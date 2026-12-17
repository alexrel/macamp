import Foundation
import AVFoundation

private enum Constants {
    static let windowID = "autotag"
    static let windowTitle = "Auto-Tag"
    static let windowHeight = 406
    static let userAgent = "MacAmp-AutoTag/1.0 ( https://github.com/alexrel/macamp )"
    static let searchURL = "https://musicbrainz.org/ws/2/recording"
    static let resultLimit = 100 // a song has dozens of recordings (live, remasters); the canonical one is rarely first
    static let minScore = 80
    static let durationTolerance: TimeInterval = 3
    static let requestGap: TimeInterval = 1.1 // MusicBrainz allows one request a second
    static let retryDelay: TimeInterval = 3 // then 6, 9: MusicBrainz answers 503 while a client goes too fast
    static let attempts = 4
    static let requestTimeout: TimeInterval = 20
    static let maxFiles = 1000 // two lines a file within MacAmp's 2,000-line limit
    static let lineLimit = 200
    static let redrawGap: TimeInterval = 0.5
    static let commandGap: TimeInterval = 0.1 // reread per file, under MacAmp's 20 commands a second
    static let id3Padding = 2048
    static let flacPadding = 4096
    static let copyChunk = 1 << 20
    static let writable: Set<String> = ["mp3", "flac", "m4a"]
    static let vendor = "MacAmp Auto-Tag"
}

private struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private final class Output: @unchecked Sendable {
    private let lock = NSLock()

    func send(_ object: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(object),
              var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        data.append(0x0a)
        lock.lock()
        FileHandle.standardOutput.write(data)
        lock.unlock()
    }
}

private func log(_ text: String) {
    FileHandle.standardError.write(Data("gen_autotag: \(text)\n".utf8))
}

// MARK: - Tags

struct Tags: Equatable {
    var title = ""
    var artist = ""
    var album = ""
    var year = ""
    var track = 0
    var total = 0

    var trackText: String { track > 0 ? (total > 0 ? "\(track)/\(total)" : "\(track)") : "" }

    var summary: String {
        var text = "\(artist) - \(title)"
        if !album.isEmpty { text += " · \(album)" }
        if !year.isEmpty { text += " (\(year))" }
        if track > 0 { text += " #\(track)" }
        return text
    }
}

// MARK: - MusicBrainz

enum MusicBrainz {
    struct Query: Equatable {
        let title: String
        let artist: String
        let duration: TimeInterval
    }

