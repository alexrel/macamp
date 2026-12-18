import SwiftUI

// MARK: - Plex

/// Library ▸ Plex ▸ a music library: its artists and albums above the tracks, like Local Media ▸ Audio.
/// The search box under the panes asks the server (Enter). Albums and tracks are fetched when picked, never the whole library.
struct PlexLibraryPage: View {
    /// Redraws with the new skin's colours: GenexTheme.current is read in body and is not observable by itself
    @ObservedObject private var skinManager = SkinManager.shared
    @ObservedObject private var plex = PlexLibrary.shared
    let id: String
    @State private var artist: String?
    @State private var albums: [PlexAlbum] = []
    @State private var album: String?
    @State private var tracks: [PlexTrack] = []
    @State private var search = ""
    @State private var status = ""

    var body: some View {
        let theme = GenexTheme.current
        VStack(spacing: 0) {
            ArtistAlbumPanes { artistPane } albums: { albumPane }
            HStack(spacing: 4) {
                SearchBar(text: $search).onSubmit { runSearch() }
                Text(status).font(.system(size: 10)).foregroundColor(theme.windowText).lineLimit(1).frame(maxWidth: 220, alignment: .leading)
            }
            .padding(.bottom, 3)
            MediaListPage(items: tracks.map(\.libraryItem), searchable: false)
        }
        .task {
            if plex.artists[id] == nil { loadArtists() }
        }
    }

    private var artistPane: some View {
        let columns: [MediaListView<PlexArtist>.Column] = [("Artist", 190, .leading, { $0.name })]
        let selection = Binding<Set<String>>(get: { Set(artist.map { [$0] } ?? []) }, set: { pick(artist: $0.first) })
        return MediaListView(rows: plex.artists[id] ?? [], columns: columns, selection: selection, autosave: "PlexArtists", defaultSort: "Artist") { rows, shift in
            playArtist(rows.first, shift: shift)
        }
    }

    private var albumPane: some View {
        let columns: [MediaListView<PlexAlbum>.Column] = [("Album", 170, .leading, { $0.name }),
                                                         ("Year", 40, .leading, { $0.year.map(String.init) ?? "" }),
                                                         ("Tracks", 46, .trailing, { $0.trackCount.map(String.init) ?? "" })]
        let selection = Binding<Set<String>>(get: { Set(album.map { [$0] } ?? []) }, set: { pick(album: $0.first) })
        return MediaListView(rows: albums, columns: columns, selection: selection, autosave: "PlexAlbums") { rows, shift in
            guard let row = rows.first else { return }
            fetch { LibraryActions.doubleClick(try await Plex.tracks(albumID: row.id).map(\.trackItem), shift: shift) }
        }
    }

    /// Runs a server request, showing "Loading..." and then the error, if any
    private func fetch(_ work: @escaping @MainActor () async throws -> Void) {
        status = "Loading..."
        Task { @MainActor in
            do {
                try await work()
                if status == "Loading..." { status = "" }
            } catch {
                status = "[Error] \(error.localizedDescription)"
            }
        }
    }

    private func loadArtists() {
        fetch {
            let found = try await Plex.artists(library: id)
            plex.artists[id] = found
            status = "\(found.count) artists"
        }
    }

    private func pick(artist picked: String?) {
        guard let picked, picked != artist else { return }
        artist = picked
        album = nil
        albums = []
        tracks = []
        fetch { let found = try await Plex.albums(library: id, artistID: picked); if artist == picked { albums = found } }
    }

    private func pick(album picked: String?) {
        guard let picked, picked != album else { return }
        album = picked
        fetch { let found = try await Plex.tracks(albumID: picked); if album == picked { tracks = found } }
    }

    private func runSearch() {
        let text = search.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        album = nil
        fetch {
            let found = try await Plex.search(text, library: id)
            guard text == search.trimmingCharacters(in: .whitespaces), album == nil else { return }
            tracks = found
            status = found.count == Plex.searchLimit ? "First \(found.count) found" : "\(found.count) found"
        }
    }

    /// Double-click an artist: all their albums, oldest first
    private func playArtist(_ row: PlexArtist?, shift: Bool) {
        guard let row else { return }
        fetch {
            var found: [TrackItem] = []
            for album in try await Plex.albums(library: id, artistID: row.id) {
                found += try await Plex.tracks(albumID: album.id).map(\.trackItem)
            }
            LibraryActions.doubleClick(found, shift: shift)
        }
    }
}

/// Library ▸ Plex ▸ a playlist saved on the server: its tracks in the playlist's order, fetched when opened
struct PlexPlaylistPage: View {
    /// Redraws with the new skin's colours: GenexTheme.current is read in body and is not observable by itself
    @ObservedObject private var skinManager = SkinManager.shared
    let id: String
    @State private var tracks: [PlexTrack] = []
    @State private var status = ""

    var body: some View {
        VStack(spacing: 3) {
            if !status.isEmpty {
                Text(status).font(.system(size: 10)).foregroundColor(GenexTheme.current.windowText).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            MediaListPage(items: tracks.map(\.libraryItem), searchable: false)
        }
        .task(id: id) {
            tracks = []
            status = "Loading..."
            do {
                tracks = try await Plex.tracks(playlistID: id)
                status = ""
            } catch {
                if !Task.isCancelled { status = "[Error] \(error.localizedDescription)" }
            }
        }
    }
}
