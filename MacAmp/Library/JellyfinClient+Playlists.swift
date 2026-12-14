import Foundation

struct JellyfinPlaylist: Decodable, Identifiable, Equatable {
    let Id, Name: String
    var id: String { JellyfinClient.itemID(Id) ?? "" }
}

struct JellyfinPlaylistEntry: Equatable {
    struct Identity: Equatable {
        let itemID, entryID: String?
    }

    let identity: Identity
    let song: MediaLibraryItem?

    static func destination(from source: Int, relativeTo target: Int, after: Bool) -> Int {
        let insertion = target + (after ? 1 : 0)
        return insertion - (source < insertion ? 1 : 0)
    }

    static func editableID(at index: Int, in entries: [Self]) -> String? {
        guard entries.indices.contains(index), let id = entries[index].identity.entryID,
              entries.filter({ $0.identity.entryID == id }).count == 1 else { return nil }
        return id
    }
}

extension JellyfinClient {
    private struct Page<Item: Decodable>: Decodable {
        let Items: [Item]
        let TotalRecordCount: Int
    }

    private var userQuery: [URLQueryItem] {
        [.init(name: "userId", value: account.userID), .init(name: "enableImages", value: "false"),
         .init(name: "enableUserData", value: "false")]
    }

    private var songFields: URLQueryItem { .init(name: "fields", value: "Genres") }

    private func pages<Item: Decodable>(_ path: String, _ query: [URLQueryItem], limit: Int? = nil) async throws -> [Item] {
        var items: [Item] = []
        repeat {
            try Task.checkCancellation()
            let count = min(500, limit.map { $0 - items.count } ?? 500)
            let page: Page<Item> = try await json(request(path, userQuery + query + [
                .init(name: "startIndex", value: String(items.count)), .init(name: "limit", value: String(count))
            ]))
            try Task.checkCancellation()
            items.append(contentsOf: page.Items.prefix(count))
            if items.count >= min(page.TotalRecordCount, limit ?? Int.max) { return items }
            guard !page.Items.isEmpty else { throw JellyfinError("Couldn’t read the next page. Try Refresh.") }
        } while true
    }

    func playlists() async throws -> [JellyfinPlaylist] {
        let lists: [JellyfinPlaylist] = try await pages("Items", [
            .init(name: "recursive", value: "true"), .init(name: "includeItemTypes", value: "Playlist"),
            .init(name: "sortBy", value: "SortName")
        ])
        var seen = Set<String>()
        return lists.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
    }

    private func playlistPath(_ id: String) throws -> String {
        guard let id = Self.itemID(id) else { throw JellyfinError("Invalid Jellyfin playlist ID.") }
        return "Playlists/\(id)"
    }

    func playlist(_ id: String) async throws -> JellyfinPlaylist {
        guard let id = Self.itemID(id) else { throw JellyfinError("Invalid Jellyfin playlist ID.") }
        let list: JellyfinPlaylist = try await json(request("Items/\(id)", [.init(name: "userId", value: account.userID)]))
        guard list.id == id else { throw JellyfinError("Unexpected Jellyfin playlist.") }
        return list
    }

    func playlistEntries(_ id: String) async throws -> [JellyfinPlaylistEntry] {
        let rows: [Song] = try await pages(playlistPath(id) + "/Items", [songFields])
        let scope = account.scope
        return rows.map { row in
            JellyfinPlaylistEntry(identity: .init(itemID: Self.itemID(row.Id), entryID: row.PlaylistItemId.flatMap(Self.itemID)),
                                  song: row.isAudio ? row.item(scope: scope) : nil)
        }
    }

    func mayEditPlaylist(_ id: String) async throws -> Bool {
        struct Permission: Decodable { let CanEdit: Bool }
        guard let userID = Self.itemID(account.userID) else { return false }
        let request = try request(playlistPath(id) + "/Users/\(userID)")
        let (data, response) = try await Self.session.data(for: request)
        if let status = (response as? HTTPURLResponse)?.statusCode, status == 403 || status == 404 { return false }
        try Self.check(response)
        return try JSONDecoder().decode(Permission.self, from: data).CanEdit
    }

    private func requireEditPermission(_ id: String) async throws {
        guard try await mayEditPlaylist(id) else { throw JellyfinError.playlistReadOnly }
    }

    /// Return a distinct error for an edit whose response was lost or whose result couldn't be read back.
    private func write<Result>(_ request: URLRequest, playlistEdit: Bool = false,
                               verify: (Data) async throws -> Result) async throws -> Result {
        try Task.checkCancellation()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await Self.session.data(for: request)
        } catch {
            throw JellyfinError.unverified
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if playlistEdit, code == 403 { throw JellyfinError.playlistReadOnly }
        if code >= 500 || code == 408 || code == 0 { throw JellyfinError.unverified }
        try Self.check(response)
        do {
            return try await verify(data)
        } catch {
            throw JellyfinError.unverified
        }
    }

    static func trackIDs(_ tracks: [TrackItem], account: JellyfinAccount) throws -> [String] {
        let ids = tracks.compactMap { Self.trackID($0.url, account: account) }
        guard ids.count == tracks.count else {
            throw JellyfinError("Only songs from this Jellyfin account can be saved to a Jellyfin playlist.")
        }
        return ids
    }

