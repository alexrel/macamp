import Foundation
import OSLog

/// Network settings from Preferences ▸ Setup (Winamp "Internet settings"), applied to every
/// connection MacAmp opens itself: radio streams and remote playlists.
public enum MacAmpNetwork {
    /// "No Internet connection available": don't open network streams at all
    public static var isOffline: Bool { PersistenceManager.shared.state.networkOffline }

    /// An http(s) address: what lists from the web may name (not local files, subsonic:// or upnp://)
    public static func isWeb(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased() ?? "") }

    /// Parses Winamp's "Server:Port" proxy field; nil for blank or malformed input.
    public static func parseProxy(_ text: String) -> (host: String, port: Int)? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let withoutScheme = trimmed.replacingOccurrences(of: "http://", with: "", options: [.anchored, .caseInsensitive])
        let parts = withoutScheme.split(separator: ":", maxSplits: 1).map(String.init)
        guard let host = parts.first, !host.isEmpty else { return nil }
        let port = parts.count == 2 ? Int(parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "/"))) : 80
        guard let port, (1...65535).contains(port) else { return nil }
        return (host, port)
    }

    /// Session configuration with the user's HTTP proxy (or the system settings when blank).
    public static func configuration(from base: URLSessionConfiguration = .default) -> URLSessionConfiguration {
        let config = base
        if let proxy = parseProxy(PersistenceManager.shared.state.httpProxy) {
            config.connectionProxyDictionary = [
                "HTTPEnable": 1,
                "HTTPProxy": proxy.host,
                "HTTPPort": proxy.port,
                "HTTPSEnable": 1,
                "HTTPSProxy": proxy.host,
                "HTTPSPort": proxy.port
            ]
        }
        return config
    }

    /// Shared session for short requests (playlist downloads), rebuilt when the proxy changes.
    public static var session: URLSession {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        let proxy = PersistenceManager.shared.state.httpProxy
        if proxy != cachedProxy || cachedSession == nil {
            cachedSession = URLSession(configuration: configuration())
            cachedProxy = proxy
        }
        return cachedSession!
    }
    private static let sessionLock = NSLock()
    private static var cachedSession: URLSession?
    private static var cachedProxy: String?

    /// A remote playlist is text: anything bigger is an audio stream behind a playlist address, or junk
    static let maxPlaylistBytes = 1 << 20
    static let playlistTimeout: TimeInterval = 10
    /// A service's JSON or XML answer (Subsonic, radio directories, Last.fm, UPnP, MusicBrainz, GitHub): a big library's
    /// index is a few MB; past this the server is broken or hostile
    static let maxReplyBytes = 32 << 20
    /// A cover picture
    static let maxImageBytes = 16 << 20
    /// One HLS segment of a radio stream: seconds of audio, well under a MB
    static let maxSegmentBytes = 16 << 20

    /// One short request, as every service of MacAmp makes it: refused in offline mode, signed with `agent` unless the
    /// request names itself, given up past `limit` bytes, and an error status is an error (its page isn't the answer).
    /// `accepting`: services that explain an error in the body of a reply with an error status
    static func data(for request: URLRequest, limit: Int, agent: String = AppConstants.App.apiUserAgent,
                     accepting: @escaping @Sendable (Int) -> Bool = { (200..<300).contains($0) }) async throws -> (Data, URLResponse) {
        guard !isOffline else { throw offlineError }
        var request = request
        if request.value(forHTTPHeaderField: "User-Agent") == nil { request.setValue(agent, forHTTPHeaderField: "User-Agent") }
        return try await load(request, limit: limit, session: session) { response in
            guard let status = (response as? HTTPURLResponse)?.statusCode, !accepting(status) else { return }
            log.error("\(response.url?.host ?? "?", privacy: .public) answered HTTP \(status)")
            throw HTTPStatusError(status: status)
        }
    }

    /// `session.data(for:)` that gives up past `limit` bytes, so an endless stream can't fill memory.
    /// `accept` sees the headers before the body is read and may throw
    static func load(_ request: URLRequest, limit: Int, session: URLSession,
                     accept: @escaping @Sendable (URLResponse) throws -> Void) async throws -> (Data, URLResponse) {
        let task = session.dataTask(with: request)
        let collector = ReplyCollector(limit: limit, accept: accept)
        task.delegate = collector
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                collector.start(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// Takes a reply in the pieces it arrives in: `URLSession.bytes` hands it over a byte at a time, many times slower.
    /// Every callback comes on the session's serial delegate queue; only `continuation` and `result` cross threads
    private final class ReplyCollector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let limit: Int
        private let accept: @Sendable (URLResponse) throws -> Void
        private var data = Data()
        private var failure: Error?
        private let lock = NSLock()
        private var continuation: CheckedContinuation<(Data, URLResponse), Error>?
        private var result: Result<(Data, URLResponse), Error>?

        init(limit: Int, accept: @escaping @Sendable (URLResponse) throws -> Void) {
            self.limit = limit
            self.accept = accept
        }

        /// A request cancelled at once may be over before anybody waits for it
        func start(_ waiting: CheckedContinuation<(Data, URLResponse), Error>) {
            let done = lock.withLock { () -> Result<(Data, URLResponse), Error>? in
                if result == nil { continuation = waiting }
                return result
            }
            if let done { waiting.resume(with: done) }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            do {
                try accept(response)
                guard response.expectedContentLength <= Int64(limit) else { throw URLError(.dataLengthExceedsMaximum) }
                completionHandler(.allow)
            } catch {
                failure = error
                completionHandler(.cancel)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
            guard failure == nil else { return }
            guard data.count + chunk.count <= limit else {
                failure = URLError(.dataLengthExceedsMaximum)
                return dataTask.cancel()
            }
            data.append(chunk)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let outcome = Result<(Data, URLResponse), Error> {
                if let error = failure ?? error { throw error }
                guard let response = task.response else { throw URLError(.badServerResponse) }
                return (data, response)
            }
            lock.withLock { () -> CheckedContinuation<(Data, URLResponse), Error>? in
                result = outcome
                return continuation
            }?.resume(with: outcome)
        }
    }

    private static let log = Logger(category: "Network")

    public static let offlineError = URLError(.notConnectedToInternet, userInfo: [
        NSLocalizedDescriptionKey: "Internet access is turned off in Preferences ▸ Setup"
    ])
}

/// The server's answer was an error page
struct HTTPStatusError: LocalizedError, Equatable {
    let status: Int
    var errorDescription: String? { "Server answered HTTP \(status)" }
}
