import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

// The books: folders of audio files under the user's folder, read in the background and kept between runs

struct Chapter: Codable, Equatable {
    var file: String
    var title: String
    var duration: Double
}

struct Book: Codable, Equatable {
    /// Its folder, or the file of a book that is one file
    var path: String
    var title: String
    var author: String
    var chapters: [Chapter]
    /// Its files' names, sizes and dates: read again only when they change
    var stamp: String
    var hasCover: Bool

    var duration: Double { chapters.reduce(0) { $0 + $1.duration } }

    /// Seconds from the book's start to a place in a chapter
    func offset(_ chapter: Int, _ position: Double) -> Double { chapters[..<chapter].reduce(0) { $0 + $1.duration } + position }

    /// The chapter and place `seconds` from (`chapter`, `position`), stopping at the book's ends
    func place(_ chapter: Int, _ position: Double, moved seconds: Double) -> (chapter: Int, position: Double) {
        var index = chapter, target = position + seconds
        while target < 0, index > 0 {
            index -= 1
            target += chapters[index].duration
        }
        while index < chapters.count - 1, chapters[index].duration > 0, target >= chapters[index].duration {
            target -= chapters[index].duration
            index += 1
        }
        target = max(0, target)
        return (index, chapters[index].duration > 0 ? min(target, max(0, chapters[index].duration - 1)) : target)
    }
}

enum BookScanner {
    /// What MacAmp plays by itself, without MIDI and video
    static let types: Set<String> = ["mp3", "m4a", "aac", "flac", "ogg", "oga", "opus", "wav", "aif", "aiff", "alac", "mp2"]
    /// Files read at once: a network drive answers several requests as fast as one
    static let parallelReads = 4
    /// Raised when books are read differently: those kept from before are read again
    static let readVersion = 3

    /// A book found on disk: its files in order, not read yet
    struct Found {
        var path: String
        var files: [URL]
        var stamp: String
    }

    /// Every book under `root`; nil when the folder can't be read (a drive that isn't connected). `failed`: folders inside it that couldn't be
    static func find(in root: URL) -> (books: [Found], failed: [String])? {
        guard let items = contents(root) else { return nil }
        var books: [Found] = [], failed: [String] = []
        for file in items.files { books.append(found(file.path, [file])) } // a file beside the folders is a whole book
        for folder in items.folders { search(folder, &books, &failed) }
        return (books, failed)
    }

    private static func search(_ folder: URL, _ books: inout [Found], _ failed: inout [String]) {
        guard let items = contents(folder) else { return failed.append(folder.path) }
        var files = items.files, inner = items.folders
        for part in items.folders where isPart(part.lastPathComponent) {
            guard let sub = contents(part) else { failed.append(folder.path); return }
            files += sub.files
            inner.removeAll { $0 == part }
            inner += sub.folders
        }
        if !files.isEmpty { books.append(found(folder.path, files)) }
        inner.forEach { search($0, &books, &failed) }
    }

