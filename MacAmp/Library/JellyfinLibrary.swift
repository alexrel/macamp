import Foundation

/// Keep the catalog in memory only. Keychain is first read when the user browses or plays music.
@MainActor
final class JellyfinLibrary: ObservableObject {
    static let shared = JellyfinLibrary()
    @Published private(set) var account = PersistenceManager.shared.state.jellyfin
    var tracks: [MediaLibraryItem]?
    var cachedClient: JellyfinClient?

    @Published private(set) var playlists: [JellyfinPlaylist]?
    @Published private(set) var entries: [String: [JellyfinPlaylistEntry]] = [:]
    @Published private(set) var editable: [String: Bool] = [:]
    @Published private(set) var favorites: [MediaLibraryItem]?
    @Published private(set) var recent: [MediaLibraryItem]?
    @Published private(set) var isEditing = false
    @Published private(set) var editRevision = 0
    @Published private(set) var notice = ""
    private var editTask: Task<Void, Never>?
    private var playTask: Task<Void, Never>?
    private var keychainRead: (account: JellyfinAccount, id: UUID, task: Task<String, Error>)?

    func clearNotice() {
        if !isEditing { notice = "" }
    }

    func client() async throws -> JellyfinClient {
        guard let account = PersistenceManager.shared.state.jellyfin else { throw JellyfinError.signIn }
        if let cachedClient, cachedClient.account == account { return cachedClient }
        guard try JellyfinClient.serverURL(account.server.absoluteString) == account.server else { throw JellyfinError.signIn }

        // The Keychain can wait for a system prompt. Share the read and keep that wait off the UI thread.
        if keychainRead?.account != account {
            keychainRead = (account, UUID(), Task.detached { try account.loadToken() })
        }
        guard let read = keychainRead else { throw JellyfinError.signIn }
        defer { if keychainRead?.id == read.id { keychainRead = nil } }
        let token = try await read.task.value
        guard PersistenceManager.shared.state.jellyfin == account else { throw CancellationError() }
        let client = JellyfinClient(account: account, token: token)
        cachedClient = client
        try Task.checkCancellation()
        return client
    }

    func connect(_ client: JellyfinClient) throws {
        try client.account.saveToken(client.token)
        cachedClient = client
        clearLibrary()
        account = client.account
        PersistenceManager.shared.state.jellyfin = account
        PersistenceManager.shared.saveSession()
        LibraryNavigation.shared.node = .jellyfinMusic
    }

    func disconnect() async throws {
        let old = try? await client()
        try account?.saveToken(nil)
        if JellyfinPlaybackReporter.shared.isActive ||
            PlayerCoordinator.shared.playlist.currentTrack.map({ JellyfinClient.isTrack($0.url) }) == true {
            AudioEngine.shared.stop()
        }
        account = nil
        cachedClient = nil
        clearLibrary()
        if LibraryNavigation.shared.node.isJellyfin { LibraryNavigation.shared.node = .localMedia }
        await JellyfinPlaybackReporter.shared.drain()
        PersistenceManager.shared.state.jellyfin = nil
        PersistenceManager.shared.saveSession()
        do { try await old?.logout() }
        catch { throw JellyfinError("Removed on this Mac. Couldn't confirm server sign-out.") }
    }

    private func clearLibrary() {
        editTask?.cancel()
        editTask = nil
        playTask?.cancel()
        playTask = nil
        keychainRead?.task.cancel()
        keychainRead = nil
        isEditing = false
        tracks = nil
        playlists = nil
        entries = [:]
        editable = [:]
        favorites = nil
        recent = nil
        notice = ""
        editRevision += 1
    }

    private func checkCurrent(_ client: JellyfinClient, revision: Int? = nil) throws {
        try Task.checkCancellation()
        guard account == client.account, revision == nil || editRevision == revision else { throw CancellationError() }
    }

    func loadPlaylists(refresh: Bool = false) async throws {
        guard refresh || playlists == nil else { return }
        let client = try await client()
        let revision = editRevision
        let lists = try await client.playlists()
        try checkCurrent(client, revision: revision)
        playlists = lists
    }

    func loadPlaylist(_ id: String, refresh: Bool = false) async throws {
        let client = try await client()
        let revision = editRevision
        if refresh || entries[id] == nil {
            let fetched = try await client.playlistEntries(id)
            try checkCurrent(client, revision: revision)
            entries[id] = fetched
        }
        if refresh || editable[id] == nil {
            let permission = try? await client.mayEditPlaylist(id)
            try checkCurrent(client, revision: revision)
            editable[id] = permission
        }
    }

    func loadFavorites(refresh: Bool = false) async throws {
        guard refresh || favorites == nil else { return }
        let client = try await client()
        let revision = editRevision
        let songs = try await client.favorites()
        try checkCurrent(client, revision: revision)
        favorites = songs
    }

    func loadRecent(refresh: Bool = false) async throws {
        guard refresh || recent == nil else { return }
        let client = try await client()
        let songs = try await client.recentlyAdded()
        try checkCurrent(client)
        recent = songs
    }

