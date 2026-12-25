import Foundation
import CryptoKit
import AudioToolbox
import OSLog

/// MacAmp plug-ins, Winamp's in_*.dll as separate programs: ~/Library/Application Support/MacAmp/Plug-ins/*.macampplugin.
/// MacAmp can't load unsigned code into itself, and a codec that crashes takes only its own process down.
/// Converter plug-ins turn a file MacAmp can't read into one it plays as usual. Other kinds and their contracts live in
/// Plugins+Kinds.swift; every package stays out of the MacAmp process.
enum PluginManager {
    struct Converter {
        let bundle: URL
        let title: String
        let audioExtensions: Set<String>
        let videoExtensions: Set<String>
        /// A plug-in's own tool instead of ffmpeg: prints "progress=<0...1>" lines, writes a WAV
        var renderer: URL?
        /// Formats its ffmpeg can write (MacAmpPluginEncoders: "ogg", "mp3"), for CD Ripping and Disk Writer
        var encoders: Set<String> = []
        /// Formats holding several songs (MacAmpPluginTrackExtensions: NSF, GBS...), listed as one entry per song
        var trackExtensions: Set<String> = []
        var ffmpeg: URL { bundle.appendingPathComponent("Contents/MacOS/ffmpeg") }
        var ffprobe: URL { bundle.appendingPathComponent("Contents/MacOS/ffprobe") }
        var extensions: Set<String> { audioExtensions.union(videoExtensions) }
    }

    /// Formats the FFmpeg plug-in adds: files with these extensions get "install the plug-in" instead of silence
    static let ffmpegFormats: Set<String> = ["mkv", "webm", "avi", "wmv", "asf", "flv", "mpg", "mpeg", "vob", "ts", "m2ts", "mts", "3gp", "ogv",
                                             "wma", "ape", "wv", "tta", "ac3", "dts", "mka", "amr", "dsf", "dff"]
    /// Tracker modules the Module plug-in (in_mod, libopenmpt) adds
    static let moduleFormats: Set<String> = ["mod", "xm", "s3m", "it", "mptm", "mtm", "669", "stm", "ult", "med", "okt", "far",
                                             "amf", "dmf", "psm", "umx"]

    /// Game console music the Chiptune plug-in (in_gme, Game_Music_Emu) adds
    static let chiptuneFormats: Set<String> = ["nsf", "nsfe", "spc", "gbs", "vgm", "vgz", "gym", "hes", "kss", "ay", "sap"]

    /// Plug-in formats MacAmp's Info.plist claims (Alternate): offered in File types while their plug-in is installed
    static var declaredFormats: Set<String> { ffmpegFormats.union(moduleFormats).union(chiptuneFormats) }

    /// The plug-in a format needs, for "install the ... plug-in" when it's missing
    static func missingPlugin(for ext: String) -> String? {
        ffmpegFormats.contains(ext) || needsFFmpegForOgg(ext) ? "FFmpeg"
            : moduleFormats.contains(ext) ? "Module" : chiptuneFormats.contains(ext) ? "Chiptune" : nil
    }

    /// Ogg Vorbis and Opus: Core Audio reads them from macOS 15 on; on macOS 14 the FFmpeg plug-in converts them
    static let oggFormats: Set<String> = ["ogg", "oga", "opus"]
    static let coreAudioExtensions: Set<String> = {
        var list: Unmanaged<CFArray>?
        var size = UInt32(MemoryLayout<Unmanaged<CFArray>?>.size)
        guard AudioFileGetGlobalInfo(kAudioFileGlobalInfo_AllExtensions, 0, nil, &size, &list) == noErr else { return [] }
        return Set((list?.takeRetainedValue() as? [String]) ?? [])
    }()
    static func needsFFmpegForOgg(_ ext: String) -> Bool { oggFormats.contains(ext) && !coreAudioExtensions.contains(ext) }

    static var folder: URL {
        .macAmpSupport("Plug-ins")
    }

    private static let log = Logger(category: "Plugins")
    static let lock = NSLock()
    nonisolated(unsafe) static var packageCache: [Package]?

    /// Installed converters (read once, again after an install)
    static var converters: [Converter] {
        lock.lock(); defer { lock.unlock() }
        return packagesLocked.compactMap(\.converter)
    }

    static func reload() {
        lock.lock(); packageCache = nil; lock.unlock()
        PluginConversion.forgetInfo()
    }

    static let kindKey = "MacAmpPluginKind", titleKey = "MacAmpPluginTitle"

    /// The bundle's Info.plist when it is a MacAmp plug-in of this kind
    static func info(_ bundle: URL, kind: String) -> [String: Any]? {
        guard let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
              info[kindKey] as? String == kind else { return nil }
        return info
    }

