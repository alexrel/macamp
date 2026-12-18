import Foundation

/// The file behind a track, for the File info box. Apart from PlexTrack, so an odd value here can't stop playback.
private struct PlexFileDetails: Decodable {
    struct Version: Decodable {
        var bitrate: Int?
        var audioChannels: Int?
        var audioCodec: String?
        var Part: [File]?
    }
    struct File: Decodable {
        var file: String?
        var size: Int64?
        var Stream: [AudioStream]?
    }
    struct AudioStream: Decodable {
        var streamType: Int?
        var samplingRate: Int?
    }
    var parentIndex: Int?
    var Media: [Version]?
}

extension Plex {
    /// Adds what the server knows about the track to `metadata`
    static func fileInfo(for url: URL, into metadata: AudioFileMetadata) async throws -> AudioFileMetadata {
        guard let id = trackID(url) else { throw PlexError.notFound }
        let data = try await get("/library/metadata/\(id)")
        guard let track = try parse(data, as: PlexTrack.self).items.first else { throw PlexError.notFound }
        let details = try parse(data, as: PlexFileDetails.self).items.first
        let item = track.libraryItem
        var info = metadata

        info.id3v2.title = item.title
        info.id3v2.artist = item.artist
        info.id3v2.album = item.album
        info.id3v2.year = item.year
        info.id3v2.genre = item.genre
        info.id3v2.trackNumber = track.index.map(String.init) ?? ""
        info.id3v2.discNumber = details?.parentIndex.map(String.init) ?? ""

        info.techInfo.duration = item.length
        if let version = details?.Media?.first {
            let file = version.Part?.first
            info.location = file?.file
            info.techInfo.fileSize = file?.size ?? 0
            info.techInfo.bitrate = version.bitrate ?? 0
            info.techInfo.sampleRate = Double(file?.Stream?.first { $0.streamType == 2 }?.samplingRate ?? 0) // 2: audio
            if let codec = version.audioCodec { info.techInfo.formatDescription = codec.uppercased() }
            switch version.audioChannels {
            case 1: info.techInfo.channelMode = "Mono"
            case 2: info.techInfo.channelMode = "Stereo"
            case let count?: info.techInfo.channelMode = "\(count) Channels"
            case nil: break
            }
        }
        return info
    }
}
