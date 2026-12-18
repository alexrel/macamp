import AppKit
import Security

/// Library ▸ Plex: the music libraries of the user's Plex Media Server, at home or away.
/// Off until the user signs in (Preferences ▸ Library ▸ Plex): no tree node, no requests.
public struct PlexArtist: Decodable, Hashable, Identifiable {
    public let id: String
    public let name: String

    enum CodingKeys: String, CodingKey { case id = "ratingKey", name = "title" }
}

public struct PlexAlbum: Decodable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public var year: Int?
    public var trackCount: Int?

    enum CodingKeys: String, CodingKey { case id = "ratingKey", name = "title", year, trackCount = "leafCount" }
}

public struct PlexPlaylist: Decodable, Hashable, Identifiable {
    public let id: String
    public let name: String

    enum CodingKeys: String, CodingKey { case id = "ratingKey", name = "title" }
}

/// A library (Plex calls it a section) with music in it; audiobooks are often a second one
public struct PlexMusicLibrary: Decodable, Hashable, Identifiable {
    public let id: String
    public let name: String
    let type: String

    enum CodingKeys: String, CodingKey { case id = "key", name = "title", type }
}

public struct PlexTrack: Decodable, Hashable, Identifiable {
    struct Version: Decodable, Hashable { var Part: [File]? }
    struct File: Decodable, Hashable { let key: String }
    struct Tag: Decodable, Hashable { let tag: String }

    let ratingKey: String
    let title: String
    /// The track's own artist, when it differs from the album's (compilations)
    var originalTitle: String?
    var grandparentTitle: String?
    var parentTitle: String?
    var index: Int?
    var parentYear: Int?
    /// Milliseconds
    var duration: Int?
    var thumb: String?
    var parentThumb: String?
    var Genre: [Tag]?
    var Media: [Version]?

    public var id: String { ratingKey }
    /// The file's path on the server: "/library/parts/12/1600000000/file.flac"
    var partKey: String? { Media?.first?.Part?.first?.key }

    /// A playlist entry: `plex://track/<id>.<type>`, no server or token in it
    public var trackItem: TrackItem {
        TrackItem(url: Plex.trackURL(id: id, type: partKey.map { ($0 as NSString).pathExtension } ?? ""), title: title,
                  artist: originalTitle ?? grandparentTitle ?? "", duration: TimeInterval(duration ?? 0) / 1000)
    }

    public var libraryItem: MediaLibraryItem {
        let track = trackItem
        var item = MediaLibraryItem(url: track.url, title: title)
        item.artist = track.artist
        item.album = parentTitle ?? ""
        item.length = track.duration
        item.trackNumber = index ?? 0
        item.genre = Genre?.first?.tag ?? ""
        item.year = parentYear.map(String.init) ?? ""
        return item
    }
}

public struct PlexError: LocalizedError, Equatable {
    public let message: String
    public var errorDescription: String? { message }

    static let signedOut = PlexError(message: "Not signed in: Preferences ▸ Library ▸ Plex")
    static let expired = PlexError(message: "Plex sign-in is no longer valid: sign in again in Preferences")
    static let notFound = PlexError(message: "Not found on the Plex server")
    static let unreachable = PlexError(message: "Can't reach the Plex server")
    static let badReply = PlexError(message: "Not a Plex reply")
}

/// A server the account can use, as plex.tv lists it
struct PlexServer: Decodable, Equatable {
    struct Connection: Decodable, Equatable {
        let uri: String
        var relay: Bool?
    }
    let name: String
    let clientIdentifier: String
    let provides: String
    var owned: Bool?
    var accessToken: String?
    var connections: [Connection]?

    /// Only HTTPS, so the token never travels in clear text; no relays, whose bandwidth is limited
    var addresses: [String] {
        (connections ?? []).filter { $0.relay != true && $0.uri.lowercased().hasPrefix("https://") }.map(\.uri)
    }
}

/// The tokens, in the login Keychain only: never in session.json, the playlist, a URL or the log
struct PlexTokens: Codable, Equatable {
    /// For plex.tv
    var account: String
    /// For the server
    var server: String

    /// Tests use an item of their own
    static var keychainService = "MacAmp Plex"
    private static var item: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: keychainService, kSecAttrAccount: "tokens"]
    }

    static func read() -> PlexTokens? {
        var query = item
        query[kSecReturnData] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return try? JSONDecoder().decode(PlexTokens.self, from: data)
    }

    func save() throws {
        let data = try JSONEncoder().encode(self)
        var status = SecItemUpdate(Self.item as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var new = Self.item
            new[kSecValueData] = data
            status = SecItemAdd(new as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw PlexError(message: "Couldn't save to the Keychain: \(SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)")")
        }
    }

    static func remove() { SecItemDelete(item as CFDictionary) }
}

