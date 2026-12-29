import Foundation
import AVFoundation
import MacAmpObjC

extension AudioEngine {
    // MARK: - Track Loading
    /// A track still loading (a slow network file) won't start: the user pressed Stop meanwhile
    func cancelPendingLoad() { loadGeneration += 1 }

    /// A track was chosen and its load() is about to start: from now on the end of the playing one doesn't move on
    func expectLoad() {
        loadGeneration += 1
        pendingLoad = loadGeneration
    }

    @MainActor
    public func load(url: URL) async throws -> TrackMetadata {
        stalledRecoveryAttempts = 0
        pausedByStalledOutput = false
        activeLoads += 1
        updatePlaybackActivity()
        defer {
            activeLoads -= 1
            updatePlaybackActivity()
        }
        loadGeneration += 1
        let loadToken = loadGeneration
        pendingLoad = loadToken
        defer { if pendingLoad == loadToken { pendingLoad = nil } }
        // Gapless: the node already plays this track (adopted at the boundary); only its tags and level are new
        if let adopted = gaplessAdoptedURL {
            gaplessAdoptedURL = nil
            if adopted == url, status == .playing, let file = audioFile as? AVAudioFile {
                holdSecurityScope(for: url)
                let meta = try await useLocalFile(file, url: url, audioURL: url.withoutPlaybackRange, loadToken: loadToken)
                playerNode.volume = trackGain
                gaplessContinues = true
                return meta
            }
        }
        // A Subsonic / media server track is read over the network as it plays; a type only a plug-in decodes, or a server
        // without Range requests, plays from a downloaded copy. The old track keeps playing while it opens.
        var url = url
        var remote: RemoteAudioFile?
        var stream = url // what plays as radio when there is no file to read
        if url.isPluginEntry, let resolveEntry {
            guard !MacAmpNetwork.isOffline else { throw MacAmpNetwork.offlineError }
            stream = try await resolveEntry(url)
            guard loadToken == loadGeneration else { throw CancellationError() }
            remote = try await RemoteTrack.open(web: stream)
            guard loadToken == loadGeneration else { throw CancellationError() }
        } else if RemoteTrack.isTrack(url) {
            remote = try await RemoteTrack.open(url)
            guard loadToken == loadGeneration else { throw CancellationError() }
            if remote == nil {
                url = try await RemoteTrack.localFile(for: url)
                guard loadToken == loadGeneration else { throw CancellationError() }
            }
        }

        // A new track while one plays starts as a track change (no "first start" fade)
        if status == .playing { trackChangeStart = true }
        // Track change: quick fade so the old track doesn't end with a click
        if status == .playing && fadeOutDuration > 0 && !crossfadeArmed {
            await fadeOutAsync(duration: min(AppConstants.Audio.trackChangeFadeMax, fadeOutDuration))
            guard loadToken == loadGeneration else { throw CancellationError() }
        }

        // Loading a new track always ends the previous one; otherwise a paused segment of the
        // old file would be resumed by play() instead of the new track.
        let cutsIn = status != .stopped && !crossfadeArmed // the user's choice, not the end of the last track (stopped by now)
        teardownCurrentSource()
        if cutsIn { airPlay?.flush() }
        if status != .stopped {
            status = .stopped
        }

        holdSecurityScope(for: url)

        if let remote {
            return useRemoteFile(remote, url: url)
        }

        // Remote Audio / SHOUTcast / Icecast stream handling
        if !url.isFileURL {
            guard !MacAmpNetwork.isOffline else { throw MacAmpNetwork.offlineError }
            // Resolve direct stream endpoint if URL is a .pls or .m3u
            let resolvedURL = await ICYStreamSession.resolveStreamURL(from: stream)
            guard loadToken == loadGeneration else { throw CancellationError() }

            self.streamURL = resolvedURL
            self.streamElapsed = 0
            self.fileDuration = 0
            self.currentTrackTime = 0
            self.reconnectAttempts = 0
            startStreamSession()

            let fallbackTitle = resolvedURL.lastPathComponent.isEmpty ? (resolvedURL.host ?? AppConstants.Audio.radioTitlePlaceholder) : resolvedURL.lastPathComponent
            let meta = TrackMetadata(
                url: url,
                title: fallbackTitle,
                artist: AppConstants.Audio.radioArtistPlaceholder,
                duration: 0,
                bitrate: AppConstants.Audio.defaultStreamBitrate,
                sampleRate: AppConstants.Audio.defaultStreamSampleRate,
                audioMode: .stereo
            )
            self.currentMetadata = meta
            return meta
        }

        // Local audio file (a CUE track plays a range of it)
        let localURL = url.withoutPlaybackRange
        let audioURL = try await Self.audioFile(for: localURL)
        guard loadToken == loadGeneration else { throw CancellationError() }
        let file = try await Self.openFile(audioURL)
        guard loadToken == loadGeneration else { throw CancellationError() }
        CacheStore.touch(audioURL)
        readAhead(audioURL)

        return try await useLocalFile(file, url: url, audioURL: audioURL, loadToken: loadToken)
    }

