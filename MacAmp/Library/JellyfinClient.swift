import Foundation
import CryptoKit
import Security

struct JellyfinError: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
    static let signIn = JellyfinError("Sign in under Preferences > Library > Media Servers.")
    static let playlistReadOnly = JellyfinError("You don’t have permission to edit this Jellyfin playlist.")
    static let playlistChanged = JellyfinError("This Jellyfin playlist changed. Refresh it and try again.")
    static let unverified = JellyfinError("Couldn’t verify the change on Jellyfin. Refresh before trying again.")
}

/// Only this account description goes into session.json. A playlist knows its account by a one-way digest.
struct JellyfinAccount: Codable, Equatable {
    let server: URL
    let deviceID: UUID
    let userID: String
    let name: String

    var scope: String {
        SHA256.hash(data: Data("\(server.absoluteString)\n\(userID)".utf8)).prefix(16)
            .map { String(format: "%02x", $0) }.joined()
    }

    private var key: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "MacAmp.Jellyfin",
         kSecAttrAccount as String: scope]
    }

    func loadToken() throws -> String {
        var query = key
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let token = String(data: data, encoding: .utf8), !token.isEmpty else {
            throw JellyfinError.signIn
        }
        return token
    }

    func saveToken(_ token: String?) throws {
        let status: OSStatus
        if let token {
            var item = key
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            item[kSecValueData as String] = Data(token.utf8)
            let added = SecItemAdd(item as CFDictionary, nil)
            status = added == errSecDuplicateItem
                ? SecItemUpdate(key as CFDictionary, [kSecValueData: Data(token.utf8)] as CFDictionary) : added
        } else {
            status = SecItemDelete(key as CFDictionary)
            if status == errSecItemNotFound { return }
        }
        guard status == errSecSuccess else { throw JellyfinError("Couldn't update the Jellyfin login in Keychain (\(status)).") }
    }
}

struct JellyfinClient {
    let account: JellyfinAccount
    let token: String

    /// Never forward a password, pairing secret or Authorization header to a redirect target.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static let session: URLSession = {
        let config = MacAmpNetwork.configuration(from: .ephemeral)
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    static func serverURL(_ text: String) throws -> URL {
        var address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !address.contains("://") { address = "https://" + address }
        guard var parts = URLComponents(string: address), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil,
              parts.scheme?.lowercased() == "https" ||
              (parts.scheme?.lowercased() == "http" && ["127.0.0.1", "localhost", "[::1]"].contains(host)) else {
            throw JellyfinError("Enter the HTTPS address of your Jellyfin server.")
        }
        parts.query = nil
        parts.fragment = nil
        var path = parts.path.split(separator: "/")
        if let web = path.firstIndex(of: "web") { path.removeSubrange(web...) }
        parts.path = path.isEmpty ? "" : "/" + path.joined(separator: "/")
        guard let url = parts.url else { throw JellyfinError("Invalid server address.") }
        return url
    }

    func request(_ path: String, _ query: [URLQueryItem] = [], post: Bool = false,
                 body: [String: String]? = nil) throws -> URLRequest {
        guard !MacAmpNetwork.isOffline else { throw MacAmpNetwork.offlineError }
        var url = account.server.appending(path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url, timeoutInterval: 25)
        var auth = "MediaBrowser Client=\"MacAmp\", Device=\"Mac\", DeviceId=\"\(account.deviceID.uuidString)\", Version=\"\(AppConstants.App.version)\""
        if !token.isEmpty { auth += ", Token=\"\(token)\"" }
        request.setValue(auth, forHTTPHeaderField: "Authorization")
        request.setValue(AppConstants.App.apiUserAgent, forHTTPHeaderField: "User-Agent")
        if post || body != nil { request.httpMethod = "POST" }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        return request
    }