    func playlistSongs(_ id: String) -> [MediaLibraryItem] {
        let rows = entries[id] ?? []
        let counts = rows.compactMap(\.identity.entryID).reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        return rows.enumerated().compactMap { index, entry in
            guard var song = entry.song else { return nil }
            song.playlistPosition = index
            if let entryID = entry.identity.entryID, counts[entryID] == 1 { song.playlistEntryID = entryID }
            return song
        }
    }

    private var songLists: [[MediaLibraryItem]] {
        [tracks ?? [], favorites ?? [], recent ?? []] + entries.values.map { $0.compactMap(\.song) }
    }

    func droppedTracks(_ ids: [String]) -> [TrackItem] {
        let wanted = Set(ids)
        var songs: [String: MediaLibraryItem] = [:]
        for list in songLists {
            for song in list where wanted.contains(song.url.absoluteString) && songs[song.url.absoluteString] == nil {
                songs[song.url.absoluteString] = song
            }
        }
        return ids.compactMap { songs[$0]?.track }
    }

    func coverArt(for url: URL) async throws -> Data? {
        let album = songLists.lazy.compactMap { $0.first { $0.url == url } }.first?.albumID
        return try await client().coverArt(for: url, album: album)
    }

    private func play(_ fetch: @escaping (JellyfinClient) async throws -> [TrackItem], enqueue: Bool) {
        playTask?.cancel()
        guard let account else { return }
        playTask = Task {
            do {
                let client = try await client()
                guard account == client.account else { return }
                let tracks = try await fetch(client)
                try checkCurrent(client)
                if tracks.isEmpty { notice = "No playable Jellyfin songs." }
                LibraryActions.play(tracks, enqueue: enqueue)
            } catch is CancellationError {
            } catch {
                if self.account == account { notice = error.localizedDescription }
            }
        }
    }

    func playPlaylist(_ id: String, enqueue: Bool) {
        play({ client in
            let entries = try await client.playlistEntries(id)
            try self.checkCurrent(client)
            return entries.compactMap { $0.song?.track }
        }, enqueue: enqueue)
    }

    func playMix(_ track: TrackItem, enqueue: Bool) {
        play({ try await $0.instantMix(from: track).map(\.track) }, enqueue: enqueue)
    }

    private func edit(affectedPlaylist: String? = nil, favoriting: Bool = false,
                      _ action: @escaping (JellyfinClient) async throws -> Void) {
        guard let account, !isEditing else { return }
        isEditing = true
        notice = "Contacting Jellyfin…"
        editTask = Task {
            defer {
                if self.account == account && !Task.isCancelled {
                    editTask = nil
                    isEditing = false
                    editRevision += 1
                }
            }
            do {
                let client = try await client()
                try checkCurrent(client)
                try await action(client)
                try checkCurrent(client)
                notice = "Saved on Jellyfin."
            } catch is CancellationError {
            } catch {
                guard self.account == account, !Task.isCancelled else { return }
                notice = error.localizedDescription
                if favoriting { favorites = nil }
                if let affectedPlaylist {
                    entries[affectedPlaylist] = nil
                    editable[affectedPlaylist] = nil
                }
                if !favoriting { playlists = nil }
            }
        }
    }

    func createPlaylist(named name: String, tracks: [TrackItem]) {
        edit { client in
            let (list, rows) = try await client.createPlaylist(named: name, tracks: tracks)
            try self.checkCurrent(client)
            self.store(list)
            self.entries[list.id] = rows
            self.editable[list.id] = true
            LibraryNavigation.shared.node = .jellyfinPlaylist(list.id)
        }
    }

    func renamePlaylist(_ list: JellyfinPlaylist, to name: String) {
        guard name != list.Name else { return }
        edit(affectedPlaylist: list.id) { client in
            let renamed = try await client.renamePlaylist(list, to: name)
            try self.checkCurrent(client)
            self.store(renamed)
        }
    }

    private func store(_ list: JellyfinPlaylist) {
        guard let playlists else { return }
        self.playlists = (playlists.filter { $0.id != list.id } + [list]).sorted {
            $0.Name.localizedStandardCompare($1.Name) == .orderedAscending
        }
    }

    func addToPlaylist(_ id: String, tracks: [TrackItem]) {
        edit(affectedPlaylist: id) { client in
            let rows = try await client.addToPlaylist(id, tracks: tracks)
            try self.checkCurrent(client)
            self.entries[id] = rows
        }
    }

    func editPlaylist(_ id: String, entries: [JellyfinPlaylistEntry], change: JellyfinClient.PlaylistEdit) {
        edit(affectedPlaylist: id) { client in
            let rows = try await client.editPlaylist(id, entries: entries, edit: change)
            try self.checkCurrent(client)
            self.entries[id] = rows
        }
    }

    func setFavorite(_ favorite: Bool, song: MediaLibraryItem) {
        edit(favoriting: true) { client in
            try await client.setFavorite(favorite, for: song.track)
            try self.checkCurrent(client)
            if let favorites = self.favorites {
                let others = favorites.filter { $0.url != song.url }
                var added = song
                added.playlistPosition = nil
                added.playlistEntryID = nil
                self.favorites = favorite ? (others + [added]).sorted {
                    ($0.albumArtist ?? $0.artist, $0.title) < ($1.albumArtist ?? $1.artist, $1.title)
                } : others
            } else {
                try? await self.loadFavorites()
            }
        }
    }
}