    /// From the playlist's artist and title; an untagged file by its name: "03 - Artist - Title.mp3" or yt-dlp's
    /// "Title (Artist) [id].mp3". Nil without an artist.
    static func query(title: String, artist: String, path: String, duration: TimeInterval) -> Query? {
        if !artist.isEmpty, !title.isEmpty { return Query(title: title, artist: artist, duration: duration) }
        var name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        if let number = name.range(of: #"^\d{1,3}[\s._-]+"#, options: .regularExpression) { name.removeSubrange(number) }
        if let videoID = name.range(of: #"\s*\[[A-Za-z0-9_-]{11}\]$"#, options: .regularExpression) { name.removeSubrange(videoID) }
        let found: Query
        let parts = name.components(separatedBy: " - ")
        if parts.count >= 2 {
            found = Query(title: parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespaces),
                          artist: parts[0].trimmingCharacters(in: .whitespaces), duration: duration)
        } else if let open = name.range(of: #"\([^()]+\)$"#, options: .regularExpression) {
            // "(Artist, words by X)": the artist is before the first comma; "(Live)" finds no such artist and stays untouched
            let credit = name[open].dropFirst().dropLast()
            found = Query(title: name[..<open.lowerBound].trimmingCharacters(in: .whitespaces),
                          artist: (credit.split(separator: ",").first.map(String.init) ?? "").trimmingCharacters(in: .whitespaces),
                          duration: duration)
        } else {
            return nil
        }
        return found.title.isEmpty || found.artist.isEmpty ? nil : found
    }

    static func request(_ query: Query) -> URLRequest {
        func phrase(_ text: String) -> String {
            "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        var lucene = "recording:\(phrase(query.title)) AND artist:\(phrase(query.artist))"
        if query.duration > 0 {
            let milliseconds = Int(query.duration * 1000), tolerance = Int(Constants.durationTolerance * 1000)
            lucene += " AND dur:[\(milliseconds - tolerance) TO \(milliseconds + tolerance)]"
        }
        var components = URLComponents(string: Constants.searchURL)!
        components.queryItems = [
            URLQueryItem(name: "query", value: lucene),
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: "\(Constants.resultLimit)"),
        ]
        // URLComponents leaves "+" alone, and the server reads it as a space
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: components.url!, timeoutInterval: Constants.requestTimeout)
        request.setValue(Constants.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// Letters and digits only, case and accents folded, "(Remastered)" and "[Live]" parts dropped
    static func normalize(_ text: String) -> String {
        let plain = text.replacingOccurrences(of: #"\([^)]*\)|\[[^\]]*\]"#, with: "", options: .regularExpression)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return String(plain.filter { $0.isLetter || $0.isNumber })
    }

    /// The best release of the recordings that match title, artist and length: an official studio album first, then
    /// singles and EPs, compilations, live; of those the recording on the most releases (the well-known one, not a
    /// compilation's copy), then the earliest. Nil when nothing matches for sure.
    static func pick(_ data: Data, for query: Query) -> Tags? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let recordings = root["recordings"] as? [[String: Any]] else { return nil }
        let wantedTitle = normalize(query.title)
        let wantedArtist = normalize(query.artist)
        var best: (rank: (Int, Int, String), tags: Tags)?
        for recording in recordings {
            guard ((recording["score"] as? NSNumber)?.intValue ?? 0) >= Constants.minScore,
                  let title = recording["title"] as? String, normalize(title) == wantedTitle else { continue }
            let artist = (recording["artist-credit"] as? [[String: Any]] ?? [])
                .map { ($0["name"] as? String ?? "") + ($0["joinphrase"] as? String ?? "") }.joined()
            let foundArtist = normalize(artist)
            guard !foundArtist.isEmpty, foundArtist.contains(wantedArtist) || wantedArtist.contains(foundArtist) else { continue }
            if query.duration > 0, let length = (recording["length"] as? NSNumber)?.doubleValue,
               abs(length / 1000 - query.duration) > Constants.durationTolerance { continue }
            let releases = recording["releases"] as? [[String: Any]] ?? []
            if releases.isEmpty, best == nil { best = ((99, 0, ""), Tags(title: title, artist: artist)) }
            for release in releases {
                let group = release["release-group"] as? [String: Any]
                let primary = group?["primary-type"] as? String
                let secondary = group?["secondary-types"] as? [String] ?? []
                var kind = release["status"] as? String == "Official" ? 0 : 10
                if secondary.isEmpty {
                    kind += primary == "Album" ? 0 : (primary == "Single" || primary == "EP") ? 1 : 3
                } else {
                    kind += secondary.contains("Live") ? 4 : 2
                }
                let date = release["date"] as? String ?? ""
                let medium = (release["media"] as? [[String: Any]])?.first
                let offset = (medium?["track-offset"] as? NSNumber)?.intValue
                let tags = Tags(title: title, artist: artist, album: release["title"] as? String ?? "",
                                year: String(date.prefix(4)), track: offset.map { $0 + 1 } ?? 0,
                                total: (medium?["track-count"] as? NSNumber)?.intValue ?? 0)
                let rank = (kind, -releases.count, date.isEmpty ? "9999" : date)
                if best.map({ rank < $0.rank }) ?? true { best = (rank, tags) }
            }
        }
        return best?.tags
    }

    static func lookup(_ query: Query) async throws -> Tags? {
        let session = URLSession(configuration: .ephemeral)
        for attempt in 1...Constants.attempts {
            let (data, response) = try await session.data(for: request(query))
            let http = response as? HTTPURLResponse
            let code = http?.statusCode ?? 0
            if code == 503, attempt < Constants.attempts { // busy or too fast: again, a little later each time
                let asked = http?.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? 0
                try await Task.sleep(for: .seconds(max(asked, Constants.retryDelay * Double(attempt))))
                continue
            }
            guard code == 200 else { throw Failure("MusicBrainz answered \(code)") }
            return pick(data, for: query)
        }
        throw Failure("MusicBrainz is busy")
    }
}

// MARK: - Writing tags

enum TagWriter {
    static func write(_ tags: Tags, to url: URL) async throws {
        guard FileManager.default.isWritableFile(atPath: url.path) else { throw Failure("read-only file") }
        switch url.pathExtension.lowercased() {
        case "mp3": try ID3.write(tags, to: url)
        case "flac": try FLAC.write(tags, to: url)
        case "m4a": try await MP4.write(tags, to: url)
        default: throw Failure("can't write .\(url.pathExtension)")
        }
    }

    /// A new start for the file and the rest of it from `offset`, through a hidden copy beside it that then takes its place
    static func rewrite(_ url: URL, head: Data, tailFrom offset: UInt64) throws {
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).autotag")
        guard FileManager.default.createFile(atPath: temp.path, contents: head) else { throw Failure("can't write beside the file") }
        do {
            let output = try FileHandle(forWritingTo: temp)
            let input = try FileHandle(forReadingFrom: url)
            try output.seekToEnd()
            try input.seek(toOffset: offset)
            while let chunk = try input.read(upToCount: Constants.copyChunk), !chunk.isEmpty { try output.write(contentsOf: chunk) }
            try input.close()
            try output.synchronize()
            try output.close()
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }

    static func overwrite(_ handle: FileHandle, with data: Data) throws {
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: data)
    }
}

/// ID3v2.3 / 2.4 at the start of an MP3: the five frames change, the rest (cover, comments, ReplayGain) stays as it was
enum ID3 {
    struct Tag {
        var version: UInt8 = 3
        var frames: [(id: String, raw: [UInt8])] = []
        /// Bytes the tag takes at the start of the file, 0 without one
        var size = 0
    }

