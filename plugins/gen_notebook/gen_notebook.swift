import AppKit
import Foundation

enum Constants {
    static let windowID = "notebook"
    static let windowTitle = "Track Notebook"
    static let windowHeight = 232
    static let menuID = "note"
    static let menuTitle = "Add to Track Notebook"
    /// ~/Library/Application Support/<this>/notes.json: notes are the user's own, macOS may empty the cache folder
    static let dataFolder = "MacAmp/Plugins/com.macamp.plugin.notebook"
    static let file = "notes.json"
    static let findKey = "find", exportKey = "export", exportFolderKey = "exportFolder"
    static let defaultExportFolder = "~/Music"
    /// A lines window shows at most 2,000 lines: the oldest notes go first
    static let maxNotes = 2000
    static let maxText = 200
    static let timeFormat = "yyyy-MM-dd HH:mm"
    static let fileTimeFormat = "yyyy-MM-dd HH-mm-ss"
}

/// Where Find looks a song up, by the setting's choices
enum SongFinder: String {
    case appleMusic = "Apple Music"
    case youTube = "YouTube"

    func url(_ song: String) -> URL? {
        let (page, key) = self == .appleMusic ? ("https://music.apple.com/search", "term") : ("https://www.youtube.com/results", "search_query")
        var parts = URLComponents(string: page)
        parts?.queryItems = [URLQueryItem(name: key, value: song)]
        // URLComponents leaves +, which a query reads as a space
        let query = parts?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        parts?.percentEncodedQuery = query
        return parts?.url
    }
}

private func send(_ object: [String: Any]) {
    guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
    data.append(0x0a)
    FileHandle.standardOutput.write(data)
}

/// What was playing, and when: for radio, the song the station announced and the station
struct Note: Codable, Equatable {
    var time: Date
    var artist: String
    var title: String
    /// The station's name for a stream's song, else empty
    var station: String
    /// A file's path or a stream's address, to enqueue it again
    var url: String
    var stream: Bool

    /// "Artist - Title", or the part there is
    var song: String { [artist, title].filter { !$0.isEmpty }.joined(separator: " - ") }

    func line(_ format: DateFormatter) -> String {
        format.string(from: time) + "  " + song + (station.isEmpty || station == song ? "" : "  (\(station))")
    }

    /// From a `track` event's fields; nil without a url
    init?(_ fields: [String: Any], station: String = "", time: Date = Date()) {
        guard let url = fields["url"] as? String, !url.isEmpty else { return nil }
        func text(_ key: String) -> String {
            String((fields[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ").prefix(Constants.maxText))
        }
        self.time = time
        artist = text("artist")
        title = text("title").isEmpty ? (url as NSString).lastPathComponent : text("title")
        self.station = String(station.prefix(Constants.maxText))
        self.url = url
        stream = fields["stream"] as? Bool ?? false
    }
}

/// The notes, newest first, kept on this Mac
struct Notebook {
    var notes: [Note] = []
    let file: URL?

    init(folder: URL?) {
        file = folder?.appendingPathComponent(Constants.file)
        guard let file, let data = try? Data(contentsOf: file) else { return }
        if let saved = try? Self.decoder.decode([Note].self, from: data) {
            notes = Array(saved.prefix(Constants.maxNotes))
        } else { // unreadable: kept beside, the next save must not overwrite it
            try? FileManager.default.moveItem(at: file, to: file.appendingPathExtension("bad-\(Int(Date().timeIntervalSince1970))"))
        }
    }

    static func dataFolder() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent(Constants.dataFolder, isDirectory: true)
    }

    func csv(_ format: DateFormatter) -> String {
        /// Quoted; a title a station sent must not run as a formula in a spreadsheet
        func cell(_ text: String) -> String {
            let safe = text.first.map { "=+-@\t\r".contains($0) } == true ? "'" + text : text
            return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let rows = notes.map { [format.string(from: $0.time), $0.artist, $0.title, $0.station, $0.url].map(cell).joined(separator: ",") }
        return (["Time,Artist,Title,Station,Address"] + rows).joined(separator: "\r\n") + "\r\n"
    }

    mutating func add(_ new: [Note]) {
        notes = Array((new.reversed() + notes).prefix(Constants.maxNotes))
    }

    /// Returns the error, if any: the notes stay in memory
    func save() -> Error? {
        guard let file else { return nil }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Self.encoder.encode(notes).write(to: file, options: .atomic)
            return nil
        } catch { return error }
    }

    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }()
    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
}

final class NotebookPlugin {
    private var notebook = Notebook(folder: nil)
    /// The last `track` event, and the name a stream had before its station announced a song
    private var playing: [String: Any]?
    private var stations: [String: String] = [:]
    private var selected: Int?
    private var shown = false
    private var finder = SongFinder.appleMusic
    private var exportFolder = Constants.defaultExportFolder
    private let format: DateFormatter = { let f = DateFormatter(); f.dateFormat = Constants.timeFormat; return f }()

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

