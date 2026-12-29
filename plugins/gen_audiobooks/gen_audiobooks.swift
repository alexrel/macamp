import AppKit

// Audiobooks: books are folders of files. The window opens a book where it was left, jumps by seconds, minutes and
// chapters, keeps each book's speed, bookmarks, a history and the reading time. MacAmp plays the chapters from its playlist.

enum Constants {
    static let window = "books", windowTitle = "Audiobooks", windowHeight = 348
    static let folderKey = "folder", rescanKey = "rescan"
    static let defaultFolder = "~/Audiobooks"
    /// In ~/Library/Application Support: macOS and Clear cache may empty the cache folder
    static let dataFolder = "MacAmp/Plugins/com.macamp.plugin.audiobooks"
    static let coversFolder = "covers"
    /// A chapter clicked by mistake and left at once doesn't move the book's place or go into History
    static let settledSeconds = 5.0
    /// Less than this since the last count is between a new track's `state` and `track`: the position isn't this chapter's
    static let minSeconds = 0.5
    /// A pause this long, or a jump this far, starts a new line in History
    static let sessionGap = 600.0, sessionJump = 300.0
    static let saveInterval = 30.0
    /// The last chapter left this close to its end: the book is finished
    static let endSeconds = 3.0
    /// How long a chapter may take to start before the jump into it is forgotten
    static let startTimeout = 30.0
    static let maxCoversLength = 600 << 10
    static let drawDelay = 0.05, noticeTime = 4.0
    /// MacAmp drops a plug-in's lines past 20 a second: a page, up to 5 lines, waits until it surely fits, with room for the player's own
    static let linesBeforeDraw = 11, drawRetry = 0.2
    /// Six in the narrowest window
    static let keyWidth = 38
    static let speeds = [1.0, 1.25, 1.5, 1.75, 2.0]
    static let speedRange = 1.0...2.0, speedStep = 0.05
    static let jumps: [(id: String, icon: String, text: String, tip: String, seconds: Double)] = [
        ("back60", "rewind", "1m", "Back 1 minute", -60), ("back10", "back", "10s", "Back 10 seconds", -10),
        ("ahead10", "ahead", "10s", "Forward 10 seconds", 10), ("ahead60", "forward", "1m", "Forward 1 minute", 60),
    ]
}

enum Page: String, CaseIterable {
    case player = "Player", books = "Books", chapters = "Chapters", speed = "Speed", bookmarks = "Bookmarks", stats = "Stats"
}

final class BooksPlugin: @unchecked Sendable {
    /// Lines go to stdout; the self-test reads them here
    var write: ([String: Any]) -> Void = { object in
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        data.append(0x0a)
        FileHandle.standardOutput.write(data)
    }
    private var writtenAt: [TimeInterval] = []
    let queue = DispatchQueue(label: "MacAmpAudiobooks")
    var store: Store
    /// Seconds that stand still while the Mac sleeps
    let clock: () -> TimeInterval
    let wall: () -> Date
    var covers: URL?

    // The books folder
    var folder = Constants.defaultFolder
    var scanning = false
    private var scanNumber = 0
    private var chapterOf: [String: (book: Int, chapter: Int)] = [:]

    // The player
    private(set) var playing = false
    private(set) var paused = false
    private(set) var liveFile: String?
    var rate = 1.0
    private var base = 0.0, since = 0.0
    private var counted = 0.0, heard = 0.0
    private var lastHeard: Date?
    private var session: Listen?
    private var pending: (file: String, position: Double, at: TimeInterval)?
    private var playlistIndex: [String: Int] = [:]
    private var shuffle = false
    private var askedSpeed: Double?
    private var stopArmed = false
    private var savedAt = 0.0

    // The window
    var shown = false
    var page = Page.player
    var historyShown = false
    var openPath: String?
    var selectedMark: Mark?
    /// Where a bar held by the mouse is: shown at once, done when it lets go
    var slidPlace: (chapter: Int, position: Double)?, slidSpeed: Double?
    var actions: [RowAction] = []
    var colors: [String: String] = [:]
    var sent = Sent()
    /// In the bottom line for a moment
    var notice: String? {
        didSet {
            guard let shownNow = notice else { return }
            queue.asyncAfter(deadline: .now() + Constants.noticeTime) { [weak self] in
                guard let self, notice == shownNow else { return }
                notice = nil
                draw()
            }
        }
    }
    private var drawPending = false
    private var timer: DispatchSourceTimer?
    private var timerInterval = 0.0

