import SwiftUI

/// The standard Winamp Audio view, with Refresh beside the search field.
struct JellyfinPage: View {
    @ObservedObject private var library = JellyfinLibrary.shared
    @State private var request = 0
    @State private var items = JellyfinLibrary.shared.tracks
    @State private var status = "No music found for this user."
    @State private var loading = false

    var body: some View {
        Group {
            if let items, !items.isEmpty {
                ArtistAlbumPage(items: items, refresh: refresh)
            } else {
                InfoPage(text: status, buttons: loading ? [] : [("Refresh", refresh)])
            }
        }
        .task(id: request) {
            guard items == nil else { return }
            loading = true
            status = "Loading music..."
            defer { loading = false }
            do {
                let client = try await library.client()
                let songs = try await client.songs { count in status = "Loading music... \(count) tracks" }
                try Task.checkCancellation()
                guard library.account == client.account else { return }
                library.tracks = songs
                items = songs
                status = "No music found for this user."
            } catch {
                guard !Task.isCancelled else { return }
                status = error.localizedDescription
            }
        }
    }

    private func refresh() {
        library.tracks = nil
        items = nil
        status = "Loading music..."
        request += 1
    }
}
