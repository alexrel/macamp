import Cocoa
import Foundation
import SQLite3
import AVFoundation
import CoreMedia
import Network
import UniformTypeIdentifiers
import SwiftUI
import CGoom
@testable import MacAmp

func libraryTests() {
    testGroup("Media Library: Skinned Lists (gen_ml)") {
        typealias Item = SkinnedListController.Item
        let items = [("All (3)", "3"), ("Zemfira", "10"), ("air", "9"), ("Кино", "4:58"), ("Air", "10:01")].enumerated().map {
            Item(id: AnyHashable($0.offset), values: [$0.element.0, $0.element.1], url: nil)
        }
        func order(_ column: Int?, _ ascending: Bool, pinned: Bool = false) -> [String] {
            SkinnedListController.sorted(items, column: column, ascending: ascending, pinsFirstRow: pinned).map { $0.values[0] }
        }
        assertEqual(order(nil, true), ["All (3)", "Zemfira", "air", "Кино", "Air"], "No sort column: order given")
        assertEqual(order(0, true, pinned: true), ["All (3)", "air", "Air", "Zemfira", "Кино"], "\"All\" row stays on top; ties keep their order")
        assertEqual(order(0, false, pinned: true).first, "All (3)", "Pinned row on top when descending too")
        assertEqual(SkinnedListController.sorted(Array(items.dropFirst()), column: 1, ascending: true, pinsFirstRow: false).map { $0.values[1] },
                    ["4:58", "9", "10", "10:01"], "Numbers and times compare as numbers")

        // Header clicks: same column reverses, another column keeps the direction (ml_local)
        let c = SkinnedListController(columns: [.init(title: "A", width: 50, alignment: .left), .init(title: "B", width: 50, alignment: .left)],
                                      autosave: "Test.\(UUID().uuidString)", defaultSort: "A")
        assertEqual(c.sortColumn, 0, "Default sort column")
        c.clickedHeader(0)
        assertTrue(c.sortColumn == 0 && !c.ascending, "Same column: reversed")
        c.clickedHeader(1)
        assertTrue(c.sortColumn == 1 && !c.ascending, "Other column: keeps the direction")

        // Prefs ▸ Library ▸ Column resizing, when the list gets 100 px wider
        assertEqual(SkinnedListController.resized([100, 50, 50], from: 200, to: 300, mode: 0, sorted: 1), [100, 50, 50], "Normal: columns keep their widths")
        assertEqual(SkinnedListController.resized([100, 50, 50], from: 200, to: 300, mode: 1, sorted: 1), [100, 150, 50], "Selected column only: sorted column takes it")
        assertEqual(SkinnedListController.resized([100, 50, 50], from: 200, to: 100, mode: 1, sorted: nil), [100, 50, 16], "No sort: last column, never under 16 px")
        assertEqual(SkinnedListController.resized([100, 50, 50], from: 200, to: 300, mode: 2, sorted: 1), [150, 75, 75], "Proportional: all scale")

        // Base skin leaves the list selection colours unset: they follow the playlist selection, as in wa_dlg.h
        SkinManager.shared.resetToBaseSkin()
        let theme = GenexTheme.current
        assertEqual(theme.ns(.selectionBackground), theme.ns(.playlistSelection), "Selection bar falls back to the playlist selection")
        assertEqual(theme.ns(.selectionText), theme.ns(.windowText), "Selection text falls back to window text")
    }

    testGroup("Library preferences (2.95 General / Internet Radio)") {
        let state = AppState()
        assertTrue(!state.libraryRememberSearch && state.libraryPlayWholePlaylist && !state.libraryPlayWholeQuery, "2.95 defaults (General)")
        assertTrue(state.libraryOnLightningBolt && state.libraryTVButtonOpensVideo, "Bolt and TV button open the Library")
        assertEqual(state.radioRefreshHours, 1, "Radio list refreshes hourly")
        assertEqual(MainWindowView.lightningBolt, NSRect(x: 253, y: 91, width: 13, height: 15), "Lightning bolt hit area")
    }

    testGroup("Media Library: Window, Radio, Prefs") {
        var item = MediaLibraryItem(url: URL(fileURLWithPath: "/Music/a.mp3"), title: "A")
        item.length = 3725
        assertEqual(LibraryActions.summary([item]), "1 item [1:02:05]", "Status line: one item, h:mm:ss")
        item.length = 65
        assertEqual(LibraryActions.summary([item, item]), "2 items [2:10]", "Status line: m:ss")
        assertEqual(LibraryActions.summary([]), "0 items [0:00]", "Status line: empty")
        // Radio Browser JSON (fields MacAmp reads)
        let json = #"[{"stationuuid":"u1","name":"Radio Paradise","url_resolved":"https://stream.radioparadise.com/mp3-192","tags":"eclectic, rock","bitrate":192,"clickcount":1500,"codec":"MP3","extra":1}]"#
        let stations = try JSONDecoder().decode([RadioStation].self, from: Data(json.utf8))
        assertEqual(stations.first?.genre, "eclectic", "Station genre: first tag")
        assertEqual(stations.first?.streamURL?.host, "stream.radioparadise.com", "Station stream URL")
        assertTrue(RadioDirectory.Bandwidth.broadband.minBitrate == 128 && RadioDirectory.Bandwidth.low.maxBitrate == 63, "Bandwidth bounds")
        assertTrue(RadioDirectory.Bandwidth.any.minBitrate == nil && RadioDirectory.Bandwidth.any.maxBitrate == nil, "Bandwidth Any: no filter")
        // Preferences ▸ Options ▸ Media Library, Window menu, ⌥L, size behaviour
        assertEqual(PrefTreeItem.library.parent, .options, "Media Library page under Options")
        assertTrue(WindowID.library.keepsOwnSize, "Library keeps its size at 2x")
        let state = AppState()
        assertEqual(state.libraryMaxStreams, 500, "Radio: 500 stations by default")
        assertTrue(!state.libraryDoubleClickEnqueues && !state.isLibraryVisible, "Double-click plays; library hidden by default")
    }

    testGroup("Media Library: Queries, Scanning, Search") {
        func item(_ artist: String, _ title: String, length: Double = 200, video: Bool = false, path: String = "/Music/x.mp3") -> MediaLibraryItem {
            var i = MediaLibraryItem(url: URL(fileURLWithPath: path), title: title)
            i.artist = artist; i.length = length; i.isVideo = video
            return i
        }
        let air = item("Air", "La Femme d'Argent", length: 430, path: "/Music/Air/01.mp3")
        let airShort = item("Air", "Sexy Boy", length: 298, path: "/Music/Air/02.mp3")
        let clip = item("Massive Attack", "Teardrop", length: 330, video: true, path: "/Volumes/Video/teardrop.mp4")
        let all = [air, airShort, clip]
        func run(_ q: String) throws -> [String] { let query = try LibraryQuery.parse(q); return all.filter(query.matches).map(\.title) }
        // Winamp's own examples (Add view dialog)
        assertEqual(try run("type = 0"), ["La Femme d'Argent", "Sexy Boy"], "type = 0: audio")
        assertEqual(try run("type = 1"), ["Teardrop"], "type = 1: video")
        assertEqual(try run("type = 0 & artist = \"air\" & length > 360"), ["La Femme d'Argent"], "Audio by Air longer than 360 s")
        assertEqual(try run("filename BEGINS /Volumes"), ["Teardrop"], "filename BEGINS")
        assertEqual(try run("title HAS boy | artist LIKE \"mass*\""), ["Sexy Boy", "Teardrop"], "HAS, LIKE with *, OR")
        assertEqual(try run("!(artist = air)"), ["Teardrop"], "NOT and parentheses")
        assertEqual(try run(""), ["La Femme d'Argent", "Sexy Boy", "Teardrop"], "Empty query: everything")
        assertTrue((try? LibraryQuery.parse("colour = red")) == nil, "Unknown field rejected")
        assertTrue((try? LibraryQuery.parse("artist = \"air")) == nil, "Unterminated quote rejected")
        assertEqual(MediaLibrary.filter(all, search: "air sexy").map(\.title), ["Sexy Boy"], "Search: every word must match")

        // Scanning a folder, compact, persistence
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macamp-tests/library", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        let src = try makeTestWAV(named: "lib-src.wav", seconds: 1.0)
        for name in ["a.wav", "sub/b.wav", "notes.txt"] { try FileManager.default.copyItem(at: src, to: dir.appendingPathComponent(name)) }
        let storeDir = dir.deletingLastPathComponent().appendingPathComponent("library-db-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: storeDir) }
        let store = storeDir.appendingPathComponent("library.sqlite")
        let library = MediaLibrary(database: LibraryDatabase(url: store))
        awaitValue { await library.addDirectory(dir) }
        assertEqual(library.items.map { $0.url.lastPathComponent }.sorted(), ["a.wav", "b.wav"], "Scan finds audio files in subfolders, skips others")
        assertTrue(library.items.allSatisfy { abs($0.length - 1) < 0.1 }, "Lengths read")
        assertEqual(library.views.map(\.name), ["Audio", "Video"], "Default views: Local Media ▸ Audio / Video")
        library.createPlaylist(named: "Mix", tracks: [library.items[0].track])
        try FileManager.default.removeItem(at: dir.appendingPathComponent("a.wav"))
        assertEqual(library.compact(), 1, "Compact removes the missing file")
        let reloaded = MediaLibrary(database: LibraryDatabase(url: store))
        assertEqual(reloaded.items.map { $0.url.lastPathComponent }, ["b.wav"], "Library saved and reloaded")
        assertEqual(reloaded.playlists.map(\.name), ["Mix"], "Playlists saved")
        assertEqual(reloaded.folders.map(\.lastPathComponent), ["library"], "Folders remembered for rescans")
    }

    testGroup("Subsonic: token, responses, subsonic:// tracks") {
        // Token example from the Subsonic API docs
        assertEqual(Subsonic.token(password: "sesame", salt: "c19b2d"), "26719a1196d2a940705a59634eb18eab", "md5(password + salt)")
        let url = Subsonic.requestURL("ping", server: "http://music.local:4533", user: "admin", password: "sesame", salt: "c19b2d")!.absoluteString
        assertTrue(url.hasPrefix("http://music.local:4533/rest/ping.view?") && url.contains("t=26719a1196d2a940705a59634eb18eab") && url.contains("s=c19b2d"),
                   "Request carries user, token and salt (\(url))")
        assertTrue(!url.contains("sesame") && !url.contains("p="), "The password itself is never in the URL")
        assertEqual(Subsonic.normalized(" music.local:4533/ "), "http://music.local:4533", "Server address: scheme added, slash dropped")
        assertEqual(Subsonic.normalized("https://nd.example.org"), "https://nd.example.org", "https kept")
        assertEqual(Subsonic.normalized("http://demo.subsonic.org/login.view?user=guest&password=guest"), "http://demo.subsonic.org", "A web page of the server: its root")
        assertEqual(Subsonic.normalized("https://demo.navidrome.org/app/#/login"), "https://demo.navidrome.org", "Navidrome's web app address: its root")
        assertEqual(Subsonic.normalized("https://host.example/music/rest/"), "https://host.example/music", "A path prefix stays, /rest goes")
        assertTrue(Subsonic.credentials(in: "http://demo.subsonic.org/login.view?user=guest&password=secret")! == ("guest", "secret"), "User and password from a pasted link")
        assertTrue(Subsonic.savePassword("sesame", server: "http://music.local:4533/", user: " admin"), "Password saved")
        assertEqual(Subsonic.savedPassword(server: "http://music.local:4533", user: "admin"), "sesame", "Read back for the same server and user")
        let stored = UserDefaults.standard.data(forKey: Subsonic.passwordDefaultsPrefix + "admin@http://music.local:4533") ?? Data()
        assertTrue(!stored.isEmpty && stored.range(of: Data("sesame".utf8)) == nil, "Stored encrypted, not as plain text")
        Subsonic.savePassword("", server: "http://music.local:4533", user: "admin")
        assertTrue(Subsonic.savedPassword(server: "http://music.local:4533", user: "admin") == nil, "An empty password removes it")
        assertTrue(Subsonic.credentials(in: "http://h/rest/ping.view?u=bob&p=enc:736563726574")! == ("bob", "secret"), "u= / p=enc: hex")
        assertTrue(Subsonic.credentials(in: "http://music.local:4533") == nil, "A plain address has none")

        // Saved server answers (OpenSubsonic examples; Cyrillic; empty results come without the array)
        let artists = Data("""
        {"subsonic-response":{"status":"ok","version":"1.16.1","artists":{"ignoredArticles":"The","index":[
          {"name":"A","artist":[{"id":"5","name":"Antígona","albumCount":1}]},
          {"name":"К","artist":[{"id":"9","name":"Кино","albumCount":3}]}]}}}
        """.utf8)
        assertEqual(try Subsonic.parseArtists(Subsonic.payload(artists, key: "artists")).map(\.name), ["Antígona", "Кино"], "getArtists: every index flattened")
        let empty = Data(#"{"subsonic-response":{"status":"ok","version":"1.16.1","artists":{"ignoredArticles":"The"}}}"#.utf8)
        assertEqual(try Subsonic.parseArtists(Subsonic.payload(empty, key: "artists")).count, 0, "Empty collection")
        let album = Data("""
        {"subsonic-response":{"status":"ok","version":"1.16.1","album":{"id":"6","name":"Группа крови","song":[
          {"id":"79","title":"Закрой за мной дверь","artist":"Кино","album":"Группа крови","track":2,"discNumber":1,"duration":254,"suffix":"flac"},
          {"id":"78","title":"Группа крови","artist":"Кино","album":"Группа крови","track":1,"discNumber":1,"duration":286,"suffix":"mp3","year":1988}]}}}
        """.utf8)
        let songs = try Subsonic.parseAlbum(Subsonic.payload(album, key: "album"))
        assertEqual(songs.map(\.title), ["Группа крови", "Закрой за мной дверь"], "getAlbum: tracks in album order")
        assertEqual(songs[0].trackItem.duration, 286, "Length straight from the server")
        assertEqual(songs[0].trackItem.artist, "Кино", "Artist straight from the server")
        assertEqual(songs[0].libraryItem.year, "1988", "Year for the list")
        let none = Data(#"{"subsonic-response":{"status":"ok","version":"1.16.1","searchResult3":{}}}"#.utf8)
        assertEqual(try Subsonic.parseSearch(Subsonic.payload(none, key: "searchResult3")).count, 0, "search3 with nothing found")
        let failed = Data(#"{"subsonic-response":{"status":"failed","version":"1.16.1","error":{"code":40,"message":"Wrong username or password"}}}"#.utf8)
        do {
            _ = try Subsonic.payload(failed, key: "artists")
            assertTrue(false, "A failed answer throws")
        } catch let error as SubsonicError {
            assertEqual(error, SubsonicError(code: 40, message: "Wrong username or password"), "Failed status (HTTP 200) becomes the server's error")
        }
        assertTrue((try? Subsonic.payload(Data("<html>".utf8), key: nil)) == nil, "Not a Subsonic server")

        // Playlist entries: subsonic://song/<id>.<suffix>, nothing secret, saved and read back
        let track = songs[1].trackItem
        assertEqual(track.url.absoluteString, "subsonic://song/79.flac", "Track URL has only the song id and type")
        assertEqual(Subsonic.songID(track.url), "79", "Song id read back")
        let saved = String(data: try JSONEncoder().encode([track]), encoding: .utf8)!
        assertTrue(!saved.contains("t=") && !saved.contains("music.local"), "playlist.json holds no server or token")
        assertEqual(try JSONDecoder().decode([TrackItem].self, from: Data(saved.utf8)).first?.url, track.url, "Entry read back from playlist.json")
        assertEqual(TrackItem.entry(url: track.url).artist, "", "A Subsonic entry isn't an Internet Stream")
        assertEqual(PlaylistIO.resolveEntry("subsonic://song/79.flac", baseURL: URL(fileURLWithPath: "/tmp/")), track.url, "And comes back from an M3U line")

        // Download through a local server: stream with format=raw, an error answer, then the cache
        let wav = try Data(contentsOf: try makeTestWAV(named: "subsonic-src.wav", seconds: 0.5))
        let server = try TestHTTPServer { path in
            if path.contains("/rest/stream.view") && path.contains("id=78") && path.contains("format=raw") { return ("audio/wav", wav) }
            return ("application/json", Data(#"{"subsonic-response":{"status":"failed","version":"1.16.1","error":{"code":70,"message":"Song not found"}}}"#.utf8))
        }
        defer { server.stop() }
        let base = "http://127.0.0.1:\(server.port)"
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("macamp-tests/subsonic", isDirectory: true)
        try? FileManager.default.removeItem(at: cache)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let got = awaitValue { try? await Subsonic.download(id: "78", to: cache.appendingPathComponent("78.wav"), server: base, user: "u", password: "p") }
        assertEqual(got.flatMap { try? Data(contentsOf: $0) }, wav, "stream: the original file downloaded")
        let missing = awaitValue { () -> String in
            do { _ = try await Subsonic.download(id: "1", to: cache.appendingPathComponent("1.mp3"), server: base, user: "u", password: "p"); return "" }
            catch { return error.localizedDescription }
        }
        assertEqual(missing, "Song not found", "An error body instead of audio is reported, not saved")
        assertTrue(!FileManager.default.fileExists(atPath: cache.appendingPathComponent("1.mp3").path), "Nothing cached for it")
        let cached = Subsonic.cacheFolder.appendingPathComponent("cached1.wav")
        try FileManager.default.createDirectory(at: Subsonic.cacheFolder, withIntermediateDirectories: true)
        try wav.write(to: cached)
        let local = awaitValue { try? await Subsonic.localFile(for: Subsonic.trackURL(id: "cached1", suffix: "wav")) }
        assertEqual(local?.standardizedFileURL, cached.standardizedFileURL, "A cached track plays without the network")
        let engine = AudioEngine.shared
        assertTrue(abs((try loadSync(engine, Subsonic.trackURL(id: "cached1", suffix: "wav"))).duration - 0.5) < 0.05, "The engine plays a subsonic:// track as a file (seekable, with length)")
        engine.stop()
        try? FileManager.default.removeItem(at: cached)

        // Shared cache (Converted + Subsonic): newest files across both folders stay within limit,
        // the playing file stays even above the limit, .partial. files are untouched, and clear leaves only the playing file
        let pruneConv = cache.appendingPathComponent("prune-converted", isDirectory: true)
        let pruneSub = cache.appendingPathComponent("prune-subsonic", isDirectory: true)
        try FileManager.default.createDirectory(at: pruneConv, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pruneSub, withIntermediateDirectories: true)
        let folders = [pruneConv, pruneSub]
        let c0 = pruneSub.appendingPathComponent("c0.bin") // oldest (playing)
        let c1 = pruneConv.appendingPathComponent("c1.bin") // middle (converted)
        let c2 = pruneSub.appendingPathComponent("c2.bin") // newest (subsonic)
        let partial = pruneConv.appendingPathComponent("work.partial.flac")
        for (f, age) in [(c0, 300.0), (c1, 200.0), (c2, 100.0), (partial, 400.0)] {
            try Data(count: 1000).write(to: f)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: f.path)
        }
        assertEqual(CacheStore.size(in: folders), 3000, "In-progress .partial. files are not counted in cache size")
        CacheStore.trim(limit: 1500, keeping: c0, folders: folders)
        assertTrue(FileManager.default.fileExists(atPath: c0.path) && FileManager.default.fileExists(atPath: c2.path),
                   "Newest file and playing file are kept across both folders")
        assertTrue(!FileManager.default.fileExists(atPath: c1.path), "Older file over the limit is removed")
        assertTrue(FileManager.default.fileExists(atPath: partial.path), "In-progress .partial. file is never touched")
        CacheStore.clear(keeping: c0, folders: folders)
        assertTrue(FileManager.default.fileExists(atPath: c0.path) && !FileManager.default.fileExists(atPath: c2.path)
                   && FileManager.default.fileExists(atPath: partial.path),
                   "Clear removes everything except the playing file and .partial. conversions")
        assertEqual(AppState().cacheLimitBytes, 1 << 30, "Default cache limit is 1 GB")

        // Active playing file (CacheStore.activeFile()) is protected even when oldest and without passing keeping:,
        // and playing from cache updates modification date so eviction follows last playback (LRU)
        let activeOld = Subsonic.cacheFolder.appendingPathComponent("lru-active-old.wav")
        let secondNew = Subsonic.cacheFolder.appendingPathComponent("lru-second-new.wav")
        defer {
            engine.stop()
            try? FileManager.default.removeItem(at: activeOld)
            try? FileManager.default.removeItem(at: secondNew)
        }
        try wav.write(to: activeOld)
        try wav.write(to: secondNew)
        _ = try loadSync(engine, activeOld)
        engine.preparePaused(at: 0)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -300)], ofItemAtPath: activeOld.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -100)], ofItemAtPath: secondNew.path)
        CacheStore.trim(limit: Int64(wav.count / 2), folders: [Subsonic.cacheFolder])
        assertTrue(FileManager.default.fileExists(atPath: activeOld.path), "Oldest active playing file survives trim without keeping:")
        assertTrue(!FileManager.default.fileExists(atPath: secondNew.path), "Newer non-active file over limit is evicted")

        try wav.write(to: secondNew)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -300)], ofItemAtPath: activeOld.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -50)], ofItemAtPath: secondNew.path)
        _ = try loadSync(engine, activeOld)
        engine.stop()
        let activeMtime = (try? FileManager.default.attributesOfItem(atPath: activeOld.path)[.modificationDate] as? Date) ?? .distantPast
        let secondMtime = (try? FileManager.default.attributesOfItem(atPath: secondNew.path)[.modificationDate] as? Date) ?? .distantFuture
        assertTrue(activeMtime > secondMtime, "Playing a cached file refreshes its modification date for LRU eviction")
        CacheStore.trim(limit: Int64(wav.count + wav.count / 2), folders: [Subsonic.cacheFolder])
        assertTrue(FileManager.default.fileExists(atPath: activeOld.path) && !FileManager.default.fileExists(atPath: secondNew.path),
                   "Recently played cached file stays while less recently played file is evicted")
    }

    testGroup("Last.fm Scrobbler: signature, Last.fm's rule, queue") {
        assertEqual(LastFM.signature(["api_key": "K", "method": "auth.getSession", "token": "T"], secret: "S"),
                    "a9b7c596842f7f7bf14e3f42ba211de8", "md5 of sorted name+value pairs, then the secret")
        assertTrue(Scrobbler.threshold(for: 30) == nil, "30 s and shorter never count")
        assertEqual(Scrobbler.threshold(for: 100), 50, "Half of the track...")
        assertEqual(Scrobbler.threshold(for: 600), 240, "...or 4 minutes, whichever comes first")

        var reply = #"{"scrobbles":{"@attr":{"accepted":1,"ignored":0}}}"#
        let server = try TestHTTPServer { _ in ("application/json", Data(reply.utf8)) }
        defer { server.stop() }
        let saved = (LastFM.apiURL, LastFM.apiKey, LastFM.sharedSecret)
        LastFM.apiURL = URL(string: "http://127.0.0.1:\(server.port)/2.0/")!
        LastFM.apiKey = "K"; LastFM.sharedSecret = "S"
        defer { (LastFM.apiURL, LastFM.apiKey, LastFM.sharedSecret) = saved }
        let state = PersistenceManager.shared
        let scrobbler = Scrobbler.shared
        var clock = Date(timeIntervalSince1970: 1_000)
        scrobbler.now = { clock }
        defer { scrobbler.now = Date.init; scrobbler.disconnect(); scrobbler.setEnabled(false); state.state.lastFMQueue = [] }
        state.state.lastFMQueue = []
        LocalSecret.write("SK", for: LastFM.sessionSecretName)
        scrobbler.setEnabled(true)
        func waitForQueue(_ count: Int) -> Bool { spinRunLoop(until: { state.state.lastFMQueue.count == count }, timeout: 5) }
        func scrobbleRequests() -> [String] { server.requests.filter { $0.contains("method=track.scrobble") } }

        scrobbler.trackStarted(artist: "Artist", title: "Song & Co", duration: 100)
        scrobbler.playbackChanged(playing: true)
        clock += 30; scrobbler.playbackChanged(playing: false)
        clock += 500; scrobbler.playbackChanged(playing: true)  // paused time doesn't count
        clock += 15; scrobbler.checkPlayed()
        assertTrue(state.state.lastFMQueue.isEmpty && scrobbleRequests().isEmpty, "45 of 50 s played: not yet")
        clock += 5; scrobbler.checkPlayed()
        assertTrue(spinRunLoop(until: { !scrobbleRequests().isEmpty }, timeout: 5) && waitForQueue(0), "50 s played: scrobbled and sent")
        let sent = scrobbleRequests()[0]
        assertTrue(sent.hasPrefix("POST ") && sent.contains("artist%5B0%5D=Artist") && sent.contains("track%5B0%5D=Song%20%26%20Co")
                   && sent.contains("timestamp%5B0%5D=1000") && sent.contains("sk=SK") && sent.contains("api_sig="),
                   "POST with the track, its start time and the session, signed")
        assertTrue(server.requests.contains { $0.contains("method=track.updateNowPlaying") }, "Now Playing went out when the track started")
        clock += 100; scrobbler.checkPlayed()
        assertEqual(scrobbleRequests().count, 1, "A track counts once")

        scrobbler.trackStarted(artist: "Artist", title: "Jingle", duration: 20)
        scrobbler.playbackChanged(playing: true)
        clock += 20; scrobbler.checkPlayed()
        assertTrue(state.state.lastFMQueue.isEmpty, "Tracks of 30 s or less are skipped")
        assertEqual(scrobbler.status, "Not scrobbled: 30 seconds or shorter", "The plug-in page says why")
        scrobbler.trackStarted(artist: "", title: "Song [F5Tb8BGwmgk]", duration: 189)
        assertEqual(scrobbler.status, "Not scrobbled: “Song [F5Tb8BGwmgk]” has no artist or title tag")
        scrobbler.trackStarted(artist: "Station", title: "Show", duration: 0, isStream: true)
        assertEqual(scrobbler.status, "Not scrobbled: radio isn't scrobbled")

        reply = #"{"error":11,"message":"Service Offline"}"#
        scrobbler.trackStarted(artist: "Artist", title: "Later", duration: 300)
        assertEqual(scrobbler.status, "", "A track that counts clears the reason")
        scrobbler.playbackChanged(playing: true)
        clock += 150; scrobbler.checkPlayed()
        assertTrue(spinRunLoop(until: { scrobbleRequests().count == 2 }, timeout: 5), "Tried to send")
        assertTrue(spinRunLoop(until: { scrobbler.status.contains("Service Offline") }, timeout: 5) && state.state.lastFMQueue.count == 1,
                   "Last.fm down: the scrobble waits in the queue")

        reply = #"{"error":9,"message":"Invalid session key"}"#
        _ = awaitValue { await scrobbler.flush(); return true }
        assertTrue(!scrobbler.isConnected && state.state.lastFMQueue.count == 1, "Session revoked: disconnected, scrobble kept for later")
    }

    testGroup("SQLite Media Library, Migrations, and Multi-Source Radio (0.15)") {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macamp-tests/sqlite-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. One-time import from legacy library.json (without deleting library.json)
        let legacyJSON = dir.appendingPathComponent("library.json")
        let dbURL = dir.appendingPathComponent("library.sqlite")
        struct LegacyStore: Encodable {
            let items: [MediaLibraryItem]
            let folders: [URL]
            let views: [LibraryView]
            let playlists: [LibraryPlaylist]
        }
        var sampleItem = MediaLibraryItem(url: URL(fileURLWithPath: "/Music/Track.flac"), title: "Track")
        sampleItem.artist = "Artist"; sampleItem.album = "Album"; sampleItem.length = 180
        let samplePlaylist = LibraryPlaylist(name: "Favs", tracks: [sampleItem.track])
        let legacyData = try JSONEncoder().encode(LegacyStore(
            items: [sampleItem],
            folders: [URL(fileURLWithPath: "/Music")],
            views: [LibraryView(name: "Audio", query: "type = 0", artistAlbumBrowser: true)],
            playlists: [samplePlaylist]
        ))
        try legacyData.write(to: legacyJSON)

        let db = LibraryDatabase(url: dbURL, legacyJSONURL: legacyJSON)
        assertEqual(db.schemaVersion, LibraryDatabase.currentSchemaVersion, "SQLite initialized to current schema version")
        assertTrue(!db.isReadOnly, "Writable database")
        assertTrue(FileManager.default.fileExists(atPath: legacyJSON.path), "Legacy library.json preserved on disk for safe downgrade")
        let snap = db.loadLibrary()
        assertEqual(snap.items.map(\.title), ["Track"], "Legacy library items imported into SQLite")
        assertEqual(snap.folders.map(\.path), ["/Music"], "Legacy folders imported")
        assertEqual(snap.playlists.map(\.name), ["Favs"], "Legacy playlists imported")
        assertEqual(snap.playlists.first?.tracks.first?.title, "Track", "Legacy playlist tracks imported")

        // 2. Schema upgrade v1 -> v2 creates .v1.bak backup, and opening v2 with v1-only migrations is read-only
        let v2Migrations = LibraryDatabase.defaultMigrations + [(2, "ALTER TABLE library_items ADD COLUMN rating INTEGER NOT NULL DEFAULT 0;")]
        let upgraded = LibraryDatabase(url: dbURL, migrations: v2Migrations)
        assertEqual(upgraded.schemaVersion, 2, "Migrated to v2")
        let backup = dir.appendingPathComponent("library.sqlite.v1.bak")
        assertTrue(FileManager.default.fileExists(atPath: backup.path), "Pre-migration v1 backup created")
        let olderReader = LibraryDatabase(url: dbURL, migrations: LibraryDatabase.defaultMigrations)
        assertTrue(olderReader.isReadOnly && olderReader.schemaVersion == 2, "Older build refuses destructive changes on newer DB")

        // 3. Multi-source radio parsers: SomaFM, Icecast yp.xml, Custom M3U/PLS
        let somaJSON = #"{"channels":[{"id":"groovesalad","title":"Groove Salad","genre":"ambient|chill","listeners":"1234","playlists":[{"url":"https://somafm.com/groovesalad130.pls","format":"aac","quality":"highest"},{"url":"https://somafm.com/groovesalad.pls","format":"mp3","quality":"highest"}]}]}"#
        let soma = try RadioProviders.parseSomaFMJSON(Data(somaJSON.utf8))
        assertEqual(soma.first?.name, "SomaFM: Groove Salad", "SomaFM channel parsed")
        assertEqual(soma.first?.url_resolved, "https://somafm.com/groovesalad.pls", "SomaFM prefers highest MP3")
        assertEqual(soma.first?.providerId, RadioProviderID.somafm.rawValue, "SomaFM providerId set")

        let icecastXML = """
        <directory>
          <entry><server_name>Ice Rock</server_name><listen_url>http://ice.example.com/rock</listen_url><genre>rock indie</genre><bitrate>192</bitrate><server_type>audio/mpeg</server_type></entry>
        </directory>
        """
        let ice = RadioProviders.parseIcecastXML(Data(icecastXML.utf8), limit: 10)
        assertEqual(ice.first?.name, "Ice Rock", "Icecast XML parsed")
        assertEqual(ice.first?.codec, "MP3", "Icecast MIME mapped to MP3")

        let customM3U = "#EXTM3U\n#EXTINF:-1,My Stream\nhttps://stream.example.com/live.mp3\n"
        let custom = RadioProviders.parseCustomPlaylist(Data(customM3U.utf8), sourceURL: URL(string: "https://example.com/list.m3u")!)
        assertEqual(custom.first?.name, "My Stream", "Custom M3U parsed")
        assertEqual(custom.first?.stationuuid, "https://stream.example.com/live.mp3", "Custom station id stable across refreshes")

        // 4. SQLite radio queries: multi-language, country, genre, bandwidth, search, facets, favorites
        let rbStations = [
            RadioStation(providerId: "radiobrowser", stationuuid: "r1", name: "Nashe Radio", url_resolved: "http://r1", tags: "rock, russian", bitrate: 128, clickcount: 500, codec: "MP3", country: "Russia", countrycode: "RU", language: "russian"),
            RadioStation(providerId: "radiobrowser", stationuuid: "r2", name: "BBC 6 Music", url_resolved: "http://r2", tags: "indie, rock", bitrate: 192, clickcount: 900, codec: "AAC", country: "United Kingdom", countrycode: "GB", language: "english"),
            RadioStation(providerId: "radiobrowser", stationuuid: "r3", name: "FIP Jazz", url_resolved: "http://r3", tags: "jazz", bitrate: 64, clickcount: 300, codec: "MP3", country: "France", countrycode: "FR", language: "french"),
        ]
        db.replaceStations(rbStations, forProvider: "radiobrowser")
        db.replaceStations(soma, forProvider: "somafm")
        assertEqual(db.queryStations(languages: ["russian", "english"]).count, 3, "Multi-language query matches russian + english across providers")
        db.replaceStations(ice, forProvider: RadioProviderID.icecast.rawValue)
        assertEqual(db.queryStations(providers: ["radiobrowser", "icecast"], languages: ["french"]).map(\.name), ["FIP Jazz", "Ice Rock"],
                    "Preferred languages never hide stations of a directory without languages")
        assertEqual(db.queryStations(search: "russia").map(\.name), ["Nashe Radio"], "Search matches the country")
        assertEqual(db.queryStations(genre: "jazz").map(\.name), ["FIP Jazz"], "Genre filter works")
        assertEqual(db.queryStations(providers: ["radiobrowser"], bandwidth: .broadband).count, 2, "Bandwidth ≥ 128 kbps filter works")
        assertEqual(db.queryStations(search: "bbc").map(\.name), ["BBC 6 Music"], "Search filter works")
        assertEqual(db.radioGenres(providers: ["radiobrowser"]).sorted(), ["indie", "jazz", "rock"], "Genre box from the local copy")
        assertEqual(db.queryStations(bandwidth: .low).count, 0, "Bandwidth < 64 kbps")
        db.setFavorite(providerId: "radiobrowser", stationId: "r1", isFavorite: true)
        assertEqual(db.queryStations(favoritesOnly: true).map(\.name), ["Nashe Radio"], "Favorites filter works")
        assertEqual(RadioProviders.parsePreferredLanguages(" Russian , English , "), ["russian", "english"], "Preferred languages parsed")
        // A failed statement rolls the whole save back: the library on disk stays as it was
        var raw: OpaquePointer?
        sqlite3_open(dbURL.path, &raw); sqlite3_exec(raw, "DROP TABLE library_views;", nil, nil, nil); sqlite3_close(raw)
        assertTrue(!db.saveLibrary(items: [], folders: [], views: [], playlists: []), "Save fails without its table")
        assertEqual(db.loadLibrary().items.map(\.title), ["Track"], "Failed save rolled back: items kept")
    }

}

