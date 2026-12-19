import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

// A file's cover as a small JPEG for the database: from its tags, else a cover image in its folder

enum Art {
    /// Pixels a side: sharp in the window's biggest frame at 2x, a few KB each
    static let side = 96
    static let quality = 0.8
    /// A cover file bigger than this is someone's poster, not worth reading
    static let maxSourceBytes = 20 << 20
    /// Folder images, by name, best first (as Winamp's Album Art plug-in looked for them)
    static let folderNames = ["cover", "folder", "front", "albumart"]
    static let folderTypes: Set<String> = ["jpg", "jpeg", "png"]

    /// The thumbnail and a hash of it (one row however many tracks share the cover); nil when the file has none
    static func thumbnail(forFile path: String) async -> (jpeg: Data, hash: String)? {
        let url = URL(fileURLWithPath: path)
        if let data = await tagged(url).flatMap(thumbnail) { return data }
        return folderImage(near: url).flatMap(thumbnail)
    }

    private static func tagged(_ url: URL) async -> Data? {
        guard let items = try? await AVURLAsset(url: url).load(.metadata) else { return nil }
        for item in items where item.commonKey == .commonKeyArtwork {
            if let data = try? await item.load(.dataValue), data.count <= maxSourceBytes { return data }
        }
        return nil
    }

    private static func folderImage(near url: URL) -> Data? {
        let folder = url.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let images = names.filter { folderTypes.contains(($0 as NSString).pathExtension.lowercased()) }
        for wanted in folderNames {
            guard let name = images.first(where: { ($0 as NSString).deletingPathExtension.lowercased().hasPrefix(wanted) }) else { continue }
            let file = folder.appendingPathComponent(name)
            if let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= maxSourceBytes {
                return try? Data(contentsOf: file)
            }
        }
        return nil
    }

    static func thumbnail(_ image: Data) -> (jpeg: Data, hash: String)? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        guard let source = CGImageSourceCreateWithData(image as CFData, nil),
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, small, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let jpeg = data as Data
        return (jpeg, SHA256.hash(data: jpeg).map { String(format: "%02x", $0) }.joined())
    }
}