    static func title(_ info: [String: Any], _ bundle: URL) -> String {
        info[titleKey] as? String ?? bundle.deletingPathExtension().lastPathComponent
    }

    static func read(_ bundle: URL) -> Converter? {
        guard let info = info(bundle, kind: "converter") else { return nil }
        // A tool name only, never a path out of the bundle
        let renderer = (info["MacAmpPluginRenderer"] as? String).flatMap { $0.isEmpty || $0.contains("/") ? nil : $0 }
            .map { bundle.appendingPathComponent("Contents/MacOS/\($0)") }
        let converter = Converter(bundle: bundle, title: title(info, bundle),
                                  audioExtensions: Set((info["MacAmpPluginAudioExtensions"] as? [String] ?? []).map { $0.lowercased() }),
                                  videoExtensions: Set((info["MacAmpPluginVideoExtensions"] as? [String] ?? []).map { $0.lowercased() }),
                                  renderer: renderer,
                                  encoders: Set((info["MacAmpPluginEncoders"] as? [String] ?? []).map { $0.lowercased() }),
                                  trackExtensions: Set((info["MacAmpPluginTrackExtensions"] as? [String] ?? []).map { $0.lowercased() }))
        let tools = renderer.map { [$0] } ?? [converter.ffmpeg, converter.ffprobe]
        guard tools.allSatisfy({ FileManager.default.isExecutableFile(atPath: $0.path) }) else { return nil }
        return converter
    }

