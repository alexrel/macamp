import Foundation
import CryptoKit
import AudioToolbox
import os

/// Converting a file once with a converter plug-in (Caches/MacAmp/Converted), then playing the result:
/// audio → FLAC (lossless); video → MP4, its streams copied when macOS decodes them, else H.264 (the Mac's
/// hardware encoder) / AAC; text subtitles → mov_text. All audio tracks and subtitles come along.
enum PluginConversion {
    static var cacheFolder: URL {
        .macAmpCaches("Converted")
    }

    /// Progress (0...1) of a running conversion, for the marquee and the video window
    @MainActor static var onProgress: ((URL, Double) -> Void)?

    static func needsConversion(_ url: URL) -> Bool { PluginManager.converter(for: url) != nil }

    static func cacheKey(_ url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let song = url.song.map { "|track=\($0)" } ?? "" // nothing added for other files: their cache stays valid
        // Copies made before `flacBlock` don't play: these types are converted again
        let blocks = longBlockTypes.contains(url.pathExtension.lowercased()) ? "|block=\(flacBlock)" : ""
        let stamp = "\(url.standardizedFileURL.path)|\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(values?.fileSize ?? 0)\(song)\(blocks)"
        return Insecure.MD5.hash(data: Data(stamp.utf8)).hex
    }

