import Foundation
import CryptoKit
import OSLog

/// Library ▸ Subsonic: home music servers (Navidrome, Gonic, Airsonic...) over the Subsonic API / OpenSubsonic.
/// Off until a server is added in Preferences ▸ Media Library: no tree node, no requests.
public struct SubsonicServer: Codable, Hashable, Identifiable {
    /// The host of its tracks' URLs in playlists: stays when the address or the user changes
    public let id: String
    public var address: String
    public var user: String
    /// What the user calls it, if they do
    public var name: String?

    init(id: String, address: String, user: String, name: String = "") {
        self.id = id
        self.address = Subsonic.normalized(address)
        self.user = user.trimmingCharacters(in: .whitespaces)
        let name = name.trimmingCharacters(in: .whitespaces)
        self.name = name.isEmpty ? nil : name
    }

    /// "music.local:4533"
    var host: String { address.replacingOccurrences(of: "^https?://", with: "", options: [.regularExpression, .caseInsensitive]) }

    /// The same for the same address and user, so a server removed and added again finds its playlist entries.
    /// `firstOwner`: who had the first server's id and was removed; for another server its entries would play other songs
    static func newID(address: String, user: String, taken: [String], firstOwner: String?) -> String {
        var id = account(address: address, user: user)
        if !taken.contains(Subsonic.firstServerID), firstOwner == nil || firstOwner == id { return Subsonic.firstServerID }
        repeat {
            id = SHA256.hash(data: Data(id.utf8)).prefix(8).hex
        } while taken.contains(id)
        return id
    }

    static func account(address: String, user: String) -> String { "\(user)@\(address)" }
}

public struct SubsonicArtist: Decodable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public var albumCount: Int?
}

public struct SubsonicAlbum: Decodable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public var artist: String?
    public var year: Int?
    public var songCount: Int?
}

public struct SubsonicSong: Decodable, Hashable, Identifiable {
    public let id: String
    public let title: String
    public var artist: String?
    public var album: String?
    public var track: Int?
    public var discNumber: Int?
    public var duration: Int?
    public var year: Int?
    public var genre: String?
    public var suffix: String?

    /// A playlist entry: `subsonic://<server's id>/<id>.<suffix>`, no address or credentials in it
    public func trackItem(on server: SubsonicServer) -> TrackItem {
        TrackItem(url: Subsonic.trackURL(id: id, suffix: suffix, server: server.id), title: title, artist: artist ?? "", duration: TimeInterval(duration ?? 0))
    }

    public func libraryItem(on server: SubsonicServer) -> MediaLibraryItem {
        var item = MediaLibraryItem(url: trackItem(on: server).url, title: title)
        item.artist = artist ?? ""
        item.album = album ?? ""
        item.length = TimeInterval(duration ?? 0)
        item.trackNumber = track ?? 0
        item.genre = genre ?? ""
        item.year = year.map(String.init) ?? ""
        return item
    }
}

public struct SubsonicPlaylist: Decodable, Hashable, Identifiable {
    public let id: String
    public let name: String
}

/// `"status": "failed"` from the server (it comes with HTTP 200)
public struct SubsonicError: LocalizedError, Equatable {
    public let code: Int
    public let message: String
    public var errorDescription: String? { message.isEmpty ? "Subsonic error \(code)" : message }
    /// The API's codes MacAmp raises itself (subsonic.org/pages/api.jsp)
    static let wrongCredentials = 40
    static let notFound = 70
}

public enum Subsonic {
    static let apiVersion = "1.16.1"
    static let clientName = "MacAmp"
    public static let scheme = "subsonic"
    static let searchLimit = 500

    // MARK: Settings

    public static var servers: [SubsonicServer] { PersistenceManager.shared.state.subsonicServers }
    /// The first server's id: entries saved before 0.21, when there was only one, are `subsonic://song/...`
    static let firstServerID = "song"

    /// The server a playlist entry is on
    static func server(of url: URL) throws -> SubsonicServer {
        guard let server = servers.first(where: { $0.id == url.host }) else {
            throw SubsonicError(code: SubsonicError.notFound, message: "This track's server isn't in Preferences ▸ Media Library ▸ Subsonic")
        }
        return server
    }