    static func read(_ handle: FileHandle) throws -> Tag {
        try handle.seek(toOffset: 0)
        let head = [UInt8](try handle.read(upToCount: 10) ?? Data())
        guard head.count == 10, head[0..<3] == [0x49, 0x44, 0x33] else { return Tag() }
        guard head[3] == 3 || head[3] == 4 else { throw Failure("ID3v2.\(head[3]) tag") }
        guard head[5] & 0xC0 == 0 else { throw Failure("unsynchronised ID3 tag") }
        let size = syncsafe(head, 6)
        let body = [UInt8](try handle.read(upToCount: size) ?? Data())
        guard body.count == size else { throw Failure("damaged ID3 tag") }
        var tag = Tag(version: head[3], size: 10 + size + (head[5] & 0x10 != 0 ? 10 : 0))
        var index = 0
        while index + 10 <= size, body[index] != 0 {
            let length = head[3] == 4 ? syncsafe(body, index + 4) : bigEndian(body, index + 4)
            guard index + 10 + length <= size else { throw Failure("damaged ID3 tag") }
            tag.frames.append((String(decoding: body[index..<index + 4], as: UTF8.self), Array(body[index..<index + 10 + length])))
            index += 10 + length
        }
        return tag
    }

    static func write(_ tags: Tags, to url: URL) throws {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        let old = try read(handle)
        let version = old.version
        let values = [("TIT2", tags.title), ("TPE1", tags.artist), ("TALB", tags.album),
                      (version == 4 ? "TDRC" : "TYER", tags.year), ("TRCK", tags.trackText)].filter { !$0.1.isEmpty }
        // Only what has a new value goes; a year replaces both the v2.3 and the v2.4 frame
        let replaced = Set(values.map(\.0) + (tags.year.isEmpty ? [] : ["TYER", "TDRC"]))
        var body = old.frames.filter { !replaced.contains($0.id) }.flatMap(\.raw)
        for (id, value) in values { body += frame(id, value, version: version) }
        let inPlace = old.size > 0 && body.count + 10 <= old.size
        let total = inPlace ? old.size : body.count + 10 + Constants.id3Padding
        var tag: [UInt8] = [0x49, 0x44, 0x33, version, 0, 0] + syncsafeBytes(total - 10) + body
        tag += [UInt8](repeating: 0, count: total - tag.count)
        try updateV1(tags, handle) // before a rewrite, which copies the end of the file
        if inPlace {
            try TagWriter.overwrite(handle, with: Data(tag))
        } else {
            try TagWriter.rewrite(url, head: Data(tag), tailFrom: UInt64(old.size))
        }
    }

    /// An ID3v1 tag at the end, if there is one, gets the same names, as far as its 30 Latin-1 characters go
    static func updateV1(_ tags: Tags, _ handle: FileHandle) throws {
        let end = try handle.seekToEnd()
        guard end >= 128 else { return }
        try handle.seek(toOffset: end - 128)
        var v1 = [UInt8](try handle.read(upToCount: 128) ?? Data())
        guard v1.count == 128, v1[0..<3] == [0x54, 0x41, 0x47] else { return }
        func put(_ text: String, _ at: Int, _ length: Int) {
            guard !text.isEmpty else { return }
            let bytes = [UInt8]((text.data(using: .isoLatin1, allowLossyConversion: true) ?? Data()).prefix(length))
            v1.replaceSubrange(at..<at + length, with: bytes + [UInt8](repeating: 0, count: length - bytes.count))
        }
        put(tags.title, 3, 30)
        put(tags.artist, 33, 30)
        put(tags.album, 63, 30)
        put(tags.year, 93, 4)
        if v1[125] == 0, (1...255).contains(tags.track) { v1[126] = UInt8(tags.track) }
        try handle.seek(toOffset: end - 128)
        try handle.write(contentsOf: Data(v1))
    }

    static func frame(_ id: String, _ text: String, version: UInt8) -> [UInt8] {
        var body: [UInt8]
        if let latin = text.data(using: .isoLatin1) {
            body = [0] + latin
        } else if version == 4 {
            body = [3] + Array(text.utf8)
        } else {
            body = [1, 0xFF, 0xFE] + [UInt8](text.data(using: .utf16LittleEndian) ?? Data())
        }
        let size = version == 4 ? syncsafeBytes(body.count) : [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: body.count >> $0) }
        return Array(id.utf8) + size + [0, 0] + body
    }

    /// A text frame's value (for the self-test)
    static func text(_ raw: [UInt8]) -> String {
        let body = Array(raw.dropFirst(10))
        guard let encoding = body.first else { return "" }
        let bytes = Data(body.dropFirst())
        let decoded: String? = switch encoding {
        case 0: String(data: bytes, encoding: .isoLatin1)
        case 1: String(data: bytes, encoding: .utf16)
        case 2: String(data: bytes, encoding: .utf16BigEndian)
        default: String(data: bytes, encoding: .utf8)
        }
        return decoded?.trimmingCharacters(in: CharacterSet(charactersIn: "\0")) ?? ""
    }

    static func syncsafe(_ bytes: [UInt8], _ at: Int) -> Int {
        (0..<4).reduce(0) { $0 << 7 | Int(bytes[at + $1] & 0x7F) }
    }

    static func bigEndian(_ bytes: [UInt8], _ at: Int) -> Int {
        (0..<4).reduce(0) { $0 << 8 | Int(bytes[at + $1]) }
    }

    static func syncsafeBytes(_ value: Int) -> [UInt8] { [21, 14, 7, 0].map { UInt8((value >> $0) & 0x7F) } }
}