    static func check(_ response: URLResponse) throws {
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200...299: return
        case 300...399: throw JellyfinError("Use the server's final HTTPS address.")
        case 401: throw JellyfinError.signIn
        case 403: throw JellyfinError("Jellyfin denied this request.")
        case 404: throw JellyfinError("Item or server address not found.")
        case let code: throw JellyfinError("Server returned HTTP \(code).")
        }
    }

    func json<T: Decodable>(_ request: URLRequest) async throws -> T {
        let (data, response) = try await Self.session.data(for: request)
        try Self.check(response)
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw JellyfinError("Unexpected reply. Check the Jellyfin server address.") }
    }

    /// A fresh login gets its own device, so signing out cannot invalidate another player's session.
    static func signIn(server: String, credentials: (user: String, password: String)? = nil,
                       showCode: @MainActor (String) -> Void) async throws -> Self {
        let url = try serverURL(server)
        let device = UUID()
        let login = Self(account: JellyfinAccount(server: url, deviceID: device, userID: "", name: ""), token: "")
        struct Auth: Decodable {
            struct UserInfo: Decodable { let Id, Name: String }
            let User: UserInfo
            let AccessToken: String
        }
        let auth: Auth
        if let credentials {
            do {
                auth = try await login.json(login.request("Users/AuthenticateByName",
                    body: ["Username": credentials.user, "Pw": credentials.password]))
            } catch let error as JellyfinError where error == .signIn {
                throw JellyfinError("Sign-in failed. Check your username and password.")
            }
        } else {
            struct Pair: Decodable { let Code, Secret: String }
            struct Status: Decodable { let Authenticated: Bool }
            let enabled: Bool = try await login.json(login.request("QuickConnect/Enabled"))
            guard enabled else { throw JellyfinError("Quick Connect is disabled. Use your username and password.") }
            let pair: Pair = try await login.json(login.request("QuickConnect/Initiate", post: true))
            guard !pair.Secret.isEmpty, !pair.Code.isEmpty else { throw JellyfinError("No Quick Connect code received.") }
            await showCode(pair.Code)
            let deadline = ContinuousClock.now + .seconds(300)
            while true {
                try await Task.sleep(for: .seconds(3))
                guard ContinuousClock.now < deadline else { throw JellyfinError("Code expired. Try Quick Connect again.") }
                let status: Status = try await login.json(login.request("QuickConnect/Connect", [.init(name: "secret", value: pair.Secret)]))
                if status.Authenticated { break }
            }
            auth = try await login.json(login.request("Users/AuthenticateWithQuickConnect", body: ["Secret": pair.Secret]))
        }
        guard !auth.AccessToken.isEmpty, auth.AccessToken.utf8.allSatisfy({ (33...126).contains($0) && $0 != 34 && $0 != 92 }),
              !auth.User.Id.isEmpty else { throw JellyfinError("Incomplete Jellyfin sign-in.") }
        return Self(account: JellyfinAccount(server: url, deviceID: device, userID: auth.User.Id, name: auth.User.Name),
                    token: auth.AccessToken)
    }

    func logout() async throws {
        let (_, response) = try await Self.session.data(for: request("Sessions/Logout", post: true))
        try Self.check(response)
    }
}

// MARK: Music library

extension JellyfinClient {
    struct Song: Decodable {
        let Id, Name: String
        let Artists, Genres: [String]?
        let Album, AlbumArtist, AlbumId, Container: String?
        let itemType, MediaType, PlaylistItemId: String?
        let IndexNumber, ProductionYear: Int?
        let RunTimeTicks: Int64?

        private enum CodingKeys: String, CodingKey {
            case Id, Name, Artists, Genres, Album, AlbumArtist, AlbumId, Container, MediaType, PlaylistItemId
            case IndexNumber, ProductionYear, RunTimeTicks
            case itemType = "Type"
        }

        var isAudio: Bool { itemType == "Audio" || (itemType == nil && MediaType == "Audio") }

        func item(scope: String) -> MediaLibraryItem? {
            guard let id = JellyfinClient.itemID(Id) else { return nil }
            let album = AlbumId.flatMap(JellyfinClient.itemID)
            var type = Container?.lowercased().split(separator: ",").first.map(String.init) ?? ""
            if type == "mov" { type = "m4a" }
            if !JellyfinClient.validType(type) { type = "" }
            let suffix = type.isEmpty ? "" : "." + type
            guard let url = URL(string: "jellyfin://\(scope)/\(id)\(suffix)") else { return nil }
            var item = MediaLibraryItem(url: url, title: Name)
            item.album = Album ?? ""
            item.albumID = album
            item.albumArtist = AlbumArtist
            item.artist = Artists?.joined(separator: ", ") ?? ""
            if item.artist.isEmpty { item.artist = AlbumArtist ?? "" }
            item.trackNumber = IndexNumber ?? 0
            item.length = Double(max(0, RunTimeTicks ?? 0)) / 10_000_000
            item.genre = Genres?.joined(separator: ", ") ?? ""
            item.year = ProductionYear.map(String.init) ?? ""
            return item
        }
    }

