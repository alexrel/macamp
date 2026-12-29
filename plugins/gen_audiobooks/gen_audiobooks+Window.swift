import AppKit

// The window's pages: rows, the cover and the week's chart, and what a click on each does

enum RowAction: Equatable {
    case none, wholeBook, chapterBar, speedBar
    case chapter(Int), mark(Mark), book(String), listen(Listen)
}

/// What the window shows now: only changes are sent
struct Sent {
    var page: String?
    var controls: NSArray?
    var picture: String?
    var rows: NSArray?
    var line: Int?
    var footer: String?
    /// Small covers by book, base64
    var covers: [String: String] = [:]
}

enum Format {
    static func clock(_ seconds: Double) -> String {
        let all = Int(max(0, seconds)), hours = all / 3600
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, all / 60 % 60, all % 60) : String(format: "%d:%02d", all / 60, all % 60)
    }

    static func time(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 1 { return seconds > 0 ? "< 1 min" : "0 min" }
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    }

    /// A speed button's id: "speed125"
    static func speedID(_ speed: Double) -> String { "speed\(Int((speed * 100).rounded()))" }

    static func speed(_ speed: Double) -> String { String(format: "%.2fx", speed) }

    static func date(_ date: Date, now: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        format.dateFormat = days == 0 ? "'Today' HH:mm" : days == 1 ? "'Yesterday' HH:mm" : "MMM d, HH:mm"
        return format.string(from: date)
    }
}

extension BooksPlugin {
    // MARK: Clicks

    func control(_ id: String) {
        notice = nil
        if let page = Page(rawValue: id) { return turn(to: page) }
        if let jump = Constants.jumps.first(where: { $0.id == id }) { return self.jump(jump.seconds) }
        if let speed = Constants.speeds.first(where: { Format.speedID($0) == id }) { return setSpeed(speed) }
        switch id {
        case "previous": if openPlace.chapter > 0 { go(to: openPlace.chapter - 1, 0) } else { go(to: 0, 0) }
        case "next": if let open, openPlace.chapter < open.chapters.count - 1 { go(to: openPlace.chapter + 1, 0) }
        case "add": addMark()
        case "remove": removeMark()
        case "time", "history":
            historyShown = id == "history"
            draw()
        default: break
        }
    }

    func click(_ line: Int) {
        guard actions.indices.contains(line) else { return }
        notice = nil
        switch actions[line] {
        case .chapter(let chapter):
            if let open { start(open, chapter: chapter, at: 0) }
            turn(to: .player)
        case .mark(let mark):
            selectedMark = mark
            play(mark.book, mark.file, mark.position)
        case .listen(let listen):
            if play(listen.book, listen.file, listen.position) { turn(to: .player) }
        case .book(let path):
            openPath = path
            selectedMark = nil
            turn(to: .player)
        case .none, .wholeBook, .chapterBar, .speedBar: break
        }
    }

    @discardableResult
    private func play(_ path: String, _ file: String, _ position: Double) -> Bool {
        guard let book = store.books.first(where: { $0.path == path }), let chapter = book.chapters.firstIndex(where: { $0.file == file }) else {
            notice = "This book is no longer in the folder"
            draw()
            return false
        }
        start(book, chapter: chapter, at: position)
        draw()
        return true
    }

    func slide(_ line: Int, level: Double, done: Bool) {
        guard actions.indices.contains(line), let open else { return }
        switch actions[line] {
        case .wholeBook: slidPlace = open.place(0, 0, moved: level * open.duration)
        case .chapterBar:
            let chapter = openPlace.chapter
            slidPlace = (chapter, level * open.chapters[chapter].duration)
        case .speedBar:
            let range = Constants.speedRange
            let speed = ((range.lowerBound + level * (range.upperBound - range.lowerBound)) / Constants.speedStep).rounded() * Constants.speedStep
            slidSpeed = (speed * 100).rounded() / 100
        default: return
        }
        notice = nil
        guard done else { return draw(after: 0) }
        let (place, speed) = (slidPlace, slidSpeed)
        (slidPlace, slidSpeed) = (nil, nil)
        if let place { go(to: place.chapter, place.position) }
        if let speed { setSpeed(speed) }
    }

    // MARK: Drawing

