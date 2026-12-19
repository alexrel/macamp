import Foundation

// A resolve can be cancelled. Confirm the loaded track and a moving playhead before counting it.
@MainActor
final class Reporting {
    private var playing = false
    private var url = ""
    private var entry: Entry?
    private var client: Jellyfin?
    private var session = ""
    private var sentStart = false
    private var position = 0.0
    private var since = 0.0
    private var tick: Task<Void, Never>?
    private var sender: Task<Void, Never>?
    private let get: () -> Void
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    init(get: @escaping () -> Void) { self.get = get }

    func loaded(_ url: String, client: Jellyfin?) {
        guard self.url != url else { return }
        finish()
        guard let client, let entry = Entry(url, scope: client.scope) else { return }
        self.url = url
        self.entry = entry
        self.client = client
        session = UUID().uuidString
        position = 0
        since = now
        schedule()
    }

    func state(_ state: String, _ seconds: Double) {
        if state == "stopped" { finish(); playing = false; return }
        let wasPlaying = playing
        playing = state == "playing"
        guard entry != nil, seconds.isFinite else { return }
        if !sentStart && wasPlaying && seconds > position && now - since > 0.1 {
            sentStart = true
            position = seconds
            report("")
        } else if sentStart && playing != wasPlaying {
            position = seconds
            report("/Progress")
        }
        position = seconds
        since = now
        if !playing { tick?.cancel(); tick = nil }
        else if !wasPlaying || tick == nil { schedule() }
    }

    func seek(_ seconds: Double) {
        guard entry != nil, seconds.isFinite else { return }
        position = seconds
        since = now
        if sentStart { report("/Progress") }
    }

    private func schedule() {
        guard playing, entry != nil else { return }
        tick?.cancel()
        tick = Task { [weak self] in
            guard let self else { return }
            do { try await Task.sleep(for: .milliseconds(sentStart ? 10000 : 850)) } catch { return }
            tick = nil
            if sentStart {
                position += now - since
                since = now
                report("/Progress")
                schedule()
            } else { get() }
        }
    }

    private func report(_ suffix: String) {
        guard let client, let entry else { return }
        let ticks = Int64((min(1e9, max(0, position)) * 10_000_000).rounded())
        let body: JSON = ["ItemId":entry.id, "PlaySessionId":session, "PositionTicks":ticks, "CanSeek":true,
                          "PlayMethod":entry.transcode ? "Transcode" : "DirectPlay", "IsPaused":!playing]
        guard var request = try? client.request("Sessions/Playing" + suffix, body: body) else { return }
        request.timeoutInterval = 4
        let previous = sender
        sender = Task {
            await previous?.value
            // A lost response may already have incremented the play count.
            _ = try? await client.data(request)
        }
    }

    func finish() {
        tick?.cancel()
        tick = nil
        if sentStart {
            if playing { position += now - since }
            report("/Stopped")
        }
        url = ""
        sentStart = false
        client = nil
        entry = nil
    }

    func drain() async { await sender?.value }
}
