import Foundation

/// `playlist.read`: the whole playlist, sent only to plug-ins that require it (it can be thousands of entries) when
/// they start, on `get`, and once its changes settle.
extension GeneralPluginHost {
    private var playlistReaders: [String] {
        processes.keys.filter { plugins[$0]?.requires.contains(Constants.playlistCapability) == true }
    }

    /// Called on every change to the playlist; the event goes out once, `playlistDelay` after the first of a burst.
    /// While tags of a big playlist are being read it never settles: the next event waits until the last one is made
    func playlistChanged() {
        guard !playlistReaders.isEmpty else { return }
        playlistStale = true
        guard !playlistScheduled else { return }
        playlistScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Constants.playlistDelay) { [weak self] in
            guard let self else { return }
            playlistStale = false
            sendPlaylist(to: playlistReaders) { [weak self] in
                guard let self else { return }
                playlistScheduled = false
                if playlistStale { playlistChanged() }
            }
        }
    }

    func sendPlaylist(to id: String) {
        guard playlistReaders.contains(id) else { return }
        sendPlaylist(to: [id])
    }

    /// Made once for all and away from the main thread: with 12,000 songs it takes long enough to stop the visualizer
    private func sendPlaylist(to ids: [String], done: @escaping @MainActor () -> Void = {}) {
        let readers = ids.compactMap { processes[$0] }
        let tracks = readers.isEmpty ? [] : actions.playlist()
        playlistQueue.async {
            if !readers.isEmpty, let line = GeneralPluginProcess.line(["event": "playlist", "tracks": tracks.map(Self.trackFields)]) {
                readers.forEach { $0.write(line) }
            }
            DispatchQueue.main.async { done() }
        }
    }
}