    func drawNow() {
        let key = page == .stats && historyShown ? "history" : page.rawValue
        let turned = sent.page != key
        sent.page = key
        sendControls()
        let picture = self.picture()
        if sent.picture != picture?.key ?? "" {
            sent.picture = picture?.key ?? ""
            var command: [String: Any] = ["cmd": "window_picture", "window": Constants.window, "image": picture?.image() ?? "", "lines": true, "text": picture?.label ?? ""]
            if page == .player { command["after"] = 1 } // the whole book above the cover, the chapter below
            output(command)
        }
        var (rows, chosen) = self.rows()
        // MacAmp takes a line of up to 1 MB: in a long list the last rows go without covers
        var room = Constants.maxCoversLength
        for index in rows.indices {
            room -= (rows[index].0["picture"] as? String)?.utf8.count ?? 0
            if room < 0 { rows[index].0["picture"] = nil }
        }
        actions = rows.map(\.1)
        let lines = rows.map(\.0) as NSArray
        if turned || sent.rows != lines {
            sent.rows = lines
            output(["cmd": "window_lines", "window": Constants.window, "lines": lines, "keep": !turned])
            if turned { sent.line = nil }
        }
        if sent.line != chosen {
            sent.line = chosen
            output(["cmd": "window_select", "window": Constants.window, "line": chosen ?? NSNull()])
        }
        if slidPlace == nil { sendFooter() } // while a bar is dragged MacAmp's 20 lines a second go to its row
    }

    private func sendControls() {
        var controls: [[String: Any]] = []
        func button(_ id: String, _ text: String, row: Int, on: Bool = false, tip: String? = nil) {
            var item: [String: Any] = ["id": id, "type": "button", "text": text, "row": row, "value": on]
            item["tip"] = tip
            controls.append(item)
        }
        func key(_ id: String, _ icon: String, _ text: String = "", tip: String) {
            controls.append(["id": id, "type": "button", "icon": icon, "text": text, "tip": tip, "width": Constants.keyWidth, "bar": "bottom", "center": true])
        }
        for item in [Page.player, .chapters, .speed] { button(item.rawValue, item.rawValue, row: 1, on: item == page) }
        for item in [Page.books, .bookmarks, .stats] { button(item.rawValue, item.rawValue, row: 2, on: item == page) }
        if page == .bookmarks {
            button("add", "Add", row: 3, tip: "Add a bookmark here")
            button("remove", "Remove", row: 3, tip: "Remove the bookmark")
        } else if page == .stats {
            button("time", "Time", row: 3, on: !historyShown)
            button("history", "History", row: 3, on: historyShown)
        }
        key("previous", "previous", tip: "Previous chapter")
        Constants.jumps.forEach { key($0.id, $0.icon, $0.text, tip: $0.tip) }
        key("next", "next", tip: "Next chapter")
        controls.append(["id": "status", "type": "label", "text": sent.footer ?? "", "row": 2, "bar": "bottom"])
        let shape = controls.map { $0.filter { $0.key != "text" } } as NSArray // the label's text goes by window_set
        guard sent.controls != shape else { return }
        sent.controls = shape
        output(["cmd": "window_controls", "window": Constants.window, "controls": controls])
    }

    func sendFooter() {
        let text = notice ?? footer()
        guard shown, text != sent.footer else { return }
        sent.footer = text
        output(["cmd": "window_set", "window": Constants.window, "id": "status", "text": text])
    }

    /// The speed the open book plays at: its own, else the player's
    var openSpeed: Double { slidSpeed ?? openPath.flatMap { store.saved.speeds[$0] } ?? rate }

    private func footer() -> String {
        if page == .books { return scanning ? "Looking for books..." : store.books.count == 1 ? "1 book" : "\(store.books.count) books" }
        guard let open else { return "" }
        let now = openPlace
        if store.saved.places[open.path]?.finished == true, !openIsPlaying { return "Finished" }
        return "Left \(Format.clock((open.duration - open.offset(now.chapter, now.position)) / openSpeed)) at \(Format.speed(openSpeed))"
    }

    /// How much of a book was heard, 0...1
    func progress(_ book: Book) -> Double {
        guard let place = store.saved.places[book.path] else { return 0 }
        if place.finished { return 1 }
        guard book.duration > 0, let chapter = book.chapters.firstIndex(where: { $0.file == place.file }) else { return 0 }
        return min(1, book.offset(chapter, place.position) / book.duration)
    }

    private typealias Row = ([String: Any], RowAction)