    func createPlaylist(named name: String, tracks: [TrackItem]) async throws -> (JellyfinPlaylist, [JellyfinPlaylistEntry]) {
        struct NewPlaylist: Encodable {
            let Name: String
            let Ids: [String]
            let MediaType = "Audio"
            let IsPublic = false
        }
        struct Created: Decodable { let Id: String }
        let ids = try Self.trackIDs(tracks, account: account)
        var create = try request("Playlists", post: true)
        create.setValue("application/json", forHTTPHeaderField: "Content-Type")
        create.httpBody = try JSONEncoder().encode(NewPlaylist(Name: name, Ids: ids))
        return try await write(create) { data in
            let id = try JSONDecoder().decode(Created.self, from: data).Id
            let list = try await playlist(id)
            let entries = try await playlistEntries(id)
            guard list.Name == name, entries.map(\.identity.itemID) == ids.map(Optional.some) else {
                throw JellyfinError.unverified
            }
            return (list, entries)
        }
    }

    func renamePlaylist(_ list: JellyfinPlaylist, to name: String) async throws -> JellyfinPlaylist {
        try await requireEditPermission(list.id)
        guard try await playlist(list.id).Name == list.Name else { throw JellyfinError.playlistChanged }
        let rename = try request(playlistPath(list.id), body: ["Name": name])
        return try await write(rename, playlistEdit: true) { _ in
            let current = try await playlist(list.id)
            guard current.Name == name else { throw JellyfinError.unverified }
            return current
        }
    }

    func addToPlaylist(_ id: String, tracks: [TrackItem]) async throws -> [JellyfinPlaylistEntry] {
        let ids = try Self.trackIDs(tracks, account: account)
        try await requireEditPermission(id)
        let before = try await playlistEntries(id)
        guard !ids.isEmpty else { return before }
        let add = try request(playlistPath(id) + "/Items", [
            .init(name: "userId", value: account.userID), .init(name: "ids", value: ids.joined(separator: ","))
        ], post: true)
        return try await write(add, playlistEdit: true) { _ in
            let after = try await playlistEntries(id)
            guard after.map(\.identity.itemID) == before.map(\.identity.itemID) + ids.map(Optional.some) else {
                throw JellyfinError.unverified
            }
            return after
        }
    }

    enum PlaylistEdit {
        case remove([Int])
        case move(Int, to: Int)
    }

    func editPlaylist(_ id: String, entries: [JellyfinPlaylistEntry], edit: PlaylistEdit) async throws -> [JellyfinPlaylistEntry] {
        try await requireEditPermission(id)
        let path = try playlistPath(id)
        let before = try await playlistEntries(id).map(\.identity)
        guard before == entries.map(\.identity) else { throw JellyfinError.playlistChanged }

        let mutation: URLRequest
        var expected = before
        switch edit {
        case .remove(let indexes):
            let ids = indexes.compactMap { JellyfinPlaylistEntry.editableID(at: $0, in: entries) }
            guard !ids.isEmpty, ids.count == indexes.count else {
                throw JellyfinError("Jellyfin did not give these entries distinct IDs.")
            }
            var remove = try request(path + "/Items", [.init(name: "entryIds", value: ids.joined(separator: ","))])
            remove.httpMethod = "DELETE"
            mutation = remove
            let removing = Set(indexes)
            expected = before.enumerated().filter { !removing.contains($0.offset) }.map(\.element)
        case .move(let source, let destination):
            guard before.indices.contains(destination), let entryID = JellyfinPlaylistEntry.editableID(at: source, in: entries) else {
                throw JellyfinError("Jellyfin did not give this entry a distinct ID.")
            }
            guard source != destination else { return entries }
            mutation = try request(path + "/Items/\(entryID)/Move/\(destination)", post: true)
            let moved = expected.remove(at: source)
            expected.insert(moved, at: destination)
        }
        return try await write(mutation, playlistEdit: true) { _ in
            let after = try await playlistEntries(id)
            guard after.map(\.identity) == expected else { throw JellyfinError.unverified }
            return after
        }
    }

    func favorites() async throws -> [MediaLibraryItem] {
        try await trackList(query: [.init(name: "isFavorite", value: "true"),
                                    .init(name: "sortBy", value: "AlbumArtist,SortName")])
    }

    func recentlyAdded() async throws -> [MediaLibraryItem] {
        try await trackList(query: [.init(name: "sortBy", value: "DateCreated"), .init(name: "sortOrder", value: "Descending")], limit: 100)
    }

    private func trackList(query: [URLQueryItem], limit: Int? = nil) async throws -> [MediaLibraryItem] {
        let rows: [Song] = try await pages("Items", query + [
            .init(name: "recursive", value: "true"), .init(name: "includeItemTypes", value: "Audio"), songFields
        ], limit: limit)
        let scope = account.scope
        return rows.compactMap { $0.item(scope: scope) }
    }

    func setFavorite(_ favorite: Bool, for track: TrackItem) async throws {
        struct UserData: Decodable { let IsFavorite: Bool }
        guard let id = Self.trackID(track.url, account: account) else { throw JellyfinError.signIn }
        let user = [URLQueryItem(name: "userId", value: account.userID)]
        var change = try request("UserFavoriteItems/\(id)", user, post: favorite)
        if !favorite { change.httpMethod = "DELETE" }
        try await write(change) { _ in
            let state: UserData = try await json(request("UserItems/\(id)/UserData", user))
            guard state.IsFavorite == favorite else { throw JellyfinError.unverified }
        }
    }

    func instantMix(from track: TrackItem) async throws -> [MediaLibraryItem] {
        guard let id = Self.trackID(track.url, account: account) else { throw JellyfinError.signIn }
        let page: Page<Song> = try await json(request("Songs/\(id)/InstantMix",
            userQuery + [songFields, .init(name: "limit", value: "50")]))
        let scope = account.scope
        return page.Items.prefix(50).compactMap { $0.isAudio ? $0.item(scope: scope) : nil }
    }
}
