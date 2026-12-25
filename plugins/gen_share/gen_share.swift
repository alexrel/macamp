import AppKit
import AVFoundation
import Foundation

enum Constants {
    static let menuID = "card"
    static let menuTitle = "Share Track..."
    static let window = "share"
    static let windowTitle = "Share Track"
    static let windowHeight = 232
    static let statusText = "status", copyKey = "copy", saveKey = "save", linkKey = "link", shareKey = "share"
    /// The card as a file for the Share menu, in the cache folder
    static let shareFolder = "share"
    static let hint = "Click a song in the playlist for its card"
    static let noSong = "Play a song or click one in the playlist"
    /// MacAmp takes pictures up to 512 points a side and 256 KB
    static let previewWidth = 512
    static let previewQuality = 0.85
    static let searchURL = "https://itunes.apple.com/search"
    /// Odesli's page for an Apple Music song: one link, every service the song is on
    static let linkURL = "https://song.link/i/"
    static let searchLimit = 25
    static let searchTimeout: TimeInterval = 15
    /// `searchLimit` songs are about 40 KB; past this the answer isn't a search result
    static let maxAnswerBytes = 1 << 20
    /// The link-preview size chats and social sites show whole
    static let width = 1200
    static let height = 630
    static let margin: CGFloat = 60
    /// The skin's window colour around the playlist colours, as Winamp's frame around its list
    static let frame: CGFloat = 16
    static let maxText = 200
    /// A cover file bigger than this is someone's poster, not worth reading
    static let maxCoverBytes = 20 << 20
    /// Folder images, by name, best first (as Winamp's Album Art plug-in looked for them)
    static let folderNames = ["cover", "folder", "front", "albumart"]
    static let folderTypes: Set<String> = ["jpg", "jpeg", "png"]
    static let folder = "Pictures/MacAmp"
    static let maxFileName = 120
}

private func send(_ object: [String: Any]) {
    guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
    data.append(0x0a)
    FileHandle.standardOutput.write(data)
}

/// The playlist's colours of the active skin (`skin` event); the base skin's until one comes
struct Palette {
    var background = NSColor.black
    var title = NSColor.white
    var text = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
    var frame = NSColor(srgbRed: 0.22, green: 0.22, blue: 0.33, alpha: 1)

    init() {}

    init(_ event: [String: Any]) {
        func color(_ key: String) -> NSColor? {
            guard var hex = event[key] as? String else { return nil }
            if hex.hasPrefix("#") { hex.removeFirst() }
            guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
            return NSColor(srgbRed: CGFloat(value >> 16 & 0xff) / 255, green: CGFloat(value >> 8 & 0xff) / 255, blue: CGFloat(value & 0xff) / 255, alpha: 1)
        }
        background = color("lcdBg") ?? background
        title = color("currentText") ?? title
        text = color("text") ?? text
        frame = color("windowBg") ?? frame
    }
}

struct Song: Equatable {
    var url: String
    var title: String
    var artist: String
    var album: String
    /// A file's path, for its cover; nil for streams and server tracks
    var path: String?

