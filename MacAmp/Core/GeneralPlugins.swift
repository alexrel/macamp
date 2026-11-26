import Cocoa
import Foundation

/// Hosts `general` plug-ins outside MacAmp. Events are JSON Lines on stdin; commands are JSON Lines on stdout.
/// There is no polling: processes receive only player changes and otherwise block in `readLine()`.
@MainActor
final class GeneralPluginHost {
    enum Constants {
        static let commandLimit = 20
        static let errorLimit = 10
        static let commandWindow: TimeInterval = 1
        static let shutdownTimeout: TimeInterval = 1
        static let statusLimit = 200
        static let reqLimit = 64
        static let maxLineBytes = 1 << 20
        static let runningStatus = "running"
        static let disabledStatus = "disabled"
        static let crashedStatus = "stopped: crashed"
        static let needsNewerStatusPrefix = "needs a newer MacAmp: "
    }

    /// Root folder for plug-in caches (`Caches/MacAmp/Plugins/<id>`), cleared by Clear cache
    nonisolated static var cacheRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacAmp/Plugins", isDirectory: true)
    }

    nonisolated static func cacheFolder(for pluginID: String) -> URL {
        let cleaned = pluginID.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        let folder = (cleaned.isEmpty || cleaned == "." || cleaned == "..") ? "plugin" : cleaned
        return cacheRoot.appendingPathComponent(folder, isDirectory: true)
    }

    struct Track {
        let url: URL
        let title: String
        let artist: String
        let album: String?
        let duration: TimeInterval
        let index: Int
        let stream: Bool
        let file: URL?

        init(url: URL, title: String, artist: String, album: String?, duration: TimeInterval,
             index: Int, stream: Bool, file: URL? = nil) {
            self.url = url
            self.title = title
            self.artist = artist
            self.album = album
            self.duration = duration
            self.index = index
            self.stream = stream
            self.file = file
        }
    }

    struct Actions {
        var offline: () -> Bool
        var track: () -> Track?
        var playback: () -> (state: PlayerStatus, position: TimeInterval)
        var volume: () -> Int
        var play: () -> Void
        var pause: () -> Void
        var stop: () -> Void
        var next: () -> Void
        var previous: () -> Void
        var seek: (TimeInterval) -> Void
        var fadeout: () -> Void
        var stopAfterCurrent: (Bool) -> Void
        var setVolume: (Int) -> Void
        var enqueue: (URL) -> Void
        var status: (String) -> Void
    }

    private struct RateState {
        var started = Date.distantPast
        var count = 0
    }

    private let actions: Actions
    let windows: PluginWindowManager
    let log: GeneralPluginLog
    private var processes: [String: GeneralPluginProcess] = [:]
    private var plugins: [String: PluginManager.General] = [:]
    private var restarts: [String: Int] = [:]
    private var rates: [String: RateState] = [:]
    private var errorRates: [String: RateState] = [:]
    private var statuses: [String: String] = [:]
    private var shuttingDown = false

    init(actions: Actions, windows: PluginWindowManager? = nil, log: GeneralPluginLog = .shared) {
        self.actions = actions
        self.windows = windows ?? PluginWindowManager()
        self.log = log
        self.windows.onVisibilityChanged = { [weak self] pluginID, windowID, visible in
            guard let self else { return }
            self.processes[pluginID]?.send(["event": visible ? "window_shown" : "window_hidden", "window": windowID])
        }
        self.windows.onClick = { [weak self] pluginID, windowID, line in
            guard let self else { return }
            self.processes[pluginID]?.send(["event": "window_click", "window": windowID, "line": line])
        }
    }

    convenience init(coordinator: PlayerCoordinator) {
        self.init(actions: Actions(
            offline: { [weak coordinator] in coordinator?.persistence.state.networkOffline ?? true },
            track: { [weak coordinator] in
                guard let coordinator, let track = coordinator.playlist.currentTrack else { return nil }
                let index = (coordinator.playlist.currentIndex ?? 0) + 1
                let stream = !track.url.isFileURL && track.url.scheme != Subsonic.scheme
                let localFile: URL?
                if track.url.isFileURL {
                    localFile = track.url.withoutPlaybackRange
                } else if Subsonic.isTrack(track.url) {
                    localFile = Subsonic.cacheFile(for: track.url).flatMap {
                        FileManager.default.fileExists(atPath: $0.path) ? $0 : nil
                    }
                } else {
                    localFile = nil
                }
                return Track(url: track.url, title: track.title, artist: track.artist, album: nil,
                             duration: track.duration, index: index, stream: stream, file: localFile)
            },
            playback: { [weak coordinator] in
                (coordinator?.audioEngine.status ?? .stopped, coordinator?.audioEngine.currentTime ?? 0)
            },
            volume: { [weak coordinator] in Int(round((coordinator?.audioEngine.volume ?? 0) * 100)) },
            play: { [weak coordinator] in
                guard let coordinator, coordinator.audioEngine.status != .playing else { return }
                coordinator.handlePlay()
            },
            pause: { [weak coordinator] in
                guard let coordinator, coordinator.audioEngine.status == .playing else { return }
                coordinator.handlePause()
            },
            stop: { [weak coordinator] in coordinator?.handleStop() },
            next: { [weak coordinator] in coordinator?.handleNext() },
            previous: { [weak coordinator] in coordinator?.handlePrev() },
            seek: { [weak coordinator] in coordinator?.seek(to: $0) },
            fadeout: { [weak coordinator] in coordinator?.handleStopWithFadeout() },
            stopAfterCurrent: { [weak coordinator] in coordinator?.setStopAfterCurrent($0) },
            setVolume: { [weak coordinator] in coordinator?.setVolumeFromPlugin($0) },
            enqueue: { [weak coordinator] in coordinator?.enqueueFromPlugin($0) },
            status: { [weak coordinator] in
                coordinator?.mainView?.marquee.showTemporaryMessage($0, duration: AppConstants.Marquee.noticeDuration)
            }
        ), windows: PluginWindowManager(coordinator: coordinator))
    }

    func startEnabled(_ installed: [PluginManager.General] = PluginManager.general) {
        installed.filter { PersistenceManager.shared.state.generalPluginEnabled[$0.id] == true }.forEach(start)
    }

    func installedPluginsChanged() {
        let installed = Dictionary(uniqueKeysWithValues: PluginManager.general.map { ($0.id, $0) })
        let removed = processes.keys.filter { installed[$0] == nil || PersistenceManager.shared.state.generalPluginEnabled[$0] != true }
        removed.forEach(stop)
    }

    func setEnabled(_ plugin: PluginManager.General, _ enabled: Bool) {
        if enabled, !plugin.isCompatible { return }
        PersistenceManager.shared.state.generalPluginEnabled[plugin.id] = enabled
        PersistenceManager.shared.saveSession()
        if enabled {
            restarts[plugin.id] = 0
            start(plugin)
        } else {
            stop(plugin.id)
        }
        refreshPreferences()
    }

    func isEnabled(_ plugin: PluginManager.General) -> Bool {
        plugin.isCompatible && PersistenceManager.shared.state.generalPluginEnabled[plugin.id] == true
    }

    func status(for plugin: PluginManager.General) -> String {
        if let reason = plugin.incompatibilityReason { return Constants.needsNewerStatusPrefix + reason }
        return statuses[plugin.id] ?? (isEnabled(plugin) ? Constants.crashedStatus : Constants.disabledStatus)
    }

    func processID(for id: String) -> Int32? { processes[id]?.processIdentifier }
    var processCount: Int { processes.count }
    func restartCount(for id: String) -> Int { restarts[id] ?? 0 }

    func settings(for plugin: PluginManager.General) -> [String: PluginSettingValue] {
        let saved = PersistenceManager.shared.state.generalPluginSettings[plugin.id] ?? [:]
        return Dictionary(uniqueKeysWithValues: plugin.settings.map { setting in
            let value = saved[setting.key].flatMap { setting.accepts($0) ? $0 : nil } ?? setting.defaultValue
            return (setting.key, value)
        })
    }

    @discardableResult
    func setSetting(_ value: PluginSettingValue, key: String, plugin: PluginManager.General) -> Bool {
        guard let descriptor = plugin.settings.first(where: { $0.key == key }), descriptor.accepts(value) else { return false }
        PersistenceManager.shared.state.generalPluginSettings[plugin.id, default: [:]][key] = value
        PersistenceManager.shared.saveSession()
        sendSettings(to: plugin.id)
        refreshPreferences()
        return true
    }

    func trackChanged() { broadcast { self.trackEvent() } }
    func playbackChanged() { broadcast { self.stateEvent() } }
    func seekChanged(_ position: TimeInterval) { broadcast { ["event": "seek", "position": position] } }
    func volumeChanged(_ value: Double) { broadcast { ["event": "volume", "value": Int(round(value * 100))] } }
    func offlineChanged() { broadcast { id in self.settingsEvent(for: id) } }

    func shutdown() {
        shuttingDown = true
        windows.saveLayout()
        windows.removeAllWindows(clearPersistedVisibility: false)
        let active = Array(processes.values)
        active.forEach { $0.requestQuit() }
        let deadline = Date().addingTimeInterval(Constants.shutdownTimeout)
        while active.contains(where: \.isRunning), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        active.filter(\.isRunning).forEach { $0.terminate() }
        processes.removeAll()
    }

    private func start(_ plugin: PluginManager.General) {
        guard plugin.isCompatible, !shuttingDown, processes[plugin.id] == nil,
              PersistenceManager.shared.state.generalPluginEnabled[plugin.id] == true else { return }
        plugins[plugin.id] = plugin
        let logger = log
        let process = GeneralPluginProcess(plugin: plugin,
            onLine: { [weak self] line, oversized in Task { @MainActor in self?.receive(line, oversized: oversized, from: plugin.id) } },
            onStderr: { [plugin, logger] text in
                print("General plug-in \(plugin.title): \(text)")
                logger.append("stderr: \(text)", for: plugin.id)
            },
            onExit: { [weak self] expected in Task { @MainActor in self?.exited(plugin.id, expected: expected) } })
        processes[plugin.id] = process
        rates[plugin.id] = RateState()
        errorRates[plugin.id] = RateState()
        do {
            try process.start()
            statuses[plugin.id] = Constants.runningStatus
            log.append("started \(plugin.title) (API \(plugin.api))", for: plugin.id)
            process.send(helloEvent(for: plugin))
            if let track = trackEvent() { process.send(track) }
            process.send(stateEvent())
            process.send(volumeEvent())
        } catch {
            print("General plug-in \(plugin.title): \(error.localizedDescription)")
            log.append("failed to start: \(error.localizedDescription)", for: plugin.id)
            processes[plugin.id] = nil
            exited(plugin.id, expected: false)
        }
        refreshPreferences()
    }

    private func stop(_ id: String) {
        statuses[id] = Constants.disabledStatus
        windows.removeWindows(for: id, clearPersistedVisibility: true)
        guard let process = processes[id] else { return }
        log.append("stopping (disabled)", for: id)
        process.requestQuit()
        DispatchQueue.main.asyncAfter(deadline: .now() + Constants.shutdownTimeout) { [weak self, weak process] in
            guard let self, let process, self.processes[id] === process else { return }
            if process.isRunning { process.terminate() }
        }
    }

    private func exited(_ id: String, expected: Bool) {
        processes[id] = nil
        if expected {
            log.append("exited cleanly", for: id)
            return
        }
        guard !shuttingDown else { return }
        windows.removeWindows(for: id, clearPersistedVisibility: false)
        guard PersistenceManager.shared.state.generalPluginEnabled[id] == true,
              let plugin = plugins[id] else { return }
        if (restarts[id] ?? 0) < 1 {
            restarts[id, default: 0] += 1
            log.append("crashed; restarting once", for: id)
            start(plugin)
        } else {
            statuses[id] = Constants.crashedStatus
            log.append("crashed again; stopped", for: id)
            refreshPreferences()
        }
    }

    private func receive(_ line: String, oversized: Bool, from id: String) {
        guard allowRate(&rates, for: id, limit: Constants.commandLimit) else {
            print("General plug-in \(id): command rate limit exceeded")
            return
        }
        guard let plugin = plugins[id] else { return }
        guard !oversized, line.utf8.count <= Constants.maxLineBytes else {
            sendError(to: id, cmd: nil, req: nil, code: .limit, message: "command line exceeds size limit")
            return
        }
        guard let data = line.data(using: .utf8),
              let command = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            sendError(to: id, cmd: nil, req: nil, code: .invalid, message: "command must be a JSON object")
            return
        }
        let req = parseReq(command["req"])
        guard let name = command["cmd"] as? String, !name.isEmpty else {
            sendError(to: id, cmd: nil, req: req, code: .invalid, message: "missing or invalid cmd")
            return
        }
        guard let capability = PluginCapability.capability(forCommand: name) else {
            sendError(to: id, cmd: name, req: req, code: .unknownCommand, message: "unknown command \(name)")
            return
        }
        guard capability.status == .stable, capability.kinds.contains(.general) else {
            let reason = capability.status != .stable ? "\(name) requires \(capability.name), which is not supported"
                : "\(name) is not supported for general plug-ins"
            sendError(to: id, cmd: name, req: req, code: .unsupported, message: reason)
            return
        }
        func fail(_ code: PluginErrorCode, _ message: String) {
            sendError(to: id, cmd: name, req: req, code: code, message: message)
        }
        switch name {
        case "play": actions.play()
        case "pause": actions.pause()
        case "stop": actions.stop()
        case "next": actions.next()
        case "previous": actions.previous()
        case "fadeout": actions.fadeout()
        case "seek":
            guard let value = number(command["seconds"]), value.isFinite, value >= 0 else { return fail(.invalid, "invalid seconds") }
            actions.seek(value)
        case "stop_after_current":
            guard let value = PluginManager.strictBool(command["on"]) else { return fail(.invalid, "invalid on flag") }
            actions.stopAfterCurrent(value)
        case "volume":
            guard let value = number(command["value"]), value.isFinite, (0...100).contains(value) else { return fail(.invalid, "volume must be 0...100") }
            actions.setVolume(Int(round(value)))
        case "enqueue":
            guard let raw = command["url"] as? String, let url = acceptedEnqueueURL(raw) else { return fail(.invalid, "invalid enqueue url") }
            actions.enqueue(url)
        case "status":
            guard let raw = command["text"] as? String, !raw.isEmpty else { return fail(.invalid, "status text must be non-empty") }
            actions.status(String(raw.prefix(Constants.statusLimit)))
        case "get":
            if let track = trackEvent() { processes[id]?.send(track) }
            processes[id]?.send(stateEvent())
            processes[id]?.send(volumeEvent())
        case "setting":
            guard let key = command["key"] as? String, !key.isEmpty else { return fail(.invalid, "invalid setting key") }
            guard plugin.settings.contains(where: { $0.key == key }) else { return fail(.notFound, "unknown setting \(key)") }
            guard let value = settingValue(command["value"]), setSetting(value, key: key, plugin: plugin) else {
                return fail(.invalid, "invalid value for setting \(key)")
            }
        case "window":
            if let rawContent = command["content"] {
                guard let content = rawContent as? String else { return fail(.invalid, "invalid window content") }
                if PluginCapability.plannedWindowContents.contains(content) {
                    return fail(.unsupported, "window content \(content) is not supported")
                }
                guard PluginCapability.supportedWindowContents.contains(content) else {
                    return fail(.invalid, "invalid window content \(content)")
                }
            }
            guard let windowID = command["id"] as? String,
                  let title = command["title"] as? String,
                  let height = number(command["height"]) else { return fail(.invalid, "invalid window arguments") }
            if let error = windows.declareWindow(pluginID: id, pluginTitle: plugin.title, windowID: windowID, title: title, height: height) {
                return fail(error, error == .limit ? "window limit reached" : "invalid window arguments")
            }
        case "window_lines":
            guard let windowID = command["window"] as? String,
                  let lines = command["lines"] as? [String] else { return fail(.invalid, "invalid window_lines arguments") }
            if let error = windows.setLines(lines, pluginID: id, windowID: windowID) {
                return fail(error, error == .notFound ? "unknown window \(windowID)" : "line limit exceeded")
            }
        case "window_select":
            guard let windowID = command["window"] as? String,
                  let rawLine = command["line"] else { return fail(.invalid, "invalid window_select arguments") }
            let line: Int?
            if rawLine is NSNull {
                line = nil
            } else if let value = PluginManager.strictInt(rawLine), value >= 0 {
                line = value
            } else {
                return fail(.invalid, "invalid line index")
            }
            if let error = windows.selectLine(line, pluginID: id, windowID: windowID) {
                return fail(error, error == .notFound ? "unknown window \(windowID)" : "line index out of range")
            }
        case "window_style":
            guard let windowID = command["window"] as? String else { return fail(.invalid, "invalid window id") }
            guard var style = windows.style(pluginID: id, windowID: windowID) else { return fail(.notFound, "unknown window \(windowID)") }
            if let rawFont = command["font"] {
                if rawFont is NSNull {
                    style.fontName = nil
                } else if let fontName = rawFont as? String, !fontName.isEmpty {
                    style.fontName = fontName
                } else {
                    return fail(.invalid, "invalid font")
                }
            }
            if let rawSize = command["size"] {
                guard let size = PluginManager.strictInt(rawSize), AppState.fontSizeRange.contains(size) else {
                    return fail(.invalid, "size must be \(AppState.fontSizeRange.lowerBound)...\(AppState.fontSizeRange.upperBound)")
                }
                style.fontSize = size
            }
            if let rawAlign = command["align"] {
                guard let raw = rawAlign as? String, let align = PluginTextAlignment(rawValue: raw) else {
                    return fail(.invalid, "invalid alignment")
                }
                style.alignment = align
            }
            windows.setStyle(style, pluginID: id, windowID: windowID)
        case "window_show":
            guard let windowID = command["window"] as? String else { return fail(.invalid, "invalid window id") }
            if let error = windows.showWindow(pluginID: id, windowID: windowID) {
                return fail(error, "unknown window \(windowID)")
            }
        case "window_hide":
            guard let windowID = command["window"] as? String else { return fail(.invalid, "invalid window id") }
            if let error = windows.hideWindow(pluginID: id, windowID: windowID) {
                return fail(error, "unknown window \(windowID)")
            }
        default:
            fail(.unknownCommand, "unknown command \(name)")
        }
    }

    private func allowRate(_ table: inout [String: RateState], for id: String, limit: Int, now: Date = Date()) -> Bool {
        var rate = table[id] ?? RateState()
        if now.timeIntervalSince(rate.started) >= Constants.commandWindow {
            rate = RateState(started: now, count: 0)
        }
        guard rate.count < limit else { table[id] = rate; return false }
        rate.count += 1
        table[id] = rate
        return true
    }

    private func parseReq(_ value: Any?) -> Any? {
        if let text = value as? String, text.count <= Constants.reqLimit { return text }
        if let integer = PluginManager.strictInt(value) { return integer }
        return nil
    }

    private func sendError(to id: String, cmd: String?, req: Any?, code: PluginErrorCode, message: String) {
        let cmdLabel = cmd ?? "<none>"
        let line = "error [\(code.rawValue)] \(cmdLabel): \(message)"
        print("General plug-in \(id): \(line)")
        log.append(line, for: id)
        guard allowRate(&errorRates, for: id, limit: Constants.errorLimit) else { return }
        var event: [String: Any] = ["event": "error", "code": code.rawValue, "message": message]
        if let cmd { event["cmd"] = cmd }
        if let req { event["req"] = req }
        processes[id]?.send(event)
    }

    private func broadcast(_ event: () -> [String: Any]?) {
        for process in processes.values { if let event = event() { process.send(event) } }
    }

    private func broadcast(_ event: (String) -> [String: Any]) {
        for (id, process) in processes { process.send(event(id)) }
    }

    private func helloEvent(for plugin: PluginManager.General) -> [String: Any] {
        ["event": "hello", "api": plugin.api, "version": AppConstants.App.version,
         "offline": actions.offline(), "settings": jsonSettings(settings(for: plugin)),
         "supports": PluginCapability.supportedNames(for: .general), "cache": Self.cacheFolder(for: plugin.id).path]
    }

    private func trackEvent() -> [String: Any]? {
        guard let track = actions.track() else { return nil }
        var event: [String: Any] = ["event": "track", "url": track.url.isFileURL ? track.url.path : track.url.absoluteString,
                                    "title": track.title, "artist": track.artist, "duration": track.duration,
                                    "index": track.index, "stream": track.stream]
        if let album = track.album, !album.isEmpty { event["album"] = album }
        if let file = track.file { event["file"] = file.path }
        return event
    }

    private func stateEvent() -> [String: Any] {
        let playback = actions.playback()
        return ["event": "state", "state": playback.state.rawValue, "position": playback.position]
    }

    private func volumeEvent() -> [String: Any] { ["event": "volume", "value": actions.volume()] }

    private func settingsEvent(for id: String) -> [String: Any] {
        let values = plugins[id].map(settings(for:)) ?? [:]
        return ["event": "settings", "offline": actions.offline(), "settings": jsonSettings(values)]
    }

    private func sendSettings(to id: String) { processes[id]?.send(settingsEvent(for: id)) }

    private func jsonSettings(_ values: [String: PluginSettingValue]) -> [String: Any] {
        values.mapValues(\.jsonValue)
    }

    private func acceptedEnqueueURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased() else { return nil }
        if scheme == "file" {
            var directory: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && !directory.boolValue ? url : nil
        }
        return ["http", "https"].contains(scheme) ? url : nil
    }

    private func settingValue(_ value: Any?) -> PluginSettingValue? {
        if let value = PluginManager.strictBool(value) { return .bool(value) }
        if let value = value as? String { return .string(value) }
        if let value = PluginManager.strictInt(value) { return .int(value) }
        return nil
    }

    private func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue
    }

    private func refreshPreferences() {
        PreferencesWindow.sharedController?.refreshPluginSettings()
    }
}
