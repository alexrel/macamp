import Foundation

@main
struct Checks {
    static func main() throws {
        let base = try Account.address("https://music.example/prefix/web/index.html#home")
        precondition(base.absoluteString == "https://music.example/prefix")
        for bad in ["http://music.example", "https://user:pass@music.example", "file:///a", ""] {
            precondition((try? Account.address(bad)) == nil)
        }
        let user = String(repeating: "1", count: 32)
        let scope = Account(server: base, deviceID: UUID(), userID: user, name: "Test").scope
        let other = Account(server: base, deviceID: UUID(), userID: String(repeating: "2", count: 32), name: "Test")
        let id = String(repeating: "a", count: 32)
        let url = Entry.url(scope, id, "m4a")
        precondition(Entry(url, scope: other.scope) == nil)
        precondition(Entry(url + "?copy=2", scope: scope)?.id == id)
        for suffix in ["/", ".mp3", "%2F", "?copy=-1", "?copy=01", "#foo", "?api_key=test"] {
            precondition(Entry(url + suffix, scope: scope) == nil)
        }
        func song(_ number: Int, _ album: String) throws -> Track {
            let raw: JSON = ["Id": String(format: "%032x", number), "Type":"Audio", "Name":"Café \(number)",
                             "Album":"One", "AlbumId":album, "Artists":["Solo"], "AlbumArtist":"Group",
                             "RunTimeTicks":15_000_000, "Container": number == 1 ? "mov,mp4,m4a" : "ogg"]
            let row = try JSONDecoder().decode(Song.self, from: JSONSerialization.data(withJSONObject: raw))
            return row.track(scope)!
        }
        let tracks = try [song(1, user), song(2, id), song(3, user)]
        precondition(tracks[0].length == 1.5 && tracks[0].url.hasSuffix(".m4a"))
        precondition(Entry(tracks[1].url, scope: scope)?.transcode == true)
        let catalog = Catalog(tracks)
        precondition(catalog.search("Cafe 2 group") == [tracks[1]])
        let songs = catalog.browse("music")!
        precondition(songs.compactMap { $0["url"] as? String } == tracks.map(\.url))
        let lists = [Playlist(Id: user, Name: "Drive"), Playlist(Id: id, Name: "Drive")]
        precondition(Catalog.top(playlists: lists).compactMap { $0["folder"] as? String } ==
                     ["music", "artists", "favorites", "recent", "list/" + user, "list/" + id])
        precondition(Catalog.top(playlists: nil).compactMap { $0["folder"] as? String } == ["music","artists"])
        let pair = [tracks[1].url, tracks[0].url, tracks[1].url + "?copy=2"]
        precondition(Entry.ids(pair, scope: scope) == [2, 1, 2].map { String(format:"%032x", $0) })
        precondition(Entry.ids(pair + ["/local.mp3"], scope: scope) == nil)
        precondition(Entry.ids(pair + [Entry.url(other.scope, id, "m4a")], scope: scope) == nil)
        precondition(Entry.ids(pair, scope: other.scope) == nil && Entry.ids([], scope: scope) == nil)
        precondition(AudioSource.range("bytes=123-899999", size: 900000) == 123..<900000)
        precondition(AudioSource.range("bytes=43-", size: 99) == 43..<99)
        precondition(AudioSource.range("bytes=-9", size: 99) == 90..<99)
        precondition(AudioSource.range("bytes=0-\(Int.max)", size: 99) == 0..<99)
        for bad in ["bytes=-", "bytes=-0", "bytes=7-2", "bytes=99-", "bytes=0-3,6-9", "bytes=+1-2"] {
            precondition(AudioSource.range(bad, size: 99) == nil)
        }
        precondition(catalog.browse("artist/Group")?.count == 2)
        precondition(catalog.browse("album/" + user)?.compactMap { $0["url"] as? String } == [tracks[0].url, tracks[2].url])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try JSONEncoder().encode(tracks).write(to: file)
        precondition(Catalog.read(file, scope: scope)?.tracks == tracks)
        precondition(Catalog.read(file, scope: other.scope) == nil)
        try JSONEncoder().encode(tracks + tracks).write(to: file)
        precondition(Catalog.read(file, scope: scope) == nil)
        try Data("[".utf8).write(to: file)
        precondition(Catalog.read(file, scope: scope) == nil)
        print("Jellyfin account, URL, catalog, playlist, selection, range and cache checks passed")
    }
}
