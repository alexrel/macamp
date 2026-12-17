import Foundation
import AVFoundation

/// Vorbis comments (FLAC, Ogg Vorbis, Ogg Opus) read by MacAmp itself, for when AVFoundation gives none: macOS 14 reads
/// no FLAC tags and no Ogg at all. Keys and common keys as AVFoundation gives them on macOS 15.
enum VorbisComments {
    /// A comment block or packet larger than this is not a tag list (Ogg cover art lives in it, still far below)
    static let maxBytes = 16 << 20
    static let commonKeys: [String: AVMetadataKey] = ["TITLE": .commonKeyTitle, "ARTIST": .commonKeyArtist, "ALBUM": .commonKeyAlbumName,
                                                      "DATE": .commonKeyCreationDate, "DESCRIPTION": .commonKeyDescription,
                                                      "ENCODER": .commonKeySoftware]

    static func metadata(of url: URL) -> [MetadataValues] {
        let ext = url.pathExtension.lowercased()
        guard ext == "flac" || PluginManager.oggFormats.contains(ext), url.isFileURL,
              let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        guard let comments = ext == "flac" ? flacBlock(handle) : oggPacket(handle) else { return [] }
        return entries(comments).map { MetadataValues(key: $0, commonKey: commonKeys[$0], string: $1, number: nil, data: nil) }
    }

    /// The VORBIS_COMMENT block (type 4) of a FLAC file
    private static func flacBlock(_ handle: FileHandle) -> [UInt8]? {
        guard read(handle, 4)?.elementsEqual("fLaC".utf8) == true else { return nil }
        while let header = read(handle, 4) {
            let length = Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
            if header[0] & 0x7F == 4 { return read(handle, length) }
            guard header[0] & 0x80 == 0, let offset = try? handle.offset(),
                  (try? handle.seek(toOffset: offset + UInt64(length))) != nil else { return nil }
        }
        return nil
    }

    /// The second packet of an Ogg stream, the comment header: "\u{3}vorbis" or "OpusTags", then the comments
    private static func oggPacket(_ handle: FileHandle) -> [UInt8]? {
        var packet: [UInt8] = [], packets = 0
        while let header = read(handle, 27), header.starts(with: "OggS".utf8), let lacing = read(handle, Int(header[26])),
              let body = read(handle, lacing.reduce(0) { $0 + Int($1) }) {
            var at = 0
            for size in lacing.map(Int.init) {
                packet += body[at ..< at + size]
                at += size
                guard size < 255 else { continue } // 255: the packet goes on in the next segment
                packets += 1
                if packets == 2 {
                    let magic = ["\u{3}vorbis", "OpusTags"].first { packet.starts(with: $0.utf8) }
                    return magic.map { Array(packet.dropFirst($0.utf8.count)) }
                }
                packet = []
            }
            guard packet.count <= maxBytes else { return nil }
        }
        return nil
    }

    /// "KEY=value" entries after the vendor string, keys upper-cased
    static func entries(_ bytes: [UInt8]) -> [(String, String)] {
        var at = 0
        func le32() -> Int? {
            guard at + 4 <= bytes.count else { return nil }
            defer { at += 4 }
            return Int(bytes[at]) | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24
        }
        guard let vendor = le32(), vendor <= bytes.count - at else { return [] }
        at += vendor
        guard let count = le32() else { return [] }
        var result: [(String, String)] = []
        for _ in 0 ..< count {
            guard let length = le32(), length <= bytes.count - at else { break }
            let entry = String(decoding: bytes[at ..< at + length], as: UTF8.self)
            at += length
            guard let equals = entry.firstIndex(of: "=") else { continue }
            result.append((entry[..<equals].uppercased(), String(entry[entry.index(after: equals)...])))
        }
        return result
    }

    private static func read(_ handle: FileHandle, _ count: Int) -> [UInt8]? {
        guard count > 0 else { return [] }
        guard count <= maxBytes, let data = try? handle.read(upToCount: count), data.count == count else { return nil }
        return [UInt8](data)
    }
}