    /// The API root from what was typed or pasted: "music.local:4533/" → "http://music.local:4533";
    /// a web page of the server ("…/login.view?user=…", Navidrome's "…/app/#/login", "…/rest") → its root.
    /// A path prefix the server is mounted under ("https://host/music") stays.
    static func normalized(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return s }
        if !s.lowercased().hasPrefix("http://"), !s.lowercased().hasPrefix("https://") { s = "http://" + s }
        guard var components = URLComponents(string: s) else { return s }
        components.query = nil
        components.fragment = nil
        var parts = components.path.split(separator: "/").map(String.init)
        if let app = parts.firstIndex(of: "app") { parts.removeSubrange(app...) }
        if parts.last?.lowercased().hasSuffix(".view") == true { parts.removeLast() }
        if parts.last == "rest" { parts.removeLast() }
        components.path = parts.isEmpty ? "" : "/" + parts.joined(separator: "/")
        return components.string ?? s
    }

    /// A password given as hex ("enc:73657361…"), as Subsonic links may carry it
    static let encodedPasswordPrefix = "enc:"

    /// User and password from a pasted link like "…/login.view?user=guest&password=guest" (or u= / p=, "enc:" hex)
    static func credentials(in text: String) -> (user: String, password: String)? {
        guard let items = URLComponents(string: text.trimmingCharacters(in: .whitespaces))?.queryItems else { return nil }
        func value(_ names: [String]) -> String? { items.first { names.contains($0.name) }?.value.flatMap { $0.isEmpty ? nil : $0 } }
        guard let user = value(["user", "u"]), var password = value(["password", "p"]) else { return nil }
        if password.hasPrefix(encodedPasswordPrefix) {
            let hex = Array(password.dropFirst(encodedPasswordPrefix.count))
            let bytes = stride(from: 0, to: hex.count - 1, by: 2).compactMap { UInt8(String(hex[$0...$0 + 1]), radix: 16) }
            password = String(decoding: bytes, as: UTF8.self)
        }
        return (user, password)
    }

    // MARK: Requests

    /// Token auth: md5(password + salt) with a fresh salt; the password itself never goes over the network
    static func token(password: String, salt: String) -> String {
        Insecure.MD5.hash(data: Data((password + salt).utf8)).hex
    }

    static func requestURL(_ method: String, _ query: [URLQueryItem] = [], server: String, user: String, password: String,
                           salt: String = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()) -> URL? {
        guard var components = URLComponents(string: "\(server)/rest/\(method).view") else { return nil }
        components.queryItems = [URLQueryItem(name: "u", value: user), URLQueryItem(name: "t", value: token(password: password, salt: salt)),
                                 URLQueryItem(name: "s", value: salt), URLQueryItem(name: "v", value: apiVersion),
                                 URLQueryItem(name: "c", value: clientName), URLQueryItem(name: "f", value: "json")] + query
        return components.url
    }

    /// The JSON under "subsonic-response" ▸ `key`, or the server's error
    static func payload(_ data: Data, key: String?) throws -> Data {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let body = root["subsonic-response"] as? [String: Any] else {
            throw SubsonicError(code: 0, message: notSubsonicMessage)
        }
        guard body["status"] as? String == "ok" else {
            let error = body["error"] as? [String: Any]
            throw SubsonicError(code: error?["code"] as? Int ?? 0, message: error?["message"] as? String ?? "")
        }
        guard let key else { return Data() }
        let value = body[key] ?? [String: Any]()
        // A string or number here would make data(withJSONObject:) raise an Objective-C exception
        guard JSONSerialization.isValidJSONObject(value) else { throw SubsonicError(code: 0, message: notSubsonicMessage) }
        return try JSONSerialization.data(withJSONObject: value)
    }

    /// A signed request to `server`, with its saved password unless one is given
    static func request(_ method: String, _ query: [URLQueryItem] = [], on server: SubsonicServer, password: String? = nil) throws -> URLRequest {
        guard let password = password ?? savedPassword(server: server.address, user: server.user) else {
            throw SubsonicError(code: SubsonicError.wrongCredentials, message: noPasswordMessage)
        }
        guard let url = requestURL(method, query, server: server.address, user: server.user, password: password) else {
            throw SubsonicError(code: 0, message: "Bad server address")
        }
        var request = URLRequest(url: url)
        request.setValue(AppConstants.App.apiUserAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    static func get(_ method: String, _ query: [URLQueryItem] = [], key: String?, on server: SubsonicServer, password: String? = nil) async throws -> Data {
        var request = try request(method, query, on: server, password: password)
        request.timeoutInterval = 15
        // The server's own error says more than the HTTP status it may come with
        let (data, response) = try await MacAmpNetwork.data(for: request, limit: MacAmpNetwork.maxReplyBytes, accepting: { _ in true })
        do {
            return try payload(data, key: key)
        } catch let error as SubsonicError where error.message == notSubsonicMessage {
            // A proxy's "502" page: the address is right, the server is down
            guard let status = (response as? HTTPURLResponse)?.statusCode, status >= 500 else { throw error }
            throw SubsonicError(code: status, message: HTTPStatusError(status: status).localizedDescription)
        }
    }

    /// Test connection, with what's typed in Preferences (before it's saved)
    public static func ping(server: String, user: String, password: String) async throws {
        _ = try await get("ping", key: nil, on: SubsonicServer(id: "", address: server, user: user), password: password)
    }

    public static func artists(on server: SubsonicServer) async throws -> [SubsonicArtist] {
        try parseArtists(try await get("getArtists", key: "artists", on: server))
    }

    static func parseArtists(_ data: Data) throws -> [SubsonicArtist] {
        struct Index: Decodable { var artist: [SubsonicArtist]? }
        struct Artists: Decodable { var index: [Index]? }
        return try JSONDecoder().decode(Artists.self, from: data).index?.flatMap { $0.artist ?? [] } ?? []
    }

    public static func albums(artistID: String, on server: SubsonicServer) async throws -> [SubsonicAlbum] {
        struct Artist: Decodable { var album: [SubsonicAlbum]? }
        let data = try await get("getArtist", [URLQueryItem(name: "id", value: artistID)], key: "artist", on: server)
        return try JSONDecoder().decode(Artist.self, from: data).album ?? []
    }

    /// Album tracks in disc / track order
    public static func songs(albumID: String, on server: SubsonicServer) async throws -> [SubsonicSong] {
        try parseAlbum(try await get("getAlbum", [URLQueryItem(name: "id", value: albumID)], key: "album", on: server))
    }

    static func parseAlbum(_ data: Data) throws -> [SubsonicSong] {
        struct Album: Decodable { var song: [SubsonicSong]? }
        return (try JSONDecoder().decode(Album.self, from: data).song ?? [])
            .sorted { ($0.discNumber ?? 0, $0.track ?? 0) < ($1.discNumber ?? 0, $1.track ?? 0) }
    }

    /// Songs matching the Library search box (search3; artists and albums are left to the panes)
    public static func search(_ text: String, on server: SubsonicServer) async throws -> [SubsonicSong] {
        try parseSearch(try await get("search3", [URLQueryItem(name: "query", value: text), URLQueryItem(name: "artistCount", value: "0"),
                                                  URLQueryItem(name: "albumCount", value: "0"),
                                                  URLQueryItem(name: "songCount", value: String(searchLimit))], key: "searchResult3", on: server))
    }

    static func parseSearch(_ data: Data) throws -> [SubsonicSong] {
        struct Result: Decodable { var song: [SubsonicSong]? }
        return try JSONDecoder().decode(Result.self, from: data).song ?? []
    }

    /// Playlists saved on the server: the user's own and those shared with them
    public static func playlists(on server: SubsonicServer) async throws -> [SubsonicPlaylist] {
        try parsePlaylists(try await get("getPlaylists", key: "playlists", on: server))
    }

    static func parsePlaylists(_ data: Data) throws -> [SubsonicPlaylist] {
        struct Playlists: Decodable { var playlist: [SubsonicPlaylist]? }
        return try JSONDecoder().decode(Playlists.self, from: data).playlist ?? []
    }

    /// A playlist's tracks in the playlist's order
    public static func songs(playlistID: String, on server: SubsonicServer) async throws -> [SubsonicSong] {
        try parsePlaylist(try await get("getPlaylist", [URLQueryItem(name: "id", value: playlistID)], key: "playlist", on: server))
    }

    static func parsePlaylist(_ data: Data) throws -> [SubsonicSong] {
        struct Playlist: Decodable { var entry: [SubsonicSong]? }
        return try JSONDecoder().decode(Playlist.self, from: data).entry ?? []
    }

    // MARK: Tracks

    public static func trackURL(id: String, suffix: String?, server: String) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = server
        components.path = "/" + id + (suffix.map { $0.isEmpty ? "" : "." + $0 } ?? "")
        return components.url!
    }

    public static func isTrack(_ url: URL) -> Bool { url.scheme == scheme }

    static func songID(_ url: URL) -> String? {
        guard isTrack(url) else { return nil }
        let name = url.lastPathComponent
        return url.pathExtension.isEmpty ? name : String(name.dropLast(url.pathExtension.count + 1))
    }

    static var cacheFolder: URL {
        .macAmpCaches("Subsonic")
    }

    /// The track as a local file: the original (`format=raw`, no transcoding) downloaded once into the cache.
    /// Only for what can't be read as it plays (RemoteTrack.open): types a plug-in decodes, servers without Range requests
    public static func localFile(for url: URL) async throws -> URL {
        guard let id = songID(url), !id.isEmpty, let file = cacheFile(for: url) else { throw SubsonicError(code: SubsonicError.notFound, message: "Not a Subsonic track") }
        if FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            return file
        }
        return try await download(id: id, to: file, from: server(of: url))
    }

    /// The original file (`format=raw`) as the server streams it; the token lives in memory only, never in the playlist
    static func streamRequest(for url: URL) throws -> URLRequest {
        guard let id = songID(url), !id.isEmpty else { throw SubsonicError(code: SubsonicError.notFound, message: "Not a Subsonic track") }
        return try streamRequest(id: id, on: server(of: url))
    }

    private static func streamRequest(id: String, on server: SubsonicServer, password: String? = nil) throws -> URLRequest {
        try request("stream", [URLQueryItem(name: "id", value: id), URLQueryItem(name: "format", value: "raw")], on: server, password: password)
    }

    /// Where the track's download lives in the cache (it may not be there yet)
    static func cacheFile(for url: URL) -> URL? {
        guard let id = songID(url), !id.isEmpty else { return nil }
        let ext = url.pathExtension.isEmpty ? "mp3" : url.pathExtension
        // Song 79 of another server is another song
        let song = url.host == firstServerID ? id : "\(url.host ?? "")-\(id)"
        let name = song.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "-" ? String($0) : "_" }.joined()
        return cacheFolder.appendingPathComponent(name + "." + ext)
    }

    /// `known` with what the server says of the song and its file (getSong); servers leave out what they don't have
    static func info(for url: URL, known: AudioFileMetadata) async throws -> AudioFileMetadata {
        guard let id = songID(url) else { return known }
        let data = try await get("getSong", [URLQueryItem(name: "id", value: id)], key: "song", on: server(of: url))
        return try parseInfo(data, known: known)
    }

    static func parseInfo(_ data: Data, known: AudioFileMetadata) throws -> AudioFileMetadata {
        // Apart from SubsonicSong: a server's odd value here must not cost the Library its lists
        struct File: Decodable {
            var bitRate, samplingRate, channelCount: Int?
            var size: Int64?
            var path, comment, displayComposer: String?
        }
        let song = try JSONDecoder().decode(SubsonicSong.self, from: data)
        var metadata = known
        for (path, value) in [(\ID3v2Tag.title, song.title), (\.artist, song.artist), (\.album, song.album), (\.genre, song.genre)] {
            if let value, !value.isEmpty { metadata.id3v2[keyPath: path] = value }
        }
        for (path, value) in [(\ID3v2Tag.year, song.year), (\.trackNumber, song.track), (\.discNumber, song.discNumber)] {
            if let value, value > 0 { metadata.id3v2[keyPath: path] = String(value) }
        }
        if let seconds = song.duration, seconds > 0 { metadata.techInfo.duration = TimeInterval(seconds) }
        guard let file = try? JSONDecoder().decode(File.self, from: data) else { return metadata }
        metadata.id3v2.composer = file.displayComposer ?? ""
        metadata.id3v2.comment = file.comment ?? ""
        metadata.techInfo.bitrate = max(0, file.bitRate ?? 0)
        metadata.techInfo.sampleRate = Double(max(0, file.samplingRate ?? 0))
        metadata.techInfo.fileSize = max(0, file.size ?? 0)
        metadata.techInfo.channelMode = AudioTechnicalInfo.channelMode(file.channelCount ?? 0)
        if let path = file.path, !path.isEmpty { metadata.location = path }
        return metadata
    }

    /// The song's cover from the server: getSong gives its coverArt id, getCoverArt the picture; nil if it has none
    public static func coverArt(for url: URL) async throws -> Data? {
        guard let id = songID(url) else { return nil }
        struct Song: Decodable { var coverArt: String? }
        let server = try server(of: url)
        let song = try JSONDecoder().decode(Song.self, from: try await get("getSong", [URLQueryItem(name: "id", value: id)], key: "song", on: server))
        guard let art = song.coverArt else { return nil }
        let request = try request("getCoverArt", [URLQueryItem(name: "id", value: art), URLQueryItem(name: "size", value: String(coverArtSize))], on: server)
        let (data, response) = try await MacAmpNetwork.data(for: request, limit: MacAmpNetwork.maxImageBytes)
        // An error comes back as JSON instead of the picture
        if let mime = response.mimeType, mime.contains("json") || mime.contains("xml") { _ = try payload(data, key: nil) }
        return data
    }

    /// Pixels asked for: enough for the Album Art window at 200%
    static let coverArtSize = 600

    static func download(id: String, to file: URL, from server: SubsonicServer, password: String? = nil) async throws -> URL {
        return try await CacheStore.download(streamRequest(id: id, on: server, password: password), to: file) { response, temp in
            let mime = response.mimeType ?? ""
            // Errors come back as a JSON / XML body instead of audio
            if mime.contains("json") || mime.contains("xml") {
                _ = try payload(try Data(contentsOf: temp), key: nil)
            }
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw SubsonicError(code: http.statusCode, message: "Server answered HTTP \(http.statusCode)")
            }
        }
    }

    // MARK: Password (LocalSecret: encrypted in the app's defaults, never in session.json)

    private static func passwordKey(server: String, user: String) -> String { "\(passwordDefaultsPrefix)\(user)@\(server)" }
    static let passwordDefaultsPrefix = "SubsonicPassword "

    public static func savedPassword(server: String, user: String) -> String? {
        LocalSecret.read(passwordKey(server: server, user: user))
    }

    static let notSubsonicMessage = "Not a Subsonic server"
    static let noPasswordMessage = "No password: set it in Preferences ▸ Media Library ▸ Subsonic"

    /// Saves the password for this server and user; an empty one removes it
    @discardableResult
    public static func savePassword(_ password: String, server: String, user: String) -> Bool {
        LocalSecret.write(password, for: passwordKey(server: normalized(server), user: user.trimmingCharacters(in: .whitespaces)))
    }
}

