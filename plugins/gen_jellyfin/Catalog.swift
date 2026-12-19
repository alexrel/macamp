import Foundation
import CryptoKit

private func folderKey(_ name: String) -> String {
    if name.count <= 980 { return name }
    return SHA256.hash(data: Data(name.utf8)).map { String(format:"%02x", $0) }.joined()
}

struct Entry: Equatable {
    let id: String
    let type: String

    static func url(_ scope: String, _ id: String, _ type: String) -> String {
        "plugin://\(pluginID)/\(scope)/\(id)" + (type.isEmpty ? "" : "." + type)
    }

    init?(_ url: String, scope: String) {
        let prefix = "plugin://\(pluginID)/\(scope)/"
        guard url.hasPrefix(prefix) else { return nil }
        let parts = url.dropFirst(prefix.count).split(separator: "?", omittingEmptySubsequences: false)
        guard parts.count == 1 || (parts.count == 2 && parts[1].hasPrefix("copy=") &&
            Int(parts[1].dropFirst(5)).map({ $0 > 0 && parts[1] == "copy=\($0)" }) == true) else { return nil }
        let tuple = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        guard let first = tuple.first, let id = itemID(String(first)), id == first else { return nil }
        let type = tuple.count == 2 ? String(tuple[1]) : ""
        guard Self.valid(type), prefix + parts[0] == Self.url(scope, id, type) else { return nil }
        self.id = id
        self.type = type
    }

    static func valid(_ type: String) -> Bool {
        type.utf8.count <= 12 && type.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) }
    }

    static func ids(_ urls: [String], scope: String) -> [String]? {
        let ids = urls.compactMap { Entry($0, scope: scope)?.id }
        return !ids.isEmpty && ids.count == urls.count ? ids : nil
    }

    var transcode: Bool {
        !["", "mp3", "mp2", "m4a", "m4b", "mp4", "aac", "wav", "flac", "aif", "aiff", "aifc", "caf"].contains(type)
    }
}

struct Track: Codable, Equatable {
    let url, title, artist, album: String
    let length: Double
    let albumID, albumArtist, genre, year: String?

    var group: String { albumArtist?.isEmpty == false ? albumArtist! : artist }
    var albumKey: String { albumID ?? folderKey("\(group)\n\(album)") }

    var fields: JSON {
        ["url": url, "title": String(title.prefix(200)), "artist": String(artist.prefix(200)),
         "album": String(album.prefix(200)), "duration": length]
    }
}

struct Song: Decodable {
    let Id, Name: String
    let Artists, Genres: [String]?
    let Album, AlbumArtist, AlbumId, Container, `Type`, MediaType, PlaylistItemId: String?
    let RunTimeTicks: Int64?
    let ProductionYear: Int?

    func track(_ scope: String) -> Track? {
        guard Type == "Audio" || (Type == nil && MediaType == "Audio"), let id = itemID(Id) else { return nil }
        var type = Container?.lowercased().split(separator: ",").first.map(String.init) ?? ""
        if type == "mov" { type = "m4a" }
        if !Entry.valid(type) { type = "" }
        let artists = Artists?.joined(separator: ", ") ?? ""
        let length = Double(max(0, RunTimeTicks ?? 0)) / 10_000_000
        return Track(url: Entry.url(scope, id, type), title: Name, artist: artists.isEmpty ? AlbumArtist ?? "" : artists,
                     album: Album ?? "", length: length < 1e9 ? length : 0, albumID: AlbumId.flatMap(itemID),
                     albumArtist: AlbumArtist, genre: Genres?.joined(separator: ", "), year: ProductionYear.map(String.init))
    }
}

struct Playlist: Decodable {
    let Id, Name: String
}

struct Page<T: Decodable>: Decodable {
    let Items: [T]
    let TotalRecordCount: Int
}

extension Jellyfin {
    func pages<T: Decodable>(_ path: String, _ query: [String: String], limit: Int = 250_000) async throws -> [T] {
        var result: [T] = []
        var previous: Int?
        repeat {
            var params = query
            params["userId"] = account.userID
            params["enableImages"] = "false"
            params["enableUserData"] = "false"
            params["fields"] = "Genres"
            params["startIndex"] = String(result.count)
            let count = min(1000, limit - result.count)
            params["limit"] = String(count)
            let page: Page<T> = try await json(request(path, params))
            guard page.TotalRecordCount >= 0, previous == nil || previous == page.TotalRecordCount,
                  page.Items.count <= count, page.Items.count + result.count <= page.TotalRecordCount else {
                throw Failure("Library changed during refresh. Try again.")
            }
            previous = page.TotalRecordCount
            result += page.Items
            if result.count == page.TotalRecordCount || (limit == 100 && result.count == limit) { return result }
            guard !page.Items.isEmpty, result.count < limit else { throw Failure("Incomplete Jellyfin library.") }
        } while true
    }