public enum Plex {
    public static let scheme = "plex"
    static let searchLimit = 500
    static let pageSize = 1000
    /// Pixels asked for a cover: enough for the Album Art window at 200%
    static let coverArtSize = 600
    /// Tests point this at a local server
    static var accountAPI = "https://plex.tv/api/v2"

    public static var isConfigured: Bool { !PersistenceManager.shared.state.plexServerID.isEmpty }

    // MARK: Requests

    /// The token goes in a header, so it can't end up in a log or an error that shows the address
    static func request(_ address: String, token: String?, clientID: String = PersistenceManager.shared.state.plexClientID) throws -> URLRequest {
        guard let url = URL(string: address) else { throw PlexError.badReply }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(AppConstants.App.apiUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("MacAmp", forHTTPHeaderField: "X-Plex-Product")
        request.setValue(clientID, forHTTPHeaderField: "X-Plex-Client-Identifier")
        request.setValue(token, forHTTPHeaderField: "X-Plex-Token")
        return request
    }

    static func send(_ request: URLRequest) async throws -> Data {
        guard !MacAmpNetwork.isOffline else { throw MacAmpNetwork.offlineError }
        let (data, response) = try await MacAmpNetwork.session.data(for: request)
        try check(response)
        return data
    }

    static func check(_ response: URLResponse) throws {
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200..<300: return
        case 401: throw PlexError.expired
        case 404: throw PlexError.notFound
        case let code: throw PlexError(message: "Server answered HTTP \(code)")
        }
    }

    static func path(_ path: String, _ query: [URLQueryItem]) -> String {
        guard !query.isEmpty else { return path }
        var components = URLComponents()
        components.queryItems = query
        // "+" would be read as a space
        return path + "?" + (components.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
    }

    /// GET from the server. When the address stops answering (the Mac went from home to another network),
    /// the server is looked for again and asked once more.
    static func get(_ path: String, _ query: [URLQueryItem] = []) async throws -> Data {
        guard isConfigured, let token = PlexTokens.read()?.server else { throw PlexError.signedOut }
        let target = Self.path(path, query)
        let address = try await PlexConnection.shared.address()
        do {
            return try await send(request(address + target, token: token))
        } catch let error as URLError where error.code != .cancelled && !MacAmpNetwork.isOffline {
            let other = try await PlexConnection.shared.address(failed: address)
            return try await send(request(other + target, token: token))
        }
    }

    private struct Reply<Item: Decodable>: Decodable {
        struct Container: Decodable {
            var totalSize: Int?
            var Metadata: [Item]?
            var Directory: [Item]?
        }
        let MediaContainer: Container
    }

    static func parse<Item: Decodable>(_ data: Data, as type: Item.Type = Item.self) throws -> (items: [Item], total: Int?) {
        guard let reply = try? JSONDecoder().decode(Reply<Item>.self, from: data).MediaContainer else { throw PlexError.badReply }
        return (reply.Metadata ?? reply.Directory ?? [], reply.totalSize)
    }

    /// Every item of a list, page by page
    private static func list<Item: Decodable>(_ path: String, _ query: [URLQueryItem] = [], limit: Int = .max) async throws -> [Item] {
        var items: [Item] = []
        while items.count < limit {
            let page: (items: [Item], total: Int?) = try parse(try await get(path, query + [
                URLQueryItem(name: "X-Plex-Container-Start", value: String(items.count)),
                URLQueryItem(name: "X-Plex-Container-Size", value: String(min(pageSize, limit - items.count)))]))
            items += page.items
            // Without a total the server sent the whole list at once
            guard !page.items.isEmpty, let total = page.total, items.count < total else { break }
        }
        return items
    }

    // MARK: Browsing

    private static func type(_ number: Int) -> URLQueryItem { URLQueryItem(name: "type", value: String(number)) }
    private static let artistType = 8, albumType = 9, trackType = 10

    static func musicLibraries() async throws -> [PlexMusicLibrary] {
        let all: [PlexMusicLibrary] = try await list("/library/sections")
        return all.filter { $0.type == "artist" }
    }

    static func artists(library: String) async throws -> [PlexArtist] {
        try await list("/library/sections/\(library)/all", [type(artistType)])
    }

    /// Asked from the library, not from the artist's children: those leave out some albums
    static func albums(library: String, artistID: String) async throws -> [PlexAlbum] {
        try await list("/library/sections/\(library)/all", [type(albumType), URLQueryItem(name: "artist.id", value: artistID),
                                                           URLQueryItem(name: "sort", value: "year,titleSort")])
    }

    /// Album tracks in disc / track order, as the server sends them
    static func tracks(albumID: String) async throws -> [PlexTrack] {
        try await list("/library/metadata/\(albumID)/children")
    }

    /// Tracks whose title, artist or album has the text
    static func search(_ text: String, library: String) async throws -> [PlexTrack] {
        try await list("/library/sections/\(library)/all", searchQuery(text), limit: searchLimit)
    }

    /// Plex's filter syntax: (artist OR album OR track)
    static func searchQuery(_ text: String) -> [URLQueryItem] {
        [type(trackType), URLQueryItem(name: "push", value: "1"),
         URLQueryItem(name: "artist.title", value: text), URLQueryItem(name: "or", value: "1"),
         URLQueryItem(name: "album.title", value: text), URLQueryItem(name: "or", value: "1"),
         URLQueryItem(name: "track.title", value: text), URLQueryItem(name: "pop", value: "1")]
    }

    static func playlists() async throws -> [PlexPlaylist] {
        try await list("/playlists", [URLQueryItem(name: "playlistType", value: "audio")])
    }

    /// A playlist's tracks in the playlist's order
    static func tracks(playlistID: String) async throws -> [PlexTrack] {
        try await list("/playlists/\(playlistID)/items")
    }

    // MARK: Tracks

    static func trackURL(id: String, type: String) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "track"
        components.path = "/" + id + (type.isEmpty ? "" : "." + type)
        return components.url!
    }