    /// Kinds "avs-presets" and "milkdrop-presets": a pack of presets (Contents/Resources/<folder>/…), installed into
    /// that visualizer's preset folder. Returns its title, whether it is MilkDrop's, and the folders it brings.
    static func presetPack(_ bundle: URL) -> (title: String, milkdrop: Bool, folders: [URL])? {
        let milkdrop = info(bundle, kind: "milkdrop-presets")
        guard let info = milkdrop ?? info(bundle, kind: "avs-presets") else { return nil }
        let resources = bundle.appendingPathComponent("Contents/Resources", isDirectory: true)
        let folders = (try? FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)) ?? []
        return (title(info, bundle), milkdrop != nil, folders)
    }

    /// Kind "skins": a pack of skins (Contents/Resources/…, .msz / .wsz, folders allowed), e.g. the HD skins.
    /// Returns its title and the skin files it brings.
    static func skinPack(_ bundle: URL) -> (title: String, skins: [URL])? {
        guard let info = info(bundle, kind: "skins") else { return nil }
        let resources = bundle.appendingPathComponent("Contents/Resources", isDirectory: true)
        let skins = (FileManager.default.enumerator(at: resources, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { AppConstants.Audio.skinExtensions.contains($0.pathExtension.lowercased()) && !isLink($0) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return (title(info, bundle), skins)
    }

    private static func isLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }

    /// True when the package is a link itself or a link in it leads out of it or nowhere. Links inside are normal
    /// (frameworks).
    static func linksOutside(_ bundle: URL) -> Bool {
        func real(_ url: URL) -> String? {
            guard let path = realpath(url.path, nil) else { return nil }
            defer { free(path) }
            return String(cString: path)
        }
        guard !isLink(bundle), let root = real(bundle),
              let items = FileManager.default.enumerator(at: bundle, includingPropertiesForKeys: [.isSymbolicLinkKey]) else { return true }
        return items.lazy.compactMap { $0 as? URL }.contains { isLink($0) && real($0)?.hasPrefix(root + "/") != true }
    }

    /// Copies a pack's skins into the Skins folder. Unlike presets, a skin of the same name is replaced: a newer pack
    /// brings newer skins. Returns how many were copied.
    static func installSkins(_ skins: [URL], into folder: URL) -> Int {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return skins.filter { skin in
            let target = folder.appendingPathComponent(skin.lastPathComponent)
            do {
                let staged = try StagedFile(for: target)
                defer { staged.discard() }
                try fm.copyItem(at: skin, to: staged.url)
                try staged.install(at: target, options: .usingNewMetadataOnly)
                return true
            } catch {
                return false
            }
        }.count
    }

    /// Copies preset files with this extension, or folders of them (keeping their subfolders), into `folder`;
    /// presets already there stay as they are. Returns how many were copied.
    nonisolated static func copyPresets(_ urls: [URL], extension ext: String, into folder: URL) -> Int {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var copied = 0
        func copy(_ url: URL, into destination: URL) {
            // A pack's link would be copied as a link to anywhere on disk: presets are plain files and folders
            if isLink(url) { return }
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let target = destination.appendingPathComponent(url.lastPathComponent, isDirectory: true)
                try? fm.createDirectory(at: target, withIntermediateDirectories: true)
                for item in (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey],
                                                         options: [.skipsHiddenFiles])) ?? [] {
                    copy(item, into: target)
                }
            } else if url.pathExtension.lowercased() == ext {
                let target = destination.appendingPathComponent(url.lastPathComponent)
                guard !fm.fileExists(atPath: target.path) else { return }
                if (try? fm.copyItem(at: url, to: target)) != nil { copied += 1 }
            }
        }
        for url in urls { copy(url, into: folder) }
        return copied
    }

    static var extensions: Set<String> { converters.reduce(into: Set<String>()) { $0.formUnion($1.extensions) } }
    static var videoExtensions: Set<String> { converters.reduce(into: Set<String>()) { $0.formUnion($1.videoExtensions) } }

    /// Installed plug-ins that run their own ffmpeg (FFmpeg); Modules and Chiptune render with a tool of their own
    static var ffmpegConverters: [Converter] { converters.filter { $0.renderer == nil } }

    /// The installed plug-in whose ffmpeg writes this format ("ogg", "mp3")
    static func encoder(for ext: String) -> Converter? {
        ffmpegConverters.first { $0.encoders.contains(ext) }
    }

    static func converter(for url: URL) -> Converter? {
        guard url.isFileURL else { return nil }
        let ext = url.pathExtension.lowercased()
        return converters.first { $0.extensions.contains(ext) } ?? (needsFFmpegForOgg(ext) ? ffmpegConverters.first : nil)
    }

    /// A new version of an enabled General plug-in stays enabled (and restarts) unless it needs a newer MacAmp
    /// or asks for the network the installed version didn't use; a first install is always disabled.
    @MainActor static func keepsEnabledOnUpdate(_ plugin: General) -> Bool {
        guard plugin.isCompatible, PersistenceManager.shared.state.generalPluginEnabled[plugin.id] == true,
              let installed = general.first(where: { $0.id == plugin.id }) else { return false }
        return installed.usesNetwork || !plugin.usesNetwork
    }

    /// Copies a plug-in into the Plug-ins folder (replacing an older copy) and clears the "downloaded from the
    /// internet" mark so macOS lets MacAmp run its programs. Called only after the user confirms.
    @MainActor static func install(_ bundle: URL) throws -> Package {
        guard let package = readPackage(bundle) else { throw CocoaError(.fileReadCorruptFile) }
        let keepEnabled = package.general.map(keepsEnabledOnUpdate) ?? false
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(bundle.lastPathComponent)
        if let plugin = package.general {
            let bundles = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            if let conflict = bundles.first(where: {
                $0.pathExtension == Constants.bundleExtension && $0.standardizedFileURL.path != target.standardizedFileURL.path
                    && readGeneral($0)?.id == plugin.id
            }) {
                throw PluginConversion.PluginError(message: "Plug-in ID \(plugin.id) already belongs to \(conflict.lastPathComponent).")
            }
        }
        if bundle.standardizedFileURL.path != target.standardizedFileURL.path {
            let staged = try StagedFile(for: target)
            defer { staged.discard() }
            try fm.copyItem(at: bundle, to: staged.url)
            // Checked in the copy: a link to the original's own path leads out of it too
            guard !linksOutside(staged.url) else {
                log.warning("Not installed, a link leads out of the package: \(bundle.lastPathComponent)")
                throw PluginConversion.PluginError(message: "\(bundle.lastPathComponent) contains a link to files outside it.")
            }
            guard let copy = readPackage(staged.url), copy.general?.id == package.general?.id else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try staged.install(at: target, options: .usingNewMetadataOnly)
        }
        let paths = [target.path] + (FileManager.default.enumerator(atPath: target.path)?.compactMap { $0 as? String }.map { target.appendingPathComponent($0).path } ?? [])
        for path in paths { removexattr(path, "com.apple.quarantine", XATTR_NOFOLLOW) }
        reload()
        guard let installed = readPackage(target) else { throw CocoaError(.fileReadCorruptFile) }
        switch installed {
        case .general(let plugin): PersistenceManager.shared.state.generalPluginEnabled[plugin.id] = keepEnabled
        case .converter: break
        }
        PersistenceManager.shared.scheduleSave()
        return installed
    }
}

/// Shared cache across plug-in conversions, downloaded Subsonic / media server tracks and General Purpose plug-in caches.
enum CacheStore {
    static let defaultLimit: Int64 = 1 << 30
    static let limits: [(bytes: Int64, title: String)] = [
        (256 << 20, "256 MB"),
        (512 << 20, "512 MB"),
        (1 << 30, "1 GB"),
        (2 << 30, "2 GB"),
        (4 << 30, "4 GB"),
    ]
    static var folders: [URL] { [PluginConversion.cacheFolder, Subsonic.cacheFolder, UPnP.cacheFolder, GeneralPluginHost.cacheRoot,
                                       MIDIRenderer.cacheFolder, VideoTracks.cacheFolder] }