/// FLAC's Vorbis comment block: the five names change, other comments, pictures and the audio stay
enum FLAC {
    /// The metadata blocks and where the audio starts
    static func blocks(_ handle: FileHandle) throws -> (blocks: [(type: UInt8, body: [UInt8])], end: Int) {
        try handle.seek(toOffset: 0)
        guard try handle.read(upToCount: 4) == Data("fLaC".utf8) else { throw Failure("not a FLAC file") }
        var blocks: [(type: UInt8, body: [UInt8])] = []
        var end = 4
        var last = false
        while !last {
            let head = [UInt8](try handle.read(upToCount: 4) ?? Data())
            guard head.count == 4 else { throw Failure("damaged FLAC header") }
            last = head[0] & 0x80 != 0
            let length = Int(head[1]) << 16 | Int(head[2]) << 8 | Int(head[3])
            let body = length > 0 ? [UInt8](try handle.read(upToCount: length) ?? Data()) : []
            guard body.count == length else { throw Failure("damaged FLAC header") }
            blocks.append((head[0] & 0x7F, body))
            end += 4 + length
        }
        guard blocks.first?.type == 0 else { throw Failure("damaged FLAC header") }
        return (blocks, end)
    }

    static func comments(_ body: [UInt8]) throws -> (vendor: [UInt8], items: [String]) {
        var index = 0
        func number() throws -> Int {
            guard index + 4 <= body.count else { throw Failure("damaged FLAC tags") }
            defer { index += 4 }
            return (0..<4).reduce(0) { $0 | Int(body[index + $1]) << (8 * $1) }
        }
        func bytes(_ count: Int) throws -> [UInt8] {
            guard count >= 0, index + count <= body.count else { throw Failure("damaged FLAC tags") }
            defer { index += count }
            return Array(body[index..<index + count])
        }
        let vendor = try bytes(try number())
        let count = try number()
        var items: [String] = []
        for _ in 0..<count { items.append(String(decoding: try bytes(try number()), as: UTF8.self)) }
        return (vendor, items)
    }

    static func write(_ tags: Tags, to url: URL) throws {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        let (old, end) = try blocks(handle)
        var kept = old.filter { $0.type != 1 } // padding goes back at the end
        let index = kept.firstIndex { $0.type == 4 }
        var (vendor, items) = try index.map { try comments(kept[$0].body) } ?? (Array(Constants.vendor.utf8), [])
        let values = [("TITLE", tags.title), ("ARTIST", tags.artist), ("ALBUM", tags.album), ("DATE", tags.year),
                      ("TRACKNUMBER", tags.track > 0 ? "\(tags.track)" : ""), ("TRACKTOTAL", tags.total > 0 ? "\(tags.total)" : "")]
            .filter { !$0.1.isEmpty }
        // Only what has a new value goes; a new track number takes the old total with it
        let replaced = Set(values.map(\.0) + (tags.track > 0 ? ["TRACKTOTAL", "TOTALTRACKS"] : []))
        items.removeAll { replaced.contains($0.prefix { $0 != "=" }.uppercased()) }
        items += values.map { "\($0.0)=\($0.1)" }
        var body = littleEndian(vendor.count) + vendor + littleEndian(items.count)
        for item in items { body += littleEndian(item.utf8.count) + Array(item.utf8) }
        guard body.count < 1 << 24 else { throw Failure("tags too large") }
        if let index { kept[index].body = body } else { kept.insert((4, body), at: 1) }
        var meta = Array("fLaC".utf8)
        for block in kept { meta += [block.type] + bigEndian24(block.body.count) + block.body }
        let room = end - meta.count - 4 // what a padding block can fill without moving the audio
        let inPlace = room >= 0 && room < 1 << 24
        let padding = inPlace ? room : Constants.flacPadding
        meta += [0x81] + bigEndian24(padding) + [UInt8](repeating: 0, count: padding) // padding, the last block
        if inPlace {
            try TagWriter.overwrite(handle, with: Data(meta))
        } else {
            try TagWriter.rewrite(url, head: Data(meta), tailFrom: UInt64(end))
        }
    }

    static func littleEndian(_ value: Int) -> [UInt8] { [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: value >> $0) } }
    static func bigEndian24(_ value: Int) -> [UInt8] { [16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
}

/// M4A: AVFoundation copies the audio as it is into a new file with the changed iTunes tags, which then takes its place
enum MP4 {
    static func write(_ tags: Tags, to url: URL) async throws {
        let asset = AVURLAsset(url: url)
        let existing = try await asset.load(.metadata)
        var items: [AVMetadataItem] = []
        func add(_ identifier: AVMetadataIdentifier, _ value: (NSCopying & NSObjectProtocol)?) {
            guard let value else { return } // only what has a new value goes
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value
            items.append(item)
        }
        add(.iTunesMetadataSongName, tags.title.isEmpty ? nil : tags.title as NSString)
        add(.iTunesMetadataArtist, tags.artist.isEmpty ? nil : tags.artist as NSString)
        add(.iTunesMetadataAlbum, tags.album.isEmpty ? nil : tags.album as NSString)
        add(.iTunesMetadataReleaseDate, tags.year.isEmpty ? nil : tags.year as NSString)
        if (1...0xFFFF).contains(tags.track) {
            let number = [0, 0, UInt8(tags.track >> 8), UInt8(tags.track & 0xFF),
                          UInt8(min(tags.total, 0xFFFF) >> 8), UInt8(min(tags.total, 0xFFFF) & 0xFF), 0, 0]
            add(.iTunesMetadataTrackNumber, Data(number) as NSData)
        }
        items += existing.filter { old in !items.contains { $0.identifier == old.identifier } }
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw Failure("can't copy this M4A")
        }
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.deletingPathExtension().lastPathComponent).autotag.m4a")
        try? FileManager.default.removeItem(at: temp)
        session.outputURL = temp
        session.outputFileType = .m4a
        session.metadata = items
        await session.export()
        guard session.status == .completed else {
            try? FileManager.default.removeItem(at: temp)
            throw session.error ?? Failure("can't copy this M4A")
        }
        do {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }
}

