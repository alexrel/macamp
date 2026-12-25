import Foundation
import CoreGraphics
import AppKit
import ImageIO
import OSLog

public class SkinLoader {
    public static let shared = SkinLoader()
    
    private init() {}
    
    /// Loads a skin archive or a directory containing skin files.
    public func loadSkin(from url: URL) -> Skin? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return nil
        }
        
        let rootDir: URL
        if isDir.boolValue {
            rootDir = url
        } else {
            // Unpack archive to cache directory
            guard let unpackedDir = unpackArchive(at: url) else {
                return nil
            }
            rootDir = unpackedDir
        }
        // Everything is read into memory below
        defer { if !isDir.boolValue { try? FileManager.default.removeItem(at: rootDir) } }
        
        let skinDir = resolveSkinDirectory(from: rootDir)
        let skinName = url.deletingPathExtension().lastPathComponent
        let skin = Skin(name: skinName)
        
        loadBitmaps(from: skinDir, into: skin)
        if url.pathExtension.lowercased() == AppConstants.Skins.hdExtension {
            // An HD skin is exactly 4× the classic main window; any other density isn't one
            let scale = AppConstants.Skins.hdScale
            guard let main = skin.images["MAIN"], main.width == Int(AppConstants.Window.width) * scale,
                  main.height == Int(AppConstants.Window.height) * scale,
                  skin.images.values.allSatisfy({ $0.width.isMultiple(of: scale) && $0.height.isMultiple(of: scale) })
            else { return nil }
            skin.pixelScale = scale
        }
        loadPlaylistStyle(from: skinDir, into: skin)
        loadVisualizerColors(from: skinDir, into: skin)
        loadRegion(from: skinDir, into: skin)
        loadCursors(from: skinDir, into: skin)
        
        return skin
    }
    
    /// Loads Windows cursor files (*.CUR, *.ANI — including RIFF ACON animated cursors renamed to .CUR).
    /// Like Winamp, every cursor the skin lacks falls back to Winamp's built-in one.
    private func loadCursors(from dir: URL, into skin: Skin) {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for file in files where ["CUR", "ANI"].contains(file.pathExtension.uppercased()) {
            guard let data = try? Data(contentsOf: file) else { continue }
            let stem = file.deletingPathExtension().lastPathComponent.uppercased()
            if let animated = SkinLoader.makeAnimatedCursor(fromANI: data) {
                skin.cursors[stem] = animated.frames[0]
                if animated.frames.count > 1 { skin.animatedCursors[stem] = animated }
            } else if let cursor = SkinLoader.makeCursor(fromCUR: data) {
                skin.cursors[stem] = cursor
            }
        }
        skin.cursors = BuiltInCursors.complete(skin.cursors)
    }

    /// Decodes a .CUR file (ImageIO reads the bitmap; the hotspot comes from the first ICONDIRENTRY).
    /// Applies the 1-bit AND mask when ImageIO drops it on 24-bit DIB cursors.
    static func makeCursor(fromCUR data: Data) -> NSCursor? {
        guard data.count > 22, data[2] == 2, // ICONDIR.type 2 = cursor
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let rawImage = image(from: source) else {
            return nil
        }
        let image = applyCursorANDMask(rawImage, fromCUR: data) ?? rawImage
        let hotX = CGFloat(Int(data[10]) | Int(data[11]) << 8)
        let hotY = CGFloat(Int(data[12]) | Int(data[13]) << 8)
        let size = NSSize(width: image.width, height: image.height)
        let hotSpot = NSPoint(x: min(hotX, size.width - 1), y: min(hotY, size.height - 1))
        return NSCursor(image: NSImage(cgImage: image, size: size), hotSpot: hotSpot)
    }

    /// macOS ImageIO ignores the 1-bit AND mask on 24-bit DIB .CUR images, leaving transparent pixels opaque black.
    private static func applyCursorANDMask(_ image: CGImage, fromCUR data: Data) -> CGImage? {
        switch image.alphaInfo {
        case .none, .noneSkipLast, .noneSkipFirst: break
        default: return nil
        }
        func le32(_ o: Int) -> UInt32 {
            UInt32(data[o]) | UInt32(data[o + 1]) << 8 | UInt32(data[o + 2]) << 16 | UInt32(data[o + 3]) << 24
        }
        func le16(_ o: Int) -> Int { Int(data[o]) | Int(data[o + 1]) << 8 }
        let imgOffset = Int(le32(18))
        guard imgOffset >= 22, imgOffset + 40 <= data.count else { return nil }
        let biSize = Int(le32(imgOffset))
        let biWidth = Int(Int32(bitPattern: le32(imgOffset + 4)))
        let biHeight = Int(Int32(bitPattern: le32(imgOffset + 8)))
        let biBitCount = le16(imgOffset + 14)
        let biCompression = le32(imgOffset + 16)
        let biClrUsed = Int(le32(imgOffset + 32))
        let width = image.width, height = image.height
        guard biSize >= 40, biCompression == 0, biWidth == width, abs(biHeight) == height * 2,
              biBitCount > 0, biBitCount <= 24 else { return nil }
        let paletteBytes = biBitCount <= 8 ? (biClrUsed > 0 ? biClrUsed : (1 << biBitCount)) * 4 : 0
        let xorStride = ((width * biBitCount + 31) / 32) * 4
        let andStride = ((width + 31) / 32) * 4
        let andOffset = imgOffset + biSize + paletteBytes + xorStride * height
        guard andOffset + andStride * height <= data.count else { return nil }

        // The context owns its pixels: a pointer from `&array` is only valid during the init call (release builds lost the image)
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: Skin.colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let base = ctx.data else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = base.bindMemory(to: UInt8.self, capacity: ctx.bytesPerRow * height)
        let bottomUp = biHeight > 0
        for y in 0..<height {
            let dibRow = bottomUp ? (height - 1 - y) : y
            let rowBase = andOffset + dibRow * andStride
            for x in 0..<width {
                let maskBit = (data[rowBase + (x >> 3)] >> (7 - (x & 7))) & 1
                if maskBit == 1 {
                    let p = (y * width + x) * 4
                    pixels[p] = 0; pixels[p + 1] = 0; pixels[p + 2] = 0; pixels[p + 3] = 0
                }
            }
        }
        return ctx.makeImage()
    }

    /// ANI timing unit (1 jiffy = 1/60 s) and the frame time when the file gives none
    static let aniJiffiesPerSecond = 60.0
    static let aniDefaultJiffies: UInt32 = 10

    /// Decodes a Windows RIFF ACON (.ANI) animated cursor container into frames, per-step durations, and sequence.
    static func makeAnimatedCursor(fromANI data: Data) -> AnimatedSkinCursor? {
        guard data.count >= 12,
              data[0] == 0x52, data[1] == 0x49, data[2] == 0x46, data[3] == 0x46, // "RIFF"
              data[8] == 0x41, data[9] == 0x43, data[10] == 0x4F, data[11] == 0x4E else { // "ACON"
            return nil
        }
        func le32(_ bytes: Data, _ o: Int) -> UInt32 {
            UInt32(bytes[o]) | UInt32(bytes[o + 1]) << 8 | UInt32(bytes[o + 2]) << 16 | UInt32(bytes[o + 3]) << 24
        }
        func tag(_ bytes: Data, _ o: Int) -> String {
            String(decoding: bytes[o..<(o + 4)], as: UTF8.self)
        }
        var defaultJifRate = aniDefaultJiffies
        var rates: [UInt32] = []
        var seq: [Int] = []
        var frames: [NSCursor] = []
        var pos = 12
        while pos + 8 <= data.count {
            let cid = tag(data, pos)
            let csz = Int(le32(data, pos + 4))
            let bodyStart = pos + 8
            guard bodyStart + csz <= data.count else { break }
            switch cid {
            case "anih" where csz >= 36:
                let r = le32(data, bodyStart + 28)
                if r > 0 { defaultJifRate = r }
            case "rate":
                rates = stride(from: 0, to: csz - (csz % 4), by: 4).map { le32(data, bodyStart + $0) }
            case "seq ":
                seq = stride(from: 0, to: csz - (csz % 4), by: 4).map { Int(le32(data, bodyStart + $0)) }
            case "LIST" where csz >= 4 && tag(data, bodyStart) == "fram":
                var p2 = bodyStart + 4
                let listEnd = bodyStart + csz
                while p2 + 8 <= listEnd {
                    let scid = tag(data, p2)
                    let scsz = Int(le32(data, p2 + 4))
                    let sStart = p2 + 8
                    guard sStart + scsz <= listEnd else { break }
                    if scid == "icon", let cursor = makeCursor(fromCUR: Data(data[sStart..<(sStart + scsz)])) {
                        frames.append(cursor)
                    }
                    p2 = sStart + scsz + (scsz & 1)
                }
            default:
                break
            }
            pos = bodyStart + csz + (csz & 1)
        }
        guard !frames.isEmpty else { return nil }
        let sequence = seq.filter { $0 >= 0 && $0 < frames.count }
        let finalSeq = sequence.isEmpty ? Array(frames.indices) : sequence
        let durations = finalSeq.indices.map { i -> TimeInterval in
            let jiffies = i < rates.count && rates[i] > 0 ? rates[i] : defaultJifRate
            return Double(max(1, jiffies)) / aniJiffiesPerSecond
        }
        return AnimatedSkinCursor(frames: frames, durations: durations, sequence: finalSeq)
    }
    
    /// Resolves the actual folder containing the skin assets.
    /// Handles archives where assets were packed inside a subdirectory (e.g. intec/Main.bmp).
    private func resolveSkinDirectory(from dir: URL) -> URL {
        let fm = FileManager.default
        let keySheets = Set(["MAIN", "TITLEBAR", "PLEDIT", "EQMAIN"])
        
        // 1. Direct check in dir
        if let directFiles = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            let hasDirectSheet = directFiles.contains {
                let stem = $0.deletingPathExtension().lastPathComponent.uppercased()
                let ext = $0.pathExtension.uppercased()
                return keySheets.contains(stem) && (ext == "BMP" || ext == "PNG")
            }
            if hasDirectSheet {
                return dir
            }
        }
        
        // 2. Search subdirectories for MAIN.BMP first
        if let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for case let fileURL as URL in enumerator {
                let stem = fileURL.deletingPathExtension().lastPathComponent.uppercased()
                let ext = fileURL.pathExtension.uppercased()
                if stem == "MAIN" && (ext == "BMP" || ext == "PNG") {
                    return fileURL.deletingLastPathComponent()
                }
            }
        }
        
        // 3. Fallback: Search subdirectories for any keySheet
        if let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for case let fileURL as URL in enumerator {
                let stem = fileURL.deletingPathExtension().lastPathComponent.uppercased()
                let ext = fileURL.pathExtension.uppercased()
                if keySheets.contains(stem) && (ext == "BMP" || ext == "PNG") {
                    return fileURL.deletingLastPathComponent()
                }
            }
        }
        
        return dir
    }
    
    // MARK: - Archive Extraction
    private func unpackArchive(at url: URL) -> URL? {
        let fileManager = FileManager.default
        let skinName = url.deletingPathExtension().lastPathComponent
        let destDir = fileManager.temporaryDirectory.appendingPathComponent("MacAmp_Skins").appendingPathComponent(skinName)
        
        try? fileManager.removeItem(at: destDir)
        try? fileManager.createDirectory(at: destDir, withIntermediateDirectories: true)
        
        do {
            // unzip first: it handles the read-only folder attributes of DOS/Windows ZIPs properly; ditto opens what it can't
            if try unpack(with: "/usr/bin/unzip", ["-q", "-o", url.path, "-d", destDir.path], into: destDir)
                || unpack(with: "/usr/bin/ditto", ["-x", "-k", url.path, destDir.path], into: destDir) {
                // DOS/FAT archives may lack the execute bit on folders (e.g. reptal~1.wsz)
                _ = try unpack(with: "/bin/chmod", ["-R", "u+rwX", destDir.path], into: destDir)
                return destDir
            }
            Self.log.error("Neither unzip nor ditto could unpack a skin")
        } catch {
            Self.log.error("Skin not unpacked: \(error.localizedDescription, privacy: .private)")
        }
        try? fileManager.removeItem(at: destDir)
        return nil
    }

    /// Replaceable in tests
    var maxUnpackedBytes = AppConstants.Skins.maxUnpackedBytes
    private static let sizeCheckInterval: DispatchTimeInterval = .milliseconds(50)
    static let log = Logger(category: "Skin")

    /// Runs one tool to its end: whether it succeeded. Throws once `folder` outgrows the limit, with the tool stopped
    private func unpack(with tool: String, _ arguments: [String], into folder: URL) throws -> Bool {
        let process = Process(), done = DispatchSemaphore(value: 0)
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        var isRunning = true
        while isRunning {
            isRunning = done.wait(timeout: .now() + Self.sizeCheckInterval) == .timedOut
            guard size(of: folder) <= maxUnpackedBytes else {
                if isRunning {
                    process.terminate()
                    done.wait()
                }
                throw CocoaError(.fileReadTooLarge)
            }
        }
        return process.terminationStatus == 0
    }

    private func size(of folder: URL) -> Int {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])
        return files?.reduce(0) { $0 + ((try? ($1 as? URL)?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) } ?? 0
    }
    
    // MARK: - Bitmap Loading
    private let recognizedSheets = [
        "MAIN", "TITLEBAR", "CBUTTONS", "VOLUME", "BALANCE", "POSBAR",
        "PLAYPAUS", "NUMBERS", "NUMS_EX", "TEXT", "MONOSTER", "SHUFREP",
        "EQMAIN", "EQ_EX", "PLEDIT", "GEN", "GENEX", "MB", "VIDEO"
    ]
    
    private func loadBitmaps(from dir: URL, into skin: Skin) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return
        }
        
        for sheetName in recognizedSheets {
            // Match sheetName with .bmp or .png extension (case-insensitive)
            if let fileURL = files.first(where: {
                let stem = $0.deletingPathExtension().lastPathComponent.uppercased()
                let ext = $0.pathExtension.uppercased()
                return stem == sheetName && (ext == "BMP" || ext == "PNG")
            }) {
                if let cgImage = loadCGImage(from: fileURL) {
                    skin.images[sheetName] = cgImage
                }
            }
        }
    }
    
    private func loadCGImage(from url: URL) -> CGImage? {
        // RLE-compressed BMPs: our own decoder (ImageIO shifts rows after skip codes)
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let image = BMPDecoder.decodeRLE(data) { return processChromaKey(image) }
        // From the data, not the file: an image may be decoded when first drawn, and the unpacked skin is gone by then
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = Self.image(from: source) else {
            return nil
        }
        return processChromaKey(image)
    }

    /// The first image, if its size (read from the header) is one a skin can have: a huge one would be decoded whole
    static func image(from source: CGImageSource) -> CGImage? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width < BMPDecoder.maxSide, height < BMPDecoder.maxSide else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
    
    /// Converts pure magenta (RGB 255, 0, 255) pixels to transparent (alpha = 0).
    /// Used by classic Winamp 2.x skins for transparent button and display areas.
    private func processChromaKey(_ image: CGImage) -> CGImage {
        let width = image.width
        let height = image.height
        let colorSpace = Skin.colorSpace
        let bytesPerPixel = 4
        let bytesPerRow = bytesPerPixel * width
        let bitsPerComponent = 8
        
        // The context owns its pixels: a pointer from `&array` is only valid during the init call
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: bitsPerComponent,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ), let base = context.data else {
            return image
        }

        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let rawData = UnsafeMutableBufferPointer(start: base.bindMemory(to: UInt8.self, capacity: height * bytesPerRow),
                                                 count: height * bytesPerRow)

        var hasChroma = false
        // 32-bit big-endian RGBA: byte 0=R, 1=G, 2=B, 3=A
        for i in stride(from: 0, to: rawData.count, by: 4) {
            let r = rawData[i]
            let g = rawData[i + 1]
            let b = rawData[i + 2]
            
            // Match pure magenta (255, 0, 255) and classic cyan (0, 198, 255 / 0, 255, 255)
            let isMagenta = (r >= 250 && g <= 5 && b >= 250)
            let isCyan = (r <= 10 && (abs(Int(g) - 198) <= 10 || g >= 245) && b >= 245)
            if isMagenta || isCyan {
                rawData[i] = 0
                rawData[i + 1] = 0
                rawData[i + 2] = 0
                rawData[i + 3] = 0
                hasChroma = true
            }
        }
        
        if !hasChroma {
            return image
        }
        
        return context.makeImage() ?? image
    }
    
    // MARK: - REGION.TXT Parsing
    private func loadRegion(from dir: URL, into skin: Skin) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil),
              let fileURL = files.first(where: { $0.lastPathComponent.uppercased() == "REGION.TXT" }),
              let content = (try? String(contentsOf: fileURL, encoding: .isoLatin1)) ?? (try? String(contentsOf: fileURL, encoding: .utf8)) else {
            return
        }
        skin.region = RegionParser.parse(text: content)
    }
    
    // MARK: - PLEDIT.TXT Parsing
    private func loadPlaylistStyle(from dir: URL, into skin: Skin) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil),
              let fileURL = files.first(where: { $0.lastPathComponent.uppercased() == "PLEDIT.TXT" }),
              let content = try? String(contentsOf: fileURL, encoding: .isoLatin1) else {
            return
        }
        
        var style = PlaylistStyle()
        let lines = content.components(separatedBy: .newlines)
        
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("["), trimmed.contains("=") else { continue }
            
            let parts = trimmed.split(separator: "=", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            
            let key = parts[0].uppercased()
            let val = parts[1]
            
            switch key {
            case "NORMAL":
                if let color = parseHexColor(val) { style.normalColor = color }
            case "CURRENT":
                if let color = parseHexColor(val) { style.currentColor = color }
            case "NORMALBG":
                if let color = parseHexColor(val) { style.normalBGColor = color }
            case "SELECTEDBG":
                if let color = parseHexColor(val) { style.selectedBGColor = color }
            case "MBFG":
                if let color = parseHexColor(val) { style.minibrowserText = color }
            case "MBBG":
                if let color = parseHexColor(val) { style.minibrowserBackground = color }
            case "GENTITLEY":
                // Only a skin's own GEN can move the 7-row alphabet within the 20-row header.
                if skin.pixelScale == AppConstants.Skins.hdScale, skin.images["GEN"] != nil,
                   let y = Double(val), (0...13).contains(y) {
                    skin.genTitleY = y
                }
            case "FONT":
                style.fontName = val
            default:
                break
            }
        }
        
        skin.playlistStyle = style
    }
    
    private func parseHexColor(_ hex: String) -> NSColor? {
        let cleanHex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        if cleanHex.count == 6 {
            var int: UInt64 = 0
            if Scanner(string: cleanHex).scanHexInt64(&int) {
                let r = CGFloat((int >> 16) & 0xFF) / 255.0
                let g = CGFloat((int >> 8) & 0xFF) / 255.0
                let b = CGFloat(int & 0xFF) / 255.0
                return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
            }
        }
        return nil
    }
    
    // MARK: - VISCOLOR.TXT Parsing
    private func loadVisualizerColors(from dir: URL, into skin: Skin) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil),
              let fileURL = files.first(where: { $0.lastPathComponent.uppercased() == "VISCOLOR.TXT" }),
              let content = try? String(contentsOf: fileURL, encoding: .isoLatin1) else {
            return
        }
        
        var parsedColors: [NSColor] = []
        let lines = content.components(separatedBy: .newlines)
        
        for line in lines {
            let cleanLine = line.components(separatedBy: "//")[0].trimmingCharacters(in: .whitespaces)
            guard !cleanLine.isEmpty else { continue }
            
            let components = cleanLine.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            if components.count >= 3 {
                let r = CGFloat(max(0, min(255, components[0]))) / 255.0
                let g = CGFloat(max(0, min(255, components[1]))) / 255.0
                let b = CGFloat(max(0, min(255, components[2]))) / 255.0
                parsedColors.append(NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0))
            }
        }
        
        if parsedColors.count >= 24 {
            skin.visualizerColors.colors = Array(parsedColors.prefix(24))
        }
    }
}