    /// Off the main thread: a NAS answers in a tenth of a second, or in seconds when its disks sleep, and the windows waited
    nonisolated static func openFile(_ url: URL) async throws -> AVAudioFile { try AVAudioFile(forReading: url) }

    /// What Core Audio reads for a local file, for playing and for the Disk Writer: MIDI's rendering (made once, then cached),
    /// the audio track picked in the Video window, what the converter plug-in made of MKV / WMA / APE..., else the file itself
    static func audioFile(for url: URL) async throws -> URL {
        if let chosen = VideoTracks.audioOverride(for: url) { return chosen }
        if MIDIRenderer.isMIDI(url) { return try await MIDIRenderer.renderedFile(for: url) }
        if PluginConversion.needsConversion(url) { return try await PluginConversion.convert(url) }
        return url
    }

    /// A file on a NAS is read whole as it starts, into macOS's file cache: the player reads it bit by bit as it plays,
    /// and one slow answer from a busy share would be heard as a stutter
    func readAhead(_ url: URL) {
        readAheadTask?.cancel()
        readAheadTask = Task.detached(priority: .userInitiated) {
            guard (try? url.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == false else { return }
            Self.readThrough(url, limit: AppConstants.Audio.readAheadLimit)
        }
    }

    /// Reads the file and drops what it read; returns how many bytes that was. Stops at `limit` or when its task is cancelled
    @discardableResult
    nonisolated static func readThrough(_ url: URL, limit: Int) -> Int {
        guard let file = try? FileHandle(forReadingFrom: url) else { return 0 }
        defer { try? file.close() }
        var total = 0
        while total < limit, !Task.isCancelled {
            let count = autoreleasepool { (try? file.read(upToCount: min(AppConstants.Audio.readAheadChunk, limit - total)))?.count ?? 0 }
            guard count > 0 else { break }
            total += count
        }
        return total
    }

    private func holdSecurityScope(for url: URL) {
        if let old = currentSecurityScopedURL {
            old.stopAccessingSecurityScopedResource()
            currentSecurityScopedURL = nil
        }
        if url.isFileURL && url.startAccessingSecurityScopedResource() {
            currentSecurityScopedURL = url
        }
    }

    /// A local file (or a CUE track's range of it) becomes the current track: its tags, length and level
    func useLocalFile(_ file: AVAudioFile, url: URL, audioURL: URL, loadToken: Int) async throws -> TrackMetadata {
        let localURL = url.withoutPlaybackRange
        let range = url.playbackRange
        var duration: TimeInterval = 0
        if file.processingFormat.sampleRate > 0 && file.length > 0 {
            duration = Double(file.length) / file.processingFormat.sampleRate
        }

        // Tags of a CUE track's file describe the album; the playlist entry has the track's own
        var (artist, title) = ("", "")
        if range == nil {
            let (resolvedDur, resolvedArtist, resolvedTitle) = await TrackItem.resolveMetadataAsync(from: localURL)
            guard loadToken == loadGeneration else { throw CancellationError() }
            // A converted file's own length is what plays (a module renders with a short fade the plug-in doesn't count)
            if resolvedDur > 0, audioURL == localURL || MIDIRenderer.isMIDI(localURL) {
                duration = resolvedDur
            }
            (artist, title) = (resolvedArtist, resolvedTitle)
        }

        let fileLength = duration
        let bitrate = await Task.detached { AudioEngine.fileBitrate(audioURL, duration: fileLength) }.value
        let gain = await trackGainFor?(localURL) ?? 0
        guard loadToken == loadGeneration else { throw CancellationError() }
        self.gainPath = localURL.path
        self.trackGain = Self.gainFactor(gain)
        self.audioFile = file
        self.sampleRate = file.processingFormat.sampleRate

        // Untagged file: empty artist, title = file name (same as the playlist shows it)
        let finalTitle = title
        let finalArtist = artist

        let channels = file.processingFormat.channelCount
        let channelMode: AudioChannelMode = channels > 1 ? .stereo : .mono

        let totalFrames = file.length > 0 ? file.length : AVAudioFramePosition(duration * sampleRate)
        (rangeStartFrame, rangeEndFrame) = Self.frames(of: range, total: totalFrames, rate: sampleRate)
        if range != nil { duration = Double(rangeEndFrame - rangeStartFrame) / sampleRate }

        // Silence remover: play starts at the first sound and ends after the last (a CUE album's tracks stay whole).
        // The track keeps its length and timeline; only what plays is shorter
        silenceLead = 0
        let settings = output
        if settings.removeSilence, range == nil {
            let edges = await Task.detached {
                Self.silentEdges(of: audioURL, cutoffDb: settings.silenceCutoffDb, maxSeconds: AppConstants.Audio.silenceScanSeconds)
            }.value
            guard loadToken == loadGeneration else { throw CancellationError() }
            silenceLead = Double(edges.lead) / sampleRate
            rangeEndFrame = max(rangeStartFrame, rangeEndFrame - edges.trail)
        }

        self.fileDuration = duration

        let meta = TrackMetadata(
            url: url,
            title: finalTitle,
            artist: finalArtist,
            duration: duration,
            bitrate: bitrate,
            sampleRate: Int(sampleRate / 1000),
            audioMode: channelMode
        )
        self.currentMetadata = meta
        return meta
    }

    /// A file queued behind the current one for gapless playback, and the frames of it that play
    struct GaplessNext {
        let url: URL
        let file: AVAudioFile
        let start, end: AVAudioFramePosition
    }

    /// A CUE track's first and end frame in its file (the whole file without a range)
    nonisolated static func frames(of range: (start: TimeInterval, end: TimeInterval?)?, total: AVAudioFramePosition, rate: Double) -> (AVAudioFramePosition, AVAudioFramePosition) {
        guard let range else { return (0, total) }
        let start = min(total, AVAudioFramePosition(range.start * rate))
        return (start, max(start, range.end.map { min(total, AVAudioFramePosition($0 * rate)) } ?? total))
    }

    /// A network file becomes the current track: the whole file, its tags if it has them (else the playlist's)
    private func useRemoteFile(_ file: RemoteAudioFile, url: URL) -> TrackMetadata {
        audioFile = file
        sampleRate = file.processingFormat.sampleRate
        trackGain = 1
        gainPath = nil
        silenceLead = 0
        rangeStartFrame = 0
        rangeEndFrame = file.length
        fileDuration = sampleRate > 0 ? Double(file.length) / sampleRate : 0
        let meta = TrackMetadata(url: url, title: file.title.isEmpty ? url.deletingPathExtension().lastPathComponent : file.title,
                                 artist: file.artist, duration: fileDuration, bitrate: file.bitrate, sampleRate: Int(sampleRate / 1000),
                                 audioMode: file.processingFormat.channelCount > 1 ? .stereo : .mono)
        currentMetadata = meta
        return meta
    }

    /// Stops a file player node, and the network feed filling it
    func stopFileNode(_ node: AVAudioPlayerNode) {
        remoteFeeds.removeValue(forKey: ObjectIdentifier(node))?.cancel()
        if node === playerNode {
            remoteWaiting = false
            // A stopped node starts its clock again and drops what was queued behind the track
            gaplessNext = nil
            gaplessAdoptedURL = nil
            gaplessContinues = false
            nodeTimeBase = 0
        }
        MacAmpObjC.stop(node)
    }

    /// Stops and forgets the current file or stream source (no status change, no fade).
    private func teardownCurrentSource() {
        playbackGeneration += 1
        finishedWhilePaused = false
        if crossfadeArmed && audioFile != nil {
            // Keep the old track playing on the other node; play() fades it out under the new one
            cutCrossfade()
            swap(&playerNode, &spareNode)
            isCrossfading = true
        } else {
            crossfadeArmed = false
            cutCrossfade()
            stopFileNode(playerNode)
        }
        remoteWaiting = false
        audioFile = nil
        playbackTimer?.invalidate()
        playbackTimer = nil
        startFrameOffset = 0
        currentTrackTime = 0
        teardownStream()
    }

    public func updateCurrentMetadata(title: String, artist: String, bitrate: Int? = nil, sampleRate: Int? = nil) {
        guard let old = currentMetadata else { return }
        currentMetadata = TrackMetadata(
            url: old.url,
            title: title,
            artist: artist,
            duration: old.duration,
            bitrate: bitrate ?? old.bitrate,
            sampleRate: sampleRate ?? old.sampleRate,
            audioMode: old.audioMode
        )
    }
}
