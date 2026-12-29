import AVFoundation
import Foundation

/// The plug-in with a clock of its own, lines read here: places, speed, jumps, history, reading time, the scan of a folder
func selfTest() {
    func check(_ ok: Bool, _ what: String) {
        guard ok else { log("selftest failed: \(what)"); exit(1) }
    }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("gen_audiobooks-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }

    // A scan: a book in parts, one that is a file, a folder without audio
    let shelf = root.appendingPathComponent("Shelf")
    func sound(_ path: String, seconds: Double) {
        let file = shelf.appendingPathComponent(path)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let format = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * 8000))!
        buffer.frameLength = buffer.frameCapacity
        try? AVAudioFile(forWriting: file, settings: format.settings).write(from: buffer)
    }
    sound("A. Marlow/The Road/CD1/01.wav", seconds: 2)
    sound("A. Marlow/The Road/CD1/02.wav", seconds: 1)
    sound("A. Marlow/The Road/CD2/01.wav", seconds: 3)
    sound("Single.wav", seconds: 1)
    // Folders named by a number alone; an old Russian tag: Windows-1251 letters said to be Latin-1
    sound("Tale/2/01.wav", seconds: 1)
    let windows = "Свобода от известного".data(using: .windowsCP1251)!
    let frame = Data("TALB".utf8) + Data([0, 0, 0, UInt8(windows.count + 1), 0, 0, 0]) + windows
    let silence = Data([0xFF, 0xFB, 0x90, 0x00]) + Data(count: 413) // one MPEG frame, 128 kbit/s at 44.1 kHz
    let tagged = Data("ID3".utf8) + Data([3, 0, 0, 0, 0, 0, UInt8(frame.count)]) + frame + (0..<40).reduce(into: Data()) { data, _ in data += silence }
    try? FileManager.default.createDirectory(at: shelf.appendingPathComponent("Tale/1"), withIntermediateDirectories: true)
    try? tagged.write(to: shelf.appendingPathComponent("Tale/1/01.mp3"))
    try? FileManager.default.createDirectory(at: shelf.appendingPathComponent("Empty"), withIntermediateDirectories: true)
    check(BookScanner.find(in: root.appendingPathComponent("Gone")) == nil, "a folder that isn't there isn't an empty one")
    let found = BookScanner.find(in: shelf)?.books ?? []
    check(found.map { ($0.path as NSString).lastPathComponent } == ["Single.wav", "The Road", "Tale"], "three books (\(found.map(\.path)))")
    var read: [Book] = []
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        var books: [Book] = []
        for item in found { books.append(await BookScanner.read(item, root: shelf, covers: nil)) }
        read = books
        done.signal()
    }
    done.wait()
    check(read[1].title == "The Road" && read[1].author == "A. Marlow" && read[1].chapters.map { $0.duration.rounded() } == [2, 1, 3],
          "parts are one book, in order, with lengths (\(read[1]))")
    check(read[1].chapters.map(\.title) == ["CD1 / 01", "CD1 / 02", "CD2 / 01"], "chapters named alike tell their part")
    check(read[0].title == "Single" && read[0].author.isEmpty, "a file is a book")
    check(read[2].title == "Свобода от известного" && read[2].chapters.count == 2, "a Russian tag reads as Russian (\(read[2]))")
    check(BookScanner.isPart("Disc 2") && BookScanner.isPart("Диск1") && BookScanner.isPart("9") && !BookScanner.isPart("1984") && !BookScanner.isPart("CD stories"), "part folders by name")

    // Listening
    let files = (1...3).map { root.appendingPathComponent("b\($0).mp3").path }
    files.forEach { FileManager.default.createFile(atPath: $0, contents: Data()) }
    let book = Book(path: root.path + "/Book", title: "Book", author: "", chapters: files.enumerated().map { Chapter(file: $1, title: "Ch \($0 + 1)", duration: 1000) }, stamp: "", hasCover: false)
    check(book.place(1, 5, moved: -10) == (0, 995) && book.place(0, 995, moved: 10) == (1, 5) && book.place(0, 5, moved: -60) == (0, 0)
          && book.place(2, 990, moved: 60) == (2, 999), "jumps cross chapters and stop at the ends")
    var now = 1000.0
    let start = Date(timeIntervalSince1970: 1_798_000_000)
    let data = root.appendingPathComponent("data")
    var store = Store(folder: data)
    store.books = [book]
    let plugin = BooksPlugin(store: store, clock: { now }, wall: { start.addingTimeInterval(now - 1000) })
    var sent: [[String: Any]] = []
    plugin.write = { sent.append($0) }
    func commands() -> [String] { defer { sent = [] }; return sent.map { line in
        ["cmd", "seconds", "value", "index", "on"].compactMap { line[$0] }.map { $0 is Bool ? ($0 as? Bool == true ? "1" : "0") : "\($0)" }.joined(separator: " ")
    } }
    func track(_ file: String) { plugin.handle("track", ["url": file, "file": file, "duration": 1000, "stream": false]) }
    func state(_ state: String, _ position: Double) { plugin.handle("state", ["state": state, "position": position]) }
    func place() -> Place? { plugin.store.saved.places[book.path] }

    plugin.openPath = book.path
    plugin.playOrPause()
    check(sent.last?["cmd"] as? String == "enqueue" && (sent.last?["urls"] as? [String])?.count == 3 && sent.last?["play"] as? Int == 1, "a new book goes to the playlist from its start")
    _ = commands()
    state("playing", 0)
    track(files[0])
    now += 100
    plugin.setSpeed(1.5)
    check(commands() == ["speed 1.5"], "the book's speed")
    plugin.handle("speed", ["value": 1.5])
    now += 100
    check(plugin.position == 250, "100 s at 1x and 100 at 1.5x (\(plugin.position))")
    state("paused", 250)
    check(place()?.position == 250 && place()?.file == files[0], "a pause keeps the place")
    check(plugin.store.saved.totals[book.path] == 200 && plugin.store.week(ending: plugin.wall()).last?.seconds == 200, "reading time is the clock's")

    // Other music: the book's place stays, the speed goes back
    state("playing", 0)
    track("/Music/song.mp3")
    check(place()?.position == 250 && commands() == ["speed <null>"], "music leaves the book alone")
    now += 60
    state("stopped", 0)
    check(plugin.store.saved.totals[book.path] == 200, "music isn't reading")

    // Back to the book from its window: the chapter plays from the playlist, then jumps to the place
    plugin.handle("playlist", ["tracks": files.enumerated().map { ["file": $1, "url": $1, "index": $0 + 5] }])
    plugin.playOrPause()
    check(commands() == ["play 5"], "found in the playlist")
    state("playing", 0)
    track(files[0])
    check(commands() == ["speed 1.5", "seek 250.0"] && plugin.position == 250, "goes on from the place")
    now += 20
    plugin.jump(-60)
    check(commands() == ["seek 220.0"], "back a minute")
    now += 1
    state("stopped", 0)
    check(place()?.position == 221.5, "Stop keeps the place (\(place()?.position ?? -1))")

    // A chapter clicked by mistake for a moment
    state("playing", 0)
    track(files[2])
    check(commands().contains("stop_after_current 1"), "the book ends with its last chapter")
    now += 2
    state("stopped", 0)
    check(place()?.file == files[0], "a moment in another chapter doesn't move the place")
    check(commands().contains("stop_after_current 0"), "and Stop after current goes off")

    // History: music in between makes another line, a moment elsewhere doesn't
    check(plugin.store.saved.history.count == 2 && plugin.store.saved.history[0].position == 221.5, "two stretches, two lines (\(plugin.store.saved.history))")
    now += 3600
    plugin.start(book, chapter: 2, at: 900)
    state("playing", 0)
    track(files[2])
    now += 67
    check(plugin.position == 1000, "stops at the chapter's end")
    state("stopped", 0)
    check(plugin.store.saved.history.count == 3 && plugin.store.saved.history[0].chapter == "Ch 3", "another line after an hour")
    check(place()?.finished == true && plugin.progress(book) == 1, "the last chapter's end finishes the book")
    _ = commands()
    plugin.playOrPause()
    check(sent.first?["index"] as? Int == 5, "a finished book starts over")
    for _ in 0..<150 { plugin.store.saved.history.insert(plugin.store.saved.history[0], at: 0) }
    state("playing", 0)
    track(files[0])
    now += 30
    state("stopped", 0)
    check(plugin.store.saved.history.count == Store.historyLimit, "the last \(Store.historyLimit) lines are kept")

    // The window
    plugin.shown = true
    plugin.addMark()
    for page in Page.allCases {
        plugin.page = page
        sent = []
        plugin.drawNow()
        check(sent.contains { $0["cmd"] as? String == "window_lines" } && sent.allSatisfy(JSONSerialization.isValidJSONObject), "\(page) draws")
        sent = []
        plugin.drawNow()
        check(sent.isEmpty, "\(page): nothing changed, nothing sent (\(sent.map { $0["cmd"] ?? "" }))")
    }
    plugin.page = .speed
    plugin.drawNow()
    plugin.slide(0, level: 0.31, done: true)
    check(plugin.store.saved.speeds[book.path] == 1.3, "the speed bar steps by 0.05")
    func right(_ line: Int) -> String? { ((sent.last { $0["cmd"] as? String == "window_lines" }?["lines"] as? [[String: Any]])?[line])?["right"] as? String }
    plugin.slide(0, level: 0.6, done: false)
    plugin.drawNow()
    check(right(0) == "1.60x" && plugin.store.saved.speeds[book.path] == 1.3, "a held bar shows its speed, set only when let go")
    plugin.slide(0, level: 0.31, done: true)
    plugin.page = .player
    plugin.drawNow()
    let before = place()
    plugin.slide(0, level: 0.5, done: false)
    plugin.drawNow()
    check(right(0) == "50%" && right(2) == "8:20 / 16:40" && place() == before, "a held bar shows its time and chapter, the book stays")
    plugin.slide(0, level: 0.5, done: true)
    check(place()?.position == 500 && place()?.file == files[1], "let go: there it is")
    plugin.page = .speed
    plugin.drawNow()
    plugin.control("speed175")
    check(plugin.store.saved.speeds[book.path] == 1.75, "a speed button")
    plugin.setSpeed(1.3)

    // The same files as a part of another book
    let mark = plugin.store.saved.marks[0], place0 = place()
    var whole = book
    whole.path = root.path + "/Whole"
    whole.title = "Whole"
    plugin.show([whole])
    let kept = plugin.store.saved
    check(kept.marks.map(\.book) == [whole.path] && kept.marks[0].position == mark.position && kept.places[whole.path] == place0 && kept.places[book.path] == nil
          && kept.speeds[whole.path] == 1.3 && kept.totals[book.path] == nil && kept.history.allSatisfy { $0.book == whole.path && $0.title == "Whole" }
          && plugin.openPath == whole.path, "a book grouped otherwise keeps its place, speed, bookmarks and history")

    // Kept on disk; damage is set aside
    plugin.save()
    check(Store(folder: data).saved == plugin.store.saved, "read back as saved")
    try? Data("{broken".utf8).write(to: data.appendingPathComponent(Store.savedFile))
    check(Store(folder: data).saved == Saved(), "unreadable reads as new")
    check((try? FileManager.default.contentsOfDirectory(atPath: data.path))?.contains { $0.contains(".bad-") } == true, "and is kept beside")
    print("gen_audiobooks selftest: ok")
}
