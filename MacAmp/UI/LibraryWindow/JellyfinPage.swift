import AppKit
import SwiftUI

/// Jellyfin's remote pages share the Library's skinned track list and queue actions.
struct JellyfinPage: View {
    let node: LibraryNode
    @ObservedObject private var library = JellyfinLibrary.shared
    @ObservedObject private var skinManager = SkinManager.shared
    @State private var request = 0
    @State private var lastRequest = 0
    @State private var loading = true
    @State private var status = ""

    var body: some View {
        VStack(spacing: 3) {
            if node != .jellyfinMusic && node != .jellyfin { toolbar }
            content
            let notice = !status.isEmpty && !loading ? status : library.notice
            if !notice.isEmpty {
                Text(notice)
                    .font(.system(size: 10))
                    .foregroundColor(GenexTheme.current.windowText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("JellyfinStatus")
            }
        }
        .padding(.horizontal, 3)
        .task(id: [request, node == .jellyfinMusic || node == .jellyfinRecent ? 0 : library.editRevision]) {
            await load()
        }
        .task(id: library.editRevision) {
            if node != .jellyfinPlaylists { try? await library.loadPlaylists() }
        }
    }

    private var title: String {
        switch node {
        case .jellyfinPlaylists: "Jellyfin Playlists"
        case .jellyfinPlaylist(let id): library.playlists?.first { $0.id == id }?.Name ?? "Jellyfin Playlist"
        case .jellyfinFavorites: "Favorites"
        case .jellyfinRecent: "Recently Added"
        default: "Jellyfin"
        }
    }

    private var toolbar: some View {
        HStack(spacing: 4) {
            Text(title).font(.system(size: 11)).foregroundColor(GenexTheme.current.windowText).lineLimit(1)
            Spacer(minLength: 2)
            if node == .jellyfinPlaylists {
                GenexButton("New Playlist…") { Self.create(tracks: []) }.disabled(library.isEditing || loading)
                GenexButton("Save Current Queue…") { Self.saveQueue() }.disabled(library.isEditing || loading)
            }
            GenexButton("Refresh", action: refresh).disabled(loading || library.isEditing)
        }
    }

    @ViewBuilder private var content: some View {
        switch node {
        case .jellyfinMusic:
            if let tracks = library.tracks, !tracks.isEmpty {
                ArtistAlbumPage(items: tracks, refresh: refresh, makeMenu: { Self.songMenu($0) })
            } else {
                InfoPage(text: message(whenEmpty: "No music found for this user."),
                         buttons: loading ? [] : [("Refresh", refresh)])
            }
        case .jellyfin:
            InfoPage(text: "Browse music, playlists and favorites from your Jellyfin library.", buttons: [])
        case .jellyfinPlaylists:
            InfoPage(text: message(whenEmpty: (library.playlists ?? []).isEmpty ? "No Jellyfin playlists found." : "Select a Jellyfin playlist to view its tracks."), buttons: [])
        case .jellyfinPlaylist(let id):
            let rows = library.playlistSongs(id)
            if let entries = library.entries[id], !rows.isEmpty {
                MediaListPage(items: rows, searchable: false, listName: "JellyfinPlaylist", preservesOrder: true,
                              makeMenu: { playlistMenu($0, id: id, entries: entries, rows: rows) },
                              onMove: library.editable[id] == true && !library.isEditing && !loading ? { source, target, after in
                                  move(source, target, after: after, id: id, entries: entries)
                              } : nil)
            } else {
                InfoPage(text: message(whenEmpty: "This playlist has no playable songs."), buttons: [])
            }
        case .jellyfinFavorites:
            showSongs(library.favorites ?? [], whenEmpty: "No favorite songs on Jellyfin.", ordered: false)
        case .jellyfinRecent:
            showSongs(library.recent ?? [], whenEmpty: "No recently added songs on Jellyfin.", ordered: true)
        default:
            EmptyView()
        }
    }

    @ViewBuilder private func showSongs(_ songs: [MediaLibraryItem], whenEmpty: String, ordered: Bool) -> some View {
        if songs.isEmpty {
            InfoPage(text: message(whenEmpty: whenEmpty), buttons: [])
        } else {
            MediaListPage(items: songs, searchable: false, listName: ordered ? "JellyfinRecent" : "JellyfinFavorites",
                          preservesOrder: ordered, makeMenu: { Self.songMenu($0) })
        }
    }

    private func message(whenEmpty: String) -> String {
        if !status.isEmpty { return status }
        return loading ? "Loading from Jellyfin…" : whenEmpty
    }

    private func refresh() {
        library.clearNotice()
        request += 1
    }

    private func load() async {
        let refresh = request != lastRequest
        lastRequest = request
        loading = true
        status = ""
        defer { if !Task.isCancelled { loading = false } }
        do {
            switch node {
            case .jellyfinMusic:
                if refresh || library.tracks == nil {
                    let client = try await library.client()
                    let songs = try await client.songs { count in status = "Loading music… \(count) tracks" }
                    try Task.checkCancellation()
                    if library.account == client.account { library.tracks = songs }
                }
            case .jellyfinPlaylists: try await library.loadPlaylists(refresh: refresh)
            case .jellyfinPlaylist(let id): try await library.loadPlaylist(id, refresh: refresh)
            case .jellyfinFavorites: try await library.loadFavorites(refresh: refresh)
            case .jellyfinRecent: try await library.loadRecent(refresh: refresh)
            default: break
            }
            if !Task.isCancelled { status = "" }
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { status = error.localizedDescription }
        }
    }

    private func playlistMenu(_ picked: [MediaLibraryItem], id: String, entries: [JellyfinPlaylistEntry],
                              rows: [MediaLibraryItem]) -> NSMenu? {
        guard let menu = Self.songMenu(picked), library.editable[id] == true, !library.isEditing, !loading else {
            return Self.songMenu(picked)
        }
        let positions = picked.compactMap(\.playlistPosition)
        guard positions.count == picked.count,
              positions.allSatisfy({ JellyfinPlaylistEntry.editableID(at: $0, in: entries) != nil }) else { return menu }
        menu.addItem(.separator())
        if picked.count == 1, let source = picked.first, let index = rows.firstIndex(where: { $0.id == source.id }) {
            if index > 0 {
                menu.addItem(Win32ClosureMenuItem(title: "Move Up on Jellyfin") {
                    _ = move(source, rows[index - 1], after: false, id: id, entries: entries)
                })
            }
            if index + 1 < rows.count {
                menu.addItem(Win32ClosureMenuItem(title: "Move Down on Jellyfin") {
                    _ = move(source, rows[index + 1], after: true, id: id, entries: entries)
                })
            }
        }
        menu.addItem(Win32ClosureMenuItem(title: "Remove from Jellyfin Playlist…") {
            guard let account = library.account,
                  Win32Dialog.confirm(title: "Remove from Jellyfin Playlist",
                                      message: "Remove \(positions.count) selected playlist \(positions.count == 1 ? "entry" : "entries")?",
                                      confirmTitle: "Remove"),
                  library.account == account else { return }
            library.editPlaylist(id, entries: entries, change: .remove(positions))
        })
        return menu
    }

    private func move(_ source: MediaLibraryItem, _ target: MediaLibraryItem, after: Bool, id: String,
                      entries: [JellyfinPlaylistEntry]) -> Bool {
        guard !library.isEditing, library.editable[id] == true, let from = source.playlistPosition, let to = target.playlistPosition else { return false }
        guard JellyfinPlaylistEntry.editableID(at: from, in: entries) != nil else {
            Win32Dialog.inform(title: "Move Playlist Entry", message: "Jellyfin did not give this entry a distinct ID.")
            return false
        }
        let destination = JellyfinPlaylistEntry.destination(from: from, relativeTo: to, after: after)
        guard destination != from else { return false }
        library.editPlaylist(id, entries: entries, change: .move(from, to: destination))
        return true
    }

    private static func songMenu(_ songs: [MediaLibraryItem]) -> NSMenu? {
        guard let menu = LibraryActions.itemMenu(songs, removable: false) else { return nil }
        let library = JellyfinLibrary.shared
        let tracks = songs.map(\.track)
        menu.addItem(.separator())
        if !library.isEditing {
            let add = NSMenu(title: "Add to Jellyfin Playlist")
            add.addItem(Win32ClosureMenuItem(title: "New Playlist…") { create(tracks: tracks) })
            let lists = (library.playlists ?? []).filter { library.editable[$0.id] != false }
            if !lists.isEmpty { add.addItem(.separator()) }
            for list in lists {
                add.addItem(Win32ClosureMenuItem(title: list.Name) { library.addToPlaylist(list.id, tracks: tracks) })
            }
            let item = NSMenuItem(title: add.title, action: nil, keyEquivalent: "")
            item.submenu = add
            menu.addItem(item)
        }
        if songs.count == 1, let song = songs.first {
            if !library.isEditing {
                let isFavorite = library.favorites.map { $0.contains(where: { $0.url == song.url }) }
                if isFavorite != true {
                    menu.addItem(Win32ClosureMenuItem(title: "Add to Jellyfin Favorites") { library.setFavorite(true, song: song) })
                }
                if isFavorite != false {
                    menu.addItem(Win32ClosureMenuItem(title: "Remove from Jellyfin Favorites") { library.setFavorite(false, song: song) })
                }
            }
            menu.addItem(Win32ClosureMenuItem(title: "Play Instant Mix") { library.playMix(song.track, enqueue: false) })
            menu.addItem(Win32ClosureMenuItem(title: "Enqueue Instant Mix") { library.playMix(song.track, enqueue: true) })
        }
        return menu
    }

    private static func saveQueue() {
        let tracks = PlayerCoordinator.shared.playlist.tracks
        guard !tracks.isEmpty else {
            Win32Dialog.inform(title: "Save Current Queue", message: "Add songs to the Playlist Editor first.")
            return
        }
        create(tracks: tracks)
    }

    private static func create(tracks: [TrackItem]) {
        let library = JellyfinLibrary.shared
        guard let account = library.account, !library.isEditing else { return }
        do {
            _ = try JellyfinClient.trackIDs(tracks, account: account)
        } catch {
            Win32Dialog.inform(title: "New Jellyfin Playlist", message: error.localizedDescription)
            return
        }
        guard let name = playlistName(title: "New Jellyfin Playlist", value: "", action: "Create"),
              library.account == account else { return }
        library.createPlaylist(named: name, tracks: tracks)
    }

    static func rename(_ list: JellyfinPlaylist) {
        let library = JellyfinLibrary.shared
        guard let account = library.account, !library.isEditing,
              let name = playlistName(title: "Rename Jellyfin Playlist", value: list.Name, action: "Rename"),
              library.account == account else { return }
        library.renamePlaylist(list, to: name)
    }

    private static func playlistName(title: String, value: String, action: String) -> String? {
        guard let name = Win32Dialog.prompt(title: title, message: "Playlist name", defaultValue: value, okTitle: action)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return name
    }
}
