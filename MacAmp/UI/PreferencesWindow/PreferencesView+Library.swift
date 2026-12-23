import SwiftUI
import AppKit

extension PreferencesView {
    // MARK: - CD Ripping (Library ▸ Devices ▸ CD ▸ Extract)
    var cdRippingSection: some View {
        let state = PersistenceManager.shared.state
        return VStack(alignment: .leading, spacing: 5) {
            Win32GroupBox("Output File") {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("Folder:").font(.system(size: 11)).foregroundColor(Win32Colors.text)
                        Text(state.cdRipFolder.path)
                            .font(.system(size: 11))
                            .foregroundColor(Win32Colors.text)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.horizontal, 4)
                            .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
                            .background(Color.white)
                            .win32Sunken()
                        Win32Button("Browse...", width: 76) {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false
                            panel.canChooseDirectories = true
                            panel.canCreateDirectories = true
                            panel.directoryURL = state.cdRipFolder
                            if panel.runModal() == .OK, let url = panel.url {
                                viewModel.objectWillChange.send()
                                PersistenceManager.shared.state.cdRipFolder = url
                                PersistenceManager.shared.scheduleSave()
                            }
                        }
                    }
                    HStack(spacing: 6) {
                        Text("Naming:").font(.system(size: 11)).foregroundColor(Win32Colors.text)
                        Win32TextField(text: Binding(
                            get: { PersistenceManager.shared.state.cdRipTemplate },
                            set: { value in
                                viewModel.objectWillChange.send()
                                PersistenceManager.shared.state.cdRipTemplate = value
                                PersistenceManager.shared.scheduleSave()
                            }))
                    }
                    note("<Artist> <Album> <Title> <Year> <#> (track number); / makes a folder.")
                }
            }
            Win32GroupBox("Encoder") {
              VStack(alignment: .leading, spacing: 4) {
                // Labels never wrap; the format box takes what's left of the row, the bitrate box keeps its size
                HStack(spacing: 6) {
                    Text("Format:").font(.system(size: 11)).foregroundColor(Win32Colors.text).fixedSize()
                    Win32ComboBox(selection: Binding(
                        get: { PersistenceManager.shared.state.cdRipFormat },
                        set: { format in
                            viewModel.objectWillChange.send()
                            PersistenceManager.shared.state.cdRipFormat = format
                            PersistenceManager.shared.scheduleSave()
                        }), options: DiskWriterFormat.available.map { (value: $0, title: $0.title) })
                        if state.cdRipFormat.hasBitrate {
                        Text("Bitrate:").font(.system(size: 11)).foregroundColor(Win32Colors.text).fixedSize()
                        Win32ComboBox(selection: Binding(
                            get: { PersistenceManager.shared.state.cdRipAACKbps },
                            set: { setLibrary(\.cdRipAACKbps, $0) }), options: DiskWriterFormat.aacBitrates.map { (value: $0, title: "\($0) kbps") }, width: 90)
                    }
                }
                if !DiskWriterFormat.available.contains(.ogg) {
                    note("Ogg Vorbis and MP3: install the FFmpeg plug-in (Plug-ins ▸ Input ▸ Get plug-ins).")
                }
              }
            }
            Win32GroupBox("Tags / Library") {
                VStack(alignment: .leading, spacing: 4) {
                    Win32Checkbox("Write tags (all but WAV / AIFF), with the comment \"Extracted by MacAmp\"", isOn: setting(\.cdRipWriteTags))
                    Win32Checkbox("Add ripped files to the Media Library", isOn: setting(\.cdRipAddToLibrary))
                    note("Track names come from MusicBrainz (CDDB is gone). To rip: Media Library (⌥L) ▸ Devices ▸ CD ▸ Extract; playing a CD doesn't rip it.")
                }
            }
            Win32GroupBox("Playlist") {
                VStack(alignment: .leading, spacing: 4) {
                    note("(Playlists will only be generated when an entire CD is extracted)")
                    Win32Checkbox("Generate M3U playlist of extracted tracks", isOn: setting(\.cdRipM3U))
                    Win32Checkbox("Use extended M3U playlist format", isOn: setting(\.cdRipExtendedM3U))
                        .padding(.leading, 16)
                        .disabled(!state.cdRipM3U)
                    Win32Checkbox("Generate PLS playlist of extracted tracks", isOn: setting(\.cdRipPLS))
                    HStack(spacing: 6) {
                        Text("Filename format:").font(.system(size: 11)).foregroundColor(Win32Colors.text).fixedSize()
                        Win32TextField(text: Binding(
                            get: { PersistenceManager.shared.state.cdRipPlaylistTemplate },
                            set: { setLibrary(\.cdRipPlaylistTemplate, $0) }))
                    }
                    Win32Checkbox("Create playlist of extracted tracks in library", isOn: setting(\.cdRipLibraryPlaylist))
                }
            }
        }
    }
    
    // MARK: - Media Library (Library ▸ Library preferences...)
    var librarySection: some View {
        Win32TabView(tabs: LibraryPrefsTab.allCases, selectedTab: $libraryTab) {
            switch libraryTab {
            case .general: libraryGeneralTab
            case .radio: libraryRadioTab
            case .subsonic:
                // The group keeps its own height at the top of the tab
                VStack(spacing: 0) { SubsonicPrefsGroup().fixedSize(horizontal: false, vertical: true); Spacer(minLength: 0) }.padding(8)
            case .mediaServers:
                VStack(spacing: 0) { MediaServersPrefsGroup().fixedSize(horizontal: false, vertical: true); Spacer(minLength: 0) }.padding(8)
            }
        }
    }

    private var libraryGeneralTab: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Action on doubleclick/enter:").font(.system(size: 11)).foregroundColor(Win32Colors.text).fixedSize()
                Win32RadioButton("Play", isSelected: !PersistenceManager.shared.state.libraryDoubleClickEnqueues) { setLibrary(\.libraryDoubleClickEnqueues, false) }
                    .fixedSize()
                Win32RadioButton("Enqueue", isSelected: PersistenceManager.shared.state.libraryDoubleClickEnqueues) { setLibrary(\.libraryDoubleClickEnqueues, true) }
                    .fixedSize()
                Spacer(minLength: 0)
            }
            HStack(alignment: .top, spacing: 8) {
                Text("Column resizing:").font(.system(size: 11)).foregroundColor(Win32Colors.text).fixedSize()
                VStack(alignment: .leading, spacing: 4) {
                    ForEach([("Normal", 0), ("Selected column only", 1), ("Proportional", 2)], id: \.1) { title, mode in
                        Win32RadioButton(title, isSelected: PersistenceManager.shared.state.libraryColumnResizing == mode) { setLibrary(\.libraryColumnResizing, mode) }
                    }
                }
            }
            Win32Checkbox("Remember search filters", isOn: setting(\.libraryRememberSearch))
            Win32Checkbox("Play entire playlist on playlist item doubleclick", isOn: setting(\.libraryPlayWholePlaylist))
            Win32Checkbox("Play entire query on single query item doubleclick", isOn: setting(\.libraryPlayWholeQuery))
            Win32Checkbox("Open library on main window lightning bolt click", isOn: setting(\.libraryOnLightningBolt))
            Win32Checkbox("Open library to Video view on video/TV button click", isOn: setting(\.libraryTVButtonOpensVideo))
            // MacAmp's own (principle: new things in their own group at the bottom)
            LibraryFoldersPrefsGroup(rescanOnStart: setting(\.libraryRescanOnStart))
            Win32GroupBox("Display") {
                Win32Checkbox("Use Playlist font size in the Library", isOn: setting(\.libraryUsesPlaylistFontSize) { _ in
                    NotificationCenter.default.post(name: AppConstants.Library.fontSizeDidChange, object: nil)
                })
                .accessibilityValue(Text(PersistenceManager.shared.state.libraryUsesPlaylistFontSize ? "On" : "Off"))
            }
        }
        .padding(8)
    }

    private var libraryRadioTab: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Max. streams to fetch:").font(.system(size: 11)).foregroundColor(Win32Colors.text)
                Win32NumberField(value: Binding(
                    get: { PersistenceManager.shared.state.libraryMaxStreams },
                    set: { setLibrary(\.libraryMaxStreams, $0.clamped(to: AppState.libraryMaxStreamsRange)) }),
                    range: AppState.libraryMaxStreamsRange, width: 50)
            }
            HStack(alignment: .top, spacing: 8) {
                Text("Automatic refresh frequency:").font(.system(size: 11)).foregroundColor(Win32Colors.text)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach([("Hourly", 1), ("Daily", 24), ("Weekly", 168), ("Never", 0)], id: \.1) { title, hours in
                        Win32RadioButton(title, isSelected: PersistenceManager.shared.state.radioRefreshHours == hours) { setLibrary(\.radioRefreshHours, hours) }
                    }
                }
            }
            note("Stations are cached locally in SQLite (the SHOUTcast directory 2.95 used is gone).")
            Win32GroupBox("Radio sources & languages") {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 16) {
                        Win32Checkbox("Radio Browser", isOn: setting(\.radioEnableRadioBrowser)).fixedSize()
                        Win32Checkbox("SomaFM", isOn: setting(\.radioEnableSomaFM)).fixedSize()
                        Win32Checkbox("Icecast", isOn: setting(\.radioEnableIcecast)).fixedSize()
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 6) {
                        Text("Custom M3U/PLS URL:").font(.system(size: 11)).foregroundColor(Win32Colors.text).fixedSize()
                        Win32TextField("https://example.com/radio.m3u", text: setting(\.radioCustomURL))
                    }
                    HStack(spacing: 6) {
                        Text("Preferred languages:").font(.system(size: 11)).foregroundColor(Win32Colors.text).fixedSize()
                        Win32TextField("e.g. russian, english", text: setting(\.radioPreferredLanguages))
                    }
                    note("Comma-separated; Internet Radio then lists only stations in these languages (empty: all). Icecast reports none: it's guessed from the station's name.")
                }
            }
        }
        .padding(8)
    }

    func setLibrary<V>(_ keyPath: WritableKeyPath<AppState, V>, _ value: V) {
        viewModel.objectWillChange.send()
        PersistenceManager.shared.state[keyPath: keyPath] = value
        PersistenceManager.shared.scheduleSave()
    }
}

