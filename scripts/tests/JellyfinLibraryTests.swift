import AppKit
@testable import MacAmp

func jellyfinLibraryTests() {
    testGroup("Jellyfin: playlist entries and account isolation") {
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
    }
    if let text = ProcessInfo.processInfo.environment["MACAMP_JELLYFIN_TEST_PORT"], let port = UInt16(text) {
        testGroup("Jellyfin: disposable server readbacks") {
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
    struct PlaylistData: Decodable { let OpenAccess: Bool }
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
    try await client.logout()
}
