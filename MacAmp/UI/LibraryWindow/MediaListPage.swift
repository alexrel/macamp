import SwiftUI
import AppKit

extension MediaLibraryItem {
    init(track: TrackItem) {
        self.init(url: track.url, title: track.title)
        artist = track.artist
        length = track.duration
    }
}

// MARK: - Shared list (columns, header, rows)

struct MediaColumn {
    let title: String
    let width: CGFloat
    let alignment: Alignment
    let value: (MediaLibraryItem) -> String

    static let standard: [MediaColumn] = [
        MediaColumn(title: "Artist", width: 120, alignment: .leading) { $0.artist },
        MediaColumn(title: "Title", width: 150, alignment: .leading) { $0.title },
        MediaColumn(title: "Album", width: 120, alignment: .leading) { $0.album },
        MediaColumn(title: "Length", width: 46, alignment: .trailing) { $0.length > 0 ? PlaylistModel.formatTime($0.length) : "" },
        MediaColumn(title: "Track #", width: 46, alignment: .trailing) { $0.trackNumber > 0 ? String($0.trackNumber) : "" },
        MediaColumn(title: "Genre", width: 80, alignment: .leading) { $0.genre },
        MediaColumn(title: "Year", width: 40, alignment: .leading) { $0.year },
        MediaColumn(title: "Filename", width: 260, alignment: .leading) { $0.url.isFileURL ? $0.url.path : $0.url.absoluteString },
    ]
}

// MARK: - Local Media / views / playlist pages

struct MediaListPage: View {
    /// Redraws with the new skin's colours: GenexTheme.current is read in body and is not observable by itself
    @ObservedObject private var skinManager = SkinManager.shared
    let items: [MediaLibraryItem]
    var searchable = true
    /// Which list this is, for a remembered search ("LocalMedia", a view's id)
    var searchKey = "LocalMedia"
    var refresh: (() -> Void)?
    var listName: String?
    var preservesOrder = false
    var makeMenu: (([MediaLibraryItem]) -> NSMenu?)?
    var onMove: ((MediaLibraryItem, MediaLibraryItem, Bool) -> Bool)?
    @State private var search = ""
    @State private var selection = Set<String>()

    var body: some View {
        let theme = GenexTheme.current
        let shown = MediaLibrary.filter(items, search: search)
        let local = searchable && refresh == nil
        VStack(spacing: 3) {
            if searchable {
                HStack(spacing: 4) {
                    SearchBar(text: $search)
                    if let refresh { GenexButton("Refresh", action: refresh) }
                }
                .onAppear { if PersistenceManager.shared.state.libraryRememberSearch { search = PersistenceManager.shared.state.librarySearches[searchKey] ?? "" } }
                .onChange(of: search) { _, value in
                    guard PersistenceManager.shared.state.libraryRememberSearch else { return }
                    PersistenceManager.shared.state.librarySearches[searchKey] = value
                    PersistenceManager.shared.scheduleSave()
                }
            }
            MediaListView(rows: shown, columns: MediaColumn.standard.map { ($0.title, $0.width, $0.alignment, $0.value) },
                          selection: $selection, autosave: listName ?? (local ? "LocalMedia" : (searchable ? searchKey : "Playlist")),
                          defaultSort: local ? "Artist" : nil,
                          url: { $0.url }, menu: makeMenu ?? { LibraryActions.itemMenu($0, removable: local) },
                          onDelete: local ? { LibraryActions.removeFromLibrary($0) } : nil,
                          allowsSorting: !preservesOrder, onMove: onMove) { rows, shift in
                // 2.95: "Play entire playlist on playlist item doubleclick" / "Play entire query on single query item doubleclick"
                let state = PersistenceManager.shared.state
                let whole = searchable ? state.libraryPlayWholeQuery : state.libraryPlayWholePlaylist
                if whole, rows.count == 1, state.libraryDoubleClickEnqueues == shift, let start = shown.firstIndex(where: { $0.id == rows[0].id }) {
                    LibraryActions.play(shown.map(\.track), enqueue: false, startAt: start)
                } else {
                    LibraryActions.doubleClick(rows.map(\.track), shift: shift)
                }
            }
            HStack(spacing: 3) {
                let picked = shown.filter { selection.contains($0.id) }.map(\.track)
                GenexButton("Play", width: 46) { LibraryActions.play(picked, enqueue: false) }.disabled(picked.isEmpty)
                GenexButton("Enqueue", width: 56) { LibraryActions.play(picked, enqueue: true) }.disabled(picked.isEmpty)
                GenexButton("Play all", width: 56) { LibraryActions.play(shown.map(\.track), enqueue: false) }.disabled(shown.isEmpty)
                GenexButton("Enqueue all", width: 70) { LibraryActions.play(shown.map(\.track), enqueue: true) }.disabled(shown.isEmpty)
                Text(LibraryActions.summary(shown))
                    .font(.system(size: 10))
                    .foregroundColor(theme.windowText)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
        }
    }
}

struct SearchBar: View {
    /// Redraws with the new skin's colours: GenexTheme.current is read in body and is not observable by itself
    @ObservedObject private var skinManager = SkinManager.shared
    @Binding var text: String
    var body: some View {
        let theme = GenexTheme.current
        HStack(spacing: 4) {
            Text("Search:").font(.system(size: 11)).foregroundColor(theme.windowText)
            TextField("", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 11))
                .foregroundColor(theme.itemForeground)
                .padding(.horizontal, 3)
                .frame(height: 15)
                .background(theme.itemBackground)
                .overlay(Rectangle().stroke(theme.divider, lineWidth: 1))
        }
    }
}

