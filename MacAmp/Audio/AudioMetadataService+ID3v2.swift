import Foundation
import AVFoundation
import OSLog

extension AudioMetadataService {
    // MARK: - AVFoundation & ID3v2 Reader
    
    func readAVAndID3v2Metadata(_ items: [MetadataValues], into id3v2: inout ID3v2Tag, artwork: inout ArtworkInfo?) {
        for item in items {
            let keyStr = item.key
            guard !keyStr.isEmpty else { continue }
            
            // Title (TIT2, ©nam)
            if keyStr == "TIT2" || keyStr.contains("TIT2") || keyStr.hasSuffix("©nam") || item.commonKey == .commonKeyTitle {
                if let val = item.string.map(TextEncoding.repairCyrillic), !val.isEmpty, id3v2.title.isEmpty {
                    id3v2.title = val.trimmingCharacters(in: .whitespacesAndNewlines)
                    id3v2.hasTag = true
                }
            }
            // Artist (TPE1, ©ART)
            else if keyStr == "TPE1" || keyStr.contains("TPE1") || keyStr.hasSuffix("©ART") || item.commonKey == .commonKeyArtist {
                if let val = item.string.map(TextEncoding.repairCyrillic), !val.isEmpty, id3v2.artist.isEmpty {
                    id3v2.artist = val.trimmingCharacters(in: .whitespacesAndNewlines)
                    id3v2.hasTag = true
                }
            }
            // Album (TALB, ©alb)
            else if keyStr == "TALB" || keyStr.contains("TALB") || keyStr.hasSuffix("©alb") || item.commonKey == .commonKeyAlbumName {
                if let val = item.string.map(TextEncoding.repairCyrillic), !val.isEmpty, id3v2.album.isEmpty {
                    id3v2.album = val.trimmingCharacters(in: .whitespacesAndNewlines)
                    id3v2.hasTag = true
                }
            }
            // Year (TYER, TDRC, ©day, Vorbis DATE)
            else if keyStr == "DATE" || keyStr == "TYER" || keyStr == "TDRC" || keyStr.contains("TYER") || keyStr.contains("TDRC") || keyStr.hasSuffix("©day") {
                if let val = item.string.map(TextEncoding.repairCyrillic), !val.isEmpty, id3v2.year.isEmpty {
                    id3v2.year = String(val.trimmingCharacters(in: .whitespacesAndNewlines).prefix(4))
                    id3v2.hasTag = true
                }
            }
            // Track Number (TRCK, trkn, Vorbis TRACKNUMBER)
            else if keyStr == "TRACKNUMBER" || keyStr == "TRCK" || keyStr.contains("TRCK") || keyStr.hasSuffix("trkn") {
                if let val = item.string.map(TextEncoding.repairCyrillic), !val.isEmpty, id3v2.trackNumber.isEmpty {
                    id3v2.trackNumber = val.trimmingCharacters(in: .whitespacesAndNewlines)
                    id3v2.hasTag = true
                } else if let num = item.number, id3v2.trackNumber.isEmpty {
                    id3v2.trackNumber = "\(num)"
                    id3v2.hasTag = true
                }
            }
            // Disc Number (TPOS, disk, Vorbis DISCNUMBER)
            else if keyStr == "DISCNUMBER" || keyStr == "TPOS" || keyStr.contains("TPOS") || keyStr.hasSuffix("disk") {
                if let val = item.string.map(TextEncoding.repairCyrillic), !val.isEmpty, id3v2.discNumber.isEmpty {
                    id3v2.discNumber = val.trimmingCharacters(in: .whitespacesAndNewlines)
                    id3v2.hasTag = true
                }
            }
            // Genre (TCON, ©gen, gnre, Vorbis GENRE)
            else if keyStr == "GENRE" || keyStr == "TCON" || keyStr.contains("TCON") || keyStr.hasSuffix("©gen") || keyStr.hasSuffix("gnre") {
                if let val = item.string.map(TextEncoding.repairCyrillic), !val.isEmpty, id3v2.genre.isEmpty {
                    // Normalize standard ID3 genre (e.g. "(17)" -> "Rock")
                    var g = val.trimmingCharacters(in: .whitespacesAndNewlines)
                    if g.hasPrefix("(") && g.hasSuffix(")") {
                        let inner = String(g.dropFirst().dropLast())
                        if let idx = UInt8(inner) {
                            g = ID3Genre.name(for: idx)
                        }
                    }
                    id3v2.genre = g
                    id3v2.hasTag = true
                }
            }
            // Composer (TCOM, ©wrt)
            else if keyStr == "TCOM" || keyStr.contains("TCOM") || keyStr.hasSuffix("©wrt") {
                if let val = item.string.map(TextEncoding.repairCyrillic), !val.isEmpty, id3v2.composer.isEmpty {
                    id3v2.composer = val.trimmingCharacters(in: .whitespacesAndNewlines)
                    id3v2.hasTag = true
                }
            }
            // Original Artist (TOPE)
            else if keyStr == "TOPE" || keyStr.contains("TOPE") {
                if let val = item.string.map(TextEncoding.repairCyrillic), !val.isEmpty, id3v2.originalArtist.isEmpty {
                    id3v2.originalArtist = val.trimmingCharacters(in: .whitespacesAndNewlines)
                    id3v2.hasTag = true
                }
            }
            // Copyright (TCOP, cprt)
            else if keyStr == "TCOP" || keyStr.contains("TCOP") || keyStr.hasSuffix("cprt") {
                if let val = item.string.map(TextEncoding.repairCyrillic), !val.isEmpty, id3v2.copyright.isEmpty {
                    id3v2.copyright = val.trimmingCharacters(in: .whitespacesAndNewlines)
                    id3v2.hasTag = true
                }
            }
            // URL (WXXX, WOAR, WCOP)
            else if keyStr.hasPrefix("W") || keyStr.contains("WXXX") {
                if let val = item.string.map(TextEncoding.repairCyrillic), !val.isEmpty, id3v2.url.isEmpty {
                    id3v2.url = val.trimmingCharacters(in: .whitespacesAndNewlines)
                    id3v2.hasTag = true
                }
            }
            // Encoded By (TENC, ©too)
            else if keyStr == "TENC" || keyStr.contains("TENC") || keyStr.hasSuffix("©too") {
                if let val = item.string.map(TextEncoding.repairCyrillic), !val.isEmpty, id3v2.encodedBy.isEmpty {
                    id3v2.encodedBy = val.trimmingCharacters(in: .whitespacesAndNewlines)
                    id3v2.hasTag = true
                }
            }
            // Comment (COMM, ©cmt)
            else if keyStr == "COMM" || keyStr.contains("COMM") || keyStr.hasSuffix("©cmt") {
                if let val = item.string.map(TextEncoding.repairCyrillic), !val.isEmpty, id3v2.comment.isEmpty {
                    id3v2.comment = val.trimmingCharacters(in: .whitespacesAndNewlines)
                    id3v2.hasTag = true
                }
            }
            // Artwork / Cover Art (APIC, covr, artwork)
            else if keyStr == "APIC" || keyStr.contains("APIC") || keyStr.hasSuffix("covr") || item.commonKey == .commonKeyArtwork {
                if artwork == nil, let data = item.data {
                    let mime = (data.prefix(3) == Data([0xFF, 0xD8, 0xFF])) ? "image/jpeg" : "image/png"
                    artwork = ArtworkInfo(imageData: data, mimeType: mime)
                    id3v2.hasTag = true
                }
            }
        }
    }
    