    init?(_ fields: [String: Any]) {
        guard let url = fields["url"] as? String, !url.isEmpty else { return nil }
        func text(_ key: String) -> String {
            String((fields[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ").prefix(Constants.maxText))
        }
        let name = text("title").isEmpty ? (url as NSString).lastPathComponent : text("title")
        // yt-dlp puts the video's id at the end of a name: "Song [dQw4w9WgXcQ]" (11 characters, a digit among them)
        title = name.replacingOccurrences(of: #"\s*\[(?=[^\]]*[0-9])[A-Za-z0-9_-]{11}\](?=\.\w+$|$)"#, with: "", options: .regularExpression)
        artist = text("artist")
        album = text("album")
        path = fields["file"] as? String ?? (url.hasPrefix("/") ? url : nil)
        self.url = url
    }

    var name: String { [artist, title].filter { !$0.isEmpty }.joined(separator: " - ") }

    /// "Artist - Title.png", without the characters Finder can't keep
    var fileName: String {
        let name = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return String((name.hasPrefix(".") ? "_" + name : name).prefix(Constants.maxFileName)) + ".png"
    }
}

/// A link for a song: Apple's public search finds it, song.link shows it on every service
enum SongLink {
    /// Letters and digits only, case and accents folded, "(Remastered)" and "[Live]" parts dropped; in Latin letters, as
    /// Apple's shops abroad name Кино "Kino"
    static func normalize(_ text: String) -> String {
        let plain = text.replacingOccurrences(of: #"\([^)]*\)|\[[^\]]*\]"#, with: "", options: .regularExpression)
        let latin = (plain.applyingTransform(.toLatin, reverse: false) ?? plain).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return String(latin.filter { $0.isLetter || $0.isNumber })
    }

    /// Title and artist; an untagged "Artist - Title" is split. nil without both: a title alone finds someone else's song
    static func query(_ song: Song) -> (title: String, artist: String)? {
        if !song.artist.isEmpty { return (song.title, song.artist) }
        guard let dash = song.title.range(of: " - ") else { return nil }
        let artist = song.title[..<dash.lowerBound].trimmingCharacters(in: .whitespaces)
        let title = song.title[dash.upperBound...].trimmingCharacters(in: .whitespaces)
        return artist.isEmpty || title.isEmpty ? nil : (title, artist)
    }

    static func request(title: String, artist: String, country: String?) -> URLRequest? {
        var parts = URLComponents(string: Constants.searchURL)
        parts?.queryItems = [("media", "music"), ("entity", "song"), ("limit", "\(Constants.searchLimit)"), ("term", "\(artist) \(title)")]
            .map { URLQueryItem(name: $0.0, value: $0.1) } + (country.map { [URLQueryItem(name: "country", value: $0)] } ?? [])
        let query = parts?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        parts?.percentEncodedQuery = query
        return parts?.url.map { URLRequest(url: $0, timeoutInterval: Constants.searchTimeout) }
    }

    /// The first song of that title by that artist (the artist may be one of several credited)
    static func pick(_ answer: Data, title: String, artist: String) -> String? {
        let results = (try? JSONSerialization.jsonObject(with: answer) as? [String: Any])?["results"] as? [[String: Any]] ?? []
        let (title, artist) = (normalize(title), normalize(artist))
        guard !title.isEmpty, !artist.isEmpty else { return nil }
        let found = results.first {
            guard normalize($0["trackName"] as? String ?? "") == title else { return false }
            let by = normalize($0["artistName"] as? String ?? "")
            return by == artist || (!by.isEmpty && (by.contains(artist) || artist.contains(by)))
        }
        return (found?["trackId"] as? NSNumber).map { Constants.linkURL + $0.stringValue }
    }

    private static let session = URLSession(configuration: .ephemeral)

    static func find(title: String, artist: String) async throws -> String? {
        let region = Locale.current.region?.identifier
        let country = region.flatMap { $0.count == 2 ? $0 : nil }
        guard let request = request(title: title, artist: artist, country: country) else { return nil }
        let (data, response) = try await session.data(for: request)
        // A region without Apple Music answers 400: the US list then
        if (response as? HTTPURLResponse)?.statusCode == 400, country != nil, let request = Self.request(title: title, artist: artist, country: nil) {
            return pick(try await session.data(for: request).0, title: title, artist: artist)
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= Constants.maxAnswerBytes else { throw URLError(.badServerResponse) }
        return pick(data, title: title, artist: artist)
    }
}

enum Cover {
    /// From the file's tags, else a cover image in its folder
    static func image(forFile path: String) async -> NSImage? {
        let url = URL(fileURLWithPath: path)
        if let items = try? await AVURLAsset(url: url).load(.metadata) {
            for item in items where item.commonKey == .commonKeyArtwork {
                if let data = try? await item.load(.dataValue), data.count <= Constants.maxCoverBytes, let image = NSImage(data: data) { return image }
            }
        }
        let folder = url.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let images = names.filter { Constants.folderTypes.contains(($0 as NSString).pathExtension.lowercased()) }
        for wanted in Constants.folderNames {
            guard let name = images.first(where: { ($0 as NSString).deletingPathExtension.lowercased().hasPrefix(wanted) }) else { continue }
            let file = folder.appendingPathComponent(name)
            if let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= Constants.maxCoverBytes { return NSImage(contentsOf: file) }
        }
        return nil
    }
}

enum Card {
    /// The card as PNG: the cover on the left (a note without one), the song beside it, MacAmp's icon in the corner
    static func png(_ song: Song, cover: NSImage?, palette: Palette, icon: NSImage?) -> Data? {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Constants.width, pixelsHigh: Constants.height, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        defer { NSGraphicsContext.restoreGraphicsState() }
        let bounds = NSRect(x: 0, y: 0, width: Constants.width, height: Constants.height)
        palette.frame.setFill()
        bounds.fill()
        palette.background.setFill()
        bounds.insetBy(dx: Constants.frame, dy: Constants.frame).fill()

        let side = CGFloat(Constants.height) - 2 * Constants.margin
        let art = NSRect(x: Constants.margin, y: Constants.margin, width: side, height: side)
        if let cover {
            cover.draw(in: art, from: .zero, operation: .sourceOver, fraction: 1)
        } else {
            palette.frame.setFill()
            art.fill()
            let note = NSAttributedString(string: "♪", attributes: [.font: NSFont.systemFont(ofSize: side / 2), .foregroundColor: palette.text])
            note.draw(at: NSPoint(x: art.midX - note.size().width / 2, y: art.midY - note.size().height / 2))
        }

        let left = art.maxX + Constants.margin
        let width = CGFloat(Constants.width) - left - Constants.margin
        func draw(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, top: CGFloat, lines: Int) -> CGFloat {
            guard !text.isEmpty else { return top }
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byWordWrapping
            let string = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: style])
            let height = min(string.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).height,
                             ceil(NSFont.systemFont(ofSize: size, weight: weight).boundingRectForFont.height) * CGFloat(lines))
            string.draw(with: NSRect(x: left, y: top - height, width: width, height: height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            return top - height - size * 0.4
        }
        var top = art.maxY
        top = draw(song.title, size: 60, weight: .bold, color: palette.title, top: top, lines: 3)
        top = draw(song.artist, size: 40, weight: .regular, color: palette.text, top: top, lines: 2)
        _ = draw(song.album, size: 32, weight: .regular, color: palette.text.withAlphaComponent(0.7), top: top, lines: 1)

        let mark = NSAttributedString(string: "MacAmp", attributes: [.font: NSFont.systemFont(ofSize: 26, weight: .semibold), .foregroundColor: palette.text])
        let iconSide: CGFloat = 40
        let markX = CGFloat(Constants.width) - Constants.margin - mark.size().width
        mark.draw(at: NSPoint(x: markX, y: Constants.margin + (iconSide - mark.size().height) / 2))
        icon?.draw(in: NSRect(x: markX - iconSide - 10, y: Constants.margin, width: iconSide, height: iconSide), from: .zero, operation: .sourceOver, fraction: 1)
        return bitmap.representation(using: .png, properties: [:])
    }

    /// The card small enough for the window: a JPEG, as a photo's PNG would be over the limit
    static func preview(_ png: Data) -> Data? {
        let height = Constants.previewWidth * Constants.height / Constants.width
        guard let card = NSImage(data: png),
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Constants.previewWidth, pixelsHigh: height, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        defer { NSGraphicsContext.restoreGraphicsState() }
        context.imageInterpolation = .high
        card.draw(in: NSRect(x: 0, y: 0, width: Constants.previewWidth, height: height))
        return bitmap.representation(using: .jpeg, properties: [.compressionFactor: Constants.previewQuality])
    }
}

final class SharePlugin {
    private var palette = Palette()
    private var offline = true
    private var shown = false
    /// The song on the card: the last one clicked in the playlist, started, or picked with the menu item
    private var song: Song?
    private var selected: Song?
    private var selectionKnown = false
    /// The card in the window, as Copy and Save give it
    private var png: Data?
    private var cache: URL?
    private let icon = Bundle.main.url(forResource: "icon", withExtension: "png").flatMap(NSImage.init(contentsOf:))

    func run() {
        while let line = readLine() {
            guard let data = line.data(using: .utf8),
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let name = event["event"] as? String else { continue }
            if name == "quit" { break }
            handle(name, event)
        }
        exit(0)
    }

    private func handle(_ name: String, _ event: [String: Any]) {
        func first() -> Song? { (event["tracks"] as? [[String: Any]])?.lazy.compactMap(Song.init).first }
        switch name {
        case "hello":
            offline = event["offline"] as? Bool ?? true
            cache = (event["cache"] as? String).map { URL(fileURLWithPath: $0, isDirectory: true) }
            send(["cmd": "menu", "items": [["id": Constants.menuID, "title": Constants.menuTitle, "library": true]]])
            send(["cmd": "window", "id": Constants.window, "title": Constants.windowTitle, "height": Constants.windowHeight])
            let buttons = [(Constants.copyKey, "Copy"), (Constants.saveKey, "Save"), (Constants.linkKey, "Song Link"), (Constants.shareKey, "Share...")]
            send(["cmd": "window_controls", "window": Constants.window,
                  "controls": [["id": Constants.statusText, "type": "label", "text": Constants.noSong]]
                      + buttons.map { ["id": $0.0, "type": "button", "text": $0.1, "bar": "bottom"] }])
        case "settings":
            offline = event["offline"] as? Bool ?? offline
        case "skin":
            palette = Palette(event)
            draw()
        case "track":
            if let song = Song(event) { show(song) }
        case "selection":
            select(first())
        case "menu_click" where event["id"] as? String == Constants.menuID:
            guard let song = first() else { return }
            show(song)
            send(["cmd": "window_show", "window": Constants.window])
        case "window_shown" where event["window"] as? String == Constants.window:
            shown = true
            draw()
        case "window_hidden" where event["window"] as? String == Constants.window:
            shown = false
        case "window_control":
            switch event["id"] as? String {
            case Constants.copyKey: copy()
            case Constants.saveKey: save()
            case Constants.linkKey: link()
            case Constants.shareKey: share()
            default: break
            }
        default:
            break
        }
    }

    /// What was selected before the plug-in started doesn't take the card from the song that plays
    private func select(_ next: Song?) {
        let clicked = next?.url != selected?.url && (selectionKnown || song == nil)
        selected = next
        selectionKnown = true
        if let next, clicked || next.url == song?.url { show(next) }
    }

    /// MacAmp repeats an unchanged track
    private func show(_ next: Song) {
        guard next != song else { return }
        song = next
        draw()
    }

    private func say(_ text: String) {
        send(["cmd": "window_set", "window": Constants.window, "id": Constants.statusText, "text": text])
    }

    /// The song's card into the window, while someone sees it
    private func draw() {
        guard shown else { return }
        guard let song else { return say(Constants.noSong) }
        let cover = song.path.flatMap { path in wait { await Cover.image(forFile: path) } }
        png = Card.png(song, cover: cover, palette: palette, icon: icon)
        guard let png, let preview = Card.preview(png) else { return say("The card could not be drawn.") }
        send(["cmd": "window_picture", "window": Constants.window, "image": preview.base64EncodedString(), "text": song.name])
        say(Constants.hint)
    }

    /// One thing at a time: events wait meanwhile, as they are read in order
    private func wait<T>(_ work: @escaping () async -> T) -> T {
        let done = DispatchSemaphore(value: 0)
        var result: T!
        Task {
            result = await work()
            done.signal()
        }
        done.wait()
        return result
    }

    private func copy() {
        guard let png else { return say(Constants.noSong) }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(png, forType: .png)
        say("Card copied: paste it with ⌘V.")
    }

    private func save() {
        guard let png, let song else { return say(Constants.noSong) }
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(Constants.folder, isDirectory: true)
        do {
            _ = try write(png, song, to: folder)
            say("Card saved in \(Constants.folder).")
        } catch {
            say("Not saved: \(error.localizedDescription)")
        }
    }

    /// The Mac's Share menu, which MacAmp shows: this process has no window to show it at
    private func share() {
        guard let png, let song, let folder = cache?.appendingPathComponent(Constants.shareFolder, isDirectory: true) else { return say(Constants.noSong) }
        do {
            try? FileManager.default.removeItem(at: folder) // the last card shared
            let file = try write(png, song, to: folder)
            send(["cmd": "share", "window": Constants.window, "file": file.path])
        } catch {
            say("Not shared: \(error.localizedDescription)")
        }
    }

    private func write(_ png: Data, _ song: Song, to folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(song.fileName)
        try png.write(to: file, options: .atomic)
        return file
    }

    /// The clipboard changes only once a link is found
    private func link() {
        guard let song else { return say(Constants.noSong) }
        guard !offline else { return say("No link: internet is off in Preferences.") }
        guard let (title, artist) = SongLink.query(song) else { return say("No link: the song has no artist to look for.") }
        say("Looking for the song...")
        switch wait({ () -> Result<String?, Error> in
            do { return .success(try await SongLink.find(title: title, artist: artist)) } catch { return .failure(error) }
        }) {
        case .success(let link?):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(link, forType: .string)
            say("Song link copied: paste it with ⌘V.")
        case .success(nil): say("No link: no such song on Apple Music.")
        case .failure(let error): say("No link: \(error.localizedDescription)")
        }
    }
}

/// Cards drawn with and without a cover, file names
func selfTest() {
    func check(_ ok: Bool, _ what: String) {
        guard ok else { FileHandle.standardError.write(Data("selftest failed: \(what)\n".utf8)); exit(1) }
    }
    let song = Song(["url": "/Music/a.mp3", "title": "A Very Long Title That Goes On\nAnd On", "artist": "Band/Name", "album": "Album"])!
    check(song.title == "A Very Long Title That Goes On And On" && song.path == "/Music/a.mp3", "fields read")
    check(song.fileName == "Band-Name - A Very Long Title That Goes On And On.png", "a file name without a slash (\(song.fileName))")
    check(Song(["url": "/a.mp3", "title": "Song - Cover [Yp5ueXIgHBY]"])?.title == "Song - Cover", "a video id dropped")
    check(Song(["url": "/a.mp3", "title": "Song [Bonus-Track]"])?.title == "Song [Bonus-Track]", "other brackets kept")
    check(Song(["url": "http://radio.example/live", "title": "", "artist": ""])?.path == nil, "a stream has no cover file")
    check(Song(["url": "/x/.hidden.mp3", "title": "", "artist": ""])?.fileName == "_.hidden.mp3.png", "never a hidden file")
    let palette = Palette(["lcdBg": "#102030", "currentText": "FFFFFF", "text": "#00ff00", "windowBg": "bad"])
    check(palette.background.redComponent > 0.06 && palette.background.redComponent < 0.07, "skin colours read")
    let cover = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { NSColor.red.setFill(); $0.fill(); return true }
    for art in [cover, nil] {
        guard let png = Card.png(song, cover: art, palette: palette, icon: nil), let image = NSBitmapImageRep(data: png) else { return check(false, "card drawn") }
        check(image.pixelsWide == Constants.width && image.pixelsHigh == Constants.height, "card size")
        let corner = image.colorAt(x: 2, y: 2)
        check(corner?.redComponent ?? 0 > 0.2, "the frame in the skin's window colour (base, as the bad one was skipped)")
        let inArt = image.colorAt(x: Int(Constants.margin) + 20, y: Constants.height - Int(Constants.margin) - 20)
        check(art == nil || (inArt?.redComponent ?? 0) > 0.9, "the cover drawn")
        let small = Card.preview(png).flatMap(NSBitmapImageRep.init(data:))
        check(small?.pixelsWide == Constants.previewWidth && small?.pixelsHigh == 268, "the window's picture within its limit")
    }
    check(SongLink.query(Song(["url": "/a.mp3", "title": "Air - Sexy Boy"])!)! == ("Sexy Boy", "Air"), "an untagged name split")
    check(SongLink.query(Song(["url": "/a.mp3", "title": "track01"])!) == nil, "no artist, no search")
    check(SongLink.request(title: "A+B", artist: "C&D", country: "US")?.url?.absoluteString
          == "https://itunes.apple.com/search?media=music&entity=song&limit=25&term=C%26D%20A%2BB&country=US", "the search address")
    let answer = Data(#"{"results":[{"trackId":1,"trackName":"Sexy Boy","artistName":"Tribute Band"},{"trackId":2,"trackName":"Sexy Boy (Remastered)","artistName":"AIR"},{"trackId":3,"trackName":"Kelly","artistName":"Air"}]}"#.utf8)
    check(SongLink.pick(answer, title: "Sexy boy", artist: "Air") == "https://song.link/i/2", "the artist's own song, not a cover")
    check(SongLink.pick(answer, title: "Remember", artist: "Air") == nil && SongLink.pick(Data("x".utf8), title: "a", artist: "b") == nil, "nothing found")
    check(SongLink.normalize("Группа крови") == SongLink.normalize("Gruppa Krovi"), "a name in Latin letters")
    print("gen_share selftest: ok")
}

@main
enum Main {
    static func main() {
        if CommandLine.arguments.contains("--selftest") { selfTest() } else { SharePlugin().run() }
    }
}