    public static func isTrack(_ url: URL) -> Bool { url.scheme == scheme }

    /// Plex ids are numbers; anything else (a playlist from elsewhere) must not reach the server's paths
    static func trackID(_ url: URL) -> String? {
        guard isTrack(url) else { return nil }
        let id = url.deletingPathExtension().lastPathComponent
        return !id.isEmpty && id.utf8.allSatisfy { (48...57).contains($0) } ? id : nil
    }

    private static func track(_ url: URL) async throws -> PlexTrack {
        guard let id = trackID(url) else { throw PlexError.notFound }
        guard let track: PlexTrack = try parse(try await get("/library/metadata/\(id)")).items.first else { throw PlexError.notFound }
        return track
    }

    /// The original file, not transcoded. Its path is asked for each time: it changes when the file is replaced,
    /// and the answer also tells that the server's address still works
    static func streamRequest(for url: URL) async throws -> URLRequest {
        guard let key = try await track(url).partKey, key.hasPrefix("/") else { throw PlexError.notFound }
        guard let token = PlexTokens.read()?.server else { throw PlexError.signedOut }
        var request = try request(try await PlexConnection.shared.address() + key, token: token)
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        return request
    }

    static var cacheFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("MacAmp/Plex", isDirectory: true)
    }

    /// Where the track's download lives in the cache (it may not be there yet). The server is in the name: ids repeat between servers
    static func cacheFile(for url: URL) -> URL? {
        guard let id = trackID(url) else { return nil }
        let server = PersistenceManager.shared.state.plexServerID.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let type = url.pathExtension.isEmpty ? "mp3" : url.pathExtension
        return cacheFolder.appendingPathComponent("\(server)-\(id).\(type)")
    }

    /// The original downloaded once into the cache, for what can't be read as it plays (RemoteTrack.open)
    static func localFile(for url: URL) async throws -> URL {
        guard let file = cacheFile(for: url) else { throw PlexError.notFound }
        if FileManager.default.fileExists(atPath: file.path) {
            CacheStore.touch(file)
            return file
        }
        return try await CacheStore.download(try await streamRequest(for: url), to: file) { response, _ in try check(response) }
    }

    /// The track's cover, else its album's; nil if it has none
    static func coverArt(for url: URL) async throws -> Data? {
        let track = try await track(url)
        guard let art = track.thumb ?? track.parentThumb else { return nil }
        let size = String(coverArtSize)
        return try await get("/photo/:/transcode", [URLQueryItem(name: "width", value: size), URLQueryItem(name: "height", value: size),
                                                    URLQueryItem(name: "url", value: art)])
    }

    // MARK: Account

    struct Pin: Decodable {
        let id: Int
        let code: String
        var authToken: String?
    }

    /// Plex's page where the user allows MacAmp; the password is typed there, never in MacAmp
    static func signInPage(code: String, clientID: String) -> URL? {
        var components = URLComponents()
        components.queryItems = [URLQueryItem(name: "clientID", value: clientID), URLQueryItem(name: "code", value: code),
                                 URLQueryItem(name: "context[device][product]", value: "MacAmp")]
        return components.percentEncodedQuery.flatMap { URL(string: "https://app.plex.tv/auth#?" + $0) }
    }

    /// Opens Plex's page and waits until the user signs in there; the account's token
    static func signIn(clientID: String, poll: TimeInterval = 1, attempts: Int = 600, open: (URL) -> Void) async throws -> String {
        var create = try request(accountAPI + "/pins?strong=true", token: nil, clientID: clientID)
        create.httpMethod = "POST"
        guard let pin = try? JSONDecoder().decode(Pin.self, from: try await send(create)),
              let page = signInPage(code: pin.code, clientID: clientID) else { throw PlexError.badReply }
        open(page)
        for _ in 0..<attempts {
            try await Task.sleep(nanoseconds: UInt64(poll * 1_000_000_000))
            do {
                let data = try await send(request(accountAPI + "/pins/\(pin.id)", token: nil, clientID: clientID))
                if let token = try? JSONDecoder().decode(Pin.self, from: data).authToken, !token.isEmpty { return token }
            } catch let error as URLError where error.code != .cancelled {
                // A moment without network while the user is in the browser: ask again
            }
        }
        throw PlexError(message: "Nobody signed in: try again")
    }

    /// The account's server: its own first, else one shared with it.
    /// shortcut: the first one only; let the user pick in Preferences if someone has several
    static func server(account: String, clientID: String) async throws -> PlexServer {
        let data = try await send(request(accountAPI + "/resources?includeHttps=1", token: account, clientID: clientID))
        guard let devices = try? JSONDecoder().decode([PlexServer].self, from: data) else { throw PlexError.badReply }
        return try pick(devices)
    }

    static func pick(_ devices: [PlexServer], id: String? = nil) throws -> PlexServer {
        let servers = devices.filter { $0.provides.split(separator: ",").contains("server") && (id == nil || $0.clientIdentifier == id) }
        guard let server = servers.first(where: { $0.owned == true }) ?? servers.first else {
            throw PlexError(message: "No Plex Media Server on this account")
        }
        return server
    }

    /// Where the server is now, asked from plex.tv
    static func currentAddresses() async throws -> [String] {
        guard let account = PlexTokens.read()?.account else { throw PlexError.signedOut }
        let state = PersistenceManager.shared.state
        let data = try await send(request(accountAPI + "/resources?includeHttps=1", token: account))
        guard let devices = try? JSONDecoder().decode([PlexServer].self, from: data) else { throw PlexError.badReply }
        return try pick(devices, id: state.plexServerID).addresses
    }
}