    /// Fetch just the tags in pages. Searching, selecting and shuffling then work like Local Media.
    func songs(progress: @MainActor (Int) -> Void) async throws -> [MediaLibraryItem] {
        struct Page: Decodable { let Items: [Song]; let TotalRecordCount: Int }
        let scope = account.scope
        var result: [MediaLibraryItem] = []
        var ids = Set<String>()
        var offset = 0
        repeat {
            try Task.checkCancellation()
            let page: Page = try await json(request("Items", [
                .init(name: "userId", value: account.userID), .init(name: "recursive", value: "true"),
                .init(name: "includeItemTypes", value: "Audio"), .init(name: "fields", value: "Genres"),
                .init(name: "enableUserData", value: "false"), .init(name: "enableImages", value: "false"),
                .init(name: "sortBy", value: "AlbumArtist,Album,ParentIndexNumber,IndexNumber,SortName"),
                .init(name: "startIndex", value: String(offset)), .init(name: "limit", value: "1000")
            ]))
            try Task.checkCancellation()
            let before = result.count
            for song in page.Items where ids.insert(song.Id).inserted {
                if let item = song.item(scope: scope) { result.append(item) }
            }
            offset += page.Items.count
            if offset >= page.TotalRecordCount { break }
            guard result.count > before else { throw JellyfinError("Couldn't read the next page. Try Refresh.") }
            await progress(result.count)
        } while true
        return result
    }

    // MARK: Playlist and playback

    static func isTrack(_ url: URL) -> Bool { url.scheme?.lowercased() == "jellyfin" }

    static func itemID(_ value: String) -> String? {
        let id = value.replacingOccurrences(of: "-", with: "")
        guard id.utf8.count == 32, id.allSatisfy(\.isHexDigit), id.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        return id.lowercased()
    }

    private static func validType(_ type: String) -> Bool {
        (1...12).contains(type.utf8.count) && type.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) }
    }

    static func trackID(_ url: URL, account: JellyfinAccount) -> String? {
        let ext = url.pathExtension
        guard isTrack(url), ext.isEmpty || validType(ext),
              let id = itemID(url.deletingPathExtension().lastPathComponent) else { return nil }
        // Accept only the exact form we export, including when Foundation hides an encoded slash.
        let expected = "jellyfin://\(account.scope)/\(id)" + (ext.isEmpty ? "" : "." + ext)
        return url.absoluteString == expected ? id : nil
    }

    static var cacheFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("MacAmp/Jellyfin", isDirectory: true)
    }

    static func cacheFile(for url: URL) -> URL? {
        guard isTrack(url), let account = PersistenceManager.shared.state.jellyfin,
              let id = trackID(url, account: account) else { return nil }
        let ext = needsTranscoding(url) ? "mp3" : url.pathExtension
        return cacheFolder.appendingPathComponent(account.scope, isDirectory: true)
            .appendingPathComponent(id + (ext.isEmpty ? "" : "." + ext))
    }

    static func needsTranscoding(_ url: URL) -> Bool {
        !url.pathExtension.isEmpty && RemoteAudioFile.streamableTypes[url.pathExtension] == nil
    }

    func streamRequest(for url: URL) throws -> URLRequest {
        guard let id = Self.trackID(url, account: account) else { throw JellyfinError("Invalid track or different Jellyfin account.") }
        if Self.needsTranscoding(url) {
            return try request("Audio/\(id)/stream.mp3", [.init(name: "audioCodec", value: "mp3"),
                                                          .init(name: "audioBitRate", value: "320000")])
        }
        return try request("Audio/\(id)/stream", [.init(name: "static", value: "true")])
    }

    func localFile(for url: URL) async throws -> URL {
        guard let file = Self.cacheFile(for: url) else { throw JellyfinError.signIn }
        if FileManager.default.fileExists(atPath: file.path) {
            CacheStore.touch(file)
            return file
        }
        return try await CacheStore.download(streamRequest(for: url), to: file, session: Self.session) { response, temp in
            try Self.check(response)
            let type = response.mimeType ?? ""
            guard type.hasPrefix("audio/") || type == "application/octet-stream" || type == "video/mp4",
                  (try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0 else {
                throw JellyfinError("The server didn't return audio.")
            }
        }
    }

    func coverArt(for url: URL, album: String?) async throws -> Data? {
        guard let id = Self.trackID(url, account: account) else { return nil }
        for imageID in [album.flatMap(Self.itemID), id].compactMap({ $0 }) {
            let image = try request("Items/\(imageID)/Images/Primary", [.init(name: "maxWidth", value: "600")])
            let (data, response) = try await Self.session.data(for: image)
            if (response as? HTTPURLResponse)?.statusCode == 200, response.mimeType?.hasPrefix("image/") == true { return data }
        }
        return nil
    }
}