    /// The converted file if it's in the cache already
    static func cachedOutput(for url: URL) -> URL? {
        let key = cacheKey(url)
        return ["mp4", "flac", "wav"].map { cacheFolder.appendingPathComponent("\(key).\($0)") }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static let log = Logger(category: "PluginConversion")

    /// CoreAudio's FLAC decoder rejects 384 kHz (and FLAC caps at 655,350 Hz); DSD64 decodes at 352.8 kHz, DSD128+ higher.
    static let maxAudioSampleRate = 352_800

    /// ffmpeg makes FLAC blocks as long as the source's own (a second in WavPack and TTA), and CoreAudio can't read those
    private static let flacBlock = 4096
    private static let longBlockTypes: Set<String> = ["wv", "tta"]

    struct Stream: Decodable {
        let index: Int
        let codec_type: String?
        let codec_name: String?
        let sample_rate: String?
        let height: Int?
        let disposition: [String: Int]?
        var sampleRate: Int? { sample_rate.flatMap(Int.init) }
    }
    struct Probe: Decodable {
        struct Format: Decodable { let duration: String?; let tags: [String: String]? }
        let streams: [Stream]
        let format: Format?
        var duration: Double { Double(format?.duration ?? "") ?? 0 }
        /// Real picture streams (not album art in an audio file)
        var video: [Stream] { streams.filter { $0.codec_type == "video" && $0.disposition?["attached_pic"] != 1 } }
        var audio: [Stream] { streams.filter { $0.codec_type == "audio" } }
        var textSubtitles: [Stream] { streams.filter { $0.codec_type == "subtitle" && PluginConversion.textSubtitles.contains($0.codec_name ?? "") } }
    }

    /// Codecs an MP4 carries that macOS plays as they are
    static let copyVideo: Set<String> = ["h264", "hevc", "vp9", "av1"]
    static let copyAudio: Set<String> = ["aac", "mp3", "ac3", "eac3", "alac"]
    static let textSubtitles: Set<String> = ["subrip", "srt", "ass", "ssa", "webvtt", "mov_text", "text"]

    /// The ffmpeg arguments for one file (input, output and progress added by `convert`)
    static func arguments(for probe: Probe) -> (args: [String], ext: String) {
        guard let video = probe.video.first else {
            let audio = probe.audio.first
            let rate = audio?.sampleRate
            let resample = rate.map { $0 > maxAudioSampleRate } ?? false
            log.debug("Audio conversion: codec=\(audio?.codec_name ?? "unknown", privacy: .public) sampleRate=\(rate ?? 0) resample=\(resample)")
            let ar = resample ? ["-ar", "\(maxAudioSampleRate)"] : []
            return (["-map", "0:a:0", "-vn", "-sn"] + ar + ["-c:a", "flac", "-frame_size", "\(flacBlock)", "-map_metadata", "0"], "flac")
        }
        var args = ["-map", "0:\(video.index)"]
        if copyVideo.contains(video.codec_name ?? "") {
            args += ["-c:v", "copy"] + (video.codec_name == "hevc" ? ["-tag:v", "hvc1"] : [])
        } else {
            let height = video.height ?? 0
            let rate = height >= 1000 ? "8M" : height >= 700 ? "5M" : "2500k"
            args += ["-c:v", "h264_videotoolbox", "-b:v", rate, "-pix_fmt", "yuv420p"]
        }
        for (i, stream) in probe.audio.enumerated() {
            args += ["-map", "0:\(stream.index)"]
            args += copyAudio.contains(stream.codec_name ?? "") ? ["-c:a:\(i)", "copy"] : ["-c:a:\(i)", "aac", "-b:a:\(i)", "192k"]
        }
        for stream in probe.textSubtitles { args += ["-map", "0:\(stream.index)"] }
        if !probe.textSubtitles.isEmpty { args += ["-c:s", "mov_text"] }
        return (args + ["-map_metadata", "0"], "mp4")
    }

    static func probe(_ url: URL, with converter: PluginManager.Converter) async throws -> Probe {
        let data = try await run(converter.ffprobe, ["-v", "error", "-print_format", "json", "-show_streams", "-show_format", url.path])
        return try JSONDecoder().decode(Probe.self, from: data)
    }

    /// Converts once (cached); cancelling the task stops ffmpeg and leaves no partial file
    static func convert(_ url: URL) async throws -> URL {
        if let cached = cachedOutput(for: url) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: cached.path) // recently used
            return cached
        }
        guard let converter = PluginManager.converter(for: url) else { throw CocoaError(.fileReadUnsupportedScheme) }
        if let renderer = converter.renderer { return try await render(url, with: renderer) }
        let probe = try await probe(url, with: converter)
        let (args, ext) = arguments(for: probe)
        let duration = probe.duration
        return try await cache(url, as: ext) { partial in
            _ = try await run(converter.ffmpeg, ["-nostdin", "-y", "-v", "error", "-i", url.path] + args
                              + ["-progress", "pipe:1", "-nostats", partial.path]) { line in
                // "out_time_us=12345678" every half second
                guard duration > 0, line.hasPrefix("out_time_us="), let us = Double(line.dropFirst(12)) else { return }
                let fraction = min(1, max(0, us / 1_000_000 / duration))
                Task { @MainActor in onProgress?(url, fraction) }
            }
        }
    }

    /// What `make` writes becomes the file's cached copy. Each run has a partial file of its own: the same track may be
    /// converted twice at once (started again, or played while the Disk Writer writes it)
    private static func cache(_ url: URL, as ext: String, make: (URL) async throws -> Void) async throws -> URL {
        try FileManager.default.createDirectory(at: cacheFolder, withIntermediateDirectories: true)
        _ = sweptPartials
        let output = cacheFolder.appendingPathComponent("\(cacheKey(url)).\(ext)")
        let partial = output.deletingPathExtension().appendingPathExtension("partial.\(UUID().uuidString).\(ext)")
        do {
            try await make(partial)
            // Replaces a copy the other run made meanwhile; whoever plays that one keeps it open
            guard rename(partial.path, output.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
        await CacheStore.enforceLimit(keeping: output)
        return output
    }

    /// Left by a MacAmp that quit while converting: removed once, before the first conversion
    private static let sweptPartials: Void = {
        let files = (try? FileManager.default.contentsOfDirectory(at: cacheFolder, includingPropertiesForKeys: nil)) ?? []
        for file in files where CacheStore.isTemporary(file) { try? FileManager.default.removeItem(at: file) }
    }()

    /// Encodes into DiskWriter's private staging directory.
    static func encode(_ wav: URL, to output: URL, codec: String, kbps: Int, with encoder: PluginManager.Converter) async throws {
        _ = try await run(encoder.ffmpeg, ["-nostdin", "-y", "-v", "error", "-i", wav.path, "-c:a", codec, "-b:a", "\(kbps)k", output.path])
    }

    /// Tags into an Ogg / MP3 file with the plug-in's ffmpeg: the audio is copied, not encoded again
    static func retag(_ url: URL, tags: [String: String], with encoder: PluginManager.Converter) async throws {
        let staged = try StagedFile(for: url)
        defer { staged.discard() }
        let metadata = tags.sorted { $0.key < $1.key }.flatMap { ["-metadata", "\($0.key)=\($0.value)"] }
        _ = try await run(encoder.ffmpeg, ["-nostdin", "-y", "-v", "error", "-i", url.path, "-map", "0", "-c", "copy"] + metadata + [staged.url.path])
        try staged.install(at: url)
    }

    /// Length and tags of a file only a plug-in reads, without converting it: for the playlist before it plays
    struct Info: Sendable, Equatable {
        let duration: TimeInterval
        let artist: String
        let title: String
        /// Songs in the file (the renderer's "tracks=" line)
        var tracks = 1
    }

    /// NSF, GBS and the like count songs in one byte; the rest is room for other formats
    static let maxSongs = 1000

    /// A file holding several songs as one URL per song (file#track=N); any other file as it is
    static func songs(of url: URL) async -> [URL] {
        guard url.song == nil, let converter = PluginManager.converter(for: url),
              converter.trackExtensions.contains(url.pathExtension.lowercased()),
              let count = await info(for: url)?.tracks, count > 1 else { return [url] }
        if count > maxSongs { log.warning("A file claims \(count) songs, taking \(maxSongs)") }
        return (1...min(count, maxSongs)).map { url.withSong($0) }
    }

    /// Asked once per file (a playlist reads length and tags separately, often at the same time). A plug-in without
    /// this (an older in_mod) answers nil and the playlist keeps the file name and 0:00 until the file plays.
    static func info(for url: URL) async -> Info? {
        guard let converter = PluginManager.converter(for: url) else { return nil }
        return await infoCache.task(for: cacheKey(url)) { await readInfo(url, with: converter) }.value
    }

    static func forgetInfo() { infoCache.clear() }

    private static func readInfo(_ url: URL, with converter: PluginManager.Converter) async -> Info? {
        if let renderer = converter.renderer {
            // "--info" first: an older renderer then fails on it as a file name instead of writing over `url`
            guard let data = try? await run(renderer, ["--info"] + songArguments(url) + [url.path]) else { return nil }
            var fields: [String: String] = [:]
            for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
                guard let eq = line.firstIndex(of: "=") else { continue }
                fields[String(line[..<eq])] = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            }
            guard let duration = fields["duration"].flatMap(Double.init) else { return nil }
            return Info(duration: duration, artist: fields["artist"] ?? "", title: fields["title"] ?? "",
                        tracks: fields["tracks"].flatMap { Int($0) } ?? 1)
        }
        guard let probe = try? await probe(url, with: converter) else { return nil }
        // Tag names vary by format (title, TITLE, Title)
        let tags = Dictionary((probe.format?.tags ?? [:]).map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        return Info(duration: probe.duration, artist: tags["artist"] ?? "", title: tags["title"] ?? "")
    }

    private static let infoCache = InfoCache()

    private final class InfoCache: @unchecked Sendable {
        private let lock = NSLock()
        private var tasks: [String: Task<Info?, Never>] = [:]
        func task(for key: String, _ make: @escaping @Sendable () async -> Info?) -> Task<Info?, Never> {
            lock.lock(); defer { lock.unlock() }
            if let task = tasks[key] { return task }
            let task = Task { await make() }
            tasks[key] = task
            return task
        }
        func clear() { lock.lock(); tasks = [:]; lock.unlock() }
    }

    /// "--track N" for one song of a file (in_gme); nothing otherwise, so in_mod's renderer gets what it always got
    private static func songArguments(_ url: URL) -> [String] { url.song.map { ["--track", "\($0)"] } ?? [] }

    /// What a renderer prints before each progress fraction (scripts/in_mod/openmpt-render.c)
    static let rendererProgress = "progress="

    /// A plug-in's own renderer (in_mod): `<tool> <input> <output.wav>`, progress as "progress=<0...1>" lines.
    /// shortcut: WAV, 10 MB a minute, where FLAC would be half; fine for modules of a few minutes, revisit if people
    /// render hour-long ones
    static func render(_ url: URL, with tool: URL) async throws -> URL {
        try await cache(url, as: "wav") { partial in
            _ = try await run(tool, songArguments(url) + [url.path, partial.path]) { line in
                guard line.hasPrefix(rendererProgress), let fraction = Double(line.dropFirst(rendererProgress.count)) else { return }
                Task { @MainActor in onProgress?(url, min(1, max(0, fraction))) }
            }
        }
    }

    struct PluginError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Runs a plug-in program; stdout comes back (or line by line to `onLine`), stderr becomes the error message
    static func run(_ tool: URL, _ arguments: [String], onLine: (@Sendable (String) -> Void)? = nil) async throws -> Data {
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        let collected = LockedData(), errors = LockedData()
        running.insert(process)
        defer { running.remove(process) }
        let take: @Sendable (Data) -> Void = { chunk in
            guard !chunk.isEmpty else { return }
            collected.append(chunk)
            if let onLine, let text = String(data: chunk, encoding: .utf8) { text.split(separator: "\n").forEach { onLine(String($0)) } }
        }
        // Once closed, a handler left in place is called without end
        out.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil } else { take(chunk) }
        }
        // Read while it runs: a full stderr pipe would stop the program for good
        err.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil } else { errors.append(chunk, keepingLast: errorTail) }
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                process.terminationHandler = { p in
                    out.fileHandleForReading.readabilityHandler = nil
                    err.fileHandleForReading.readabilityHandler = nil
                    take(out.fileHandleForReading.readDataToEndOfFile())
                    errors.append(err.fileHandleForReading.readDataToEndOfFile(), keepingLast: errorTail)
                    let message = String(decoding: errors.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    if p.terminationReason == .uncaughtSignal { continuation.resume(throwing: CancellationError()) }
                    else if p.terminationStatus != 0 { continuation.resume(throwing: PluginError(message: message.isEmpty ? "\(tool.lastPathComponent) failed" : message)) }
                    else { continuation.resume(returning: collected.data) }
                }
                do { try process.run() } catch {
                    out.fileHandleForReading.readabilityHandler = nil
                    err.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(throwing: error)
                    return
                }
                if Task.isCancelled { process.terminate() } // Stop came before the program started
            }
        } onCancel: {
            // terminate() before launch raises an Objective-C exception
            if process.isRunning { process.terminate() }
        }
    }

    /// The end of a program's stderr kept for its error message (ffmpeg says what went wrong last)
    private static let errorTail = 4096

    /// Plug-in programs at work, so Stop can end a conversion
    private static let running = RunningProcesses()

    /// Stop pressed during "Converting for playback": end it (nothing is cached, no partial file stays)
    static func cancelAll() { running.terminateAll() }

    private final class RunningProcesses: @unchecked Sendable {
        private let lock = NSLock()
        private var processes: [ObjectIdentifier: Process] = [:]
        func insert(_ p: Process) { lock.lock(); processes[ObjectIdentifier(p)] = p; lock.unlock() }
        func remove(_ p: Process) { lock.lock(); processes[ObjectIdentifier(p)] = nil; lock.unlock() }
        func terminateAll() { lock.lock(); let all = Array(processes.values); lock.unlock(); all.filter(\.isRunning).forEach { $0.terminate() } }
    }

    private final class LockedData: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = Data()
        func append(_ chunk: Data, keepingLast limit: Int = .max) {
            lock.lock(); storage.append(chunk); if storage.count > limit { storage = storage.suffix(limit) }; lock.unlock()
        }
        var data: Data { lock.lock(); defer { lock.unlock() }; return storage }
    }
}
