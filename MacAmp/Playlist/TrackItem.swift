import Foundation
import AVFoundation
import AudioToolbox

/// A tag with its values already loaded (AVFoundation loads them asynchronously).
public struct MetadataValues: Sendable {
    public let key: String
    public let commonKey: AVMetadataKey?
    public let string: String?
    public let number: NSNumber?
    public let data: Data?
    
    /// The asset's metadata items with their values; with `common`, the common-key items come first.
    public static func load(from asset: AVAsset, common: Bool = false) async -> [MetadataValues] {
        var items = (try? await asset.load(.metadata)) ?? []
        // macOS 14 reads no FLAC tags and no Ogg: MacAmp reads their Vorbis comments itself
        if items.isEmpty, let url = (asset as? AVURLAsset)?.url { return VorbisComments.metadata(of: url) }
        if common { items = ((try? await asset.load(.commonMetadata)) ?? []) + items }
        var result: [MetadataValues] = []
        for item in items {
            let key = (item.key as? String) ?? item.commonKey?.rawValue ?? item.identifier?.rawValue ?? ""
            let (string, number, data) = (try? await item.load(.stringValue, .numberValue, .dataValue)) ?? (nil, nil, nil)
            result.append(MetadataValues(key: key, commonKey: item.commonKey, string: string, number: number, data: data))
        }
        return result
    }
}

public struct TrackItem: Codable, Identifiable, Equatable {
    public let id: UUID
    public let url: URL
    public let title: String
    public let artist: String
    public let duration: TimeInterval
    
    public init(id: UUID = UUID(), url: URL, title: String, artist: String = "", duration: TimeInterval = 0) {
        self.id = id
        self.url = url
        self.title = Self.limited(title)
        self.artist = Self.limited(artist)
        // Lengths come from playlists and servers: one no clock can show counts as unknown
        self.duration = duration.isFinite && abs(duration) < AppConstants.Audio.maxTrackSeconds ? duration : 0
    }