    // MARK: - MP3 In-Place Tag Writing
    
    func writeMP3Tags(_ metadata: AudioFileMetadata, to url: URL) throws {
        let fileData = try Data(contentsOf: url, options: .alwaysMapped)
        guard fileData.count >= 128 else {
            throw NSError(domain: "MacAmp.AudioMetadataService", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "File is too small to contain audio frames."
            ])
        }
        
        // 1. Identify and strip existing ID3v2 tag at the start of file
        var audioStartOffset = 0
        if fileData.count >= ID3v2FrameList.headerSize && fileData.prefix(3) == ID3v2FrameList.magic {
            audioStartOffset = ID3v2FrameList.length(of: fileData)
        }
        
        // 2. Identify and strip existing ID3v1 tag at the end of file (128 bytes)
        var audioEndOffset = fileData.count
        if fileData.count >= 128 {
            let last128 = fileData[(fileData.count - 128)...]
            if last128[last128.startIndex] == 0x54 && last128[last128.startIndex + 1] == 0x41 && last128[last128.startIndex + 2] == 0x47 { // "TAG"
                audioEndOffset = fileData.count - 128
            }
        }
        
        if audioStartOffset > audioEndOffset {
            audioStartOffset = 0
            audioEndOffset = fileData.count
        }
        
        let audioPayload = fileData[audioStartOffset..<audioEndOffset]
        
