import Cocoa
import Foundation
import OSLog

/// Hosts `general` plug-ins outside MacAmp. Events are JSON Lines on stdin; commands are JSON Lines on stdout.
/// There is no polling: processes receive only player changes and otherwise block in `readLine()`.
@MainActor
final class GeneralPluginHost {
    let actions: Actions
    let windows: PluginWindowManager
    let log: GeneralPluginLog
    private(set) var processes: [String: GeneralPluginProcess] = [:] {
        didSet { if Set(processes.keys) != Set(oldValue.keys) { sourcesChanged() } }
    }
    private(set) var plugins: [String: PluginManager.General] = [:]
    private var restarts: [String: Int] = [:]
    /// Updated plug-ins whose old program is quitting; the new one starts when it has
    private var pendingRestarts: Set<String> = []
    private var rates: [String: RateState] = [:]
    private var errorRates: [String: RateState] = [:]
    private var statuses: [String: String] = [:]
    /// Plug-ins whose notification may still be in Notification Center
    private var notified: Set<String> = []
    /// `gain` answers in dB by plug-in and file path, for the last `gainFiles` files asked about
    var gains: [String: [String: Double]] = [:]
    var gainPaths: [String] = []
    /// The `plugin://` entry waiting for its plug-in's `resolved`
    var resolving: Resolving?
    /// Covers given with the last `gainFiles` resolved entries (`resolved`'s `art`), loaded at once and kept
    var covers: [(entry: String, image: Task<Data?, Never>)] = []
    /// `track.info`: the events waiting for the plug-in's answer, by request number
    var infoRequests: [Int: InfoRequest] = [:]
    var nextInfoRequest = 0
    /// `library.source`: the `browse` and `search` events waiting for `items`, by request number
    var libraryRequests: [Int: LibraryRequest] = [:]
    var nextLibraryRequest = 0
    /// `menu.items`: each running plug-in's items for the playlist's item menu
    var menus: [String: [PluginMenuItem]] = [:]
    /// A `selection` event is waiting out `selectionDelay`
    var selectionScheduled = false
    private var shuttingDown = false
    /// A `playlist` event is waiting out `playlistDelay`
    var playlistScheduled = false
    /// The playlist changed since the last event was made
    var playlistStale = false
    let playlistQueue = DispatchQueue(label: "MacAmp.GeneralPlugin.playlist", qos: .utility)
    /// The last `eq` event sent on a change: a slider drag repeats the same one many times a second
    var sentEq: NSDictionary?
    /// The DSP/Effect plug-in that has the sound (`audio.process`); one at a time
    var audioSubscriber: String?
    /// The plug-in whose speed files play at (`player.speed`): the last one that asked
    var speedOwner: String?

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
        self.windows.onSlide = { [weak self] pluginID, windowID, line, level, done in
            self?.processes[pluginID]?.send(["event": "window_slide", "window": windowID, "line": line, "level": level, "done": done])
        }
        self.windows.onPictureClick = { [weak self] pluginID, windowID in
            self?.processes[pluginID]?.send(["event": "picture_click", "window": windowID])
        }
        self.windows.onControl = { [weak self] pluginID, windowID, control, values in
            self?.processes[pluginID]?.send(["event": "window_control", "window": windowID, "id": control, "values": values])
        }
        self.windows.onSkinClick = { [weak self] pluginID, id in
            self?.processes[pluginID]?.send(["event": "skin_click", "id": id])
        }
        self.windows.skinValues = { [weak self] id in
            guard let self, let plugin = PluginManager.general.first(where: { $0.id == id }) ?? self.plugins[id] else { return [:] }
            return self.settings(for: plugin)
        }
        self.windows.onSkinChange = { [weak self] id, key, value in
            guard let self, let plugin = PluginManager.general.first(where: { $0.id == id }) ?? self.plugins[id] else { return }
            self.setSetting(value, key: key, plugin: plugin)
        }
    }

    /// Configure for a plug-in with its own skinned window (`window.skin`) opens that window, as Winamp opened a DSP
    /// plug-in's own window; false when it has none or the skin was refused (then the settings dialog opens)
    @discardableResult
    /// Shows a running plug-in's skinned window; over `owner` (Preferences, which floats above the player's windows)
    /// until `windows.resetLevels()`
    func showSkinWindow(_ plugin: PluginManager.General, above owner: NSWindow? = nil) -> Bool {
        guard isEnabled(plugin), PluginSkin.exists(in: plugin.bundle) else { return false }
        do {
            try windows.openSkinWindow(plugin, show: true)
            if let owner, let window = windows.skinView(pluginID: plugin.id)?.window, window.level.rawValue < owner.level.rawValue {
                window.level = owner.level
            }
            return true
        } catch {
            log.append("skin refused: \(error)", for: plugin.id)
            return false
        }
    }

    func startEnabled(_ installed: [PluginManager.General] = PluginManager.general) {
        installed.filter { PersistenceManager.shared.state.generalPluginEnabled[$0.id] == true }.forEach(start)
    }

    func installedPluginsChanged() {
        let installed = Set(PluginManager.general.map(\.id))
        let removed = processes.keys.filter { !installed.contains($0) || PersistenceManager.shared.state.generalPluginEnabled[$0] != true }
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
        return Dictionary(uniqueKeysWithValues: plugin.settings.filter { $0.kind != .button }.map { setting in
            if setting.kind == .secret { return (setting.key, .string(LocalSecret.read(Self.secretName(plugin.id, setting.key)) ?? "")) }
            let value = saved[setting.key].flatMap { setting.accepts($0) ? $0 : nil } ?? setting.defaultValue
            return (setting.key, value)
        })
    }

    @discardableResult
    func setSetting(_ value: PluginSettingValue, key: String, plugin: PluginManager.General) -> Bool {
        setSettings([key: value], plugin: plugin)
    }

    /// Several at once (`settings`, a preset): all of them or none, and the plug-in hears one `settings` event
    @discardableResult
    func setSettings(_ values: [String: PluginSettingValue], plugin: PluginManager.General) -> Bool {
        let kinds = Dictionary(plugin.settings.map { ($0.key, $0) }) { first, _ in first }
        guard !values.isEmpty, values.allSatisfy({ kinds[$0.key]?.accepts($0.value) == true }) else { return false }
        let secrets = values.filter { kinds[$0.key]?.kind == .secret }
        for case (let key, .string(let secret)) in secrets {
            guard LocalSecret.write(secret, for: Self.secretName(plugin.id, key)) else { return false }
        }
        PersistenceManager.shared.state.generalPluginSettings[plugin.id, default: [:]]
            .merge(values.filter { secrets[$0.key] == nil }) { $1 }
        // Soon, not at once: a slider in the plug-in's window changes it many times a second
        PersistenceManager.shared.scheduleSave()
        sendSettings(to: plugin.id)
        windows.settingsChanged(pluginID: plugin.id)
        refreshPreferences()
        return true
    }

    /// A `button` setting pressed in Configure, its `confirm` accepted: the running plug-in hears it
    func press(_ key: String, plugin: PluginManager.General) {
        guard plugin.settings.contains(where: { $0.key == key && $0.kind == .button }) else { return }
        processes[plugin.id]?.send(["event": "button", "key": key])
    }

    /// Where a `secret` setting lives in the app's defaults
    static func secretName(_ pluginID: String, _ key: String) -> String { "PluginSecret \(pluginID) \(key)" }

    func trackChanged() {
        broadcast { self.trackEvent() }
        prepareNext()
    }
    func playbackChanged() { broadcast { self.stateEvent() } }
    func seekChanged(_ position: TimeInterval) {
        audioSeeked()
        broadcast { ["event": "seek", "position": position] }
    }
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
        Array(notified).forEach(clearNotification) // a copy: clearNotification removes from the set
    }

    /// A "now playing" notification is stale once its plug-in stops or MacAmp quits; Stop and Pause keep it
    private func clearNotification(_ id: String) {
        guard notified.remove(id) != nil else { return }
        actions.clearNotification(id)
    }

    private func start(_ plugin: PluginManager.General) {
        guard plugin.isCompatible, !shuttingDown, processes[plugin.id] == nil,
              PersistenceManager.shared.state.generalPluginEnabled[plugin.id] == true else { return }
        plugins[plugin.id] = plugin
        let logger = log
        let process = GeneralPluginProcess(plugin: plugin,
            // A line can reach the main thread after its process's exit was handled: a crashed plug-in mustn't get a window back
            onLine: { [weak self] line, oversized in Task { @MainActor in
                guard let self, self.processes[plugin.id] != nil else { return }
                self.receive(line, oversized: oversized, from: plugin.id)
            } },
            onStderr: { [plugin, logger] text in
                logger.append("stderr: \(text)", for: plugin.id)
            },
            onExit: { [weak self] expected in Task { @MainActor in self?.exited(plugin.id, expected: expected) } })
        processes[plugin.id] = process
        menus[plugin.id] = nil
        rates[plugin.id] = RateState()
        errorRates[plugin.id] = RateState()
        do {
            try process.start()
            statuses[plugin.id] = Constants.runningStatus
            log.append("started \(plugin.title) (API \(plugin.api))", for: plugin.id)
            process.send(helloEvent(for: plugin))
            if PluginSkin.exists(in: plugin.bundle) {
                do { try windows.openSkinWindow(plugin, show: false) } catch { log.append("skin refused: \(error)", for: plugin.id) }
            }
            if let track = trackEvent() { process.send(track) }
            playerEvents().forEach(process.send)
            sendPlaylist(to: plugin.id)
            sendSelection(to: plugin.id)
            // Enabled while a file plays: its answer applies when it comes, without restarting the track
            if plugin.requires.contains(Constants.gainCapability), let file = actions.track()?.file {
                ask(plugin.id, about: file.path)
            }
        } catch {
            log.append("failed to start: \(error.localizedDescription)", for: plugin.id)
            processes[plugin.id] = nil
            exited(plugin.id, expected: false)
        }
        refreshPreferences()
    }

    private func stop(_ id: String) {
        statuses[id] = Constants.disabledStatus
        windows.removeWindows(for: id, clearPersistedVisibility: true)
        menus[id] = nil
        clearNotification(id)
        releaseGains(id)
        releaseAudio(id)
        guard let process = processes[id] else { return }
        log.append("stopping (disabled)", for: id)
        quit(process, id: id)
    }

    /// Runs the newly installed version of an enabled plug-in, keeping its windows' visibility
    func restart(_ plugin: PluginManager.General) {
        restarts[plugin.id] = 0
        guard let process = processes[plugin.id] else { return start(plugin) }
        log.append("restarting (updated)", for: plugin.id)
        pendingRestarts.insert(plugin.id)
        windows.removeWindows(for: plugin.id, clearPersistedVisibility: false)
        quit(process, id: plugin.id)
    }

    private func quit(_ process: GeneralPluginProcess, id: String) {
        process.requestQuit()
        DispatchQueue.main.asyncAfter(deadline: .now() + Constants.shutdownTimeout) { [weak self, weak process] in
            guard let self, let process, self.processes[id] === process else { return }
            if process.isRunning { process.terminate() }
        }
    }

    private func exited(_ id: String, expected: Bool) {
        processes[id] = nil
        releaseAudio(id)
        releaseSpeed(id)
        if pendingRestarts.remove(id) != nil, let plugin = PluginManager.general.first(where: { $0.id == id }) {
            log.append("old version exited", for: id)
            return start(plugin)
        }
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
            clearNotification(id)
            releaseGains(id)
            refreshPreferences()
        }
    }

    private func receive(_ line: String, oversized: Bool, from id: String) {
        guard allowRate(&rates, for: id, limit: Constants.commandLimit) else {
            Logger(category: "Plugins").warning("\(id): command rate limit exceeded")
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
        guard capability.status == .stable, capability.kinds.contains(plugin.kind) else {
            let reason = capability.status != .stable ? "\(name) requires \(capability.name), which is not supported"
                : "\(name) is not supported for \(plugin.kind.rawValue) plug-ins"
            sendError(to: id, cmd: name, req: req, code: .unsupported, message: reason)
            return
        }
        func fail(_ code: PluginErrorCode, _ message: String) {
            sendError(to: id, cmd: name, req: req, code: code, message: message)
        }
        switch name {
        case "play", "options", "balance", "eq", "speed":
            if let error = receivePlayer(name, command, from: id) { return fail(error.code, error.message) }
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
        case "enqueue" where command["urls"] != nil:
            guard let raw = command["urls"] as? [String], !raw.isEmpty, command["url"] == nil else { return fail(.invalid, "enqueue urls must be an array of file URLs, without url") }
            guard raw.count <= Constants.enqueueLimit else { return fail(.limit, "too many urls") }
            // Not looked up here: they may be on a slow network drive, and the playlist says so itself when one is gone
            let files = raw.compactMap(URL.init(string:)).filter { $0.isFileURL && AppConstants.Audio.supportedExtensions.contains($0.pathExtension.lowercased()) }
            guard files.count == raw.count else { return fail(.invalid, "enqueue urls takes file:// URLs of files MacAmp plays") }
            let play = command["play"].map { PluginManager.strictInt($0) ?? 0 }
            guard play.map({ (1...files.count).contains($0) }) ?? true else { return fail(.invalid, "play must be a number in urls, from 1") }
            actions.player.enqueueFiles(files, play)
        case "enqueue":
            guard let raw = command["url"] as? String, let url = acceptedEnqueueURL(raw) else { return fail(.invalid, "invalid enqueue url") }
            guard url.isPluginEntry else { return actions.enqueue(url) }
            if let error = receiveEntry(url, command, from: id) { return fail(error.code, error.message) }
        case "resolved":
            if let error = receiveResolved(command, from: id) { return fail(error.code, error.message) }
        case "track_info":
            if let error = receiveInfo(command, from: id) { return fail(error.code, error.message) }
        case "items":
            if let error = receiveItems(command, from: id) { return fail(error.code, error.message) }
        case "library_changed":
            if let error = receiveLibraryChanged(from: id) { return fail(error.code, error.message) }
        case "menu":
            if let error = receiveMenu(command, from: id) { return fail(error.code, error.message) }
        case "status":
            guard let raw = command["text"] as? String, !raw.isEmpty else { return fail(.invalid, "status text must be non-empty") }
            actions.status(String(raw.prefix(Constants.statusLimit)))
        case "skin_text", "skin_set":
            if let error = receiveSkin(name, command, from: id) { return fail(error.code, error.message) }
        case "notify":
            guard let title = command["title"] as? String, !title.isEmpty else { return fail(.invalid, "notify title must be non-empty") }
            guard let text = (command["text"] ?? "") as? String else { return fail(.invalid, "notify text must be a string") }
            notified.insert(id)
            actions.notify(id, String(title.prefix(Constants.statusLimit)), String(text.prefix(Constants.statusLimit)))
        case "gain":
            if let error = receiveGain(command, from: id) { return fail(error.code, error.message) }
        case "reread":
            guard let path = command["url"] as? String, path.hasPrefix("/") else { return fail(.invalid, "reread url must be a file path") }
            guard actions.reread(path) else { return fail(.notFound, "no playlist entry plays \(path)") }
        case "get":
            if let track = trackEvent() { processes[id]?.send(track) }
            playerEvents().forEach { processes[id]?.send($0) }
            sendPlaylist(to: id)
            sendSelection(to: id)
        case "setting":
            guard let key = command["key"] as? String, !key.isEmpty else { return fail(.invalid, "invalid setting key") }
            guard plugin.settings.contains(where: { $0.key == key }) else { return fail(.notFound, "unknown setting \(key)") }
            guard let value = settingValue(command["value"]), setSetting(value, key: key, plugin: plugin) else {
                return fail(.invalid, "invalid value for setting \(key)")
            }
        case "settings":
            guard let raw = command["values"] as? [String: Any], !raw.isEmpty else { return fail(.invalid, "settings needs values") }
            if let key = raw.keys.sorted().first(where: { key in !plugin.settings.contains { $0.key == key } }) { return fail(.notFound, "unknown setting \(key)") }
            let values = raw.compactMapValues(settingValue)
            guard values.count == raw.count, setSettings(values, plugin: plugin) else { return fail(.invalid, "invalid value in settings") }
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
                  let raw = command["lines"] as? [Any], command["keep"] == nil || PluginManager.strictBool(command["keep"]) != nil else {
                return fail(.invalid, "invalid window_lines arguments")
            }
            guard raw.count <= PluginWindowManager.Constants.maxLines else { return fail(.limit, "line limit exceeded") }
            let rows = raw.compactMap(PluginRow.init)
            guard rows.count == raw.count else { return fail(.invalid, "invalid line in window_lines") }
            if let error = windows.setRows(rows, keep: PluginManager.strictBool(command["keep"]) ?? false, pluginID: id, windowID: windowID) {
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
        case "window_controls", "window_set":
            if let error = receiveControls(name, command, from: id) { return fail(error.code, error.message) }
        case "window_picture", "share":
            if let error = receivePicture(name, command, from: id) { return fail(error.code, error.message) }
        case "audio_subscribe", "audio_unsubscribe":
            if let error = receiveAudio(name, command, from: id) { return fail(error.code, error.message) }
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
        log.append(line, for: id)
        guard allowRate(&errorRates, for: id, limit: Constants.errorLimit) else { return }
        var event: [String: Any] = ["event": "error", "code": code.rawValue, "message": message]
        if let cmd { event["cmd"] = cmd }
        if let req { event["req"] = req }
        processes[id]?.send(event)
    }

    func broadcast(_ event: () -> [String: Any]?) {
        for process in processes.values { if let event = event() { process.send(event) } }
    }

    private func broadcast(_ event: (String) -> [String: Any]) {
        for (id, process) in processes { process.send(event(id)) }
    }

    private func helloEvent(for plugin: PluginManager.General) -> [String: Any] {
        ["event": "hello", "api": plugin.api, "version": AppConstants.App.version,
         "offline": actions.offline(), "settings": jsonSettings(settings(for: plugin)),
         "supports": PluginCapability.supportedNames(for: plugin.kind), "cache": Self.cacheFolder(for: plugin.id).path]
    }

    private func trackEvent() -> [String: Any]? {
        guard let track = actions.track() else { return nil }
        return Self.trackFields(track).merging(formatFields(track)) { $1 }.merging(["event": "track"]) { $1 }
    }

    /// A track's fields, the same in `track` and in each entry of `playlist`
    nonisolated static func trackFields(_ track: Track) -> [String: Any] {
        var fields: [String: Any] = ["url": track.url.isFileURL ? track.url.path : track.url.absoluteString,
                                     "title": track.title, "artist": track.artist, "duration": track.duration,
                                     "index": track.index, "stream": track.stream]
        if let album = track.album, !album.isEmpty { fields["album"] = album }
        if let file = track.file { fields["file"] = file.path }
        return fields
    }

    func stateEvent() -> [String: Any] {
        let playback = actions.playback()
        return ["event": "state", "state": playback.state.rawValue, "position": playback.position]
    }

    func volumeEvent() -> [String: Any] { ["event": "volume", "value": actions.volume()] }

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
        return MacAmpNetwork.isWeb(url) || url.isPluginEntry ? url : nil
    }

    private func settingValue(_ value: Any?) -> PluginSettingValue? {
        if let value = PluginManager.strictBool(value) { return .bool(value) }
        if let value = value as? String { return .string(value) }
        if let value = PluginManager.strictInt(value) { return .int(value) }
        return nil
    }

    func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue
    }

    private func refreshPreferences() {
        PreferencesWindow.sharedController?.refreshPluginSettings()
    }
}