/// What the Library shows for the servers: which there are, and each one's artist list, fetched once per session
@MainActor
public final class SubsonicLibrary: ObservableObject {
    public static let shared = SubsonicLibrary()
    @Published public private(set) var servers = Subsonic.servers
    /// By server id
    @Published public var artists: [String: [SubsonicArtist]] = [:]
    /// The tree's branches under each server
    @Published public private(set) var playlists: [String: [SubsonicPlaylist]] = [:]
    /// Why a server's playlists couldn't be read last time, by server id
    @Published public private(set) var playlistErrors: [String: String] = [:]
    /// Bumped on every change in Preferences: an open Subsonic page loads again
    @Published public private(set) var generation = 0

    /// The tree's name for a server: its own, else "Subsonic" for the only one, else its address, with the user where that isn't enough
    public func title(_ server: SubsonicServer) -> String {
        if let name = server.name { return name }
        guard servers.count > 1 else { return "Subsonic" }
        return servers.filter { $0.host == server.host }.count > 1 ? "\(server.user)@\(server.host)" : server.host
    }

    /// Adds a server Preferences has checked, or changes the one with `id`, whose playlist entries stay valid. Returns its id
    @discardableResult
    public func save(address: String, user: String, password: String, name: String = "", id: String? = nil) throws -> String {
        var servers = Subsonic.servers
        let typed = SubsonicServer(id: "", address: address, user: user)
        let same = servers.first { $0.address == typed.address && $0.user == typed.user }
        if let same, same.id != id { throw SubsonicError(code: 0, message: "This server and user are in the list already") }
        guard Subsonic.savePassword(password, server: typed.address, user: typed.user) else {
            throw SubsonicError(code: 0, message: "Couldn't save the password")
        }
        let id = id ?? SubsonicServer.newID(address: typed.address, user: typed.user, taken: servers.map(\.id),
                                              firstOwner: PersistenceManager.shared.state.subsonicFirstOwner)
        let server = SubsonicServer(id: id, address: typed.address, user: typed.user, name: name)
        if let index = servers.firstIndex(where: { $0.id == id }) {
            if same == nil { Subsonic.savePassword("", server: servers[index].address, user: servers[index].user) }
            servers[index] = server
        } else {
            servers.append(server)
        }
        store(servers, changed: id)
        return id
    }

