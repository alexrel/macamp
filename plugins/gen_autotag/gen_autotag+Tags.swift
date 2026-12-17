import Foundation
import AVFoundation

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