// MARK: - Plug-in

private final class AutoTagPlugin: @unchecked Sendable {
    struct Entry {
        let path: String
        let title: String
        let artist: String
        let duration: TimeInterval
    }

    enum Result {
        case found(Tags, checked: Bool)
        case none(String)
        case written
        case failed(String)
    }

    enum Work { case lookingUp, applying }

    private let output = Output()
    private let queue = DispatchQueue(label: "MacAmpAutoTag")
    private var offline = true
    private var entries: [Entry] = []
    private var results: [String: Result] = [:]
    private var lineEntries: [Int] = []
    private var work: Work?
    private var task: Task<Void, Never>?
    private var status = ""
    private var lastDraw: TimeInterval = 0

    func run() {
        while let line = readLine() {
            guard let data = line.data(using: .utf8),
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let name = event["event"] as? String else { continue }
            if name == "quit" { break }
            queue.sync { handle(name, event) }
        }
        exit(0)
    }

    private func handle(_ name: String, _ event: [String: Any]) {
        switch name {
        case "hello":
            offline = event["offline"] as? Bool ?? true
            output.send(["cmd": "window", "id": Constants.windowID, "title": Constants.windowTitle, "height": Constants.windowHeight])
            output.send(["cmd": "window_controls", "window": Constants.windowID, "controls": [
                ["id": "lookup", "type": "button", "text": "Look up"],
                ["id": "apply", "type": "button", "text": "Apply", "enabled": false],
                ["id": "all", "type": "check", "text": "All", "value": true],
                ["id": "status", "type": "label", "text": "", "bar": "bottom"],
            ]])
        case "settings":
            offline = event["offline"] as? Bool ?? offline
        case "playlist":
            readPlaylist(event["tracks"] as? [[String: Any]] ?? [])
            if work == nil {
                // Files that left the playlist leave their results; "Wrote 12 files." outlives the rereads it caused
                let paths = Set(entries.map(\.path))
                results = results.filter { paths.contains($0.key) }
                if results.isEmpty { setStatus(idleStatus) }
                updateControls()
            }
            draw(force: true)
        case "window_shown":
            draw(force: true)
        case "window_click":
            guard work == nil, let line = (event["line"] as? NSNumber)?.intValue, lineEntries.indices.contains(line) else { return }
            let path = entries[lineEntries[line]].path
            guard case .found(let tags, let checked)? = results[path] else { return }
            results[path] = .found(tags, checked: !checked)
            draw(force: true)
            updateControls()
        case "window_control":
            control(event["id"] as? String ?? "", values: event["values"] as? [String: Any] ?? [:])
        default:
            break
        }
    }

    private func control(_ id: String, values: [String: Any]) {
        switch id {
        case "lookup" where work == .lookingUp:
            task?.cancel()
        case "lookup" where work == nil:
            startLookup()
        case "apply" where work == nil:
            startApply()
        case "all" where work == nil:
            let on = values["all"] as? Bool ?? true
            for (path, result) in results { if case .found(let tags, _) = result { results[path] = .found(tags, checked: on) } }
            draw(force: true)
            updateControls()
        default:
            break
        }
    }

    /// Local MP3, FLAC and M4A files of the playlist, each once; a file that several entries play (a CUE image) is left out
    private func readPlaylist(_ tracks: [[String: Any]]) {
        var counts: [String: Int] = [:]
        for track in tracks { if let file = track["file"] as? String { counts[file, default: 0] += 1 } }
        var seen = Set<String>()
        entries = tracks.compactMap { track in
            guard track["stream"] as? Bool == false, let file = track["file"] as? String, track["url"] as? String == file,
                  counts[file] == 1, Constants.writable.contains(URL(fileURLWithPath: file).pathExtension.lowercased()),
                  seen.insert(file).inserted else { return nil }
            return Entry(path: file, title: track["title"] as? String ?? "", artist: track["artist"] as? String ?? "",
                         duration: (track["duration"] as? NSNumber)?.doubleValue ?? 0)
        }
        entries = Array(entries.prefix(Constants.maxFiles))
    }

    private var idleStatus: String {
        entries.isEmpty ? "No MP3, FLAC or M4A files in the playlist." : "\(entries.count) files. Look up asks MusicBrainz."
    }

    private func lines() -> [String] {
        lineEntries = []
        var lines: [String] = []
        func add(_ text: String, _ entry: Int) {
            lines.append(String(text.prefix(Constants.lineLimit)))
            lineEntries.append(entry)
        }
        for (index, entry) in entries.enumerated() {
            let name = entry.artist.isEmpty ? entry.title : "\(entry.artist) - \(entry.title)"
            switch results[entry.path] {
            case .found(let tags, let checked)?:
                add("\(checked ? "[x]" : "[  ]") \(name)", index)
                add("      → \(tags.summary)", index)
            case .none(let reason)?:
                add("      \(name)", index)
                add("      \(reason)", index)
            case .written?:
                add("      \(name)", index)
                add("      tags written", index)
            case .failed(let message)?:
                add("      \(name)", index)
                add("      not written: \(message)", index)
            case nil:
                add("      \(name)", index)
            }
        }
        return lines
    }

