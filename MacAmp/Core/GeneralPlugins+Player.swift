import Cocoa
import Foundation
import UserNotifications

/// The host wired to the player, and the player controls added in 0.14: `play` by playlist number, the playing format in
/// `track`, `player.options` (shuffle, repeat, balance) and `player.eq` (EQ on/off, Auto, presets, levels). Each event goes out only
/// when its value changes.
extension GeneralPluginHost {
    struct PlayerActions {
        /// Plays playlist entry `index` (from 1); false when there is none
        var playIndex: (Int) -> Bool = { _ in false }
        /// Bitrate (kbps), sample rate (Hz) and channels of the track at this URL while it is the loaded one
        var format: (URL) -> (bitrate: Int, sampleRate: Int, channels: Int)? = { _ in nil }
        var options: () -> (shuffle: Bool, repeating: Bool) = { (false, false) }
        var setShuffle: (Bool) -> Void = { _ in }
        var setRepeat: (Bool) -> Void = { _ in }
        /// -100 (left) ... 100 (right)
        var balance: () -> Int = { 0 }
        var setBalance: (Int) -> Void = { _ in }
        /// EQ on or off, Auto (a preset by the track's genre), the names in the Presets menu (built-in, then saved ones),
        /// the preset the sliders match now, and the sliders themselves (dB)
        var eq: () -> (on: Bool, auto: Bool, presets: [String], preset: String?, levels: EQPreset?) = { (false, false, [], nil, nil) }
        var setEq: (Bool) -> Void = { _ in }
        var setAuto: (Bool) -> Void = { _ in }
        /// Applies the preset with this name as the Presets menu does; false when there is none
        var applyPreset: (String) -> Bool = { _ in false }
    }

    convenience init(coordinator: PlayerCoordinator) {
        /// The local file a track plays from: a CUE track's whole file, a Subsonic track's cached copy, none for streams
        func localFile(_ url: URL) -> URL? {
            if url.isFileURL { return url.withoutPlaybackRange }
            guard Subsonic.isTrack(url) else { return nil }
            return Subsonic.cacheFile(for: url).flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        }
        /// A playlist entry as plug-ins see it; `index` counts from 1
        func entry(_ track: TrackItem, index: Int) -> Track {
            let stream = !track.url.isFileURL && track.url.scheme != Subsonic.scheme
            return Track(url: track.url, title: track.title, artist: track.artist, album: nil,
                         duration: track.duration, index: index, stream: stream, file: localFile(track.url))
        }
        self.init(actions: Actions(
            offline: { [weak coordinator] in coordinator?.persistence.state.networkOffline ?? true },
            track: { [weak coordinator] in
                guard let coordinator, let track = coordinator.playlist.currentTrack else { return nil }
                return entry(track, index: (coordinator.playlist.currentIndex ?? 0) + 1)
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
            setVolume: { [weak coordinator] in coordinator?.setVolume(Double($0) / 100, showFeedback: false) },
            enqueue: { [weak coordinator] in coordinator?.enqueueFromPlugin($0) },
            status: { [weak coordinator] in
                coordinator?.mainView?.marquee.showTemporaryMessage($0, duration: AppConstants.Marquee.noticeDuration)
            },
            notify: { pluginID, title, text in
                // macOS asks once; later calls return the saved answer. Shown only while MacAmp is not the active app.
                let center = UNUserNotificationCenter.current()
                center.requestAuthorization(options: [.alert]) { granted, _ in
                    guard granted else { return }
                    let content = UNMutableNotificationContent()
                    content.title = title
                    content.body = text
                    // One per plug-in: a new notification replaces its previous one in Notification Center
                    center.add(UNNotificationRequest(identifier: pluginID, content: content, trigger: nil))
                }
            },
            clearNotification: { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [$0]) },
            gainChanged: { [weak coordinator] in coordinator?.audioEngine.setTrackGain($1, forPath: $0) },
            nextFile: { [weak coordinator] in coordinator?.playlist.peekNext.flatMap { localFile($0.url) } },
            playlist: { [weak coordinator] in
                coordinator?.playlist.tracks.enumerated().map { entry($1, index: $0 + 1) } ?? []
            },
            player: PlayerActions(
                playIndex: { [weak coordinator] index in
                    guard let coordinator, coordinator.playlist.tracks.indices.contains(index - 1) else { return false }
                    coordinator.loadAndPlay(track: coordinator.playlist.tracks[index - 1]) // as a double-click in the playlist
                    return true
                },
                format: { [weak coordinator] url in
                    guard let engine = coordinator?.audioEngine, let meta = engine.currentMetadata, meta.url == url else { return nil }
                    // The engine keeps a file's exact rate; a stream has only the kHz its server announced
                    let rate = url.isFileURL ? Int(engine.sampleRate.rounded()) : meta.sampleRate * 1000
                    return (meta.bitrate, rate, meta.audioMode == .mono ? 1 : 2)
                },
                options: { [weak coordinator] in (coordinator?.playlist.isShuffle ?? false, coordinator?.playlist.isRepeat ?? false) },
                setShuffle: { [weak coordinator] on in
                    guard let coordinator, coordinator.playlist.isShuffle != on else { return }
                    coordinator.handleToggleShuffle()
                },
                setRepeat: { [weak coordinator] on in
                    guard let coordinator, coordinator.playlist.isRepeat != on else { return }
                    coordinator.handleToggleRepeat()
                },
                balance: { [weak coordinator] in Int(round((coordinator?.audioEngine.balance ?? 0) * 100)) },
                setBalance: { [weak coordinator] in coordinator?.setBalance(Double($0) / 100, showFeedback: false) },
                eq: { [weak coordinator] in
                    let presets = EqualizerPresetsManager.shared
                    var seen = Set<String>() // a saved preset may reuse a built-in name: list it once
                    let names = (presets.builtInPresets + presets.userPresets).map(\.name).filter { seen.insert($0).inserted }
                    guard let eqView = coordinator?.eqView else { return (false, false, names, nil, nil) }
                    // MacAmp keeps no chosen preset (the sliders may move after it): name the one they match, saved ones first
                    let now = eqView.currentEQPreset()
                    let candidates = presets.userPresets.reversed() + presets.builtInPresets + [EqualizerPresetsManager.flatPreset]
                    let match = candidates.first { preset in
                        zip([preset.preampDb] + preset.bandsDb, [now.preampDb] + now.bandsDb).allSatisfy { abs($0 - $1) < 0.05 }
                    }
                    return (eqView.onToggle.isOn, eqView.autoToggle.isOn, names, match?.name, now)
                },
                // The toggles' onChanged do the rest: turn the EQ on, save the setting, send eq
                setEq: { [weak coordinator] in coordinator?.eqView?.onToggle.isOn = $0 },
                setAuto: { [weak coordinator] in coordinator?.eqView?.autoToggle.isOn = $0 },
                applyPreset: { [weak coordinator] name in
                    let presets = EqualizerPresetsManager.shared
                    // A saved preset wins over a built-in one with the same name
                    guard let eqView = coordinator?.eqView, let preset = (presets.builtInPresets + presets.userPresets).last(where: { $0.name == name }) else { return false }
                    eqView.applyPreset(preset)
                    return true
                })
        ), windows: PluginWindowManager(coordinator: coordinator))
    }