        // 3. Build the new ID3v2 tag
        var newID3v2Data = Data()
        if metadata.id3v2.hasTag {
            do {
                let old = try ID3v2FrameList(file: fileData) ?? ID3v2FrameList()
                newID3v2Data = try old.updated(with: metadata.id3v2, artwork: metadata.artwork).data()
            } catch {
                Self.log.error("ID3v2 tag not saved: \(error.localizedDescription)")
                throw error
            }
        } else if metadata.id3v2.hasOnlyHiddenFrames {
            newID3v2Data = Data(fileData[..<audioStartOffset])
        }
        
        // 4. Build new ID3v1 tag
        var newID3v1Data = Data()
        if metadata.id3v1.hasTag {
            newID3v1Data = buildID3v1Tag(metadata.id3v1)
        }
        
        // 5. Combine: [ID3v2] + [Audio Frames] + [ID3v1]
        var combined = Data()
        combined.reserveCapacity(newID3v2Data.count + audioPayload.count + newID3v1Data.count)
        combined.append(newID3v2Data)
        combined.append(audioPayload)
        combined.append(newID3v1Data)
        
        // 6. Write atomically to disk
        try combined.write(to: url, options: .atomic)
    }

    private static let log = Logger(category: "Tags")
}

/// A file's ID3v2 tag, frame by frame. Saving keeps the tag's version, and every frame the editor doesn't show or
/// the user didn't change goes back byte for byte (album artist, lyrics, ReplayGain, ratings, more pictures).
struct ID3v2FrameList {
    static let magic = Data("ID3".utf8)
    static let headerSize = 10
    private static let maxTagSize = 1 << 28       // a synchsafe size has 28 bits
    private static let maxFrameSizeV2 = 1 << 24

    struct Frame {
        var id: String
        var flags: [UInt8] = [0, 0]
        var payload: Data
    }

    /// 2, 3 or 4: the 2.x of the tag; new tags are 2.3
    private(set) var version: UInt8 = 3
    private(set) var frames: [Frame] = []

    init() {}

    /// Whole tag at the start of `file`, header and footer included
    static func length(of file: Data) -> Int {
        let header = [UInt8](file.prefix(headerSize))
        let hasFooter = header[3] == 4 && header[5] & 0x10 != 0
        return headerSize + synchsafe(header[6...]) + (hasFooter ? headerSize : 0)
    }

    /// nil without a tag; throws when it can't be read whole, as writing it back would lose the rest
    init?(file: Data) throws {
        guard file.count >= Self.headerSize, file.prefix(3) == Self.magic else { return nil }
        let header = [UInt8](file.prefix(Self.headerSize))
        version = header[3]
        let isUnsynchronised = header[5] & 0x80 != 0
        let hasExtension = header[5] & 0x40 != 0 // in 2.2 the bit means compression, which was never defined
        let end = Self.headerSize + Self.synchsafe(header[6...])
        guard (2...4).contains(version), Self.length(of: file) <= file.count, !(version == 2 && hasExtension) else { throw Self.unreadable }
        var body = [UInt8](file[Self.headerSize..<end])
        if isUnsynchronised, version < 4 { body = Self.resynchronised(body) }
        if hasExtension {
            guard body.count >= 4 else { throw Self.unreadable }
            // Only padding, a checksum and restrictions of the old tag; 2.4 counts the size field itself
            let size = version == 4 ? Self.synchsafe(body[..<4]) : 4 + Self.bigEndian(body[..<4])
            guard size <= body.count else { throw Self.unreadable }
            body.removeFirst(size)
        }
        // iTunes wrote plain sizes into 2.4 tags
        guard let read = Self.parse(body, version: version) ?? (version == 4 ? Self.parse(body, version: version, plainSizes: true) : nil) else {
            throw Self.unreadable
        }
        frames = read
        // 2.4 may say it once for the whole tag; the new header doesn't
        if isUnsynchronised, version == 4 { for i in frames.indices { frames[i].flags[1] |= 0x02 } }
    }

    private static func parse(_ body: [UInt8], version: UInt8, plainSizes: Bool = false) -> [Frame]? {
        let idLength = version == 2 ? 3 : 4, sizeLength = idLength, flagLength = version == 2 ? 0 : 2
        var frames: [Frame] = []
        var at = 0
        while at + idLength + sizeLength + flagLength <= body.count, body[at] != 0 {
            let id = body[at..<(at + idLength)]
            // Some taggers fill a 2.2 name up to four bytes
            guard id.enumerated().allSatisfy({ i, c in (0x41...0x5A).contains(c) || i > 0 && (0x30...0x39).contains(c) || i == 3 && (c == 0 || c == 0x20) }) else { return nil }
            at += idLength
            let field = body[at..<(at + sizeLength)]
            let isSynchsafe = version == 4 && !plainSizes
            guard !isSynchsafe || field.allSatisfy({ $0 < 0x80 }) else { return nil }
            let size = isSynchsafe ? synchsafe(field) : bigEndian(field)
            at += sizeLength
            let flags = Array(body[at..<(at + flagLength)])
            at += flagLength
            guard size <= body.count - at else { return nil }
            frames.append(Frame(id: String(decoding: id, as: UTF8.self), flags: flags, payload: Data(body[at..<(at + size)])))
            at += size
        }
        return body[at...].allSatisfy { $0 == 0 } ? frames : nil // padding
    }

