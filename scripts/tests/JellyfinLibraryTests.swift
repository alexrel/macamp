import AppKit
@testable import MacAmp

func jellyfinLibraryTests() {
    testGroup("Jellyfin: playlist entries, account isolation and ordered playback reports") {
        let playlist = String(repeating: "a", count: 32)
        let trackID = String(repeating: "b", count: 32)
        let videoID = String(repeating: "c", count: 32)
        let e1 = String(repeating: "d", count: 32), e2 = String(repeating: "e", count: 32)
        let user = String(repeating: "f", count: 32)
        let server = try TestHTTPServer { path in
            func data(_ body: String) -> (String, Data) { ("application/json", Data(body.utf8)) }
            if path.hasPrefix("/Items?"), path.contains("includeItemTypes=Playlist") {
                if path.contains("startIndex=0") {
                    return data("""
                    {"Items":[{"Id":"\(playlist)","Name":"Road Trip"}],"TotalRecordCount":2}
                    """)
                }
                return data("""
                {"Items":[{"Id":"invalid","Name":"Ignore this"}],"TotalRecordCount":2}
                """)
            }
            if path == "/Playlists/\(playlist)/Users/\(user)" {
                return data(#"{"CanEdit":true}"#)
            }
            if path.hasPrefix("/Playlists/\(playlist)/Items?userId=") {
                if path.contains("startIndex=0") {
                    return data("""
                    {"Items":[{"Id":"\(trackID)","Name":"Encore","Type":"Audio","PlaylistItemId":"\(e1)","Container":"flac"},
                    {"Id":"\(videoID)","Name":"Video","Type":"Movie","PlaylistItemId":"\(videoID)"}],"TotalRecordCount":3}
                    """)
                }
                return data("""
                {"Items":[{"Id":"\(trackID)","Name":"Encore","Type":"Audio","PlaylistItemId":"\(e2)","Container":"flac"}],"TotalRecordCount":3}
                """)
            }
            if path == "/Sessions/Playing" { return ("status:500", Data()) }
            if path.hasPrefix("/Sessions/Playing/") { return ("status:204", Data()) }
            return ("status:404", Data())
        }
        defer { server.stop() }
        let account = JellyfinAccount(server: URL(string: "http://127.0.0.1:\(server.port)")!, deviceID: UUID(), userID: user, name: "Tester")
        let client = JellyfinClient(account: account, token: "unit-fixture")
        let persistence = PersistenceManager.shared
        let saved = persistence.state
        defer { persistence.state = saved }
        persistence.state.networkOffline = false
        persistence.state.jellyfin = account

        let lists = awaitValue { try? await client.playlists() }
        assertEqual(lists?.map(\.Name), ["Road Trip"], "Page playlist names and ignore invalid IDs")
        let entries = awaitValue { try? await client.playlistEntries(playlist) } ?? []
        assertEqual(entries.map(\.identity.itemID), [trackID, videoID, trackID], "Keep repeated, filtered and paged entries in server order")
        assertEqual(entries.compactMap(\.song?.title), ["Encore", "Encore"], "Only playable songs are shown")
        assertEqual(JellyfinPlaylistEntry.editableID(at: 2, in: entries), e2, "Address the second occurrence by its own ID")
        assertEqual(JellyfinPlaylistEntry.editableID(at: 2, in: [entries[0], entries[1], entries[0]]), nil, "Do not edit indistinguishable occurrences")
        assertEqual(JellyfinPlaylistEntry.destination(from: 0, relativeTo: 2, after: true), 2, "Account for a video between two songs when moving down")
        assertEqual(JellyfinPlaylistEntry.destination(from: 2, relativeTo: 0, after: false), 0, "Moving up preserves the server's index")
        let stale = awaitValue {
            do {
                _ = try await client.editPlaylist(playlist, entries: Array(entries.dropLast()), edit: .remove([0]))
                return nil as JellyfinError?
            } catch { return error as? JellyfinError }
        }
        assertEqual(stale, .playlistChanged, "No write when the server list changed since selection")
        assertTrue(!server.requests.contains { $0.hasPrefix("DELETE ") }, "Never remove an entry from a stale snapshot")
        assertTrue((try? JellyfinClient.trackIDs([.entry(url: URL(fileURLWithPath: "/test.wav"))], account: account)) == nil, "Reject local tracks when saving to Jellyfin")

        guard let song = entries.first?.song else { throw JellyfinError("Missing mock song.") }
        var now: TimeInterval = 0
        let reporter = JellyfinPlaybackReporter(uptime: { now })
        reporter.prepare(song.url, client: client)
        reporter.seeked(to: 1)
        reporter.stop(at: 1)
        assertTrue(!reporter.hasPendingReports, "No play count for a track that never rendered")
        reporter.prepare(song.url, client: client)
        reporter.rendered(at: 0.25)
        now = 9
        reporter.rendered(at: 9)
        now = 10
        reporter.rendered(at: 10)
        reporter.pauseChanged(true, at: 10)
        reporter.seeked(to: 15)
        reporter.pauseChanged(false, at: 15)
        reporter.stop(at: 16)
        assertTrue(spinRunLoop(until: { !reporter.hasPendingReports }, timeout: 5), "Drain loopback session reports")
        let reports = server.requests.filter { $0.hasPrefix("POST /Sessions/") }
        assertEqual(reports.map { $0.split(separator: " ")[1] }, [
            "/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Progress",
            "/Sessions/Playing/Progress", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped"
        ], "Report start, ten-second progress, pause, seek, resume and stop in order. Do not retry start on HTTP 500.")
        let bodies = try reports.map { request -> [String: Any] in
            let body = request.components(separatedBy: "\r\n\r\n").last ?? ""
            return try JSONSerialization.jsonObject(with: Data(body.utf8)) as! [String: Any]
        }
        assertEqual(bodies.compactMap { $0["PositionTicks"] as? Int }, [2_500_000, 100_000_000, 100_000_000, 150_000_000, 150_000_000, 160_000_000])
        assertEqual(bodies.compactMap { $0["IsPaused"] as? Bool }, [false, false, true, true, false, false])
        assertEqual(Set(bodies.compactMap { $0["PlaySessionId"] as? String }).count, 1)
        assertEqual(Set(bodies.compactMap { $0["ItemId"] as? String }), [trackID])

        reporter.prepare(song.url, client: client)
        reporter.rendered(at: 0.5)
        persistence.state.jellyfin = nil
        assertTrue(spinRunLoop(until: { !reporter.hasPendingReports }, timeout: 3), "Drop queued requests after switching accounts")
        persistence.state.jellyfin = account
        persistence.state.networkOffline = true
        reporter.stop(at: 1)
        assertTrue(!reporter.hasPendingReports, "Honor Setup's offline option")
        assertEqual(server.requests.filter { $0.hasPrefix("POST /Sessions/") }.count, 6)
    }
    if let text = ProcessInfo.processInfo.environment["MACAMP_JELLYFIN_TEST_PORT"], let port = UInt16(text) {
        testGroup("Jellyfin: disposable server readbacks and MacAmp playback") {
            let result: Result<Void, Error> = awaitValue {
                do { try await testJellyfinServer(port: port); return .success(()) }
                catch { return .failure(error) }
            }
            try result.get()
        }
    }
}

/// The optional loopback fixture has a throwaway account and three tagged songs called Alpha, Bravo and Charlie.
@MainActor private func testJellyfinServer(port: UInt16) async throws {
    struct UserData: Decodable { let PlayCount: Int; let LastPlayedDate: String? }
    struct PlaylistData: Decodable { let OpenAccess: Bool }
    struct Session: Decodable {
        struct Item: Decodable { let Id: String }
        struct State: Decodable { let IsPaused: Bool; let PositionTicks: Int64? }
        let NowPlayingItem: Item?
        let PlayState: State?
    }
    let client = try await JellyfinClient.signIn(server: "http://127.0.0.1:\(port)", credentials: ("MacAmpFixture", "fixture-local-only")) { _ in }
    guard client.account.name == "MacAmpFixture" else { throw JellyfinError("Expected disposable account.") }
    let state = PersistenceManager.shared
    let library = JellyfinLibrary.shared
    let before = (state.state, library.cachedClient)
    defer { (state.state, library.cachedClient) = before }
    state.state.networkOffline = false
    state.state.jellyfin = client.account
    library.cachedClient = client
    let user = [URLQueryItem(name: "userId", value: client.account.userID)]
    let catalog = try await client.songs { _ in }
    let ordered = catalog.sorted { $0.title < $1.title }
    assertEqual(ordered.map(\.title), ["Alpha", "Bravo", "Charlie"], "Check fixture before any writes")
    let alpha = ordered[0].track, bravo = ordered[1].track, charlie = ordered[2].track
    let reader = try await JellyfinClient.signIn(server: client.account.server.absoluteString,
                                               credentials: ("MacAmpFixtureReader", "fixture-local-only")) { _ in }
    let sharedLists = try await reader.playlists()
    guard let shared = sharedLists.first(where: { $0.Name == "Wire Fixture Renamed" }) else {
        throw JellyfinError("Shared playlist is missing from the fixture.")
    }
    let readerMayEdit = try await reader.mayEditPlaylist(shared.id)
    assertTrue(!readerMayEdit, "Shared playlists can be read-only")
    let sharedEntries = try await reader.playlistEntries(shared.id)
    assertEqual(sharedEntries.compactMap(\.song?.title), ["Alpha", "Alpha", "Charlie"], "Read songs as the shared user")
    do {
        _ = try await reader.renamePlaylist(shared, to: "Unexpected rename")
        assertTrue(false, "A read-only share must reject writes")
    } catch let error as JellyfinError {
        assertEqual(error, .playlistReadOnly)
    }
    try await reader.logout()

    let (created, originals) = try await client.createPlaylist(named: "MacAmp Test \(UUID().uuidString.prefix(8))", tracks: [alpha, bravo, alpha])
    assertEqual(originals.compactMap(\.song?.title), ["Alpha", "Bravo", "Alpha"], "Preserve repeated tracks on the real server")
    let data: PlaylistData = try await client.json(client.request("Playlists/\(created.id)"))
    assertTrue(!data.OpenAccess, "The new playlist is private")
    assertEqual(JellyfinPlaylistEntry.editableID(at: 2, in: originals), nil, "12.4 uses one ID for both copies of Alpha")
    let lists = try await client.playlists()
    assertTrue(lists.contains(created), "Playlist discovery after creation")
    let name = created.Name + " Renamed"
    let renamed = try await client.renamePlaylist(created, to: name)
    assertEqual(renamed.Name, name, "Persist the rename")
    let moved = try await client.editPlaylist(renamed.id, entries: originals, edit: .move(1, to: 0))
    assertEqual(moved.compactMap(\.song?.title), ["Bravo", "Alpha", "Alpha"], "Persist the server order")
    let added = try await client.addToPlaylist(renamed.id, tracks: [charlie])
    assertEqual(added.compactMap(\.song?.title), ["Bravo", "Alpha", "Alpha", "Charlie"], "Append in server order")
    let removed = try await client.editPlaylist(renamed.id, entries: added, edit: .remove([0]))
    assertEqual(removed.compactMap(\.song?.title), ["Alpha", "Alpha", "Charlie"], "Remove a playlist entry only")
    let readAgain = try await client.playlistEntries(renamed.id)
    assertEqual(readAgain, removed, "Read the final state independently")

    try await client.setFavorite(true, for: alpha)
    let favorites = try await client.favorites()
    assertTrue(favorites.contains { $0.url == alpha.url }, "Read the starred song back from Favorites")
    try await client.setFavorite(false, for: alpha)
    let unstarred = try await client.favorites()
    assertTrue(!unstarred.contains { $0.url == alpha.url }, "Remove the favorite")
    let recent = try await client.recentlyAdded()
    assertEqual(Set(recent.map(\.title)), ["Alpha", "Bravo", "Charlie"])
    let mix = try await client.instantMix(from: alpha)
    assertTrue(!mix.isEmpty && mix.allSatisfy { JellyfinClient.trackID($0.url, account: client.account) != nil }, "Get a playable Instant Mix")

    let coordinator = PlayerCoordinator.shared
    let engine = coordinator.audioEngine
    let oldVolume = engine.volume, oldCrossfade = engine.crossfadeDuration
    let queuedBefore = coordinator.playlist.tracks
    defer {
        engine.stop()
        engine.setVolume(oldVolume)
        engine.crossfadeDuration = oldCrossfade
        coordinator.playlist.clear()
        coordinator.playlist.add(tracks: queuedBefore)
    }
    coordinator.setupWindows()
    coordinator.setupBindings()
    engine.setVolume(0)
    engine.crossfadeDuration = 1.75
    state.state.manualPlaylistAdvance = false
    state.state.diskWriterEnabled = false
    coordinator.setStopAfterCurrent(false)
    coordinator.playlist.isShuffle = false
    coordinator.playlist.isRepeat = false

    func plays(_ track: TrackItem) async throws -> UserData {
        let id = try JellyfinClient.trackIDs([track], account: client.account)[0]
        return try await client.json(client.request("UserItems/\(id)/UserData", user))
    }
    func waitForAudio(_ track: TrackItem, after: Double) async throws {
        let cachedURL = JellyfinClient.cacheFile(for: track.url)
        for _ in 0..<200 {
            if let playing = engine.currentMetadata?.url, playing == track.url || playing == cachedURL,
               engine.status == .playing, engine.currentTime > after, !engine.remoteWaiting { return }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw JellyfinError("Audio did not reach \(track.title).")
    }

    let counts = try await [plays(alpha).PlayCount, plays(bravo).PlayCount, plays(charlie).PlayCount]
    LibraryActions.play([alpha, bravo, charlie], enqueue: false)
    try await waitForAudio(alpha, after: 0.3)
    engine.togglePause()
    engine.seek(to: 3)
    await JellyfinPlaybackReporter.shared.drain()
    let sessions: [Session] = try await client.json(client.request("Sessions", [.init(name: "deviceId", value: client.account.deviceID.uuidString)]))
    let alphaID = try JellyfinClient.trackIDs([alpha], account: client.account).first
    let playing = sessions.first { $0.NowPlayingItem?.Id == alphaID }
    assertTrue(playing?.PlayState?.IsPaused == true && playing?.PlayState?.PositionTicks == 30_000_000,
               "Jellyfin's Now Playing shows the actual paused position")
    engine.togglePause()
    try await waitForAudio(alpha, after: 3.3)
    engine.seek(to: 15)
    try await waitForAudio(bravo, after: 0.3)
    assertTrue(engine.isCrossfading, "Advance into the next Jellyfin song with a crossfade")
    coordinator.playNext()
    try await waitForAudio(charlie, after: 0.3)
    let cached = JellyfinClient.cacheFile(for: charlie.url)
    assertTrue(cached?.pathExtension == "mp3" && cached.map { FileManager.default.fileExists(atPath: $0.path) } == true,
               "Report playback through cached Jellyfin transcoding")
    coordinator.handleStop()
    await JellyfinPlaybackReporter.shared.drain()
    let results = try await [plays(alpha), plays(bravo), plays(charlie)]
    assertEqual(results.map(\.PlayCount), counts.map { $0 + 1 }, "Count crossfade and skip once each on Jellyfin")
    assertTrue(results.allSatisfy { $0.LastPlayedDate != nil }, "Jellyfin stored listening history")
    try await client.logout()
}