    func optionsChanged() { broadcast { self.optionsEvent() } }
    func balanceChanged() { broadcast { self.balanceEvent() } }
    func eqChanged() {
        let event = eqEvent()
        guard sentEq != event as NSDictionary else { return }
        sentEq = event as NSDictionary
        broadcast { event }
    }

    /// What a plug-in gets at start and on `get` after `track`
    func playerEvents() -> [[String: Any]] { [stateEvent(), volumeEvent(), optionsEvent(), balanceEvent(), eqEvent()] }

    func formatFields(_ track: Track) -> [String: Any] {
        guard let format = actions.player.format(track.url) else { return [:] }
        var fields: [String: Any] = ["channels": format.channels]
        if format.bitrate > 0 { fields["bitrate"] = format.bitrate }
        if format.sampleRate > 0 { fields["sampleRate"] = format.sampleRate }
        return fields
    }

    func receivePlayer(_ name: String, _ command: [String: Any]) -> (code: PluginErrorCode, message: String)? {
        switch name {
        case "play":
            guard let raw = command["index"] else { actions.play(); return nil }
            guard let index = PluginManager.strictInt(raw), index >= 1 else { return (.invalid, "index must be an integer from 1") }
            return actions.player.playIndex(index) ? nil : (.notFound, "no playlist entry \(index)")
        case "options":
            var values: [String: Bool] = [:]
            for key in ["shuffle", "repeat"] where command[key] != nil {
                guard let value = PluginManager.strictBool(command[key]) else { return (.invalid, "\(key) must be true or false") }
                values[key] = value
            }
            guard !values.isEmpty else { return (.invalid, "options needs shuffle or repeat") }
            values["shuffle"].map(actions.player.setShuffle)
            values["repeat"].map(actions.player.setRepeat)
        case "balance":
            guard let value = number(command["value"]), value.isFinite, (-100...100).contains(value) else {
                return (.invalid, "balance must be -100...100")
            }
            actions.player.setBalance(Int(round(value)))
        case "eq":
            let preset = command["preset"]
            guard command["on"] != nil || command["auto"] != nil || preset != nil else { return (.invalid, "eq needs on, auto or preset") }
            var toggles: [String: Bool] = [:]
            for key in ["on", "auto"] where command[key] != nil {
                guard let value = PluginManager.strictBool(command[key]) else { return (.invalid, "\(key) must be true or false") }
                toggles[key] = value
            }
            toggles["on"].map(actions.player.setEq)
            toggles["auto"].map(actions.player.setAuto)
            if let preset {
                guard let name = preset as? String, !name.isEmpty else { return (.invalid, "preset must be a preset name") }
                guard actions.player.applyPreset(name) else { return (.notFound, "no EQ preset \(name)") }
            }
        default:
            return (.unknownCommand, "unknown command \(name)")
        }
        return nil
    }

    private func optionsEvent() -> [String: Any] {
        let options = actions.player.options()
        return ["event": "options", "shuffle": options.shuffle, "repeat": options.repeating]
    }

    private func balanceEvent() -> [String: Any] { ["event": "balance", "value": actions.player.balance()] }

    private func eqEvent() -> [String: Any] {
        let eq = actions.player.eq()
        var event: [String: Any] = ["event": "eq", "on": eq.on, "auto": eq.auto, "presets": eq.presets]
        event["preset"] = eq.preset
        if let levels = eq.levels {
            // Tenths of a dB: enough to draw, and a drag repeats fewer identical events
            let tenths = { (db: Float) in (Double(db) * 10).rounded() / 10 }
            event["preamp"] = tenths(levels.preampDb)
            event["bands"] = levels.bandsDb.map(tenths)
        }
        return event
    }
}