    /// "CD1", "Disc 2", "Part 03", "Диск 1", "2": a piece of the book in the folder above, not a book
    static func isPart(_ name: String) -> Bool {
        name.range(of: #"^((cd|dis[ck]|part|диск|часть)[ ._-]*\d+|\d{1,2})$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func contents(_ folder: URL) -> (files: [URL], folders: [URL])? {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        guard let items = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles) else { return nil }
        let sorted = items.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let isFolder = { (url: URL) in (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
        return (sorted.filter { types.contains($0.pathExtension.lowercased()) && !isFolder($0) }, sorted.filter(isFolder))
    }

    private static func found(_ path: String, _ files: [URL]) -> Found {
        let facts = files.map { file in
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return "\(file.path) \(values?.fileSize ?? 0) \(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        }
        return Found(path: path, files: files, stamp: Cover.hash("\(readVersion)\n" + facts.joined(separator: "\n")))
    }

    /// Titles, lengths and the cover (into `covers`)
    static func read(_ found: Found, root: URL, covers: URL?) async -> Book {
        var facts = [Facts](repeating: Facts(), count: found.files.count)
        await withTaskGroup(of: (Int, Facts).self) { group in
            var next = 0
            func add() {
                guard next < found.files.count else { return }
                let index = next, file = found.files[index]
                next += 1
                group.addTask { (index, await readFacts(of: file, artwork: index == 0)) }
            }
            for _ in 0..<parallelReads { add() }
            for await (index, value) in group {
                facts[index] = value
                add()
            }
        }
        var names = found.files.map { $0.deletingPathExtension().lastPathComponent }
        // "01" in every part: the part's folder tells them apart
        if Set(names).count < names.count { names = zip(found.files, names).map { "\($0.deletingLastPathComponent().lastPathComponent) / \($1)" } }
        // Rips often give every file the book's own title: then the files' names tell the chapters apart
        let tagged = facts.map(\.title)
        let titles = !tagged.contains("") && Set(tagged).count == tagged.count ? tagged : names
        let path = URL(fileURLWithPath: found.path)
        let single = found.files.count == 1 && found.path == found.files[0].path
        let folderName = single ? names[0] : path.lastPathComponent
        let parent = path.deletingLastPathComponent()
        let first = facts.first ?? Facts()
        let image = first.artwork ?? (single ? nil : Cover.folderImage(in: path))
        var hasCover = false
        if let covers, let jpeg = image.flatMap(Cover.jpeg) {
            try? FileManager.default.createDirectory(at: covers, withIntermediateDirectories: true)
            hasCover = (try? jpeg.write(to: Cover.file(found.path, in: covers), options: .atomic)) != nil
        }
        return Book(path: found.path, title: first.album.isEmpty ? folderName : first.album,
                    author: first.artist.isEmpty ? (parent.standardizedFileURL == root.standardizedFileURL ? "" : parent.lastPathComponent) : first.artist,
                    chapters: found.files.indices.map { Chapter(file: found.files[$0].path, title: titles[$0], duration: facts[$0].duration) },
                    stamp: found.stamp, hasCover: hasCover)
    }

    private struct Facts: Sendable {
        var title = "", album = "", artist = "", duration = 0.0
        var artwork: Data?
    }

    private static func readFacts(of file: URL, artwork: Bool) async -> Facts {
        var facts = Facts()
        let asset = AVURLAsset(url: file)
        if let duration = try? await asset.load(.duration), duration.seconds.isFinite { facts.duration = max(0, duration.seconds) }
        for item in (try? await asset.load(.commonMetadata)) ?? [] {
            func text() async -> String {
                TextEncoding.repairCyrillic(((try? await item.load(.stringValue)) ?? nil)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
            }
            switch item.commonKey {
            case .commonKeyTitle: facts.title = await text()
            case .commonKeyAlbumName: facts.album = await text()
            case .commonKeyArtist: facts.artist = await text()
            case .commonKeyArtwork where artwork: facts.artwork = (try? await item.load(.dataValue)) ?? nil
            default: break
            }
        }
        return facts
    }
}

/// A book's cover as a JPEG in the plug-in's cache
enum Cover {
    /// Pixels a side: the most MacAmp takes, the cover grows with the window
    static let side = 512
    /// Beside a book's name in the list
    static let smallSide = 64
    /// The next one when a picture is over what MacAmp takes
    static let qualities = [0.8, 0.5, 0.2], maxBytes = 256 << 10
    static let maxSourceBytes = 20 << 20
    static let folderNames = ["cover", "folder", "front", "albumart"]
    static let folderTypes: Set<String> = ["jpg", "jpeg", "png"]

    static func hash(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined() }

    static func file(_ book: String, in folder: URL) -> URL { folder.appendingPathComponent(hash(book) + ".jpg") }

    /// cover.jpg and the like, else the folder's only picture
    static func folderImage(in folder: URL) -> Data? {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { !$0.hasPrefix(".") && folderTypes.contains(($0 as NSString).pathExtension.lowercased()) }
        let named = folderNames.lazy.compactMap { wanted in names.first { $0.lowercased().hasPrefix(wanted) } }.first
        guard let name = named ?? (names.count == 1 ? names[0] : nil) else { return nil }
        let file = folder.appendingPathComponent(name)
        guard let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= maxSourceBytes else { return nil }
        return try? Data(contentsOf: file)
    }

    static func jpeg(_ image: Data) -> Data? { thumbnail(image, side: side).flatMap(encode) }

    static func thumbnail(_ image: Data, side: Int) -> CGImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        return CGImageSourceCreateWithData(image as CFData, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary) }
    }

    static func encode(_ image: CGImage) -> Data? {
        qualities.lazy.compactMap { encode(image, quality: $0) }.first { $0.count <= maxBytes }
    }

    private static func encode(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