/// Options ▸ Library tabs (2.95)
enum LibraryPrefsTab: String, CaseIterable { case general = "General", radio = "Internet Radio", subsonic = "Subsonic", mediaServers = "Media Servers" }


/// Media Library ▸ Subsonic (MacAmp's own group): home music servers, each shown as a Library section.
/// Add and Update check the server first and only then save; the password is stored encrypted for this Mac.
struct SubsonicPrefsGroup: View {
    @ObservedObject private var library = SubsonicLibrary.shared
    @State private var selection = -1
    @State private var server = ""
    @State private var user = ""
    @State private var password = ""
    @State private var name = ""
    @State private var status = ""
    @State private var busy = false

    private var selected: SubsonicServer? { library.servers.indices.contains(selection) ? library.servers[selection] : nil }
    private var isFilled: Bool { ![server, user].contains { $0.trimmingCharacters(in: .whitespaces).isEmpty } }

    var body: some View {
        Win32GroupBox("Subsonic servers (Navidrome, Gonic, Airsonic...)") {
            VStack(alignment: .leading, spacing: 4) {
                PluginListBox(rows: library.servers.map { server in server.name.map { "\($0)  (\(server.user)@\(server.host))" } ?? "\(server.host)  (\(server.user))" },
                              selection: Binding(get: { selection }, set: { select($0); status = "" }), height: AppConstants.Library.foldersListHeight)
                    .frame(maxWidth: .infinity)
                field("Server:", Win32TextField("http://localhost:4533", text: $server))
                    .onChange(of: server) { _, text in
                        // A pasted login link: user and password go to their boxes, the address keeps the server only
                        guard let found = Subsonic.credentials(in: text) else { return }
                        user = found.user
                        password = found.password
                        server = Subsonic.normalized(text)
                    }
                HStack(spacing: 6) {
                    field("User:", Win32TextField(text: $user))
                    Text("Password:").font(.system(size: 11)).foregroundColor(Win32Colors.text).fixedSize()
                    Win32TextField(text: $password, secure: true)
                }
                field("Name:", Win32TextField("optional, shown in the Library", text: $name))
                HStack(spacing: 6) {
                    Win32Button("Add", width: nil) { connect(replacing: nil) }
                        .disabled(busy || !isFilled)
                    Win32Button("Update", width: nil) { connect(replacing: selected) }
                        .disabled(busy || !isFilled || selected == nil)
                    Win32Button("Remove", width: nil) { remove() }
                        .disabled(busy || selected == nil)
                    Text(status).font(.system(size: 10)).foregroundColor(Win32Colors.text).lineLimit(2)
                    Spacer(minLength: 0)
                }
                Text("Your own music servers. Library shows a section for each; tracks are read from the server as they play, and passwords are stored encrypted for this Mac. Update keeps the server's tracks in your playlists when its address changes.")
                    .font(.system(size: 10)).foregroundColor(Win32Colors.secondaryText).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { select(library.servers.isEmpty ? -1 : 0) }
    }

    private func field(_ label: String, _ box: Win32TextField) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 11)).foregroundColor(Win32Colors.text).frame(width: 44, alignment: .leading)
            box
        }
    }

    private func select(_ index: Int) {
        selection = index
        server = selected?.address ?? ""
        user = selected?.user ?? ""
        password = selected.flatMap { Subsonic.savedPassword(server: $0.address, user: $0.user) } ?? ""
        name = selected?.name ?? ""
    }

    private func connect(replacing old: SubsonicServer?) {
        let (address, login, secret, title) = (server, user, password, name)
        busy = true
        status = "Connecting..."
        Task { @MainActor in
            defer { busy = false }
            do {
                try await Subsonic.ping(server: address, user: login, password: secret)
                let id = try library.save(address: address, user: login, password: secret, name: title, id: old?.id)
                select(library.servers.firstIndex { $0.id == id } ?? -1)
                status = "Connected: open the Library"
            } catch {
                status = "[Error] \(error.localizedDescription)"
            }
        }
    }

    private func remove() {
        guard let selected else { return }
        library.remove(selected)
        select(-1)
        status = "Removed"
    }
}