    /// The page's rows and the highlighted one
    private func rows() -> ([([String: Any], RowAction)], Int?) {
        switch page {
        case .books: return bookRows()
        case .stats: return (historyShown ? historyRows() : timeRows(), nil)
        case .bookmarks: return markRows()
        default: break
        }
        guard let open else { return ([(["text": "Choose a book in Books."], .none)], nil) }
        let now = openPlace
        switch page {
        case .chapters:
            return (open.chapters.enumerated().map { (["text": "\($0 + 1). \($1.title)", "right": Format.clock($1.duration)], .chapter($0)) }, now.chapter)
        case .speed:
            let range = Constants.speedRange
            let level = min(1, max(0, (openSpeed - range.lowerBound) / (range.upperBound - range.lowerBound)))
            return ([(["text": "Speed of this book", "right": Format.speed(openSpeed), "level": level, "slider": true], .speedBar),
                     (["text": "", "buttons": Constants.speeds.map { ["id": Format.speedID($0), "text": Format.speed($0), "value": abs($0 - openSpeed) < 0.001] }], .none)], nil)
        default:
            let chapter = open.chapters[now.chapter], done = open.offset(now.chapter, now.position)
            var whole: [String: Any] = ["text": "\(Format.clock(done)) / \(Format.clock(open.duration))", "right": "\(Int(open.duration > 0 ? done / open.duration * 100 : 0))%"]
            if open.duration > 0 { whole["level"] = min(1, done / open.duration); whole["slider"] = true }
            var part: [String: Any] = ["text": "\(now.chapter + 1) of \(open.chapters.count): \(chapter.title)", "right": "\(Format.clock(now.position)) / \(Format.clock(chapter.duration))"]
            if chapter.duration > 0 { part["level"] = min(1, now.position / chapter.duration); part["slider"] = true }
            return ([(whole, whole["slider"] == nil ? .none : .wholeBook), (["text": open.title, "detail": open.author], .none),
                     (part, part["slider"] == nil ? .none : .chapterBar)], nil)
        }
    }

    private func bookRows() -> ([([String: Any], RowAction)], Int?) {
        guard !store.books.isEmpty else {
            return ([(["text": scanning ? "Looking for books in" : "No books in"], .none), (["text": folder], .none), (["text": ""], .none),
                     (["text": "Each book is a folder of audio files."], .none),
                     (["text": "Set the folder in Configure:"], .none), (["text": "Preferences, Plug-ins, General Purpose."], .none)], nil)
        }
        return (store.books.map { book in
            let done = progress(book)
            return (["text": book.title, "detail": book.author, "detailRight": Format.clock(book.duration),
                     "right": done == 0 ? "New" : "\(Int(done * 100))%", "picture": smallCover(book)], .book(book.path))
        }, store.books.firstIndex { $0.path == openPath })
    }

    /// Every book's, in the order of Books
    private func markRows() -> ([Row], Int?) {
        let order = Dictionary(uniqueKeysWithValues: store.books.enumerated().map { ($1.path, $0) })
        let places = store.saved.marks.map { mark in
            let index = order[mark.book]
            return (mark: mark, book: index.map { store.books[$0] }, index: index ?? Int.max,
                    chapter: index.flatMap { store.books[$0].chapters.firstIndex { $0.file == mark.file } } ?? 0)
        }.sorted { ($0.index, $0.mark.book, $0.chapter, $0.mark.position) < ($1.index, $1.mark.book, $1.chapter, $1.mark.position) }
        guard !places.isEmpty else { return ([(["text": "No bookmarks yet."], .none)], nil) }
        return (places.map { place in
            var row: [String: Any] = ["text": place.book?.title ?? store.saved.titles[place.mark.book] ?? (place.mark.book as NSString).lastPathComponent,
                                      "detail": place.book?.chapters[place.chapter].title ?? "", "detailRight": Format.clock(place.mark.position)]
            row["picture"] = place.book.map(smallCover)
            return (row, .mark(place.mark))
        }, selectedMark.flatMap { mark in places.firstIndex { $0.mark == mark } })
    }

    private func timeRows() -> [([String: Any], RowAction)] {
        let week = store.week(ending: wall()), most = store.saved.totals.values.max() ?? 0
        var rows: [Row] = [(["text": "Today", "right": Format.time(week.last?.seconds ?? 0)], .none),
                           (["text": "Last 7 days", "right": Format.time(week.reduce(0) { $0 + $1.seconds })], .none)]
        rows += store.saved.totals.sorted { $0.value > $1.value }.map {
            (["text": store.saved.titles[$0.key] ?? ($0.key as NSString).lastPathComponent, "right": Format.time($0.value), "level": most > 0 ? $0.value / most : 0], .none)
        }
        return rows
    }

    private func historyRows() -> [([String: Any], RowAction)] {
        guard !store.saved.history.isEmpty else { return [(["text": "Nothing yet."], .none)] }
        return store.saved.history.map {
            (["text": Format.date($0.date, now: wall()), "detail": "\($0.title), \($0.chapter)", "right": Format.time($0.seconds)], .listen($0))
        }
    }

    // MARK: Pictures

