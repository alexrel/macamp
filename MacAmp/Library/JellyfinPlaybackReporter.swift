import Foundation

@MainActor
final class JellyfinPlaybackReporter {
    static let shared = JellyfinPlaybackReporter()

    private struct Playback {
        let client: JellyfinClient
        let itemID: String
        let sessionID = UUID().uuidString
        let method: String
        var position: TimeInterval = 0
        var lastReport: TimeInterval?
        var paused = false
    }

    private enum Event: String {
        case start = "Sessions/Playing"
        case progress = "Sessions/Playing/Progress"
        case stop = "Sessions/Playing/Stopped"
    }

    private struct Body: Encodable {
        let ItemId: String
        let PlaySessionId: String
        let PositionTicks: Int64
        let PlayMethod: String
        let IsPaused: Bool
        let CanSeek = true
    }

    private struct Report {
        let client: JellyfinClient
        let event: Event
        let body: Body
        let periodic: Bool
    }

    private var playback: Playback?
    private var pending: [Report] = []
    private var sender: Task<Void, Never>?
    private let uptime: () -> TimeInterval

    init(uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.uptime = uptime
    }

    var isActive: Bool { playback != nil }
    var hasPendingReports: Bool { sender != nil }

    func prepare(_ url: URL, client: JellyfinClient) {
        guard let itemID = JellyfinClient.trackID(url, account: client.account) else { return }
        playback = Playback(client: client, itemID: itemID, method: JellyfinClient.needsTranscoding(url) ? "Transcode" : "DirectPlay")
    }

    func rendered(at time: TimeInterval) {
        guard var current = playback, !current.paused, !MacAmpNetwork.isOffline, time.isFinite, time > current.position else { return }
        current.position = time
        let now = uptime()
        if let last = current.lastReport {
            if now - last >= 10 {
                current.lastReport = now
                enqueue(.progress, current, periodic: true)
            }
        } else {
            current.lastReport = now
            enqueue(.start, current)
        }
        playback = current
    }

    func pauseChanged(_ paused: Bool, at time: TimeInterval) {
        guard var current = playback, paused != current.paused else { return }
        current.paused = paused
        progress(&current, at: time)
    }

    func seeked(to time: TimeInterval) {
        guard var current = playback else { return }
        progress(&current, at: time)
    }

    private func progress(_ current: inout Playback, at time: TimeInterval) {
        if time.isFinite { current.position = time }
        if current.lastReport != nil {
            current.lastReport = uptime()
            enqueue(.progress, current)
        }
        playback = current
    }

    func stop(at time: TimeInterval) {
        guard var current = playback else { return }
        playback = nil
        guard current.lastReport != nil else { return }
        if time.isFinite { current.position = time }
        enqueue(.stop, current)
    }

    private func enqueue(_ event: Event, _ current: Playback, periodic: Bool = false) {
        guard !MacAmpNetwork.isOffline else { return }
        let position = min(max(0, current.position), AppConstants.Audio.maxTrackSeconds)
        let report = Report(client: current.client, event: event,
                            body: Body(ItemId: current.itemID, PlaySessionId: current.sessionID,
                                       PositionTicks: Int64((position * 10_000_000).rounded()),
                                       PlayMethod: current.method, IsPaused: current.paused), periodic: periodic)
        if periodic, let last = pending.last, last.periodic, last.body.PlaySessionId == current.sessionID {
            pending[pending.count - 1] = report
        } else {
            pending.append(report)
        }
        guard sender == nil else { return }
        sender = Task {
            defer { sender = nil }
            while !pending.isEmpty {
                let next = pending.removeFirst()
                guard next.client.account == PersistenceManager.shared.state.jellyfin, !MacAmpNetwork.isOffline else { continue }
                do {
                    var request = try next.client.request(next.event.rawValue, post: true)
                    request.timeoutInterval = 5
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.httpBody = try JSONEncoder().encode(next.body)
                    let (_, response) = try await JellyfinClient.session.data(for: request)
                    try JellyfinClient.check(response)
                } catch {
                    // A lost start response may still have incremented the play count.
                }
            }
        }
    }

    func drain() async {
        let deadline = ContinuousClock.now + .seconds(2)
        while hasPendingReports && ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(50)) }
            catch { return }
        }
    }
}