    func handle(_ name: String, _ event: [String: Any]) {
        switch name {
        case "hello":
            notebook = Notebook(folder: Notebook.dataFolder())
            read(event["settings"] as? [String: Any] ?? [:])
            send(["cmd": "menu", "items": [["id": Constants.menuID, "title": Constants.menuTitle, "library": true]]])
            send(["cmd": "window", "id": Constants.windowID, "title": Constants.windowTitle, "height": Constants.windowHeight])
            send(["cmd": "window_controls", "window": Constants.windowID, "controls": [
                ["id": "note", "type": "button", "text": "Note"],
                ["id": "enqueue", "type": "button", "text": "Enqueue"],
                ["id": "find", "type": "button", "text": "Find"],
                ["id": "copy", "type": "button", "text": "Copy"],
                ["id": "remove", "type": "button", "text": "Remove"],
                ["id": "status", "type": "label", "text": "", "bar": "bottom"],
            ]])
        case "settings":
            read(event["settings"] as? [String: Any] ?? [:])
        case "button":
            if event["key"] as? String == Constants.exportKey { export() }
        case "track":
            guard let url = event["url"] as? String else { return }
            // A stream's first title is its playlist name; the station's announced songs come later with the same url
            if event["stream"] as? Bool == true, stations[url] == nil { stations[url] = event["title"] as? String ?? "" }
            playing = event
        case "menu_click":
            guard event["id"] as? String == Constants.menuID else { return }
            add((event["tracks"] as? [[String: Any]] ?? []).compactMap { Note($0) })
        case "window_shown":
            shown = true
            draw()
        case "window_hidden":
            shown = false
        case "window_click":
            guard let line = (event["line"] as? NSNumber)?.intValue, notebook.notes.indices.contains(line) else { return }
            selected = line
            send(["cmd": "window_select", "window": Constants.windowID, "line": line])
        case "window_control":
            control(event["id"] as? String ?? "")
        default:
            break
        }
    }

    private func read(_ settings: [String: Any]) {
        finder = (settings[Constants.findKey] as? String).flatMap(SongFinder.init) ?? finder
        let folder = (settings[Constants.exportFolderKey] as? String ?? "").trimmingCharacters(in: .whitespaces)
        exportFolder = folder.isEmpty ? Constants.defaultExportFolder : folder
    }

    /// Configure ▸ Export notes: a new CSV file each time, shown in Finder
    private func export() {
        guard !notebook.notes.isEmpty else { return send(["cmd": "status", "text": "Track Notebook: no notes to export."]) }
        let name = DateFormatter()
        name.locale = Locale(identifier: "en_US_POSIX")
        name.dateFormat = Constants.fileTimeFormat
        let folder = URL(fileURLWithPath: (exportFolder as NSString).expandingTildeInPath, isDirectory: true)
        let file = folder.appendingPathComponent("Track Notebook \(name.string(from: Date())).csv")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // The mark at the start tells Excel the text is UTF-8
            try Data(("\u{FEFF}" + notebook.csv(format)).utf8).write(to: file, options: .withoutOverwriting)
            NSWorkspace.shared.activateFileViewerSelecting([file])
            send(["cmd": "status", "text": "Track Notebook: exported to \(file.lastPathComponent)"])
        } catch {
            send(["cmd": "status", "text": "Track Notebook: not exported: \(error.localizedDescription)"])
        }
    }

    private func control(_ id: String) {
        switch id {
        case "note":
            guard let playing, let note = Note(playing, station: playing["stream"] as? Bool == true ? stations[playing["url"] as? String ?? ""] ?? "" : "") else {
                return status("Nothing is playing.")
            }
            add([note])
        case "enqueue":
            guard let note = selectedNote else { return status("Click a note first.") }
            guard note.stream ? note.url.lowercased().hasPrefix("http") : note.url.hasPrefix("/") else {
                return status("Enqueue it from where you found it: MacAmp can't add it here.")
            }
            send(["cmd": "enqueue", "url": note.stream ? note.url : URL(fileURLWithPath: note.url).absoluteString])
            status("Enqueued: \(note.song)")
        case "find":
            guard let note = selectedNote else { return status("Click a note first.") }
            guard let url = finder.url(note.song), NSWorkspace.shared.open(url) else { return status("The browser didn't open.") }
            status("Looking on \(finder.rawValue): \(note.song)")
        case "copy":
            guard let note = selectedNote else { return status("Click a note first.") }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(note.song, forType: .string)
            status("Copied: \(note.song)")
        case "remove":
            guard let selected, notebook.notes.indices.contains(selected) else { return status("Click a note first.") }
            notebook.notes.remove(at: selected)
            self.selected = nil
            save()
        default:
            break
        }
    }