/// A tiny HTTP/1.0 server for client tests: answers each request by its path and keeps every request whole
/// (headers and body) for checks
final class TestHTTPServer {
    let listener: NWListener
    private let queue = DispatchQueue(label: "test.http")
    private let lock = NSLock()
    private var received: [String] = []
    var requests: [String] { lock.withLock { received } }
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    init(answer: @escaping (String) -> (String, Data)) throws {
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [queue, lock] conn in
            conn.start(queue: queue)
            var buffer = Data()
            func reply() {
                let text = String(decoding: buffer, as: UTF8.self)
                lock.withLock { self.received.append(text) }
                let line = text.components(separatedBy: "\r\n").first ?? ""
                let path = line.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                let (type, body) = answer(path)
                let header = "HTTP/1.0 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\n\r\n"
                conn.send(content: Data(header.utf8) + body, completion: .contentProcessed { _ in conn.cancel() })
            }
            // A POST body may come after the headers in a packet of its own
            func read() {
                conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, done, _ in
                    buffer += data ?? Data()
                    let text = String(decoding: buffer, as: UTF8.self)
                    if let end = text.range(of: "\r\n\r\n") {
                        let length = text.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }
                            .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
                        if text[end.upperBound...].utf8.count >= length || done { return reply() }
                    } else if done { return reply() }
                    read()
                }
            }
            read()
        }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in if case .ready = state { ready.signal() } }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 2)
    }

    func stop() { listener.cancel() }
}