    public func remove(_ server: SubsonicServer) {
        Subsonic.savePassword("", server: server.address, user: server.user)
        if server.id == Subsonic.firstServerID {
            PersistenceManager.shared.state.subsonicFirstOwner = SubsonicServer.account(address: server.address, user: server.user)
        }
        store(Subsonic.servers.filter { $0.id != server.id }, changed: server.id)
    }

    private func store(_ list: [SubsonicServer], changed id: String) {
        PersistenceManager.shared.state.subsonicServers = list
        PersistenceManager.shared.scheduleSave()
        servers = list
        artists[id] = nil
        playlists[id] = nil
        playlistErrors[id] = nil
        generation += 1
        switch LibraryNavigation.shared.node {
        case .subsonic(let open) where !list.contains { $0.id == open }: LibraryNavigation.shared.node = .localMedia
        // The open playlist may not be on the changed server
        case .subsonicPlaylist(id, _): LibraryNavigation.shared.node = list.contains { $0.id == id } ? .subsonic(id) : .localMedia
        default: break
        }
        refreshPlaylists()
    }

    /// Opening the Library or a Subsonic page asks the servers again: playlists made elsewhere show up
    public func refreshPlaylists() {
        let asked = generation
        for server in servers {
            Task { @MainActor in
                do {
                    let found = try await Subsonic.playlists(on: server)
                    guard asked == generation else { return }
                    if found != playlists[server.id] { playlists[server.id] = found }
                    if playlistErrors[server.id] != nil { playlistErrors[server.id] = nil }
                } catch {
                    guard asked == generation else { return }
                    let reason = error.localizedDescription
                    Self.log.error("Playlists of a Subsonic server: \(reason, privacy: .private)")
                    if playlistErrors[server.id] != reason { playlistErrors[server.id] = reason }
                }
            }
        }
    }

    /// Double-click or the menu on a playlist in the tree
    public func play(playlistID: String, on serverID: String, enqueue: Bool) {
        guard let server = servers.first(where: { $0.id == serverID }) else { return }
        Task { @MainActor in
            do {
                let songs = try await Subsonic.songs(playlistID: playlistID, on: server)
                LibraryActions.play(songs.map { $0.trackItem(on: server) }, enqueue: enqueue)
            } catch {
                PlayerCoordinator.shared.mainView?.marquee.showTemporaryMessage(error.localizedDescription, duration: AppConstants.Marquee.noticeDuration)
            }
        }
    }

    private static let log = Logger(category: "Subsonic")
}