    func songs(_ folder: String) async throws -> [Track] {
        var query = ["recursive": "true", "includeItemTypes": "Audio", "sortBy": "AlbumArtist,Album,ParentIndexNumber,IndexNumber,SortName"]
        if folder == "favorites" { query["isFavorite"] = "true" }
        if folder == "recent" { query["sortBy"] = "DateCreated"; query["sortOrder"] = "Descending" }
        let rows: [Song] = try await pages("Items", query, limit: folder == "recent" ? 100 : 250_000)
        let tracks = rows.compactMap { $0.track(scope) }
        guard tracks.count == rows.count, Set(tracks.map(\.url)).count == tracks.count else {
            throw Failure("Invalid or repeated music page. Refresh to retry.")
        }
        return tracks
    }

    func playlists() async throws -> [Playlist] {
        let lists: [Playlist] = try await pages("Items", ["recursive":"true", "includeItemTypes":"Playlist", "sortBy":"SortName"])
        var seen = Set<String>()
        return lists.filter {
            guard !$0.Name.isEmpty, let id = itemID($0.Id) else { return false }
            return seen.insert(id).inserted
        }
    }

    func entries(_ id: String) async throws -> [Song] {
        guard itemID(id) == id else { throw Failure("Invalid playlist.") }
        return try await pages("Playlists/\(id)/Items", [:])
    }

    func mix(_ id: String) async throws -> [Track] {
        let page: Page<Song> = try await json(request("Songs/\(id)/InstantMix", ["userId":account.userID,"limit":"50","fields":"Genres"]))
        return page.Items.prefix(50).compactMap { $0.track(scope) }
    }
}

struct Catalog {
    let tracks: [Track]
    let albums: [String: String]
    let artists: [String: [Track]]

    init(_ tracks: [Track]) {
        self.tracks = tracks
        albums = Dictionary(tracks.compactMap { track in track.albumID.map { (track.url, $0) } }, uniquingKeysWith: { a, _ in a })
        artists = Dictionary(grouping: tracks) { folderKey($0.group) }
    }

    static func read(_ file: URL, scope: String) -> Catalog? {
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 128 << 20,
              let data = try? Data(contentsOf: file),
              let rows = try? JSONDecoder().decode([Track].self, from: data),
              Set(rows.map(\.url)).count == rows.count,
              rows.allSatisfy({ Entry($0.url, scope: scope) != nil && !$0.url.contains("?") &&
                  $0.length >= 0 && $0.length < 1e9 && ($0.albumID == nil || itemID($0.albumID!) == $0.albumID) }) else { return nil }
        return Catalog(rows)
    }

    func search(_ query: String) -> [Track] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return tracks.filter { t in
            let text = [t.title, t.artist, t.album, t.group, t.genre ?? "", t.year ?? ""].joined(separator: " ")
            return words.allSatisfy { text.localizedStandardContains($0) }
        }
    }

    static func top(playlists: [Playlist]?) -> [JSON] {
        var folders = [("music","All Music"), ("artists","Artists")]
        if let playlists {
            folders += [("favorites","Favorites"), ("recent","Recently Added")]
            for list in playlists {
                if let id = itemID(list.Id) { folders.append(("list/" + id, String(list.Name.prefix(200)))) }
            }
        }
        return folders.map { ["folder": $0.0, "title": $0.1] }
    }

    func browse(_ folder: String) -> [JSON]? {
        if folder == "music" { return tracks.map(\.fields) }
        if folder == "artists" {
            return artists.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { key in
                let name = artists[key]?.first?.group ?? ""
                return ["folder": "artist/" + key, "title": name.isEmpty ? "Unknown artist" : String(name.prefix(200))]
            }
        }
        if folder.hasPrefix("artist/"), let rows = artists[String(folder.dropFirst(7))] {
            var seen = Set<String>()
            return rows.compactMap { song -> JSON? in
                guard seen.insert(song.albumKey).inserted else { return nil }
                return ["folder": "album/" + song.albumKey, "title": song.album.isEmpty ? "Unknown album" : String(song.album.prefix(200))]
            }
        }
        if folder.hasPrefix("album/") {
            let key = String(folder.dropFirst(6))
            return tracks.filter { $0.albumKey == key }.map(\.fields)
        }
        return nil
    }
}
