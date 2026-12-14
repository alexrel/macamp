import AppKit
@testable import MacAmp

func jellyfinTests() {
    testGroup("Jellyfin: sign-in, paged library, album art, playback and private playlists") {
        let root = try JellyfinClient.serverURL(" host:8096/music/web/index.html?api_key=discard#home ")
        assertEqual(root.absoluteString, "https://host:8096/music", "Pasting Jellyfin Web keeps the reverse proxy prefix")
        for bad in ["", "file:///tmp/music", "https://user:pw@host/", "http://example.com:8096"] {
            assertTrue((try? JellyfinClient.serverURL(bad)) == nil, "Reject unsafe server addresses")
        }

        let id = "0123456789abcdef0123456789abcdef"
        let album = "f123456789abcdef0123456789abcdef"
        let wav = try Data(contentsOf: makeTestWAV(named: "jellyfin.wav", seconds: 3))
        let server = try TestHTTPServer(ranges: true) { path in
            func json(_ text: String) -> (String, Data) { ("application/json", Data(text.utf8)) }
            if path.hasPrefix("/proxy/Users/AuthenticateByName") {
                return json(#"{"User":{"Id":"user1","Name":"Example"},"AccessToken":"test-session"}"#)
            }
            if path.hasPrefix("/proxy/Items?"), path.contains("includeItemTypes=Audio"), path.contains("userId=user1") {
                if path.contains("startIndex=0") {
                    return json("""
                    {"Items":[{"Id":"\(id)","Name":"Étude","Artists":["A","B"],"AlbumArtist":"Ensemble","Album":"First",
                    "AlbumId":"\(album)","RunTimeTicks":30700000,"IndexNumber":7,"ProductionYear":1999,
                    "Genres":["Classical"],"Container":"wav"}],"TotalRecordCount":2}
                    """)
                }
                if path.contains("startIndex=1") {
                    return json("""
                    {"Items":[{"Id":"\(album)","Name":"Coda","Container":"mov,mp4,m4a,3gp,3g2,mj2"}],"TotalRecordCount":2}
                    """)
                }
            }
            if path == "/proxy/Audio/\(id)/stream?static=true" { return ("audio/wav", wav) }
            if path.hasPrefix("/proxy/Items/\(album)/Images/Primary") { return ("image/jpeg", Data([1, 2, 3])) }
            return ("status:401", Data())
        }
        defer { server.stop() }
        let state = PersistenceManager.shared
        let library = JellyfinLibrary.shared
        let saved = (state.state, library.cachedClient, library.tracks)
        let engine = AudioEngine.shared
        let oldVolume = engine.volume
        defer {
            engine.stop()
            engine.setVolume(oldVolume)
            (state.state, library.cachedClient, library.tracks) = saved
        }
        state.state.networkOffline = false
        let address = "http://127.0.0.1:\(server.port)/proxy"
        let auth = awaitValue {
            try? await JellyfinClient.signIn(server: address, credentials: ("Example", "test-password")) { _ in }
        }
        guard let client = auth else { throw JellyfinError("Test login failed") }
        state.state.jellyfin = client.account
        library.cachedClient = client
        var progress = [Int]()
        let songs = awaitValue { try? await client.songs { progress.append($0) } } ?? []
        library.tracks = songs
        assertEqual(progress, [1], "Paginate even when the server returns a short first page")
        assertEqual(songs.map(\.title), ["Étude", "Coda"], "Read both pages")
        assertEqual(songs[0].artist, "A, B", "Track artists")
        assertEqual(songs[0].albumArtist, "Ensemble", "Group compilations by album artist")
        assertEqual(songs[0].albumID, album, "Group albums by ID, even when names repeat")
        assertEqual(songs[0].length, 3.07, "Ticks to seconds")
        assertEqual(songs[0].trackNumber, 7, "Track number")
        assertEqual(songs[1].url.pathExtension, "m4a", "Jellyfin's list of M4A container names")
        let track = songs[0].track
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let entries = [songs[1].id, "file:///unrelated.mp3", songs[0].id].map { id in
            let item = NSPasteboardItem()
            item.setString(id, forType: .jellyfinTrack)
            return item
        }
        assertTrue(board.writeObjects(entries), "Drag payload")
        assertEqual(PlaylistWindowView.droppedMusic(from: board).map(\.title), ["Coda", "Étude"], "Drop order and metadata from this library only")
        assertTrue(RemoteTrack.isTrack(track.url) && TrackItem.entry(url: track.url).artist.isEmpty, "Seekable music, not radio")
        assertEqual(MediaLibrary.filter(songs, search: "Ensemble Classical Étude").count, 1, "Winamp search works on server tags")
        assertEqual(awaitValue { await AlbumArt.imageData(for: track.url) ?? Data() }, Data([1, 2, 3]), "Use album cover")
        let m3u = state.baseDir.appendingPathComponent("jellyfin.m3u")
        try PlaylistIO.saveM3U(tracks: [track], to: m3u)
        let content = try String(contentsOf: m3u, encoding: .utf8)
        assertEqual(PlaylistIO.parseM3U(content: content, baseURL: m3u).first?.url, track.url, "Playlist round trip")
        let playlist = String(decoding: try JSONEncoder().encode([track]), as: UTF8.self) + content
        let session = String(decoding: try JSONEncoder().encode(state.state), as: UTF8.self)
        assertTrue(!playlist.contains("127.0.0.1") && !playlist.contains("Example"), "No server or username in the playlist")
        for secret in ["test-password", "test-session"] {
            assertTrue(!playlist.contains(secret) && !session.contains(secret), "No credentials in playlists or session")
        }
        let other = JellyfinAccount(server: root, deviceID: UUID(), userID: "user1", name: "Example")
        assertTrue(JellyfinClient.trackID(track.url, account: other) == nil, "A new server cannot claim saved tracks")
        for bad in ["../../outside.wav", "\(id).%2Fetc", "\(id).wav?override=true", "\(id).wav#fragment", "invalid.mp3"] {
            let url = URL(string: "jellyfin://\(client.account.scope)/" + bad)!
            assertTrue((try? client.streamRequest(for: url)) == nil && RemoteTrack.cacheFile(for: url) == nil, "Reject malformed playlist entries")
        }
        engine.setVolume(0)
        let meta = try loadSync(engine, track.url)
        assertTrue(abs(meta.duration - 3) < 0.05 && engine.audioFile is RemoteAudioFile, "Remote decoder receives original audio")
        engine.play()
        assertTrue(spinRunLoop(until: { engine.currentTime > 0.15 }, timeout: 5), "Authenticated playback advances")
        engine.seek(to: 2)
        assertTrue(spinRunLoop(until: { engine.currentTime > 2.15 }, timeout: 5), "Seek and continue")
        engine.stop()
        assertTrue(!FileManager.default.fileExists(atPath: JellyfinClient.cacheFile(for: track.url)!.path), "No disk copy for ranged playback")
        let requests = server.requests
        assertTrue(requests.first?.hasPrefix("POST /proxy/Users/AuthenticateByName") == true && requests.first?.contains("test-password") == true, "POST credentials")
        assertTrue(requests.dropFirst().allSatisfy { $0.contains("Token=\"test-session\"") && !$0.contains("test-password") }, "Token on every authenticated request")
        assertTrue(requests.contains { $0.lowercased().contains("range: bytes=") }, "Byte range request")
        state.state.networkOffline = true
        assertTrue((try? client.streamRequest(for: track.url)) == nil, "Honor Setup's offline option")
    }
}
