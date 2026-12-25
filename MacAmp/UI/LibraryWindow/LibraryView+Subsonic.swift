import SwiftUI

// MARK: - Subsonic

/// Library ▸ a Subsonic server: its artists and albums above the tracks, like Local Media ▸ Audio.
/// The search box under the panes asks the server (Enter). Albums and tracks are fetched when picked, never the whole server.
struct SubsonicPage: View {
    /// Redraws with the new skin's colours: GenexTheme.current is read in body and is not observable by itself
    @ObservedObject private var skinManager = SkinManager.shared
    @ObservedObject private var library = SubsonicLibrary.shared
    let server: SubsonicServer
    @State private var artist: String?
    @State private var albums: [SubsonicAlbum] = []
    @State private var album: String?
    @State private var songs: [SubsonicSong] = []
    @State private var search = ""
    /// The search whose results the track list waits for or shows; nil once an artist or album was picked
    @State private var searched: String?
    @State private var status = ""
    @State private var lastRequest = 0
    private var artists: [SubsonicArtist] { library.artists[server.id] ?? [] }

    var body: some View {
        let theme = GenexTheme.current
        VStack(spacing: 0) {
            ArtistAlbumPanes { artistPane } albums: { albumPane }
            // As in Audio (2.95): the search box sits under the panes, over the tracks it fills
            HStack(spacing: 4) {
                SearchBar(text: $search).onSubmit { runSearch() }
                Text(status + (library.playlistErrors[server.id].map { " Playlists: \($0)" } ?? "")).font(.system(size: 10)).foregroundColor(theme.windowText).lineLimit(1).frame(maxWidth: 220, alignment: .leading)
            }
            .padding(.bottom, 3)
            MediaListPage(items: songs.map { $0.libraryItem(on: server) }, searchable: false)
        }
        // Opening the page, and a new Connect in Preferences while it is open, load the artists again
        .task(id: library.generation) {
            if artists.isEmpty {
                artist = nil; album = nil; albums = []; songs = []
                loadArtists()
            }
        }
        .onAppear { library.refreshPlaylists() }
    }

    private var artistPane: some View {
        let columns: [MediaListView<SubsonicArtist>.Column] = [("Artist", 150, .leading, { $0.name }),
                                                              ("Albums", 46, .trailing, { $0.albumCount.map(String.init) ?? "" })]
        let selection = Binding<Set<String>>(get: { Set(artist.map { [$0] } ?? []) }, set: { pick(artist: $0.first) })
        return MediaListView(rows: artists, columns: columns, selection: selection, autosave: "SubsonicArtists", defaultSort: "Artist") { rows, shift in
            playArtist(rows.first, shift: shift)
        }
    }

    private var albumPane: some View {
        let columns: [MediaListView<SubsonicAlbum>.Column] = [("Album", 170, .leading, { $0.name }),
                                                             ("Year", 40, .leading, { $0.year.map(String.init) ?? "" }),
                                                             ("Tracks", 46, .trailing, { $0.songCount.map(String.init) ?? "" })]
        let selection = Binding<Set<String>>(get: { Set(album.map { [$0] } ?? []) }, set: { pick(album: $0.first) })
        return MediaListView(rows: albums, columns: columns, selection: selection, autosave: "SubsonicAlbums") { _, shift in
            LibraryActions.doubleClick(songs.map { $0.trackItem(on: server) }, shift: shift)
        }
    }

    /// Runs a server request, showing "Loading..." and then what it returns or the error; only the latest one is shown
    private func fetch(_ work: @escaping @MainActor () async throws -> String) {
        lastRequest += 1
        let request = lastRequest
        status = "Loading..."
        Task { @MainActor in
            let result: String
            do { result = try await work() } catch { result = "[Error] \(error.localizedDescription)" }
            if request == lastRequest { status = result }
        }
    }

    private func loadArtists() {
        fetch {
            library.artists[server.id] = try await Subsonic.artists(on: server)
            return "\(artists.count) artists"
        }
    }

    private func pick(artist id: String?) {
        guard let id, id != artist else { return }
        artist = id
        album = nil
        searched = nil
        albums = []
        songs = []
        fetch { let found = try await Subsonic.albums(artistID: id, on: server); if artist == id { albums = found }; return "" }
    }

    private func pick(album id: String?) {
        guard let id, id != album else { return }
        album = id
        searched = nil
        fetch { let found = try await Subsonic.songs(albumID: id, on: server); if album == id { songs = found }; return "" }
    }

    private func runSearch() {
        let text = search.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        album = nil
        searched = text
        fetch {
            let found = try await Subsonic.search(text, on: server)
            if searched == text { songs = found }
            return "\(found.count) found"
        }
    }

    /// Double-click an artist: all their albums, in the server's order
    private func playArtist(_ row: SubsonicArtist?, shift: Bool) {
        guard let row else { return }
        fetch {
            var tracks: [TrackItem] = []
            for album in try await Subsonic.albums(artistID: row.id, on: server) {
                tracks += try await Subsonic.songs(albumID: album.id, on: server).map { $0.trackItem(on: server) }
            }
            LibraryActions.doubleClick(tracks, shift: shift)
            return ""
        }
    }
}


/// Library ▸ a Subsonic server ▸ a playlist saved on the server: its tracks in the playlist's order, fetched when opened
struct SubsonicPlaylistPage: View {
    /// Redraws with the new skin's colours: GenexTheme.current is read in body and is not observable by itself
    @ObservedObject private var skinManager = SkinManager.shared
    let server: SubsonicServer
    let id: String
    @State private var songs: [SubsonicSong] = []
    @State private var status = ""

    var body: some View {
        VStack(spacing: 3) {
            if !status.isEmpty {
                Text(status).font(.system(size: 10)).foregroundColor(GenexTheme.current.windowText).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            MediaListPage(items: songs.map { $0.libraryItem(on: server) }, searchable: false)
        }
        .task(id: id) {
            songs = []
            status = "Loading..."
            do {
                songs = try await Subsonic.songs(playlistID: id, on: server)
                status = ""
            } catch is CancellationError {
            } catch {
                status = "[Error] \(error.localizedDescription)"
            }
        }
    }
}