    /// The saved playlist goes through `init` too, so a length saved before the check is dropped
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(UUID.self, forKey: .id), url: try c.decode(URL.self, forKey: .url),
                  title: try c.decode(String.self, forKey: .title), artist: try c.decode(String.self, forKey: .artist),
                  duration: try c.decode(TimeInterval.self, forKey: .duration))
    }
    
    /// Radio or another live stream, not a track on a media server; a plug-in's entry is one while it has no length
    var isRadioStream: Bool { !url.isFileURL && !RemoteTrack.isTrack(url) && !(url.isPluginEntry && duration > 0) }

    /// Entry for a playlist line before its file is read: the title / duration the playlist file gave.
    public static func entry(url: URL, title: String? = nil, duration: TimeInterval = 0) -> TrackItem {
        guard url.isFileURL else {
            let name = url.lastPathComponent.isEmpty ? (url.host ?? url.absoluteString) : url.lastPathComponent
            let artist = RemoteTrack.isTrack(url) || url.isPluginEntry ? "" : AppConstants.Audio.radioArtistPlaceholder
            return TrackItem(url: url, title: title ?? name, artist: artist, duration: duration)
        }
        return TrackItem(url: url, title: title ?? url.deletingPathExtension().lastPathComponent, duration: duration)
    }
    
    /// Creates a TrackItem with duration and tags read from the file. Tags win over the playlist's
    /// title; its duration is used only when the file has none.
    public static func create(from url: URL, titleFallback: String? = nil, durationFallback: TimeInterval = 0) async -> TrackItem {
        guard url.isFileURL else { return entry(url: url, title: titleFallback, duration: durationFallback) }
        let resolved = await resolveMetadataAsync(from: url)
        var title = resolved.title
        if let fallback = titleFallback, !fallback.isEmpty, title == url.deletingPathExtension().lastPathComponent {
            title = fallback
        }
        let duration = resolved.duration > 0 ? resolved.duration : durationFallback
        return TrackItem(url: url, title: title, artist: resolved.artist, duration: duration)
    }
    
    /// Reads the files of playlist entries in parallel (mostly waiting on disk), keeping their order and IDs.
    public static func resolveAll(_ entries: [TrackItem]) async -> [TrackItem] {
        await withTaskGroup(of: (Int, TrackItem).self) { group in
            var items = entries
            for (i, entry) in entries.enumerated() {
                if i >= AppConstants.Audio.metadataReaderLimit, let (index, item) = await group.next() {
                    items[index] = item
                }
                group.addTask {
                    // CUE track: the sheet already gave title and artist; only an open-ended last track needs the file's length
                    if let range = entry.url.playbackRange {
                        let duration = entry.duration > 0 ? entry.duration
                            : max(0, await resolveDuration(from: entry.url.withoutPlaybackRange) - range.start)
                        return (i, TrackItem(id: entry.id, url: entry.url, title: entry.title, artist: entry.artist, duration: duration))
                    }
                    let item = await create(from: entry.url, titleFallback: entry.title, durationFallback: entry.duration)
                    return (i, TrackItem(id: entry.id, url: item.url, title: item.title, artist: item.artist, duration: item.duration))
                }
            }
            for await (i, item) in group { items[i] = item }
            return items
        }
    }
    
    /// AudioToolbox estimated duration (fastest & most resilient for MP3/AAC/VBR), then AVFoundation, then the PCM length.
    public static func resolveDuration(from url: URL) async -> TimeInterval {
        if MIDIRenderer.isMIDI(url) { return MIDIRenderer.duration(of: url) }
        // Modules, WMA, APE...: the plug-in knows the length without converting
        if PluginConversion.needsConversion(url), let info = await PluginConversion.info(for: url), info.duration > 0 { return info.duration }
        let estimated = estimatedDuration(of: url)
        if estimated > 0 { return estimated }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        if let time = try? await asset.load(.duration), time.seconds.isFinite, time.seconds > 0 {
            return time.seconds
        }
        if let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate > 0, file.length > 0 {
            let d = Double(file.length) / file.processingFormat.sampleRate
            if d.isFinite && d > 0 { return d }
        }
        return 0
    }
    
    /// AudioToolbox estimated duration; 0 if unknown.
    static func estimatedDuration(of url: URL) -> TimeInterval {
        var fileID: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &fileID) == noErr, let fileID else { return 0 }
        defer { AudioFileClose(fileID) }
        var estimatedDuration: Float64 = 0
        var propSize = UInt32(MemoryLayout<Float64>.size)
        guard AudioFileGetProperty(fileID, kAudioFilePropertyEstimatedDuration, &propSize, &estimatedDuration) == noErr,
              estimatedDuration.isFinite, estimatedDuration > 0 else { return 0 }
        return TimeInterval(estimatedDuration)
    }
    
    /// "Artist - Title", or just the title when the artist is unknown (Winamp shows untagged files by file name).
    public static func displayName(artist: String, title: String) -> String {
        let (artist, title) = (limited(artist), limited(title))
        return (artist.isEmpty || artist == legacyUnknownArtist) ? fileNameTitle(title) : "\(artist) - \(title)"
    }

    /// Tags and servers can give a megabyte of text, and the title line draws all of it on every tick
    private static func limited(_ name: String) -> String {
        String(name.unicodeScalars.prefix(AppConstants.Audio.maxNameLength))
    }
    
    /// Winamp Options ▸ "Convert %20 / underscore to space in titles", for titles that are file names (untagged).
    static func fileNameTitle(_ title: String) -> String {
        let state = PersistenceManager.shared.state
        var result = title
        if state.convertPercent20 { result = result.replacingOccurrences(of: "%20", with: " ") }
        if state.convertUnderscore { result = result.replacingOccurrences(of: "_", with: " ") }
        return result
    }
    
    public var displayName: String { TrackItem.displayName(artist: artist, title: title) }
    
    /// Placeholder older versions stored for untagged files; treated as "no artist".
    public static let legacyUnknownArtist = "Unknown Artist"
    
    /// Reads title/artist tags. Without tags the artist stays empty and the title is the file name,
    /// like Winamp: no guessing from separators, because file names don't follow one order
    /// ("Song - Artist - Cover [id]", "Song ｜ Artist ｜ Cover [id]", "Artist - Song", ...).
    public static func resolveArtistAndTitle(from url: URL) async -> (artist: String, title: String) {
        let fileBaseName = url.deletingPathExtension().lastPathComponent
        var artist = "", title = fileBaseName
        if PluginConversion.needsConversion(url), let info = await PluginConversion.info(for: url), !info.title.isEmpty {
            return (TextEncoding.repairCyrillic(info.artist), TextEncoding.repairCyrillic(info.title))
        }
        // A file a plug-in converted (module, WMA, APE...): its tags are in the converted copy, once played
        let tagged = PluginConversion.needsConversion(url) ? (PluginConversion.cachedOutput(for: url) ?? url) : url
        // Common keys first, then raw ID3 / iTunes frames
        for item in await MetadataValues.load(from: AVURLAsset(url: tagged), common: true) {
            let isTitle = item.commonKey == .commonKeyTitle || item.key.contains("TIT2") || item.key.hasSuffix("©nam")
            let isArtist = item.commonKey == .commonKeyArtist || item.key.contains("TPE1") || item.key.hasSuffix("©ART")
            guard let value = item.string?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { continue }
            if isTitle && title == fileBaseName {
                title = TextEncoding.repairCyrillic(value)
            } else if isArtist && artist.isEmpty {
                artist = TextEncoding.repairCyrillic(value)
            }
        }
        if title == fileBaseName, artist.isEmpty, let named = await AudioCD.name(for: url) {
            return named // audio CD track: MusicBrainz name
        }
        if title == fileBaseName {
            // Names extracted from old ZIP/CD rips may themselves be CP1251 mojibake
            title = TextEncoding.repairCyrillic(fileBaseName)
        }
        return (artist, title)
    }
    
    public static func resolveMetadataAsync(from url: URL) async -> (duration: TimeInterval, artist: String, title: String) {
        let isSecurityScoped = url.startAccessingSecurityScopedResource()
        defer {
            if isSecurityScoped {
                url.stopAccessingSecurityScopedResource()
            }
        }
        // One open instead of several: about 1.4× faster on a NAS. A file without a title in its tags takes the full way
        if url.isFileURL, url.pathExtension.lowercased() == "mp3" {
            let meta = await AudioMetadataService.shared.readTagsAndLength(from: url)
            let (tags, length) = (meta.id3v2, meta.techInfo.duration)
            if length.isFinite, length > 0, !tags.title.isEmpty, tags.title != url.deletingPathExtension().lastPathComponent {
                return (length, tags.artist, tags.title)
            }
        }
        async let duration = resolveDuration(from: url)
        let (artist, title) = await resolveArtistAndTitle(from: url)
        return (await duration, artist, title)
    }
    
    public var formattedDuration: String {
        guard duration > 0 else { return "0:00" }
        return PlaylistModel.formatTime(duration)
    }
    
    public func formattedTitle(with index: Int) -> String {
        PersistenceManager.shared.state.showNumbersInPlaylist ? "\(index). \(displayName)" : displayName
    }
}