    // MARK: Editing

    /// The tag with the editor's fields in it; an emptied field goes
    func updated(with tag: ID3v2Tag, artwork: ArtworkInfo?) -> ID3v2FrameList {
        var kept = frames
        var new: [Frame] = []
        // macOS names only the title, artist, album and picture of a 2.2 tag: the other fields come up empty without being emptied
        let showsAll = version > 2

        func setText(_ ids: [String], _ value: String, isShown: Bool, isSame: (String) -> Bool) {
            guard !value.isEmpty else {
                if isShown { kept.removeAll { ids.contains($0.id) && $0.strings(version) != nil } }
                return
            }
            if let old = kept.first(where: { ids.contains($0.id) }), old.strings(version)?.first.map(isSame) == true { return }
            kept.removeAll { ids.contains($0.id) }
            new.append(Frame(id: ids[0], payload: encoded(value)))
        }
        func setText(_ id: String, _ idV2: String, _ value: String, isShown: Bool) {
            setText([version == 2 ? idV2 : id], value, isShown: isShown) { $0 == value }
        }
        setText("TIT2", "TT2", tag.title, isShown: true)
        setText("TPE1", "TP1", tag.artist, isShown: true)
        setText("TALB", "TAL", tag.album, isShown: true)
        // The editor shows the year of a full date
        setText(version == 2 ? ["TYE"] : version == 3 ? ["TYER", "TDRC"] : ["TDRC", "TYER"], tag.year, isShown: showsAll) { $0.prefix(4) == tag.year }
        setText("TRCK", "TRK", tag.trackNumber, isShown: showsAll)
        setText("TPOS", "TPA", tag.discNumber, isShown: showsAll)
        setText("TCON", "TCO", tag.genre, isShown: showsAll)
        setText("TCOM", "TCM", tag.composer, isShown: showsAll)
        setText("TOPE", "TOA", tag.originalArtist, isShown: showsAll)
        setText("TCOP", "TCR", tag.copyright, isShown: showsAll)
        setText("TENC", "TEN", tag.encodedBy, isShown: showsAll)

        // Of links, comments and pictures the editor shows the first one: only that one changes
        let link = tag.url.data(using: .isoLatin1) ?? Data(tag.url.utf8)
        let shownLink = showsAll ? kept.firstIndex { $0.id.hasPrefix("W") && $0.link(version)?.isEmpty == false } : nil
        if shownLink.map({ kept[$0].link(version) != link }) ?? true {
            if let shownLink { kept.remove(at: shownLink) }
            if !link.isEmpty { new.append(Frame(id: version == 2 ? "WXX" : "WXXX", payload: Data([0, 0]) + link)) }
        }

        let shownComment = showsAll ? kept.firstIndex { $0.id == "COMM" && $0.strings(version)?.first?.isEmpty == false } : nil
        if shownComment.map({ kept[$0].strings(version)?.first != tag.comment }) ?? true {
            if let shownComment { kept.remove(at: shownComment) }
            if !tag.comment.isEmpty {
                let text = encoded(tag.comment)
                let emptyDescription = text[0] == 1 ? Data([0xFF, 0xFE, 0, 0]) : Data([0])
                new.append(Frame(id: version == 2 ? "COM" : "COMM", payload: text.prefix(1) + Data("eng".utf8) + emptyDescription + text.dropFirst()))
            }
        }

        let pictureID = version == 2 ? "PIC" : "APIC"
        let image = artwork?.imageData ?? Data()
        if image.isEmpty || !kept.contains(where: { $0.id == pictureID && $0.content(version)?.suffix(image.count) == image }) {
            if let shown = kept.firstIndex(where: { $0.id == pictureID && $0.content(version) != nil }) { kept.remove(at: shown) }
            if let artwork, !image.isEmpty {
                let format = version == 2 ? Data((artwork.mimeType == "image/png" ? "PNG" : "JPG").utf8) : Data(artwork.mimeType.utf8) + [0]
                let frontCover: UInt8 = 3
                new.append(Frame(id: pictureID, payload: Data([0]) + format + [frontCover, 0] + image))
            }
        }

        var result = self
        result.frames = new + kept
        return result
    }

