import AVFoundation
import Cocoa
@testable import MacAmp

/// What gen_audiobooks needs of the player (`window.rows`, `player.speed`, `enqueue.files`), then the plug-in itself with the real player
func audiobookTests() {
    testGroup("Plug-in windows: rows, bars, rows of buttons (window.rows)") {
        let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!.representation(using: .png, properties: [:])!.base64EncodedString()
        assertEqual(PluginRow("Plain")?.text, "Plain", "A string is a line")
        let full = PluginRow(["text": "Book", "detail": "Writer", "right": "43%", "detailRight": "9:12", "picture": picture, "level": 0.43, "slider": true])
        assertTrue(full?.detail == "Writer" && full?.right == "43%" && full?.detailRight == "9:12" && full?.picture?.width == 8 && full?.level == 0.43 && full?.slider == true, "Every field read")
        let bad: [Any] = [5, ["detail": "x"], ["text": "x", "right": 5], ["text": "x", "picture": "zz"], ["text": "x", "level": 1.5],
                          ["text": "x", "level": true], ["text": "x", "slider": true], ["text": "x", "level": 0.5, "slider": 1]]
        assertTrue(bad.allSatisfy { PluginRow($0) == nil }, "What breaks the contract is refused")

        let view = PluginLinesView(frame: NSRect(x: 0, y: 0, width: 255, height: 200))
        view.setRows([PluginRow(text: "One"), full!, PluginRow(["text": "Bar", "level": 0.0, "slider": true])!, PluginRow(text: "Last")], keep: false)
        view.layoutSubtreeIfNeeded()
        guard let list = (view.subviews.first { $0 is NSScrollView } as? NSScrollView)?.documentView else { return assertTrue(false, "The list") }
        var clicks: [Int] = [], slides: [(Int, Double, Bool)] = []
        view.onClick = { clicks.append($0) }
        view.onSlide = { slides.append(($0, $1, $2)) }
        func click(_ x: CGFloat, _ y: CGFloat) {
            list.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: list.convert(NSPoint(x: x, y: y), to: nil), modifierFlags: [], timestamp: 0,
                                                    windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
        // Lines are 13 high, from 4: One 4-17, the book two lines and its bar 17-52, Bar 52-74, Last 74-87
        click(20, 10)
        click(20, 80)
        click(127, 60)
        click(127, 95)
        assertTrue(clicks == [0, 3] && slides.map(\.2) == [false, true] && slides[1].0 == 2 && abs(slides[1].1 - 0.5) < 0.03,
                   "Clicks find rows of different heights, a bar tells its place, none under the last (\(clicks), \(slides))")
        let keys = ["text": "", "buttons": [["id": "one", "text": "1"], ["id": "two", "text": "2", "value": true]]] as [String: Any]
        var pressed: [String] = []
        view.controls.onEvent = { id, _ in pressed.append(id) }
        view.setRows([PluginRow(text: "One"), PluginRow(keys)!], keep: false)
        click(60, 27)
        click(200, 27)
        click(60, 19)
        assertTrue(pressed == ["one", "two"] && clicks == [0, 3], "A row's buttons tell their ids, not a line (\(pressed))")
        assertTrue(PluginRow(["text": "", "buttons": [["text": "x"]]]) == nil && PluginRow(["text": "", "buttons": Array(repeating: ["id": "a"], count: 9)]) == nil, "A button needs an id, a row takes 8")
        view.setRows((0..<4).map { PluginRow(text: "\($0)") }, keep: false)
        view.selectLine(3)
        view.setRows([PluginRow(text: "A"), PluginRow(text: "B"), PluginRow(text: "C"), PluginRow(text: "D")], keep: true)
        assertEqual(view.selectedLine, 3, "keep: the highlighted line stays")
        view.setRows([PluginRow(text: "A")], keep: true)
        assertEqual(view.selectedLine, nil, "unless it's gone")

        // The picture between the lines takes what they leave, and grows with the window
        view.setRows([PluginRow(text: "Top"), PluginRow(text: "Under"), PluginRow(text: "Last")], keep: false)
        view.setPicture(full!.picture, label: "Cover", after: 1)
        view.layoutSubtreeIfNeeded()
        clicks = []
        click(20, 10)
        click(20, 175)
        click(20, 190)
        assertTrue(clicks == [0, 1, 2] && list.frame.height == 200, "One line above the picture, two at the bottom, nothing to scroll (\(clicks), \(list.frame.height))")
        view.setFrameSize(NSSize(width: 255, height: 300))
        view.layoutSubtreeIfNeeded()
        click(20, 290)
        assertTrue(clicks.last == 2 && clicks.count == 4 && list.frame.height == 300, "A higher window: they stay at its bottom")
        view.setPicture(nil, label: "")
        view.setFrameSize(NSSize(width: 255, height: 200))

        let controls = [["id": "a", "type": "button", "text": "A", "value": true, "tip": "First"], ["id": "b", "type": "button", "text": "B", "row": 2]].compactMap(PluginControl.init)
        view.setControls(controls)
        view.layoutSubtreeIfNeeded()
        assertTrue(controls.count == 2 && controls[0].value && controls[0].tip == "First" && list.enclosingScrollView?.frame.height == 200 - 2 * PluginControl.Constants.barHeight,
                   "Two rows of buttons above the list")
        assertTrue(PluginControl(["id": "a", "type": "button", "row": 4]) == nil && PluginControl(["id": "a", "type": "label", "value": true]) == nil, "No fourth row, no pressed label")
        let key = PluginControl(["id": "a", "type": "button", "icon": "rewind", "center": true])
        assertTrue(key?.icon == .rewind && key?.center == true && PluginControl(["id": "a", "type": "button", "icon": "x"]) == nil
                   && PluginControl(["id": "a", "type": "label", "icon": "next"]) == nil,
                   "Signs are for buttons")
    }

    testGroup("Audiobooks plug-in with the player (gen_audiobooks)") {
        let bundle = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/plugins/MacAmp Audiobooks.macampplugin")
        guard FileManager.default.fileExists(atPath: bundle.path) else { return print("  [skip] build the plug-in with plugins/gen_audiobooks/build.sh") }
        let coordinator = PlayerCoordinator.shared, host = coordinator.generalPlugins, engine = coordinator.audioEngine
        if coordinator.mainView == nil { coordinator.start() }
        let savedTracks = coordinator.playlist.tracks, savedVolume = engine.volume
        let shelf = URL(fileURLWithPath: "/private" + FileManager.default.temporaryDirectory.path).appendingPathComponent("macamp-tests/books-\(UUID().uuidString)", isDirectory: true)
        var song = shelf
        defer { [shelf, song].forEach { try? FileManager.default.removeItem(at: $0) } }
        func chapter(_ path: String, seconds: Double) throws -> URL {
            let file = shelf.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let format = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * 8000))!
            buffer.frameLength = buffer.frameCapacity
            try AVAudioFile(forWriting: file, settings: format.settings).write(from: buffer)
            return file
        }
        let first = try chapter("A. Marlow/The Lighthouse Road/Chapter 01.wav", seconds: 100)
        let second = try chapter("A. Marlow/The Lighthouse Road/Chapter 02.wav", seconds: 100)
        song = try chapter("../song-\(UUID().uuidString).wav", seconds: 60)
        for (author, title) in [("E. Lind", "Winter Harbour"), ("T. Okada", "Nine Quiet Stations")] { _ = try chapter("\(author)/\(title)/01.wav", seconds: 40) }
        try drawnCover().write(to: first.deletingLastPathComponent().appendingPathComponent("cover.png"))

        coordinator.playlist.clear()
        engine.setVolume(0)
        guard let plugin = try PluginManager.install(bundle).general else { return assertTrue(false, "Audiobooks installs") }
        assertTrue(plugin.isCompatible, "Runs on this MacAmp (\(plugin.incompatibilityReason ?? ""))")
        _ = host.setSetting(.string(shelf.path), key: "folder", plugin: plugin)
        host.setEnabled(plugin, true)
        defer {
            host.setEnabled(plugin, false)
            _ = spinRunLoop(until: { host.processID(for: plugin.id) == nil }, timeout: 2)
            assertTrue(engine.effectiveRate == 1, "Turned off: normal speed")
            engine.stop()
            coordinator.playlist.clear()
            coordinator.playlist.add(tracks: savedTracks)
            engine.setVolume(Double(savedVolume))
            try? FileManager.default.removeItem(at: PluginManager.folder.appendingPathComponent(bundle.lastPathComponent))
            PluginManager.reload()
        }
        assertTrue(spinRunLoop(until: { host.windows.view(pluginID: plugin.id, windowID: "books") != nil }, timeout: 5), "Its window")
        guard let view = host.windows.view(pluginID: plugin.id, windowID: "books") else { return }
        host.windows.showWindow(pluginID: plugin.id, windowID: "books")
        @MainActor func press(_ id: String) { view.controls.fire(id) }
        @MainActor func shot(_ name: String) throws {
            guard let folder = ProcessInfo.processInfo.environment["MACAMP_SNAPSHOT_DIR"], !folder.isEmpty,
                  let frame = view.window?.contentView else { return }
            _ = spinRunLoop(until: { false }, timeout: 0.3)
            frame.layoutSubtreeIfNeeded()
            let size = NSSize(width: 275, height: 275 * frame.bounds.height / frame.bounds.width)
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2, bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = frame.bounds.size
            frame.cacheDisplay(in: frame.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: folder).appendingPathComponent("audiobooks-\(name).png"))
        }
        assertTrue(spinRunLoop(until: { view.lines.contains("The Lighthouse Road") && view.lines.count == 3 }, timeout: 10), "Books found (\(view.lines))")
        assertEqual(view.lines, ["The Lighthouse Road", "Winter Harbour", "Nine Quiet Stations"], "By author, then title")
        try shot("books")
        view.onClick?(0)
        assertTrue(spinRunLoop(until: { view.picture != nil && view.lines.count == 3 && view.lines[1] == "The Lighthouse Road" }, timeout: 3), "A book opens with its cover")
        view.onPictureClick?()
        assertTrue(spinRunLoop(until: { engine.status == .playing && coordinator.playlist.currentTrack?.url == first }, timeout: 10), "A click on the cover plays its first chapter (\(engine.status), \(coordinator.playlist.tracks.map(\.url)))")
        assertEqual(coordinator.playlist.tracks.map(\.url), [first, second], "The chapters are in the playlist, in order")
        press("ahead60")
        assertTrue(spinRunLoop(until: { engine.currentTime > 59 && engine.currentTime < 75 }, timeout: 4), "A minute ahead (\(engine.currentTime))")
        press("Speed")
        assertTrue(spinRunLoop(until: { view.lines.first == "Speed of this book" }, timeout: 2), "The Speed page")
        press("speed125")
        assertTrue(spinRunLoop(until: { engine.effectiveRate == 1.25 && view.rows.last?.buttons.first { $0.id == "speed125" }?.value == true }, timeout: 3), "1.25x")
        assertTrue(engine.currentTime > 59 && engine.status == .playing, "goes on from its place")
        try shot("speed")
        press("ahead60")
        assertTrue(spinRunLoop(until: { coordinator.playlist.currentTrack?.url == second && engine.status == .playing && engine.currentTime > 15 && engine.currentTime < 45 }, timeout: 6),
                   "Another minute is in the next chapter (\(engine.currentTime))")
        // Past the 5 s after which a chapter counts as where the book is
        _ = spinRunLoop(until: { false }, timeout: 5.5)
        press("Player")
        press("back10")
        try shot("player")
        if let window = view.window {
            let small = window.frame
            window.setFrame(NSRect(x: small.minX, y: small.minY, width: small.width * 1.3, height: small.height * 1.5), display: true)
            try shot("player-large")
            window.setFrame(small, display: true)
        }
        assertTrue(spinRunLoop(until: { view.rows.count == 3 && view.rows[0].slider && view.rows[2].slider }, timeout: 3), "The Player page")
        let heard = engine.currentTime
        view.onSlide?(0, 0.25, false)
        assertTrue(spinRunLoop(until: { view.rows.first?.right == "25%" && view.rows.last?.right == "0:50 / 1:40" }, timeout: 1), "A held bar shows its time at once (\(view.rows.map { $0.right ?? "" }))")
        assertTrue(coordinator.playlist.currentTrack?.url == second && abs(engine.currentTime - heard) < 3, "and the book plays on until it's let go")
        view.onSlide?(2, 0.2, true)
        assertTrue(spinRunLoop(until: { coordinator.playlist.currentTrack?.url == first && engine.status == .playing && engine.currentTime > 19 && engine.currentTime < 30 }, timeout: 6), "then goes there (\(engine.currentTime))")
        view.onSlide?(0, 0.6, true)
        assertTrue(spinRunLoop(until: { coordinator.playlist.currentTrack?.url == second && engine.status == .playing && engine.currentTime > 19 && engine.currentTime < 30 }, timeout: 6), "and back")
        _ = spinRunLoop(until: { false }, timeout: 5.5)
        press("Bookmarks")
        press("add")
        assertTrue(spinRunLoop(until: { view.lines == ["The Lighthouse Road"] }, timeout: 3), "A bookmark (\(view.lines))")
        try shot("bookmarks")
        press("Chapters")
        try shot("chapters")

        // Music at its own speed, then the book from where it was
        coordinator.playlist.add(tracks: [TrackItem(url: song, title: "Song")])
        coordinator.loadAndPlay(track: coordinator.playlist.tracks[2])
        assertTrue(spinRunLoop(until: { coordinator.playlist.currentTrack?.url == song && engine.effectiveRate == 1 }, timeout: 6), "A file outside the book: normal speed")
        press("Books")
        assertTrue(spinRunLoop(until: { view.lines.count == 3 }, timeout: 3), "The Books page")
        view.onClick?(0)
        assertTrue(spinRunLoop(until: { view.lines.count == 3 && view.lines[1] == "The Lighthouse Road" }, timeout: 3), "The book again")
        view.onPictureClick?()
        assertTrue(spinRunLoop(until: { coordinator.playlist.currentTrack?.url == second && engine.currentTime > 10 && engine.effectiveRate == 1.25 }, timeout: 8),
                   "The book goes on in its chapter, at its speed (\(engine.currentTime))")
        assertEqual(coordinator.playlist.tracks.count, 3, "Its chapters aren't added twice")
        coordinator.playlist.selectedIndices = [2]
        assertTrue(coordinator.fileInfoIndex(fromPlaylist: false) == 1 && coordinator.fileInfoIndex(fromPlaylist: true) == 2 && coordinator.fileInfoIndex(0, fromPlaylist: false) == 0,
                   "File info from the player is the playing chapter's, not the song highlighted in the playlist; from the playlist the highlighted one's")
        view.onPictureClick?()
        assertTrue(spinRunLoop(until: { engine.status == .paused }, timeout: 3), "The cover pauses")
        press("Stats")
        assertTrue(spinRunLoop(until: { view.lines.first == "Today" }, timeout: 3), "Reading time")
        try shot("stats")
        press("history")
        assertTrue(spinRunLoop(until: { view.lines.first?.hasPrefix("Today ") == true }, timeout: 3), "History (\(view.lines))")
        try shot("history")
    }
}

/// A lighthouse, for the shots
private func drawnCover() -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 400, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    func fill(_ color: UInt32, _ path: NSBezierPath) {
        NSColor(srgbRed: CGFloat(color >> 16 & 0xFF) / 255, green: CGFloat(color >> 8 & 0xFF) / 255, blue: CGFloat(color & 0xFF) / 255, alpha: 1).setFill()
        path.fill()
    }
    fill(0x1C3C5A, NSBezierPath(rect: NSRect(x: 0, y: 0, width: 400, height: 400)))
    fill(0xE8D9A0, NSBezierPath(ovalIn: NSRect(x: 270, y: 270, width: 76, height: 76)))
    fill(0x0B1826, NSBezierPath(rect: NSRect(x: 0, y: 0, width: 400, height: 80)))
    fill(0xD8D8D8, NSBezierPath(rect: NSRect(x: 100, y: 80, width: 60, height: 190)))
    fill(0xC0392B, NSBezierPath(rect: NSRect(x: 92, y: 270, width: 76, height: 40)))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