    private var selectedNote: Note? { selected.flatMap { notebook.notes.indices.contains($0) ? notebook.notes[$0] : nil } }

    private func add(_ notes: [Note]) {
        guard !notes.isEmpty else { return }
        notebook.add(notes)
        selected = nil
        send(["cmd": "window_show", "window": Constants.windowID])
        save()
    }

    private func save() {
        if let error = notebook.save() { status("Could not save the notes: \(error.localizedDescription)") } else { draw() }
    }

    private func draw() {
        guard shown else { return }
        send(["cmd": "window_lines", "window": Constants.windowID, "lines": notebook.notes.map { $0.line(format) }])
        status(notebook.notes.count == 1 ? "1 note" : "\(notebook.notes.count) notes")
    }

    private func status(_ text: String) {
        send(["cmd": "window_set", "window": Constants.windowID, "id": "status", "text": text])
    }
}

/// Notes made from track events, saved and read back
func selfTest() {
    func check(_ ok: Bool, _ what: String) {
        guard ok else { FileHandle.standardError.write(Data("selftest failed: \(what)\n".utf8)); exit(1) }
    }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gen_notebook-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let format = DateFormatter()
    format.dateFormat = Constants.timeFormat
    format.timeZone = TimeZone(identifier: "UTC")
    let time = Date(timeIntervalSince1970: 1_766_239_380) // 2025-12-20 14:03 UTC
    let song = Note(["url": "http://radio.example/live", "title": "Song\nTitle", "artist": " Band ", "stream": true], station: "Radio X", time: time)
    check(song?.line(format) == "2025-12-20 14:03  Band - Song Title  (Radio X)", "a station's song, its station and the time (\(song?.line(format) ?? "nil"))")
    let file = Note(["url": "/Music/untagged.mp3", "title": "", "artist": "", "stream": false], time: time)
    check(file?.line(format) == "2025-12-20 14:03  untagged.mp3", "an untagged file by its name")
    check(Note(["title": "No url"]) == nil, "no url, no note")
    var book = Notebook(folder: folder)
    check(book.notes.isEmpty, "a new notebook is empty")
    book.add([file!, song!])
    check(book.notes.map(\.url) == ["http://radio.example/live", "/Music/untagged.mp3"], "newest first")
    check(book.save() == nil, "saved")
    check(Notebook(folder: folder).notes == book.notes, "read back as saved")
    book.add(Array(repeating: file!, count: Constants.maxNotes))
    check(book.notes.count == Constants.maxNotes && book.notes.last == file, "the oldest go past \(Constants.maxNotes)")
    var odd = Notebook(folder: nil)
    odd.add([Note(["url": "http://r/1", "title": "=1+1, \"x\"", "artist": "Band"], station: "Radio X", time: time)!])
    check(odd.csv(format) == "Time,Artist,Title,Station,Address\r\n\"2025-12-20 14:03\",\"Band\",\"'=1+1, \"\"x\"\"\",\"Radio X\",\"http://r/1\"\r\n",
          "CSV quoted, no formulas (\(odd.csv(format)))")
    check(SongFinder.appleMusic.url("A+B & C")?.absoluteString == "https://music.apple.com/search?term=A%2BB%20%26%20C", "Apple Music's search")
    check(SongFinder.youTube.url("Кино")?.absoluteString == "https://www.youtube.com/results?search_query=%D0%9A%D0%B8%D0%BD%D0%BE", "YouTube's search")
    try? Data("{broken".utf8).write(to: folder.appendingPathComponent(Constants.file))
    check(Notebook(folder: folder).notes.isEmpty, "an unreadable file reads as no notes")
    check((try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.contains { $0.contains(".bad-") } == true, "and is kept beside")
    print("gen_notebook selftest: ok")
}

@main
enum Main {
    static func main() {
        if CommandLine.arguments.contains("--selftest") { selfTest() } else { NotebookPlugin().run() }
    }
}
