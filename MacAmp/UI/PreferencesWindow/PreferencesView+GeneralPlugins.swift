import SwiftUI

extension PreferencesView {
    private enum GeneralRow {
        case hotkeys, albumArt, lastFM
        case general(PluginManager.General)

        var title: String {
            switch self {
            case .hotkeys: "MacAmp Global Hotkeys \(AppConstants.App.version) [gen_hotkeys]"
            case .albumArt: "MacAmp Album Art \(AppConstants.App.version) [gen_albumart]"
            case .lastFM: "MacAmp Last.fm Scrobbler \(AppConstants.App.version) [gen_audioscrobbler]"
            case .general(let plugin): plugin.title
            }
        }

        var configureTitle: String {
            switch self {
            case .hotkeys: "Global Hotkeys Configuration"
            case .albumArt: "Album Art Configuration"
            case .lastFM: "Last.fm Scrobbler Configuration"
            case .general(let plugin): "\(plugin.title) Configuration"
            }
        }

        var config: PluginConfig {
            switch self {
            case .hotkeys: .hotkeys
            case .albumArt: .albumArt
            case .lastFM: .lastFM
            case .general(let plugin): .general(plugin.id)
            }
        }

        var about: (name: String, text: String)? {
            switch self {
            case .general(let plugin):
                let version = plugin.version.isEmpty ? "Unknown" : plugin.version
                let network = plugin.usesNetwork ? "Yes" : "No"
                let requiresLine = plugin.requires.isEmpty ? "" : "\nRequires: \(plugin.requires.joined(separator: ", "))"
                let compatLine = plugin.incompatibilityReason.map { "\nNeeds a newer MacAmp: \($0)" } ?? ""
                return (plugin.title, "Version: \(version)\nNetwork access: \(network)\(requiresLine)\(compatLine)\n\nPackage: \(plugin.bundle.path)")
            default: return nil
            }
        }
    }

    private var generalRows: [GeneralRow] {
        [.hotkeys, .albumArt, .lastFM]
            + PluginManager.general.map(GeneralRow.general)
    }

    var generalSection: some View {
        let rows = generalRows
        let index = min(generalPlugin, rows.count - 1)
        let selected = rows[index]
        return Win32GroupBox("General purpose plug-ins (loaded at startup)") {
            VStack(alignment: .leading, spacing: 4) {
                PluginListBox(rows: rows.map(\.title), selection: $generalPlugin, height: nil)
                pluginButtons {
                    Win32Button("Configure") {
                        showConfigure(selected.config, title: selected.configureTitle)
                    }
                    if let about = selected.about {
                        Win32Button("About") { showAbout(about.name, about.text) }
                    }
                }
            }
            .frame(height: Self.fullPageHeight)
        }
    }

    /// Album Art: off by default; on, it adds "Album Art" to the main menu
    var albumArtSection: some View {
        Win32GroupBox("Album Art") {
            VStack(alignment: .leading, spacing: 4) {
                Win32Checkbox("Enable Album Art (adds Album Art to the main menu)", isOn: Binding(
                    get: { PersistenceManager.shared.state.albumArtEnabled },
                    set: { enabled in
                        viewModel.objectWillChange.send()
                        PlayerCoordinator.shared.setAlbumArtEnabled(enabled)
                    }))
                note("A window with the playing track's cover, docked like the others: the picture in the file's tags, else folder.jpg / cover.jpg beside it; for Subsonic tracks the server's cover.")
            }
        }
    }

    func generalPluginSection(_ id: String) -> some View {
        let plugin = PluginManager.general.first { $0.id == id }
        return Win32GroupBox("General Purpose") {
            if let plugin {
                let host = PlayerCoordinator.shared.generalPlugins
                let enabled = host.isEnabled(plugin)
                VStack(alignment: .leading, spacing: 6) {
                    Win32Checkbox("Enable \(plugin.title)", isOn: Binding(
                        get: { host.isEnabled(plugin) },
                        set: { value in
                            viewModel.objectWillChange.send()
                            host.setEnabled(plugin, value)
                        }))
                        .disabled(!plugin.isCompatible)
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(plugin.settings, id: \.key) { setting in
                            generalSetting(setting, plugin: plugin)
                        }
                    }
                    .disabled(!enabled)
                    HStack(spacing: 6) {
                        Text("Status: \(host.status(for: plugin))")
                            .font(.system(size: 10))
                            .foregroundColor(Win32Colors.secondaryText)
                        Spacer()
                        Win32Button("Show Log", width: 72, height: 20) {
                            NSWorkspace.shared.open(host.log.fileURL(for: plugin.id))
                        }
                        .disabled(!host.log.hasLog(for: plugin.id))
                    }
                }
            } else {
                note("The plug-in is no longer installed.")
            }
        }
    }

    @ViewBuilder
    private func generalSetting(_ setting: PluginManager.GeneralSetting, plugin: PluginManager.General) -> some View {
        let host = PlayerCoordinator.shared.generalPlugins
        switch setting.kind {
        case .checkbox:
            Win32Checkbox(setting.title, isOn: Binding(
                get: {
                    guard case .bool(let value) = host.settings(for: plugin)[setting.key] else { return false }
                    return value
                },
                set: { value in
                    viewModel.objectWillChange.send()
                    host.setSetting(.bool(value), key: setting.key, plugin: plugin)
                }))
        case .text:
            HStack(spacing: 6) {
                Text(setting.title).font(.system(size: 11)).foregroundColor(Win32Colors.text)
                Win32TextField(text: Binding(
                    get: {
                        guard case .string(let value) = host.settings(for: plugin)[setting.key] else { return "" }
                        return value
                    },
                    set: { value in
                        viewModel.objectWillChange.send()
                        host.setSetting(.string(value), key: setting.key, plugin: plugin)
                    }))
            }
        case .choice:
            HStack(spacing: 6) {
                Text(setting.title).font(.system(size: 11)).foregroundColor(Win32Colors.text)
                Win32ComboBox(selection: Binding(
                    get: {
                        guard case .string(let value) = host.settings(for: plugin)[setting.key] else { return "" }
                        return value
                    },
                    set: { value in
                        viewModel.objectWillChange.send()
                        host.setSetting(.string(value), key: setting.key, plugin: plugin)
                    }), options: setting.choices.map { (value: $0, title: $0) }, width: 190)
                Spacer()
            }
        case .number:
            HStack(spacing: 6) {
                Text(setting.title).font(.system(size: 11)).foregroundColor(Win32Colors.text)
                Win32NumberField(value: Binding(
                    get: {
                        guard case .int(let value) = host.settings(for: plugin)[setting.key] else {
                            return setting.range?.lowerBound ?? 0
                        }
                        return value
                    },
                    set: { value in
                        viewModel.objectWillChange.send()
                        host.setSetting(.int(value), key: setting.key, plugin: plugin)
                    }), range: setting.range ?? 0...Int.max, width: 32)
                Spacer()
            }
        }
    }

}