/// Which of the server's addresses works from here: the local one at home, the public one away.
actor PlexConnection {
    static let shared = PlexConnection()
    static let probeTimeout: TimeInterval = 5
    private var current: String?
    private var search: Task<String, Error>?

    /// The address in use; `failed`: that one stopped answering, look again. Callers at the same time share one search.
    func address(failed: String? = nil) async throws -> String {
        if let current, current != failed { return current }
        if let search { return try await search.value }
        let task = Task { try await Self.find() }
        search = task
        defer { if search == task { search = nil } }
        current = nil
        let found = try await task.value
        // reset() meanwhile: the answer is for the old server
        if search == task { current = found }
        return found
    }

    func reset() {
        current = nil
        search?.cancel()
        search = nil
    }

    /// The addresses known from last time, then those plex.tv gives now (the home's public address may have changed)
    private static func find() async throws -> String {
        let (known, id) = await MainActor.run { (PersistenceManager.shared.state.plexAddresses, PersistenceManager.shared.state.plexServerID) }
        if let found = await firstAnswering(known, serverID: id) { return found }
        let fresh = try await Plex.currentAddresses()
        await MainActor.run {
            // Signed out, or another server, meanwhile
            guard PersistenceManager.shared.state.plexServerID == id else { return }
            PersistenceManager.shared.state.plexAddresses = fresh
            PersistenceManager.shared.scheduleSave()
        }
        guard let found = await firstAnswering(fresh, serverID: id) else { throw PlexError.unreachable }
        return found
    }

    /// All asked at once, without the token: the first that answers as this server is the nearest
    static func firstAnswering(_ addresses: [String], serverID: String) async -> String? {
        struct Identity: Decodable {
            struct Container: Decodable { let machineIdentifier: String }
            let MediaContainer: Container
        }
        return await withTaskGroup(of: String?.self) { group in
            for address in addresses {
                group.addTask {
                    guard var request = try? Plex.request(address + "/identity", token: nil) else { return nil }
                    request.timeoutInterval = probeTimeout
                    guard let data = try? await Plex.send(request),
                          let identity = try? JSONDecoder().decode(Identity.self, from: data),
                          identity.MediaContainer.machineIdentifier == serverID else { return nil }
                    return address
                }
            }
            for await found in group {
                if let found { group.cancelAll(); return found }
            }
            return nil
        }
    }
}