/// Local Media ▸ Audio: Artist and Album panes above the track list.
struct ArtistAlbumPage: View {
    let items: [MediaLibraryItem]
    var refresh: (() -> Void)?
    var makeMenu: (([MediaLibraryItem]) -> NSMenu?)?
    @State private var artist: String?
    @State private var album: String?

    private struct Group: Identifiable { let id: String; let name: String; let albums: Int; let tracks: Int }

    var body: some View {
        let albumKey: (MediaLibraryItem) -> String = { $0.albumID ?? $0.album }
        let byArtist = Dictionary(grouping: items) { $0.albumArtist ?? $0.artist }
        let artists = [Group(id: "*", name: "All (\(byArtist.count) artists)", albums: Set(items.map(albumKey)).count, tracks: items.count)]
            + byArtist.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }.map { name in
                Group(id: name, name: name.isEmpty ? "(unknown artist)" : name,
                      albums: Set(byArtist[name]!.map(albumKey)).count, tracks: byArtist[name]!.count)
            }
        let artistItems = artist.map { byArtist[$0] ?? [] } ?? items
        let byAlbum = Dictionary(grouping: artistItems, by: albumKey)
        let albums = [Group(id: "*", name: "All (\(byAlbum.count) albums)", albums: 0, tracks: artistItems.count)]
            + byAlbum.map { id, songs in
                let name = songs.first?.album ?? ""
                return Group(id: id, name: name.isEmpty ? "(unknown album)" : name, albums: 0, tracks: songs.count)
            }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let tracks = album.map { byAlbum[$0] ?? [] } ?? artistItems
        VStack(spacing: 0) {
            ArtistAlbumPanes {
                MediaListView(rows: artists, columns: [("Artist", 150, .leading, { $0.name }), ("Albums", 46, .trailing, { String($0.albums) }),
                                                        ("Tracks", 46, .trailing, { String($0.tracks) })],
                              selection: Binding(get: { [artist ?? "*"] }, set: { artist = $0.first == "*" ? nil : $0.first; album = nil }),
                              autosave: "AudioArtists", defaultSort: "Artist", pinsFirstRow: true) { _, shift in
                    LibraryActions.doubleClick(tracks.map(\.track), shift: shift)
                }
            } albums: {
                MediaListView(rows: albums, columns: [("Album", 170, .leading, { $0.name }), ("Tracks", 46, .trailing, { String($0.tracks) })],
                              selection: Binding(get: { [album ?? "*"] }, set: { album = $0.first == "*" ? nil : $0.first }),
                              autosave: "AudioAlbums", defaultSort: "Album", pinsFirstRow: true) { _, shift in
                    LibraryActions.doubleClick(tracks.map(\.track), shift: shift)
                }
            }
            MediaListPage(items: tracks, searchKey: refresh == nil ? "LocalMedia" : "Jellyfin", refresh: refresh, makeMenu: makeMenu)
        }
    }
}

struct InfoPage: View {
    /// Redraws with the new skin's colours: GenexTheme.current is read in body and is not observable by itself
    @ObservedObject private var skinManager = SkinManager.shared
    let text: String
    let buttons: [(String, () -> Void)]
    var body: some View {
        let theme = GenexTheme.current
        VStack(spacing: 3) {
            Spacer()
            Text(text)
                .font(.system(size: 11))
                .multilineTextAlignment(.center)
                .foregroundColor(theme.windowText)
                .padding(.horizontal, 20)
            Spacer()
            HStack(spacing: 3) {
                ForEach(buttons.indices, id: \.self) { i in GenexButton(buttons[i].0, action: buttons[i].1) }
                Spacer(minLength: 0)
            }
        }
    }
}