    /// A text with its encoding byte: UTF-8 exists only since 2.4, before it Latin-1 and UTF-16
    private func encoded(_ text: String) -> Data {
        if version == 4 { return Data([3]) + Data(text.utf8) }
        if text.utf8.allSatisfy({ $0 < 0x80 }) { return Data([0]) + Data(text.utf8) }
        return Data([1, 0xFF, 0xFE]) + (text.data(using: .utf16LittleEndian) ?? Data())
    }

    // MARK: Writing

    func data() throws -> Data {
        var body = Data()
        for frame in frames {
            guard version > 2 || frame.payload.count < Self.maxFrameSizeV2, frame.payload.count < Self.maxTagSize else { throw Self.tooBig }
            body += Data(frame.id.utf8)
            let size = UInt32(frame.payload.count)
            body += version == 4 ? Self.synchsafe(size) : withUnsafeBytes(of: size.bigEndian) { Data($0.suffix(version == 2 ? 3 : 4)) }
            if version > 2 { body += frame.flags }
            body += frame.payload
        }
        guard body.count < Self.maxTagSize else { throw Self.tooBig }
        return Self.magic + [version, 0, 0] + Self.synchsafe(UInt32(body.count)) + body
    }

    private static func error(_ text: String) -> NSError {
        NSError(domain: "MacAmp.AudioMetadataService", code: 3, userInfo: [NSLocalizedDescriptionKey: text])
    }
    private static let unreadable = error("This file's ID3v2 tag is damaged or of an unknown kind. Nothing was saved, so that no tags are lost.")
    private static let tooBig = error("The picture is too big for an ID3v2 tag.")

    // MARK: Numbers

    private static func synchsafe(_ bytes: ArraySlice<UInt8>) -> Int { bytes.reduce(0) { $0 << 7 | Int($1 & 0x7F) } }
    private static func bigEndian(_ bytes: ArraySlice<UInt8>) -> Int { bytes.reduce(0) { $0 << 8 | Int($1) } }
    private static func synchsafe(_ value: UInt32) -> Data { Data([21, 14, 7, 0].map { UInt8(value >> $0 & 0x7F) }) }

    /// Unsynchronisation puts a zero after every 0xFF: this takes it out
    fileprivate static func resynchronised(_ bytes: [UInt8]) -> [UInt8] {
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count)
        var afterFF = false
        for byte in bytes {
            if !(afterFF && byte == 0) { result.append(byte) }
            afterFF = byte == 0xFF
        }
        return result
    }
}

extension ID3v2FrameList.Frame {
    /// The payload as its frame type defines it; nil when compressed or encrypted
    func content(_ version: UInt8) -> Data? {
        guard version > 2 else { return payload }
        let format = flags[1]
        if version == 3 {
            guard format & 0xC0 == 0 else { return nil }
            return format & 0x20 != 0 ? payload.dropFirst() : payload // a group's number in front
        }
        guard format & 0x0C == 0 else { return nil }
        let data = payload.dropFirst((format & 0x40 != 0 ? 1 : 0) + (format & 0x01 != 0 ? 4 : 0)) // and the data length
        return format & 0x02 != 0 ? Data(ID3v2FrameList.resynchronised([UInt8](data))) : data
    }

    /// A text or comment frame's strings, without a comment's language and description, trimmed as the editor shows them
    func strings(_ version: UInt8) -> [String]? {
        guard let content = content(version), let encoding = content.first else { return nil }
        let isComment = id == "COMM"
        let encodings: [String.Encoding] = [.isoLatin1, .utf16, .utf16BigEndian, .utf8]
        guard encodings.indices.contains(Int(encoding)),
              let text = String(data: Data(content.dropFirst(isComment ? 4 : 1)), encoding: encodings[Int(encoding)]) else { return nil }
        let parts = text.components(separatedBy: "\0").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}").union(.whitespacesAndNewlines)) }
        return isComment ? Array(parts.dropFirst()) : parts
    }

    /// A link frame's address: Latin-1 to the end, after a description in WXXX
    func link(_ version: UInt8) -> Data? {
        guard var bytes = content(version).map([UInt8].init) else { return nil }
        while bytes.last == 0 { bytes.removeLast() }
        guard id == "WXXX" else { return Data(bytes) }
        return Data(bytes.dropFirst().split(separator: 0, omittingEmptySubsequences: false).last ?? [])
    }
}