/// What the Library and Preferences show: the server, its music libraries and playlists, and signing in
@MainActor
public final class PlexLibrary: ObservableObject {
    public static let shared = PlexLibrary()
    @Published public private(set) var isConfigured = Plex.isConfigured
    /// The tree's branches under Plex
    @Published public private(set) var libraries: [PlexMusicLibrary] = []
    @Published public private(set) var playlists: [PlexPlaylist] = []
    /// Why the libraries aren't there, else nil
    @Published public private(set) var error: String?
    /// Artists by library, fetched once per session
    @Published var artists: [String: [PlexArtist]] = [:]
    @Published public private(set) var status = Plex.isConfigured ? "Signed in: \(PersistenceManager.shared.state.plexServerName)" : ""
    @Published public private(set) var signingIn = false
    private var signInTask: Task<Void, Never>?
    /// Bumped when the server changes: answers from the old one are dropped
    private var generation = 0

    public func signIn() {
        guard !signingIn else { return }
        signingIn = true
        status = "Sign in to Plex in your browser..."
        signInTask = Task { @MainActor in
            defer { signingIn = false }
            do {
                let persistence = PersistenceManager.shared
                if persistence.state.plexClientID.isEmpty {
                    persistence.state.plexClientID = UUID().uuidString
                    persistence.scheduleSave()
                }
                let clientID = persistence.state.plexClientID
                let account = try await Plex.signIn(clientID: clientID) { NSWorkspace.shared.open($0) }
                status = "Looking for your server..."
                let server = try await Plex.server(account: account, clientID: clientID)
                try Task.checkCancellation()
                try await use(server, account: account)
                status = "Signed in: \(server.name)"
            } catch {
                status = Task.isCancelled ? "" : "[Error] \(error.localizedDescription)"
            }
        }
    }

    public func cancelSignIn() { signInTask?.cancel() }

    /// Remembers the server: the tokens in the Keychain, the rest in session.json
    func use(_ server: PlexServer, account: String) async throws {
        try PlexTokens(account: account, server: server.accessToken ?? account).save()
        await setServer(id: server.clientIdentifier, name: server.name, addresses: server.addresses)
    }

    public func signOut() {
        PlexTokens.remove()
        status = "Signed out"
        Task { await setServer(id: "", name: "", addresses: []) }
    }

    private func setServer(id: String, name: String, addresses: [String]) async {
        let persistence = PersistenceManager.shared
        persistence.state.plexServerID = id
        persistence.state.plexServerName = name
        persistence.state.plexAddresses = addresses
        persistence.scheduleSave()
        await PlexConnection.shared.reset()
        generation += 1
        isConfigured = Plex.isConfigured
        libraries = []
        playlists = []
        artists = [:]
        error = nil
        switch LibraryNavigation.shared.node {
        case .plex, .plexLibrary, .plexPlaylist: LibraryNavigation.shared.node = isConfigured ? .plex : .localMedia
        default: break
        }
        refresh()
    }

    /// Opening the Library or the Plex page asks the server again: playlists made elsewhere show up
    public func refresh() {
        guard isConfigured else { return }
        let asked = generation
        Task { @MainActor in
            do {
                let found = (try await Plex.musicLibraries(), try await Plex.playlists())
                guard asked == generation else { return }
                (libraries, playlists) = found
                error = nil
            } catch {
                guard asked == generation else { return }
                self.error = error.localizedDescription
            }
        }
    }

    /// Double-click or the menu on a playlist in the tree
    public func play(playlistID: String, enqueue: Bool) {
        Task { @MainActor in
            do {
                LibraryActions.play(try await Plex.tracks(playlistID: playlistID).map(\.trackItem), enqueue: enqueue)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
