import Foundation
import OSLog

/// final: a setting is then read by itself, not through a copy of the whole state
public final class PersistenceManager {
    public static let shared = PersistenceManager()
    private static let log = Logger(category: "Settings")
    
    public var state: AppState = AppState()
    
    /// Application Support/MacAmp (session, playlist, library)
    public var baseDir: URL {
        let dir = URL.macAmpSupport()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    
    private var sessionURL: URL {
        baseDir.appendingPathComponent("session.json")
    }
    
    private var playlistURL: URL {
        baseDir.appendingPathComponent("playlist.json")
    }
    
    /// No session yet: the first start after installing
    public private(set) var isFirstRun = false

    private init() {
        isFirstRun = !FileManager.default.fileExists(atPath: sessionURL.path)
        loadSession()
    }
    
    public func loadSession() {
        let data = try? Data(contentsOf: sessionURL)
        if let decoded = Self.load(AppState.self, from: sessionURL) {
            state = decoded
        } else if let data, let repaired = Self.repairedSession(data) {
            state = repaired
            saveSession()
        }
    }

    /// The settings of a file with some that can't be read: those get their defaults, the rest stay
    private static func repairedSession(_ data: Data) -> AppState? {
        guard var saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let defaults = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(AppState())) as? [String: Any] else { return nil }
        while true {
            do {
                let values = try JSONSerialization.data(withJSONObject: defaults.merging(saved) { $1 })
                return try JSONDecoder().decode(AppState.self, from: values)
            } catch {
                guard let name = (error as? DecodingError)?.topKey, saved.removeValue(forKey: name) != nil else { return nil }
                log.warning("Setting \(name, privacy: .public) can't be read: its default is used")
            }
        }
    }
    
    /// nil when there is no file. One that can't be read is set aside as "name.damaged.json" (the last one only),
    /// or the next save would replace it with the defaults for good
    static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            return try JSONDecoder().decode(type, from: Data(contentsOf: url))
        } catch {
            log.error("\(url.lastPathComponent, privacy: .public) can't be read, set aside: \(String(describing: error), privacy: .public)")
            let aside = url.deletingPathExtension().appendingPathExtension("damaged.json")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: url, to: aside)
            return nil
        }
    }
    
    private var pendingSave: DispatchWorkItem?
    
    /// Coalesces frequent saves (status changes, seeks) into one disk write shortly afterwards.
    /// `saveSession()` (e.g. on quit) flushes immediately and cancels the pending write.
    public func scheduleSave(after delay: TimeInterval = 1.0) {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pendingSave = nil
            self?.saveSession()
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    
    public func saveSession() {
        pendingSave?.cancel()
        pendingSave = nil
        do {
            try JSONEncoder().encode(state).write(to: sessionURL, options: .atomic)
        } catch {
            Self.log.error("Session not saved: \(error.localizedDescription, privacy: .public)")
        }
    }
    
    public func loadPlaylist() -> [TrackItem] {
        waitForPlaylistSave()
        var seen = Set<UUID>()
        // 0.22 and older could save one id twice, and such a list plays in a circle
        return (Self.load([TrackItem].self, from: playlistURL) ?? []).map {
            seen.insert($0.id).inserted ? $0 : TrackItem(url: $0.url, title: $0.title, artist: $0.artist, duration: $0.duration)
        }
    }
    
    /// In the background, one after another: 12,000 songs are 5 MB, and the visualizer stopped for each save
    public func savePlaylist(_ tracks: [TrackItem]) {
        playlistWrites.async { [playlistURL] in
            do {
                // Atomic: a kill in the middle of a write must not leave a broken playlist.json
                try JSONEncoder().encode(tracks).write(to: playlistURL, options: .atomic)
            } catch {
                Self.log.error("Playlist not saved: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Before quitting, or the last changes would be lost
    func waitForPlaylistSave() { playlistWrites.sync {} }

    private let playlistWrites = DispatchQueue(label: "MacAmp.playlist.save", qos: .utility)
}

private extension DecodingError {
    /// The outermost key of the value that did not decode
    var topKey: String? {
        switch self {
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context): return context.codingPath.first?.stringValue
        case .keyNotFound(let key, let context): return (context.codingPath.first ?? key).stringValue
        @unknown default: return nil
        }
    }
}
