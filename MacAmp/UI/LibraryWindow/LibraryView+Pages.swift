import SwiftUI
import AppKit

// MARK: - Devices ▸ CD

struct CDPage: View {
    /// Redraws with the new skin's colours: GenexTheme.current is read in body and is not observable by itself
    @ObservedObject private var skinManager = SkinManager.shared
    let disc: URL
    @State private var cd: AudioCD?
    @State private var selection = Set<String>()
    @State private var order = MediaListOrder()
    @State private var status = ""
    @ObservedObject private var progress = RipProgress.shared

    var body: some View {
        let theme = GenexTheme.current
        let volume = disc.standardizedFileURL.path
        let ripping = AudioCD.ripping.contains(volume)
        let tracks = (cd?.tracks ?? []).map { t -> MediaLibraryItem in
            var item = MediaLibraryItem(url: t.url, title: t.title)
            item.artist = t.artist
            item.trackNumber = t.number
            item.length = t.length
            return item
        }
        let picked = tracks.filter { selection.contains($0.id) }
        VStack(alignment: .leading, spacing: 3) {
            Text(cd.map { $0.album.isEmpty ? disc.lastPathComponent : "\($0.artist) - \($0.album)\($0.year.isEmpty ? "" : " (\($0.year))")" } ?? disc.lastPathComponent)
                .foregroundColor(theme.windowText).lineLimit(1)
            MediaListView(rows: tracks, columns: [("Track #", 50, .trailing, { String($0.trackNumber) }),
                                                  ("Artist", 130, .leading, { $0.artist }),
                                                  ("Title", 220, .leading, { $0.title }),
                                                  (MediaColumn.lengthTitle, 50, .trailing, { PlaylistModel.formatTime($0.length) })],
                          selection: $selection, autosave: "CD", url: { $0.url }, tracks: { $0.map(\.track) },
                          menu: { LibraryActions.itemMenu($0, removable: false) }, order: order) { rows, shift in
                play(rows, enqueue: PersistenceManager.shared.state.libraryDoubleClickEnqueues != shift)
            }
            HStack(spacing: 3) {
                GenexButton("Play CD") { play(tracks, enqueue: false) }
                GenexButton("Enqueue CD") { play(tracks, enqueue: true) }
                GenexButton("Play selected") { play(order(picked), enqueue: false) }.disabled(picked.isEmpty)
                GenexButton("Enqueue selected") { play(order(picked), enqueue: true) }.disabled(picked.isEmpty)
                GenexButton("Extract") {
                    guard let cd else { return }
                    LibraryActions.rip(cd, tracks: (picked.isEmpty ? tracks : picked).map(\.trackNumber))
                }.disabled(ripping)
                GenexButton("Eject CD") { try? NSWorkspace.shared.unmountAndEjectDevice(at: disc) }.disabled(ripping)
                Text(progress.status[volume] ?? status).font(.system(size: 10)).foregroundColor(theme.windowText).lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .task(id: disc) {
            cd = AudioCD(volume: disc)
            status = cd == nil ? "Not an audio CD" : "Looking up MusicBrainz..."
            if cd != nil, let found = await AudioCD.named(volume: disc) {
                cd = found
                status = found.album.isEmpty ? "Disc not found on MusicBrainz" : ""
            }
        }
    }

    private func play(_ items: [MediaLibraryItem], enqueue: Bool) {
        guard let cd else { return }
        LibraryActions.playCD(cd, tracks: items.map { TrackItem(url: $0.url, title: $0.title, artist: $0.artist, duration: $0.length) }, enqueue: enqueue)
    }
}

// MARK: - Internet Radio

struct RadioPage: View {
    /// Genre box entry that lists the stations starred with the context menu
    private static let favoritesGenre = "\u{1}favorites"

    /// Redraws with the new skin's colours: GenexTheme.current is read in body and is not observable by itself
    @ObservedObject private var skinManager = SkinManager.shared
    @State private var stations: [RadioStation] = []
    @State private var genres: [String] = []
    @State private var favorites: Set<String> = []
    @State private var search = ""
    @State private var genre = ""
    @State private var bandwidth = RadioDirectory.Bandwidth.any
    @State private var selection = Set<String>()
    @State private var order = MediaListOrder()
    @State private var status = ""
    @State private var syncing = false

    var body: some View {
        let theme = GenexTheme.current
        let picked = stations.filter { selection.contains($0.id) }
        VStack(spacing: 3) {
            HStack(spacing: 4) {
                SearchBar(text: $search)
                Text("Bandwidth:").foregroundColor(theme.windowText)
                Win32ComboBox(selection: $bandwidth, options: RadioDirectory.Bandwidth.allCases.map { ($0, $0.rawValue) }, width: 90)
                Text("Genre:").foregroundColor(theme.windowText)
                Win32ComboBox(selection: $genre, options: [("", ""), (Self.favoritesGenre, "Favorites")] + genres.map { ($0, $0) }, width: 110)
            }
            MediaListView(rows: stations, columns: [("Name", 200, .leading, { $0.name }), ("Genre", 90, .leading, { $0.genre }),
                                                     ("Now playing", 110, .leading, { _ in "" }),
                                                     ("Listeners", 60, .trailing, { String($0.clickcount) }),
                                                     ("Bitrate (kbps)", 80, .trailing, { $0.bitrate > 0 ? String($0.bitrate) : "" })],
                          selection: $selection, autosave: "InternetRadio", url: { $0.streamURL },
                          tracks: LibraryActions.stationTracks, menu: { stationMenu($0) }, order: order) { rows, shift in
                LibraryActions.playStations(rows, enqueue: PersistenceManager.shared.state.libraryDoubleClickEnqueues != shift)
            }
            HStack(spacing: 3) {
                GenexButton("Play", width: 46) { LibraryActions.playStations(order(picked), enqueue: false) }.disabled(picked.isEmpty)
                GenexButton("Enqueue", width: 56) { LibraryActions.playStations(order(picked), enqueue: true) }.disabled(picked.isEmpty)
                GenexButton("Refresh", width: 56) { sync(force: true) }.disabled(syncing)
                Text(status).font(.system(size: 10)).foregroundColor(theme.windowText).lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .onAppear {
            favorites = LibraryDatabase.shared.favoriteKeys()
            reloadLocal()
            sync(force: false)
        }
        .onChange(of: search) { _, _ in reloadLocal() }
        .onChange(of: genre) { _, _ in reloadLocal() }
        .onChange(of: bandwidth) { _, _ in reloadLocal() }
    }

    /// Filters the local copy (Preferences ▸ Library ▸ Internet Radio: sources and preferred languages)
    private func reloadLocal() {
        let state = PersistenceManager.shared.state
        let providers = RadioProviders.enabledProviders(state: state).map(\.rawValue)
        let favoritesOnly = genre == Self.favoritesGenre
        genres = LibraryDatabase.shared.radioGenres(providers: providers)
        stations = LibraryDatabase.shared.queryStations(
            search: search, providers: favoritesOnly ? nil : providers, favoritesOnly: favoritesOnly,
            genre: favoritesOnly ? "" : genre, languages: RadioProviders.parsePreferredLanguages(state.radioPreferredLanguages),
            bandwidth: bandwidth)
        if !syncing {
            status = providers.isEmpty && !favoritesOnly ? "No sources: Preferences ▸ Library ▸ Internet Radio" : "\(stations.count) stations"
        }
    }

    private func stationMenu(_ rows: [RadioStation]) -> NSMenu? {
        guard !rows.isEmpty else { return nil }
        let menu = NSMenu()
        func add(_ title: String, _ action: @escaping () -> Void) { menu.addItem(Win32ClosureMenuItem(title: title, handler: action)) }
        add("Play selection\tEnter") { LibraryActions.playStations(rows, enqueue: false) }
        add("Enqueue selection\t⇧Enter") { LibraryActions.playStations(rows, enqueue: true) }
        menu.addItem(.separator())
        let starred = rows.allSatisfy { favorites.contains($0.id) }
        add(starred ? "Remove from favorites" : "Add to favorites") {
            for s in rows { LibraryDatabase.shared.setFavorite(providerId: s.providerId, stationId: s.stationuuid, isFavorite: !starred) }
            favorites = LibraryDatabase.shared.favoriteKeys()
            reloadLocal()
        }
        return menu
    }

    /// Fetches the sources whose copy is older than the refresh frequency allows (Refresh: all of them), then filters it
    private func sync(force: Bool) {
        let state = PersistenceManager.shared.state
        syncing = true
        if force || stations.isEmpty { status = "Loading stations..." }
        Task { @MainActor in
            let summary = await RadioProviders.sync(providers: RadioProviders.enabledProviders(state: state), customURL: state.radioCustomURL,
                                                    limit: state.libraryMaxStreams, maxAgeHours: state.radioRefreshHours, force: force)
            syncing = false
            reloadLocal()
            // Offline: the old list stays and the error shows, as 2.95's "[Error] resolving hostname"
            if let error = summary.errors.sorted(by: { $0.key.title < $1.key.title }).first {
                status = stations.isEmpty ? "[Error] \(error.value)" : "\(stations.count) stations ([Error] \(error.key.title): \(error.value))"
            }
        }
    }
}

// MARK: - Media Servers

/// Library ▸ Media Servers ▸ a server: its folders as the server lays them out, over the tracks of the open folder.
/// A folder is fetched when opened, never the whole server.
struct MediaServerPage: View {
    /// Redraws with the new skin's colours: GenexTheme.current is read in body and is not observable by itself
    @ObservedObject private var skinManager = SkinManager.shared
    let server: UPnPServer
    /// Folders opened from the root: (object id, title)
    @State private var path: [(id: String, title: String)] = []
    @State private var entries: [UPnPEntry] = []
    @State private var selection = Set<String>()
    @State private var status = ""
    static let upRow = UPnPEntry(id: "..", title: "..", isFolder: true)

    var body: some View {
        let theme = GenexTheme.current
        let folders = (path.isEmpty ? [] : [Self.upRow]) + entries.filter(\.isFolder)
        let tracks = entries.filter { !$0.isFolder }
        VStack(spacing: 3) {
            HStack(spacing: 4) {
                Text(([server.name] + path.map(\.title)).joined(separator: " / "))
                    .foregroundColor(theme.windowText).lineLimit(1).truncationMode(.head)
                Spacer(minLength: 4)
                Text(status).font(.system(size: 10)).foregroundColor(theme.windowText).lineLimit(1)
            }
            if !folders.isEmpty {
                MediaListView(rows: folders, columns: [("Folder", 300, .leading, { $0.title })], selection: $selection, autosave: "MediaServerFolders", pinsFirstRow: !path.isEmpty, fitsRows: !tracks.isEmpty) { rows, _ in
                    guard let row = rows.first else { return }
                    if row.id == Self.upRow.id { _ = path.popLast() } else { path.append((row.id, row.title)) }
                }
            }
            if !tracks.isEmpty { MediaListPage(items: tracks.map(\.libraryItem), searchable: false) }
            if folders.isEmpty && tracks.isEmpty { Spacer() }
        }
        .task(id: path.last?.id ?? "0") { await load() }
    }

    private func load() async {
        let folder = path.last?.id ?? "0"
        entries = []
        selection = []
        status = "Loading..."
        do {
            let found = try await UPnP.browse(server, folder: folder)
            guard folder == (path.last?.id ?? "0") else { return }
            entries = found
            status = ""
        } catch is CancellationError {
        } catch {
            status = "[Error] \(error.localizedDescription)"
        }
    }
}