    /// Lines and status; while working at most every `redrawGap`, so MacAmp's command limit is never reached
    private func draw(force: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        guard force || now - lastDraw >= Constants.redrawGap else { return }
        lastDraw = now
        output.send(["cmd": "window_lines", "window": Constants.windowID, "lines": lines()])
        output.send(["cmd": "window_set", "window": Constants.windowID, "id": "status", "text": status])
    }

    private func setStatus(_ text: String) {
        status = text
    }

    private var checkedCount: Int {
        results.values.filter { if case .found(_, true) = $0 { true } else { false } }.count
    }

    private func updateControls() {
        output.send(["cmd": "window_set", "window": Constants.windowID, "id": "lookup",
                     "text": work == .lookingUp ? "Stop" : "Look up", "enabled": work != .applying])
        output.send(["cmd": "window_set", "window": Constants.windowID, "id": "apply", "enabled": work == nil && checkedCount > 0])
        output.send(["cmd": "window_set", "window": Constants.windowID, "id": "all", "enabled": work == nil])
    }

    private func startLookup() {
        guard !offline else {
            setStatus("Internet is off in Preferences.")
            draw(force: true)
            return
        }
        guard !entries.isEmpty else { return }
        let todo = Self.toLookUp(entries, results: results)
        for entry in todo { results[entry.path] = nil }
        work = .lookingUp
        updateControls()
        task = Task.detached { [self] in
            var asked = false
            for (number, entry) in todo.enumerated() {
                if Task.isCancelled { break }
                queue.sync {
                    setStatus("Looking up \(number + 1) of \(todo.count)...")
                    draw()
                }
                let result: Result
                if let query = MusicBrainz.query(title: entry.title, artist: entry.artist, path: entry.path, duration: entry.duration) {
                    if asked { try? await Task.sleep(for: .seconds(Constants.requestGap)) }
                    if Task.isCancelled { break }
                    asked = true
                    do {
                        result = try await MusicBrainz.lookup(query).map { .found($0, checked: true) } ?? .none("no match")
                    } catch {
                        if Task.isCancelled { break }
                        log("\(entry.path): \(error.localizedDescription)")
                        result = .none("lookup failed")
                    }
                } else {
                    result = .none("no artist to search by")
                }
                queue.sync { results[entry.path] = result }
            }
            queue.sync {
                let found = results.values.filter { if case .found = $0 { true } else { false } }.count
                work = nil
                task = nil
                setStatus(found == 0 ? "Nothing found." : "Found \(found) of \(entries.count). Click a line to skip it.")
                draw(force: true)
                updateControls()
            }
        }
    }

    /// Look up again keeps what it found or wrote and asks only for the rest (MusicBrainz often answers 503);
    /// with nothing left it starts over
    static func toLookUp(_ entries: [Entry], results: [String: Result]) -> [Entry] {
        let rest = entries.filter { entry in
            switch results[entry.path] {
            case .found?, .written?: false
            default: true
            }
        }
        return rest.isEmpty ? entries : rest
    }

    private func startApply() {
        let todo = entries.compactMap { entry -> (String, Tags)? in
            guard case .found(let tags, true)? = results[entry.path] else { return nil }
            return (entry.path, tags)
        }
        guard !todo.isEmpty else { return }
        work = .applying
        updateControls()
        task = Task.detached { [self] in
            var failed = 0
            for (number, (path, tags)) in todo.enumerated() {
                var result = Result.written
                do {
                    try await TagWriter.write(tags, to: URL(fileURLWithPath: path))
                } catch {
                    log("\(path): \(error.localizedDescription)")
                    result = .failed(error.localizedDescription)
                    failed += 1
                }
                queue.sync {
                    results[path] = result
                    if case .written = result { output.send(["cmd": "reread", "url": path]) }
                    setStatus("Writing \(number + 1) of \(todo.count)...")
                    draw()
                }
                try? await Task.sleep(for: .seconds(Constants.commandGap))
            }
            queue.sync {
                work = nil
                task = nil
                let written = todo.count - failed
                setStatus(failed == 0 ? "Wrote \(written) \(written == 1 ? "file" : "files")." : "Wrote \(written), \(failed) failed.")
                draw(force: true)
                updateControls()
            }
        }
    }
}

// MARK: - Self-test