    private static func isTemporary(_ url: URL) -> Bool {
        url.lastPathComponent.contains(".partial.")
    }

    private static func files(in folders: [URL]) -> [(url: URL, size: Int64, date: Date)] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        return folders.flatMap { folder in
            ((FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys)?.allObjects as? [URL]) ?? [])
                .compactMap { url -> (url: URL, size: Int64, date: Date)? in
                    guard !isTemporary(url),
                          let v = try? url.resourceValues(forKeys: Set(keys)),
                          v.isRegularFile == true else { return nil }
                    return (url, Int64(v.fileSize ?? 0), v.contentModificationDate ?? .distantPast)
                }
        }
    }

    static func size(in folders: [URL] = folders) -> Int64 {
        files(in: folders).reduce(0) { $0 + $1.size }
    }

    /// Updates a cached file's modification date so eviction follows last playback (LRU).
    static func touch(_ url: URL, in folders: [URL] = folders) {
        let target = url.standardizedFileURL.path
        let inCache = folders.contains { folder in
            let base = folder.standardizedFileURL.path
            let prefix = base.hasSuffix("/") ? base : base + "/"
            return target.hasPrefix(prefix)
        }
        guard inCache else { return }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    /// Keeps the newest files across all cache folders up to `limit` bytes; `keeping`, the active playing file and `.partial.` files stay.
    @discardableResult
    static func trim(limit: Int64 = PersistenceManager.shared.state.cacheLimitBytes,
                     keeping: URL? = nil,
                     active: URL? = nil,
                     folders: [URL] = folders) -> Int64 {
        let currentActive = active ?? (Thread.isMainThread ? MainActor.assumeIsolated { activeFile() } : nil)
        let protected = Set([keeping, currentActive].compactMap { $0?.standardizedFileURL })
        var total: Int64 = 0
        var freed: Int64 = 0
        for file in files(in: folders).sorted(by: { $0.date > $1.date }) {
            total += file.size
            if (limit <= 0 || total > limit), !protected.contains(file.url.standardizedFileURL) {
                if (try? FileManager.default.removeItem(at: file.url)) != nil {
                    freed += file.size
                }
            }
        }
        return freed
    }

    /// After a new file came into the cache, from any thread
    static func enforceLimit(keeping file: URL) async {
        let (limit, active) = await MainActor.run { (PersistenceManager.shared.state.cacheLimitBytes, activeFile()) }
        trim(limit: limit, keeping: file, active: active)
    }

    @discardableResult
    static func clear(keeping: URL? = nil, active: URL? = nil, folders: [URL] = folders) -> Int64 {
        trim(limit: 0, keeping: keeping, active: active, folders: folders)
    }

    @MainActor static func activeFile() -> URL? {
        guard AudioEngine.shared.status != .stopped, let url = AudioEngine.shared.currentMetadata?.url else { return nil }
        if RemoteTrack.isTrack(url) { return RemoteTrack.cacheFile(for: url) }
        let local = url.withoutPlaybackRange
        if let chosen = VideoTracks.audioOverride(for: local) { return chosen }
        if MIDIRenderer.isMIDI(local) { return try? MIDIRenderer.cacheURL(for: local) }
        return PluginConversion.needsConversion(local) ? PluginConversion.cachedOutput(for: local) : local
    }

    /// Downloads into a cache file, then trims the cache to its limit; `check` sees the answer and the downloaded file before it's kept
    static func download(_ request: URLRequest, to file: URL, check: (URLResponse, URL) throws -> Void) async throws -> URL {
        guard !MacAmpNetwork.isOffline else { throw MacAmpNetwork.offlineError }
        let (temp, response) = try await MacAmpNetwork.session.download(for: request)
        defer { try? FileManager.default.removeItem(at: temp) }
        try check(response, temp)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: temp, to: file)
        await enforceLimit(keeping: file)
        return file
    }

    static func formattedSize(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 KB" }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = bytes < (1 << 20) ? [.useKB] : bytes < (1 << 30) ? [.useMB] : [.useGB]
        formatter.countStyle = .binary
        return formatter.string(fromByteCount: bytes)
    }
}

/// One song of a file that holds several (NSF, GBS...), as a fragment on the file URL: `game.nsf#track=3` (from 1).
/// Like a CUE track's `#t=`, every song keeps its own URL in the playlist, the session and bookmarks.
extension URL {
    var song: Int? {
        guard isFileURL, let fragment, fragment.hasPrefix(Self.songFragment), let n = Int(fragment.dropFirst(Self.songFragment.count)), n > 0 else { return nil }
        return n
    }

    func withSong(_ n: Int) -> URL {
        var components = URLComponents(url: self, resolvingAgainstBaseURL: false)
        components?.fragment = Self.songFragment + String(n)
        return components?.url ?? self
    }

    private static let songFragment = "track="
}