    private func picture() -> (key: String, label: String, image: () -> String)? {
        if page == .player, let open {
            let playing = openIsPlaying
            return ("\(open.path) \(open.stamp) \(playing)", "\(open.title), \(playing ? "Pause" : "Play")", { [self] in
                Drawing.cover(coverData(open), title: open.title, playing: playing).flatMap(Cover.encode)?.base64EncodedString() ?? ""
            })
        }
        guard page == .stats, !historyShown else { return nil }
        let week = store.week(ending: wall())
        let ink = colors["text"] ?? "#00ff00", paper = colors["lcdBg"] ?? "#000000"
        return ("week \(week.map { Int($0.seconds / 60) }) \(ink) \(paper)", "Listening time of the last 7 days", {
            Drawing.week(week, ink: ink, paper: paper).flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }?.base64EncodedString() ?? ""
        })
    }

    private func coverData(_ book: Book) -> Data? {
        guard book.hasCover, let covers else { return nil }
        return try? Data(contentsOf: Cover.file(book.path, in: covers))
    }

    private func smallCover(_ book: Book) -> String {
        if let ready = sent.covers[book.path] { return ready }
        let image = coverData(book).flatMap { Cover.thumbnail($0, side: Cover.smallSide) } ?? Drawing.plain(book.title, side: Cover.smallSide)
        let text = image.flatMap(Cover.encode)?.base64EncodedString() ?? ""
        sent.covers[book.path] = text
        return text
    }
}

enum Drawing {
    /// The play key, a part of the cover's side
    private static let keyPart: CGFloat = 0.29
    private static let chart = NSSize(width: 510, height: 180), labelHeight: CGFloat = 34, barWidth: CGFloat = 46
    /// Dark enough for white letters
    private static let coverColors = ["#1c3c5a", "#5a2c1c", "#2c4a24", "#4a2450", "#5a4a1c", "#1c4a4a"]

    private static func image(_ size: NSSize, _ draw: () -> Void) -> CGImage? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        draw()
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }

    static func color(_ hex: String) -> NSColor {
        let value = UInt32(hex.dropFirst(), radix: 16) ?? 0
        return NSColor(srgbRed: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    /// A book without a cover: its colour and first letter, the same each time
    static func plain(_ title: String, side: Int) -> CGImage? {
        let size = NSSize(width: side, height: side)
        return image(size) {
            color(coverColors[Int(title.unicodeScalars.reduce(UInt32(0)) { ($0 &* 31) &+ $1.value } % UInt32(coverColors.count))]).setFill()
            NSRect(origin: .zero, size: size).fill()
            let letter = NSAttributedString(string: String(title.prefix(1)).uppercased(),
                                            attributes: [.font: NSFont.systemFont(ofSize: CGFloat(side) * 0.5, weight: .bold), .foregroundColor: NSColor.white])
            letter.draw(at: NSPoint(x: (size.width - letter.size().width) / 2, y: (size.height - letter.size().height) / 2))
        }
    }

    /// The cover with a play or pause key in the middle
    static func cover(_ jpeg: Data?, title: String, playing: Bool) -> CGImage? {
        guard let cover = jpeg.flatMap({ Cover.thumbnail($0, side: Cover.side) }) ?? plain(title, side: Cover.side) else { return nil }
        let size = NSSize(width: cover.width, height: cover.height)
        return image(size) {
            NSGraphicsContext.current?.cgContext.draw(cover, in: NSRect(origin: .zero, size: size))
            let keySide = min(size.width, size.height) * keyPart
            let key = NSRect(x: (size.width - keySide) / 2, y: (size.height - keySide) / 2, width: keySide, height: keySide)
            NSColor.black.withAlphaComponent(0.65).setFill()
            NSBezierPath(ovalIn: key).fill()
            NSColor.white.setFill()
            if playing {
                for x in [0.33, 0.55] { NSRect(x: key.minX + keySide * x, y: key.minY + keySide * 0.3, width: keySide * 0.12, height: keySide * 0.4).fill() }
            } else {
                let sign = NSBezierPath()
                sign.move(to: NSPoint(x: key.minX + keySide * 0.38, y: key.minY + keySide * 0.28))
                sign.line(to: NSPoint(x: key.minX + keySide * 0.38, y: key.minY + keySide * 0.72))
                sign.line(to: NSPoint(x: key.minX + keySide * 0.74, y: key.midY))
                sign.fill()
            }
        }
    }

    static func week(_ days: [(day: Date, seconds: Double)], ink: String, paper: String) -> CGImage? {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "EEE"
        let most = max(days.map(\.seconds).max() ?? 0, 60), step = chart.width / CGFloat(max(days.count, 1))
        return image(chart) {
            color(paper).setFill()
            NSRect(origin: .zero, size: chart).fill()
            for (index, day) in days.enumerated() {
                let middle = step * (CGFloat(index) + 0.5)
                color(ink).setFill()
                NSRect(x: middle - barWidth / 2, y: labelHeight, width: barWidth, height: max(2, (chart.height - labelHeight - 8) * CGFloat(day.seconds / most))).fill()
                let label = NSAttributedString(string: index == days.count - 1 ? "Today" : format.string(from: day.day),
                                               attributes: [.font: NSFont.systemFont(ofSize: 20), .foregroundColor: color(ink)])
                label.draw(at: NSPoint(x: middle - label.size().width / 2, y: 4))
            }
        }
    }
}
