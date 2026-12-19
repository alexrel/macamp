import Foundation

/// Why a plug-in's `plugin://` entry can't play
enum PluginResolveError: LocalizedError, Equatable {
    case notRunning(String)
    case timedOut(String)
    /// The plug-in's own words
    case refused(String)

    var errorDescription: String? {
        switch self {
        case .notRunning(let id): "\(id) isn't running"
        case .timedOut(let id): "\(id) didn't answer"
        case .refused(let text): text
        }
    }
}

extension URL {
    /// A plug-in's own entry, `plugin://<plug-in id>/<item>`: its web address comes from the plug-in each time it plays
    var isPluginEntry: Bool { scheme?.lowercased() == "plugin" }
}

/// `track.resolve`: a plug-in adds its own `plugin://` entries with `enqueue`. Right before one plays MacAmp asks the
/// plug-in for its stream, so links that expire keep working and no address with a key is saved in the playlist.
extension GeneralPluginHost {
    /// The entry about to play; only the last one asked about matters
    final class Resolving {
        let id: String
        let url: String
        var answer: Result<URL, PluginResolveError>?

        init(id: String, url: String) {
            self.id = id
            self.url = url
        }
    }

    /// `enqueue` of a `plugin://` entry: only the plug-in's own
    func receiveEntry(_ url: URL, _ command: [String: Any], from id: String) -> (code: PluginErrorCode, message: String)? {
        guard plugins[id]?.requires.contains(Constants.resolveCapability) == true else {
            return (.invalid, "plugin:// entries need \(Constants.resolveCapability) in MacAmpPluginRequires")
        }
        guard isOwnEntry(url, of: id) else { return (.invalid, "a plugin:// url names this plug-in's id and an item") }
        guard let title = (command["title"] ?? "") as? String, let artist = (command["artist"] ?? "") as? String else {
            return (.invalid, "title and artist must be strings")
        }
        guard let duration = number(command["duration"] ?? 0), (0..<AppConstants.Audio.maxTrackSeconds).contains(duration) else {
            return (.invalid, "invalid duration")
        }
        actions.addEntry(TrackItem(url: url, title: String((title.isEmpty ? url.lastPathComponent : title).prefix(Constants.statusLimit)),
                                   artist: String(artist.prefix(Constants.statusLimit)), duration: duration))
        return nil
    }

    /// `plugin://<id>/<item>` of this plug-in, with an item
    func isOwnEntry(_ url: URL, of id: String) -> Bool {
        url.isPluginEntry && url.host?.caseInsensitiveCompare(id) == .orderedSame && url.path.count > 1
    }

    /// Asks the entry's plug-in for its stream and waits up to `timeout` for the answer
    func resolve(_ entry: URL, timeout: TimeInterval = Constants.resolveTimeout) async throws -> URL {
        let owner = entry.host ?? ""
        guard let (id, process) = processes.first(where: {
            $0.key.caseInsensitiveCompare(owner) == .orderedSame && plugins[$0.key]?.requires.contains(Constants.resolveCapability) == true
        }) else { throw PluginResolveError.notRunning(owner) }
        let request = Resolving(id: id, url: entry.absoluteString)
        resolving = request
        process.send(["event": "resolve", "url": request.url])
        let deadline = Date().addingTimeInterval(timeout)
        // A crashed plug-in comes back as a new process, which was never asked
        while request.answer == nil, resolving === request, processes[id] === process, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard resolving === request else { throw CancellationError() } // another entry plays now
        resolving = nil
        if let answer = request.answer { return try answer.get() }
        guard processes[id] === process else { throw PluginResolveError.notRunning(id) }
        log.append("no resolved answer within \(timeout) s for \(request.url)", for: id)
        throw PluginResolveError.timedOut(id)
    }

    /// The `resolved` command; returns the refusal, if any
    func receiveResolved(_ command: [String: Any], from id: String) -> (code: PluginErrorCode, message: String)? {
        guard let entry = command["url"] as? String, !entry.isEmpty else { return (.invalid, "resolved url must be non-empty") }
        guard let resolving, resolving.id == id, resolving.url == entry else { return (.notFound, "no resolve is waiting for \(entry)") }
        var art: URL?
        if let raw = command["art"] {
            guard let text = raw as? String, let url = URL(string: text), MacAmpNetwork.isWeb(url), url.host?.isEmpty == false else {
                return (.invalid, "art must be an http(s) URL")
            }
            art = url
        }
        switch (command["stream"], command["error"]) {
        case (let raw as String, nil):
            // Only the web: a plug-in's answer never opens a file on this Mac
            guard let stream = URL(string: raw), MacAmpNetwork.isWeb(stream), stream.host?.isEmpty == false else {
                return (.invalid, "stream must be an http(s) URL")
            }
            resolving.answer = .success(stream)
            // The Album Art window asks once the track has loaded
            if let art { covers = Array((covers.filter { $0.entry != entry } + [(entry, art)]).suffix(Constants.gainFiles)) }
        case (nil, let text as String) where !text.isEmpty:
            resolving.answer = .failure(.refused(String(text.prefix(Constants.statusLimit))))
        default:
            return (.invalid, "resolved needs a stream or an error")
        }
        return nil
    }
}