/// Library ▸ General ▸ Library folders (MacAmp's own group, Winamp 5's watch folders): the folders, watched while MacAmp runs
struct LibraryFoldersPrefsGroup: View {
    let rescanOnStart: Binding<Bool>
    @ObservedObject private var library = MediaLibrary.shared
    @State private var selection = -1

    var body: some View {
        Win32GroupBox("Library folders") {
            VStack(alignment: .leading, spacing: 4) {
                PluginListBox(rows: library.folders.map(\.path), selection: $selection, height: AppConstants.Library.foldersListHeight)
                    .frame(maxWidth: .infinity)
                HStack(spacing: 6) {
                    Win32Button("Add...", width: nil) { LibraryActions.addDirectory() }
                    Win32Button("Remove", width: nil) {
                        guard library.folders.indices.contains(selection) else { return }
                        library.removeFolder(library.folders[selection])
                        selection = -1
                    }
                    .disabled(!library.folders.indices.contains(selection))
                    Win32Button("Rescan now", width: nil) { Task { await library.rescan() } }
                }
                Win32Checkbox("Rescan library folders at startup", isOn: rescanOnStart)
                Text("Changes in these folders show in the Library while MacAmp runs. Remove takes a folder's tracks out of the Library; the files stay.")
                    .font(.system(size: 10)).foregroundColor(Win32Colors.secondaryText).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Media Library ▸ Media Servers (MacAmp's own group): UPnP / DLNA servers on the local network as a Library section
struct MediaServersPrefsGroup: View {
    @ObservedObject private var upnp = UPnPLibrary.shared

    var body: some View {
        Win32GroupBox("Media servers (UPnP / DLNA)") {
            VStack(alignment: .leading, spacing: 4) {
                Win32Checkbox("Find media servers on the local network", isOn: Binding(get: { upnp.isEnabled }, set: { upnp.setEnabled($0) }))
                Text("Music on a NAS, MiniDLNA, Jellyfin, Plex... Library shows the servers found; tracks play straight from the server, nothing is copied to this Mac.")
                    .font(.system(size: 10)).foregroundColor(Win32Colors.secondaryText).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Plug-ins ▸ General Purpose ▸ Last.fm Scrobbler: off by default; Connect opens Last.fm in the browser to allow MacAmp
struct LastFMPrefsGroup: View {
    @ObservedObject private var scrobbler = Scrobbler.shared

    var body: some View {
        Win32GroupBox("Last.fm Scrobbler") {
            VStack(alignment: .leading, spacing: 4) {
                Win32Checkbox("Enable scrobbling to Last.fm", isOn: Binding(
                    get: { scrobbler.isEnabled }, set: { scrobbler.setEnabled($0) }))
                Text(account)
                    .font(.system(size: 11)).foregroundColor(Win32Colors.text)
                HStack(spacing: 6) {
                    if scrobbler.isConnected {
                        Win32Button("Disconnect", width: nil) { scrobbler.disconnect() }
                    } else {
                        Win32Button("Connect", width: nil) { scrobbler.connect() }
                            .disabled(scrobbler.isConnecting || !LastFM.hasAPIKey)
                    }
                    Text(scrobbler.status).font(.system(size: 10)).foregroundColor(Win32Colors.text).lineLimit(2)
                    Spacer(minLength: 0)
                }
                Text("Tracks you play go to your Last.fm profile once played for half their length or \(Int(AppConstants.LastFM.scrobbleAfterAtMost / 60)) minutes (\(Int(AppConstants.LastFM.shortestScrobbled)) seconds or shorter and radio are skipped). Without network they wait and are sent later.")
                    .font(.system(size: 10)).foregroundColor(Win32Colors.secondaryText).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var account: String {
        guard LastFM.hasAPIKey else { return "This build has no Last.fm API key" }
        guard scrobbler.isConnected else { return "Not connected" }
        let waiting = scrobbler.queuedCount > 0 ? " (\(scrobbler.queuedCount) waiting to be sent)" : ""
        return "Connected as \(scrobbler.user.isEmpty ? "?" : scrobbler.user)" + waiting
    }
}