    init(store: Store, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, wall: @escaping () -> Date = { Date() }) {
        self.store = store
        self.clock = clock
        self.wall = wall
        booksChanged()
        openPath = store.saved.places.filter { place in store.books.contains { $0.path == place.key } }.max { $0.value.date < $1.value.date }?.key
        if store.books.isEmpty { page = .books }
    }

    static func dataFolder() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent(Constants.dataFolder, isDirectory: true)
    }

    func run() {
        while let line = readLine() {
            guard let data = line.data(using: .utf8), let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let name = event["event"] as? String else { continue }
            queue.sync { handle(name, event) }
            if name == "quit" { break }
        }
        queue.sync { leave() }
        exit(0)
    }

    func handle(_ name: String, _ event: [String: Any]) {
        switch name {
        case "hello":
            covers = (event["cache"] as? String).map { URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent(Constants.coversFolder, isDirectory: true) }
            output(["cmd": "window", "id": Constants.window, "title": Constants.windowTitle, "height": Constants.windowHeight])
            readSettings(event)
            scan()
        case "settings":
            if readSettings(event) { scan() }
        case "button" where event["key"] as? String == Constants.rescanKey:
            scan()
        case "track":
            track(event)
        case "state":
            state(event["state"] as? String ?? "", at: number(event["position"]))
        case "seek":
            seeked(to: number(event["position"]))
        case "speed":
            rebase(position)
            rate = max(0.1, number(event["value"]))
            draw()
        case "options":
            shuffle = event["shuffle"] as? Bool ?? false
        case "playlist":
            readPlaylist(event["tracks"] as? [[String: Any]] ?? [])
        case "skin":
            colors = event.compactMapValues { $0 as? String }
            draw()
        case "window_shown":
            shown = true
            sent = Sent()
            draw()
            updateTimer()
        case "window_hidden":
            shown = false
            updateTimer()
        case "window_control":
            control(event["id"] as? String ?? "")
        case "picture_click" where page == .player:
            playOrPause()
        case "window_click":
            click(Int(number(event["line"])))
        case "window_slide":
            slide(Int(number(event["line"])), level: number(event["level"]), done: event["done"] as? Bool ?? true)
        case "quit":
            leave()
        default:
            break
        }
    }

    private func number(_ value: Any?) -> Double { (value as? NSNumber)?.doubleValue ?? 0 }

    // MARK: Books

    @discardableResult
    private func readSettings(_ event: [String: Any]) -> Bool {
        let text = ((event["settings"] as? [String: Any])?[Constants.folderKey] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let new = text.isEmpty ? Constants.defaultFolder : text
        defer { folder = new }
        return new != folder
    }

    /// Looks for books in the background; only new and changed ones are read, and each shows as soon as it is
    private func scan() {
        scanNumber += 1
        if store.booksFolder != folder { // another folder's books go, their places stay
            store.booksFolder = folder
            show([])
        }
        let number = scanNumber, known = Dictionary(store.books.map { ($0.path, $0) }) { first, _ in first }, covers = covers
        let root = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath, isDirectory: true)
        scanning = true
        draw()
        Task.detached(priority: .utility) { [self] in
            guard let (found, failed) = BookScanner.find(in: root) else {
                // Not connected: the books found last time stay
                return queue.async { [self] in finishScan(number, store.books) }
            }
            var books = known.values.filter { book in failed.contains { book.path == $0 || book.path.hasPrefix($0 + "/") } }
            for item in found {
                if let book = known[item.path], book.stamp == item.stamp,
                   !book.hasCover || covers.map({ FileManager.default.fileExists(atPath: Cover.file(book.path, in: $0).path) }) ?? true {
                    books.append(book)
                    continue
                }
                books.append(await BookScanner.read(item, root: root, covers: covers))
                let far = books
                guard queue.sync(execute: { number == scanNumber }) else { return } // another scan took over
                queue.async { [self] in if number == scanNumber { show(far + store.books.filter { old in !far.contains { $0.path == old.path } }) } }
            }
            let all = books
            queue.async { [self] in finishScan(number, all) }
        }
    }

    private func finishScan(_ number: Int, _ books: [Book]) {
        guard number == scanNumber else { return }
        scanning = false
        show(books)
        if let error = store.saveBooks() { log("books not saved: \(error.localizedDescription)") }
    }

    func show(_ books: [Book]) {
        store.books = books.sorted {
            let authors = $0.author.localizedStandardCompare($1.author)
            return (authors == .orderedSame ? $0.title.localizedStandardCompare($1.title) : authors) == .orderedAscending
        }
        sent.covers = [:]
        booksChanged()
        followFiles()
        applySpeed() // the chapter that plays may be a book's now, or its folder went
        armStop()
        updateTimer()
        draw()
    }

    private func booksChanged() {
        chapterOf = [:]
        for (index, book) in store.books.enumerated() {
            for (chapter, item) in book.chapters.enumerated() { chapterOf[item.file] = (index, chapter) }
        }
    }

    /// Folders grouped otherwise make another book of the same files: its place, speed, bookmarks and history go with them
    private func followFiles() {
        let known = Set(store.books.map(\.path)), saved = store.saved
        let kept = saved.places.map { ($0.key, $0.value.file) } + saved.marks.map { ($0.book, $0.file) } + saved.history.map { ($0.book, $0.file) }
        var moved: [String: Book] = [:]
        for (book, file) in kept where !known.contains(book) { if let at = chapterOf[file] { moved[book] = store.books[at.book] } }
        guard !moved.isEmpty else { return }
        for (old, book) in moved {
            if let place = store.saved.places.removeValue(forKey: old), place.date > store.saved.places[book.path]?.date ?? .distantPast { store.saved.places[book.path] = place }
            if let speed = store.saved.speeds.removeValue(forKey: old), store.saved.speeds[book.path] == nil { store.saved.speeds[book.path] = speed }
            if let seconds = store.saved.totals.removeValue(forKey: old) { store.saved.totals[book.path, default: 0] += seconds }
            store.saved.titles[old] = nil
            store.saved.titles[book.path] = book.title
        }
        for index in store.saved.marks.indices { if let book = moved[store.saved.marks[index].book] { store.saved.marks[index].book = book.path } }
        for index in store.saved.history.indices {
            guard let book = moved[store.saved.history[index].book] else { continue }
            store.saved.history[index].book = book.path
            store.saved.history[index].title = book.title
        }
        openPath = openPath.map { moved[$0]?.path ?? $0 }
        save()
    }

    /// The book and chapter the player has now
    var live: (book: Book, chapter: Int)? {
        liveFile.flatMap { chapterOf[$0] }.map { (store.books[$0.book], $0.chapter) }
    }

    /// The book the window shows
    var open: Book? { openPath.flatMap { path in store.books.first { $0.path == path } } }

    /// Where the open book is: with the player, else where it was left
    var openPlace: (chapter: Int, position: Double) {
        guard let open else { return (0, 0) }
        if let slidPlace { return slidPlace }
        if let live, live.book.path == open.path, playing || paused { return (live.chapter, position) }
        guard let place = store.saved.places[open.path], let chapter = open.chapters.firstIndex(where: { $0.file == place.file }) else { return (0, 0) }
        return (chapter, place.position)
    }

    var openIsPlaying: Bool { playing && live?.book.path == openPath && openPath != nil }

    // MARK: Following the player

    var position: Double {
        let now = base + (playing ? (clock() - since) * rate : 0)
        guard let live, live.book.chapters[live.chapter].duration > 0 else { return now }
        return min(now, live.book.chapters[live.chapter].duration)
    }

    private func rebase(_ position: Double) {
        base = max(0, position)
        since = clock()
    }

    private func track(_ event: [String: Any]) {
        let file = event["stream"] as? Bool == true ? nil : event["file"] as? String ?? event["url"] as? String
        guard file != liveFile else { return startPending() } // MacAmp repeats an unchanged track
        settle()
        liveFile = file
        heard = 0
        rebase(0)
        counted = clock()
        if let live { learn(number(event["duration"]), of: live) }
        if !continues(at: pending?.file == file ? pending?.position ?? 0 : 0) { session = nil }
        if let live, playing || pending?.file == file { openPath = live.book.path }
        applySpeed()
        armStop()
        startPending()
        updateTimer()
        draw()
    }

    /// The chapter that starts at `position` goes on from where the last line of History ends
    private func continues(at position: Double) -> Bool {
        guard let live, let session, session.book == live.book.path,
              let chapter = live.book.chapters.firstIndex(where: { $0.file == session.file }) else { return false }
        return abs(live.book.offset(live.chapter, position) - live.book.offset(chapter, session.position)) < Constants.sessionJump
    }

    /// MacAmp read a length the scan couldn't
    private func learn(_ duration: Double, of place: (book: Book, chapter: Int)) {
        guard duration > 0, place.book.chapters[place.chapter].duration <= 0,
              let index = store.books.firstIndex(where: { $0.path == place.book.path }) else { return }
        store.books[index].chapters[place.chapter].duration = duration
    }

    private func state(_ state: String, at position: Double) {
        let now = state == "playing"
        // Another track starts with "playing" at 0 and only then its `track`: 0 isn't a place in the chapter still here
        if playing { settle() }
        if now, abs(position - self.position) > Constants.settledSeconds { heard = 0 }
        playing = now
        paused = state == "paused"
        if state == "stopped" {
            heard = 0
            if stopArmed { disarmStop() }
        } else { rebase(position) }
        counted = clock()
        if now {
            if let live { openPath = live.book.path }
            applySpeed()
            armStop()
            startPending()
        }
        updateTimer()
        draw()
    }

    private func seeked(to position: Double) {
        if abs(position - self.position) > Constants.sessionJump { settle(); session = nil }
        rebase(position)
        draw()
    }

    /// The time heard so far goes into the book's place, the statistics and History, and to disk
    private func settle() {
        count()
        if let live, live.chapter == live.book.chapters.count - 1, live.book.chapters[live.chapter].duration > 0,
           position >= live.book.chapters[live.chapter].duration - Constants.endSeconds {
            store.saved.places[live.book.path]?.finished = true
        }
        save()
    }

    private func count() {
        let now = clock(), date = wall()
        defer { counted = now }
        guard playing, let live else { return }
        let seconds = now - counted
        guard seconds >= Constants.minSeconds else { return }
        heard += seconds
        store.add(seconds: seconds, book: live.book, on: date)
        let chapter = live.book.chapters[live.chapter]
        if heard >= Constants.settledSeconds {
            store.saved.places[live.book.path] = Place(file: chapter.file, position: position, date: date)
        }
        if let last = lastHeard, date.timeIntervalSince(last) - seconds > Constants.sessionGap { session = nil }
        lastHeard = date
        var listen = session ?? Listen(date: date.addingTimeInterval(-seconds), book: live.book.path, title: live.book.title,
                                       file: chapter.file, chapter: chapter.title, position: 0, seconds: 0)
        let known = listen.seconds >= Constants.settledSeconds
        listen.file = chapter.file
        listen.chapter = chapter.title
        listen.position = position
        listen.seconds += seconds
        session = listen
        guard listen.seconds >= Constants.settledSeconds else { return }
        if known, !store.saved.history.isEmpty { store.saved.history[0] = listen } else { store.saved.history.insert(listen, at: 0) }
        store.saved.history.removeLast(max(0, store.saved.history.count - Store.historyLimit))
    }

    func save() {
        savedAt = clock()
        if let error = store.save() { notice = "Not saved: \(error.localizedDescription)" }
    }

    private func leave() {
        if playing { settle() }
        playing = false
    }

    /// Ticks only while a book plays: every second for the clock on the Player page, else to save its place
    private func updateTimer() {
        let wanted = playing && live != nil ? (shown && page == .player ? 1 : Constants.saveInterval) : 0
        guard wanted != timerInterval else { return }
        timerInterval = wanted
        timer?.cancel()
        timer = nil
        guard wanted > 0 else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + wanted, repeating: wanted, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    private func tick() {
        count()
        if clock() - savedAt >= Constants.saveInterval { save() }
        draw()
    }

    // MARK: Driving the player

    /// Each book's speed while it plays; the player's own for the rest
    private func applySpeed() {
        let wanted = live.flatMap { store.saved.speeds[$0.book.path] }
        guard wanted != askedSpeed else { return }
        askedSpeed = wanted
        output(["cmd": "speed", "value": wanted ?? NSNull()])
    }

    /// The book ends with its last chapter: music after it in the playlist doesn't start
    private func armStop() {
        let last = playing && live.map { $0.chapter == $0.book.chapters.count - 1 } == true
        if last, !stopArmed {
            stopArmed = true
            output(["cmd": "stop_after_current", "on": true])
        } else if !last, stopArmed { disarmStop() }
    }

    private func disarmStop() {
        stopArmed = false
        output(["cmd": "stop_after_current", "on": false])
    }

    private func readPlaylist(_ tracks: [[String: Any]]) {
        playlistIndex = [:]
        for track in tracks {
            guard let file = track["file"] as? String, let index = (track["index"] as? NSNumber)?.intValue, playlistIndex[file] == nil else { continue }
            playlistIndex[file] = index
        }
    }

    private func startPending() {
        guard playing, let wanted = pending, wanted.file == liveFile else { return }
        pending = nil
        guard clock() - wanted.at < Constants.startTimeout, wanted.position > 0 else { return }
        output(["cmd": "seek", "seconds": wanted.position])
        rebase(wanted.position)
    }

    func playOrPause() {
        guard let open else { return }
        if live?.book.path == open.path, playing || paused {
            output(["cmd": playing ? "pause" : "play"])
            return
        }
        let place = store.saved.places[open.path]?.finished == true ? (0, 0) : openPlace
        start(open, chapter: place.0, at: place.1)
    }

    /// Plays a book from a place: its chapters go to the end of the playlist unless this one is there
    func start(_ book: Book, chapter: Int, at position: Double) {
        guard book.chapters.indices.contains(chapter) else { return }
        openPath = book.path
        let file = book.chapters[chapter].file
        if file == liveFile, playing || paused {
            seek(to: position)
            if paused { output(["cmd": "play"]) }
            return
        }
        guard FileManager.default.fileExists(atPath: file) else {
            notice = "The book's files aren't there: is the drive connected?"
            return draw()
        }
        pending = (file, position, clock())
        if shuffle {
            output(["cmd": "options", "shuffle": false])
            notice = "Shuffle is off: chapters play in order"
        }
        if let index = playlistIndex[file] {
            output(["cmd": "play", "index": index])
        } else {
            output(["cmd": "enqueue", "urls": book.chapters.map { URL(fileURLWithPath: $0.file).absoluteString }, "play": chapter + 1])
        }
        draw()
    }

    private func seek(to position: Double) {
        output(["cmd": "seek", "seconds": position])
        seeked(to: position)
    }

    /// Moves the open book: the player when it has it, else the place it will start from
    func go(to chapter: Int, _ position: Double) {
        guard let open else { return }
        if live?.book.path == open.path, playing || paused {
            if live?.chapter == chapter { seek(to: position) } else { start(open, chapter: chapter, at: position) }
            return
        }
        store.saved.places[open.path] = Place(file: open.chapters[chapter].file, position: position, date: wall())
        save()
        draw()
    }

    func jump(_ seconds: Double) {
        guard let open else { return }
        let now = openPlace, target = open.place(now.chapter, now.position, moved: seconds)
        go(to: target.chapter, target.position)
    }

    func setSpeed(_ speed: Double) {
        guard let open else { return }
        store.saved.speeds[open.path] = speed
        save()
        applySpeed()
        draw()
    }

    func addMark() {
        guard let open else { return }
        let now = openPlace
        let mark = Mark(book: open.path, file: open.chapters[now.chapter].file, position: now.position, date: wall())
        store.saved.marks.append(mark)
        selectedMark = mark
        notice = "Bookmark added"
        save()
        draw()
    }

    func removeMark() {
        guard let selectedMark else { notice = "Click a bookmark first"; return draw() }
        store.saved.marks.removeAll { $0 == selectedMark }
        self.selectedMark = nil
        save()
        draw()
    }

    func turn(to page: Page) {
        self.page = page
        (slidPlace, slidSpeed) = (nil, nil)
        actions = [] // until the page is drawn, a click is on the last one's rows
        updateTimer()
        draw()
    }

    func output(_ line: [String: Any]) {
        writtenAt = writtenAt.filter { clock() - $0 < 1 } + [clock()]
        write(line)
    }

    /// Changes in a burst draw the window once
    func draw(after delay: TimeInterval = Constants.drawDelay) {
        guard shown, !drawPending else { return }
        drawPending = true
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            drawPending = false
            if writtenAt.filter({ self.clock() - $0 < 1 }).count > Constants.linesBeforeDraw { draw(after: Constants.drawRetry) } else if shown { drawNow() }
        }
    }
}

func log(_ text: String) { FileHandle.standardError.write(Data("gen_audiobooks: \(text)\n".utf8)) }

@main
enum Main {
    static func main() {
        if CommandLine.arguments.contains("--selftest") { selfTest() } else { BooksPlugin(store: Store(folder: BooksPlugin.dataFolder())).run() }
    }
}
