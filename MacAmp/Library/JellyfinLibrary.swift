import Foundation

/// Keep the catalog in memory only. Keychain is first read when the user browses or plays music.
@MainActor
final class JellyfinLibrary: ObservableObject {
    static let shared = JellyfinLibrary()
    @Published private(set) var account = PersistenceManager.shared.state.jellyfin
    var tracks: [MediaLibraryItem]?
    var cachedClient: JellyfinClient?

    private var keychainRead: (account: JellyfinAccount, id: UUID, task: Task<String, Error>)?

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
        keychainRead?.task.cancel()
        keychainRead = nil
        cachedClient = client
        tracks = nil
        account = client.account
        PersistenceManager.shared.state.jellyfin = account
        PersistenceManager.shared.saveSession()
        LibraryNavigation.shared.node = .jellyfin
    }

    func disconnect() async throws {
        let old = try? await client()
        try account?.saveToken(nil)
        if let url = PlayerCoordinator.shared.playlist.currentTrack?.url, JellyfinClient.isTrack(url) {
            AudioEngine.shared.stop()
        }
        account = nil
        cachedClient = nil
        keychainRead?.task.cancel()
        keychainRead = nil
        tracks = nil
        PersistenceManager.shared.state.jellyfin = nil
        PersistenceManager.shared.saveSession()
        if LibraryNavigation.shared.node == .jellyfin { LibraryNavigation.shared.node = .localMedia }
        do { try await old?.logout() }
        catch { throw JellyfinError("Removed on this Mac. Couldn't confirm server sign-out.") }
    }

    func coverArt(for url: URL) async throws -> Data? {
        let album = tracks?.first { $0.url == url }?.albumID
        return try await client().coverArt(for: url, album: album)
    }
}