private func selfTest() async {
    func check(_ condition: Bool, _ what: String) {
        guard !condition else { return }
        FileHandle.standardError.write(Data("gen_autotag selftest FAILED: \(what)\n".utf8))
        exit(1)
    }
    let query = MusicBrainz.query(title: "03 - Daft Punk - One More Time", artist: "", path: "/m/03 - Daft Punk - One More Time.mp3", duration: 320)
    check(query == MusicBrainz.Query(title: "One More Time", artist: "Daft Punk", duration: 320), "a file name gives artist and title")
    check(MusicBrainz.query(title: "track01", artist: "", path: "/m/track01.mp3", duration: 0) == nil, "no artist, no lookup")
    check(MusicBrainz.query(title: "", artist: "", path: "/m/Холодно (Океан Ельзи) [-t-LNYyJ360].mp3", duration: 180)
          == MusicBrainz.Query(title: "Холодно", artist: "Океан Ельзи", duration: 180), "a yt-dlp name gives title and artist")
    check(MusicBrainz.query(title: "", artist: "", path: "/m/Песня (Кино, сл. В. Цой).mp3", duration: 0)
          == MusicBrainz.Query(title: "Песня", artist: "Кино", duration: 0), "the artist is before the comma")
    check(MusicBrainz.query(title: "", artist: "", path: "/m/Daft Punk - One More Time [A1b2C3d4E5f].mp3", duration: 0)
          == MusicBrainz.Query(title: "One More Time", artist: "Daft Punk", duration: 0), "a video id goes from a dash name too")
    check(MusicBrainz.query(title: "", artist: "", path: "/m/(Intro).mp3", duration: 0) == nil, "brackets alone have no title")

    let files = ["/m/a.mp3", "/m/b.mp3", "/m/c.mp3", "/m/d.mp3"].map { AutoTagPlugin.Entry(path: $0, title: "", artist: "", duration: 0) }
    let earlier: [String: AutoTagPlugin.Result] = ["/m/a.mp3": .found(Tags(title: "A", artist: "X"), checked: false),
                                                   "/m/b.mp3": .none("lookup failed"), "/m/c.mp3": .written]
    check(AutoTagPlugin.toLookUp(files, results: earlier).map(\.path) == ["/m/b.mp3", "/m/d.mp3"],
          "Look up again asks only for files without a match")
    check(AutoTagPlugin.toLookUp(Array(files.prefix(1)), results: earlier).map(\.path) == ["/m/a.mp3"],
          "with everything found, Look up starts over")
    check(MusicBrainz.request(MusicBrainz.Query(title: "A+B", artist: "C", duration: 0)).url!.absoluteString.contains("A%2BB"),
          "a plus sign stays a plus sign")
    check(MusicBrainz.request(query!).url!.absoluteString.contains("dur:%5B317000%20TO%20323000%5D"), "the length narrows the search")

    // A live recording; the studio one on its album, a single and a compilation; a compilation's own copy on an earlier
    // "album"; one of a wrong length
    let answer = """
    {"recordings":[
     {"score":100,"title":"One More Time (Live)","length":330000,"artist-credit":[{"name":"Daft Punk","joinphrase":""}],
      "releases":[{"title":"Alive 2007","status":"Official","date":"2007-11-19","release-group":{"primary-type":"Album","secondary-types":["Live"]},"media":[{"track-offset":5,"track-count":12}]}]},
     {"score":98,"title":"One More Time","length":320357,"artist-credit":[{"name":"Daft Punk","joinphrase":""}],
      "releases":[{"title":"One More Time","status":"Official","date":"2000-11-13","release-group":{"primary-type":"Single"},"media":[{"track-offset":0,"track-count":3}]},
                  {"title":"Musique Vol. 1","status":"Official","date":"2006-04-03","release-group":{"primary-type":"Album","secondary-types":["Compilation"]},"media":[{"track-offset":10,"track-count":15}]},
                  {"title":"Discovery","status":"Official","date":"2001-03-12","release-group":{"primary-type":"Album"},"media":[{"track-offset":0,"track-count":14}]}]},
     {"score":100,"title":"One More Time","length":320000,"artist-credit":[{"name":"Daft Punk","joinphrase":""}],
      "releases":[{"title":"Essentials","status":"Official","date":"2000","release-group":{"primary-type":"Album"},"media":[{"track-offset":4,"track-count":20}]}]},
     {"score":95,"title":"One More Time","length":200000,"artist-credit":[{"name":"Daft Punk","joinphrase":""}],
      "releases":[{"title":"Edit","status":"Official","date":"1999","release-group":{"primary-type":"Album"},"media":[{"track-offset":0,"track-count":1}]}]}]}
    """
    let picked = MusicBrainz.pick(Data(answer.utf8), for: query!)
    check(picked == Tags(title: "One More Time", artist: "Daft Punk", album: "Discovery", year: "2001", track: 1, total: 14),
          "the studio album of the recording of this length (\(String(describing: picked)))")
    check(MusicBrainz.pick(Data(answer.utf8), for: MusicBrainz.Query(title: "One More Time", artist: "Justice", duration: 320)) == nil,
          "another artist matches nothing")

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gen_autotag-selftest-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let tags = Tags(title: "Один раз", artist: "Daft Punk", album: "Discovery", year: "2001", track: 1, total: 14)
    func frames(_ url: URL) -> [String: String] {
        guard let handle = try? FileHandle(forReadingFrom: url), let tag = try? ID3.read(handle) else { return [:] }
        return Dictionary(tag.frames.map { ($0.id, $0.id.hasPrefix("T") ? ID3.text($0.raw) : "\($0.raw.count)") }) { $1 }
    }

    // MP3 without a tag: a new one in front, the audio and the ID3v1 tag at the end after it
    let audio = [UInt8](repeating: 0x55, count: 5000)
    var v1 = [UInt8](repeating: 0, count: 128)
    v1.replaceSubrange(0..<3, with: Array("TAG".utf8))
    let bare = folder.appendingPathComponent("bare.mp3")
    FileManager.default.createFile(atPath: bare.path, contents: Data(audio + v1))
    do { try await TagWriter.write(tags, to: bare) } catch { check(false, "MP3 without a tag: \(error)") }
    var written = frames(bare)
    check(written["TIT2"] == "Один раз" && written["TPE1"] == "Daft Punk" && written["TALB"] == "Discovery"
          && written["TYER"] == "2001" && written["TRCK"] == "1/14", "MP3: a new ID3v2.3 tag (\(written))")
    let bareData = [UInt8](try! Data(contentsOf: bare))
    check(Array(bareData.suffix(128 + audio.count).prefix(audio.count)) == audio, "MP3: the audio is untouched")
    check(String(decoding: bareData.suffix(128)[bareData.count - 128 + 33..<bareData.count - 128 + 42], as: UTF8.self) == "Daft Punk"
          && bareData[bareData.count - 2] == 1, "MP3: the ID3v1 tag follows")

    // MP3 with a tag and padding: written in place, a comment frame stays, the file keeps its size
    let comment = ID3.frame("TXXX", "replaygain", version: 3)
    let old = ID3.frame("TIT2", "Old", version: 3) + comment
    let tagged = folder.appendingPathComponent("tagged.mp3")
    let header: [UInt8] = [0x49, 0x44, 0x33, 3, 0, 0] + ID3.syncsafeBytes(old.count + 1000)
    FileManager.default.createFile(atPath: tagged.path, contents: Data(header + old + [UInt8](repeating: 0, count: 1000) + audio))
    do { try await TagWriter.write(tags, to: tagged) } catch { check(false, "MP3 with a tag: \(error)") }
    written = frames(tagged)
    check(written["TIT2"] == "Один раз" && written["TXXX"] == "replaygain", "MP3: names replaced, other frames kept (\(written))")
    let taggedData = [UInt8](try! Data(contentsOf: tagged))
    check(taggedData.count == header.count + old.count + 1000 + audio.count && Array(taggedData.suffix(audio.count)) == audio,
          "MP3: written in the padding, the audio where it was")

    // FLAC and M4A made by afconvert from a second of tone
    let wav = folder.appendingPathComponent("tone.wav")
    let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100)!
    buffer.frameLength = 44100
    for frame in 0..<44100 { for channel in 0..<2 { buffer.floatChannelData![channel][frame] = Float(sin(Double(frame) * 0.06)) * 0.3 } }
    do {
        let file = try AVAudioFile(forWriting: wav, settings: format.settings)
        try file.write(from: buffer)
    } catch { check(false, "a WAV to convert: \(error)") }
    func convert(_ name: String, _ arguments: [String]) -> URL {
        let url = folder.appendingPathComponent(name)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
        process.arguments = arguments + [wav.path, url.path]
        try? process.run()
        process.waitUntilExit()
        check(process.terminationStatus == 0, "afconvert made \(name)")
        return url
    }
    func frames(of url: URL) -> AVAudioFramePosition { (try? AVAudioFile(forReading: url))?.length ?? -1 }

    let flac = convert("tone.flac", ["-f", "flac", "-d", "flac"])
    let flacFrames = frames(of: flac)
    do { try await TagWriter.write(tags, to: flac) } catch { check(false, "FLAC: \(error)") }
    do { try await TagWriter.write(Tags(title: "Again", artist: "Daft Punk"), to: flac) } catch { check(false, "FLAC again: \(error)") }
    let flacHandle = try! FileHandle(forReadingFrom: flac)
    let flacBlocks = try? FLAC.blocks(flacHandle)
    let flacComments = flacBlocks?.blocks.first { $0.type == 4 }.flatMap { try? FLAC.comments($0.body).items } ?? []
    check(flacComments.contains("TITLE=Again") && !flacComments.contains("TITLE=Один раз") && flacComments.contains("ALBUM=Discovery")
          && flacComments.contains("TRACKTOTAL=14"), "FLAC: comments replaced, the rest kept (\(flacComments))")
    check(frames(of: flac) == flacFrames && flacFrames > 0, "FLAC: still plays, as long as before")

    let m4a = convert("tone.m4a", ["-f", "m4af", "-d", "aac"])
    let m4aFrames = frames(of: m4a)
    do { try await TagWriter.write(tags, to: m4a) } catch { check(false, "M4A: \(error)") }
    let metadata = (try? await AVURLAsset(url: m4a).load(.metadata)) ?? []
    var values: [String: String] = [:]
    for item in metadata {
        guard let id = item.identifier else { continue }
        let text = try? await item.load(.stringValue)
        let data = try? await item.load(.dataValue)
        values[id.rawValue] = text ?? data.map { "\([UInt8]($0))" }
    }
    check(values[AVMetadataIdentifier.iTunesMetadataSongName.rawValue] == "Один раз"
          && values[AVMetadataIdentifier.iTunesMetadataAlbum.rawValue] == "Discovery"
          && values[AVMetadataIdentifier.iTunesMetadataTrackNumber.rawValue] == "[0, 0, 0, 1, 0, 14, 0, 0]", "M4A: iTunes tags (\(values))")
    check(abs(frames(of: m4a) - m4aFrames) < 4096 && m4aFrames > 0, "M4A: still plays, as long as before")
    check((try? FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".") }) == [], "no copies left behind")
    FileHandle.standardError.write(Data("gen_autotag selftest passed\n".utf8))
}

if CommandLine.arguments.contains("--selftest") {
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        await selfTest()
        done.signal()
    }
    done.wait()
} else {
    AutoTagPlugin().run()
}
