import Foundation
import AVFoundation
import MacAmpObjC

extension AudioEngine {
    // MARK: - Playback Control
    public func play() {
        stalledRecoveryAttempts = 0
        pausedByStalledOutput = false
        if isStreaming {
            if status == .playing { return }
            status = .playing
            if crossfadeArmed && isCrossfading {
                // File -> stream: the file fades out while the stream connects
                crossfadeArmed = false
                startCrossfadeRamp(over: crossfadeDuration)
            }
            startStreamTimer()
            if let sp = streamPlayer {
                sp.play()
            } else if streamNeedsRestart || icySession == nil {
                resetStreamNode()
                startStreamSession()
            } else {
                startStreamNodeIfReady()
            }
            return
        }

        guard let file = audioFile else { return }

        // load(url:) kept a gapless track playing on the node: nothing to start
        if gaplessContinues {
            gaplessContinues = false
            if status == .playing { return }
        }

        // Resuming from pause: unpause the node (or, if the pause fade is still running, just cancel it)
        if status == .paused {
            guard ensureEngineRunning() else {
                onStreamEvent?(AppConstants.Audio.outputUnavailableMessage)
                return
            }
            status = .playing
            if finishedWhilePaused {
                finishedWhilePaused = false
                handlePlaybackCompletion()
                return
            }
            // A network file still filling its queue starts when its feed says so
            if !remoteWaiting, !MacAmpObjC.play(playerNode) {
                seek(to: currentTrackTime, fading: false)
                return
            }
            fade(to: 1.0, duration: max(AudioEngine.fadeInDuration, fadeOutDuration))
            startTimer()
            return
        }

        playbackGeneration += 1
        let gen = playbackGeneration
        finishedWhilePaused = false

        stopFileNode(playerNode)

        // Fade on first start (Play from Stop) or on every start; a track change is never a first start
        let firstStartFade = trackChangeStart ? 0 : output.fadeLength(.firstStart)
        let startFade = max(AudioEngine.fadeInDuration, firstStartFade > 0 ? firstStartFade : output.fadeLength(.start))
        trackChangeStart = false
        let from = max(currentTrackTime, silenceLead)
        currentTrackTime = from
        let startFrame = rangeStartFrame + AVAudioFramePosition(max(0, min(from, fileDuration)) * sampleRate)
        let frameCount = AVAudioFrameCount(clamping: rangeEndFrame - startFrame)
        guard frameCount > 0 else {
            handlePlaybackCompletion()
            return
        }
        startFrameOffset = startFrame
        guard ensureEngineRunning() else {
            crossfadeArmed = false
            cutCrossfade()
            onStreamEvent?(AppConstants.Audio.outputUnavailableMessage)
            status = .playing
            startTimer()
            return
        }

        if crossfadeArmed && isCrossfading {
            crossfadeArmed = false
            playerNode.volume = 0
            startFileNode(file: file, from: startFrame, frames: frameCount, generation: gen)
            status = .playing
            startCrossfadeRamp(over: crossfadeDuration)
        } else {
            crossfadeArmed = false
            cutCrossfade()
            sourceMixer.outputVolume = 0
            startFileNode(file: file, from: startFrame, frames: frameCount, generation: gen)
            status = .playing
            fade(to: 1.0, duration: startFade)
        }
        startTimer()
    }

    private func startFileNode(file: PlaybackSource, from startFrame: AVAudioFramePosition, frames: AVAudioFrameCount, generation gen: Int) {
        scheduleFileSegment(file, from: startFrame, frames: frames, generation: gen)
        // A network file's node starts once its feed has queued enough (scheduleRemote)
        if file is RemoteAudioFile || MacAmpObjC.play(playerNode) {
            return
        }
        // Engine reported isRunning == true while its HAL IO unit was wedged/asleep ("player did not see an IO cycle.")
        guard forceRestartEngine() else { return }
        // Invalidate any completion callback flushed when forceRestartEngine() stopped the engine.
        playbackGeneration += 1
        let retryGen = playbackGeneration
        scheduleFileSegment(file, from: startFrame, frames: frames, generation: retryGen)
        _ = MacAmpObjC.play(playerNode)
    }

    private func scheduleFileSegment(_ file: PlaybackSource, from startFrame: AVAudioFramePosition, frames: AVAudioFrameCount, generation gen: Int) {
        if frames == .max { Self.log.warning("The file's stated length is more than one segment can hold: cut") }
        if let remote = file as? RemoteAudioFile {
            scheduleRemote(remote, from: startFrame, frames: frames, generation: gen)
            return
        }
        guard let file = file as? AVAudioFile else { return }
        // Back from a network file's format, or a mono one would leave every later track mono
        if let localFileFormat { matchConnectionFormat(of: playerNode, to: localFileFormat) }
        // .dataPlayedBack: fire when the audio has actually been heard, not merely read from disk
        // (otherwise short files "finish" immediately and long ones lose their tail).
        _ = MacAmpObjC.scheduleSegment(on: playerNode, file: file, startingFrame: startFrame, frameCount: frames) { [weak self] in
            DispatchQueue.main.async {
                // An output change can stop the engine and deliver this callback for unplayed audio;
                // a track the node already left at a gapless boundary is not the current one any more
                guard let self, self.playbackGeneration == gen, self.engine.isRunning, self.audioFile === file else { return }
                self.handlePlaybackCompletion()
            }
        }
    }

    /// A network file is decoded into buffers as it arrives: the node waits until a few are queued, pauses when the
    /// network falls behind (Buffering...) and plays on when it catches up, so the time shown stays the time heard
    private func scheduleRemote(_ file: RemoteAudioFile, from startFrame: AVAudioFramePosition, frames: AVAudioFrameCount, generation gen: Int) {
        let node = playerNode
        matchConnectionFormat(of: node, to: file.processingFormat)
        remoteWaiting = true
        let current = { [weak self] () -> AudioEngine? in
            guard let self, self.playbackGeneration == gen, self.playerNode === node else { return nil }
            return self
        }
        let feed = file.schedule(on: node, from: startFrame, frames: frames, ready: {
            DispatchQueue.main.async {
                guard let self = current(), self.remoteWaiting else { return }
                self.remoteWaiting = false
                guard self.status == .playing else { return }
                if !MacAmpObjC.play(node), self.forceRestartEngine() { self.seek(to: self.currentTrackTime, fading: false) }
            }
        }, starved: {
            DispatchQueue.main.async {
                guard let self = current(), self.status == .playing else { return }
                self.currentTrackTime = self.nodePlaybackTime() ?? self.currentTrackTime
                self.remoteWaiting = true
                MacAmpObjC.pause(node)
                self.onStreamEvent?(AppConstants.Audio.bufferingMessage)
            }
        }, done: {
            DispatchQueue.main.async {
                guard let self = current(), self.engine.isRunning else { return }
                self.handlePlaybackCompletion()
            }
        }, failed: { error in
            DispatchQueue.main.async { current()?.onStreamEvent?(error.localizedDescription) }
        })
        remoteFeeds[ObjectIdentifier(node)] = feed
    }

    /// Buffers must come in the format the node is connected with; a file player is reconnected when the next file's differs
    private func matchConnectionFormat(of node: AVAudioPlayerNode, to format: AVAudioFormat) {
        let current = node.outputFormat(forBus: AudioNodeBus.main)
        guard current.sampleRate != format.sampleRate || current.channelCount != format.channelCount,
              let point = engine.outputConnectionPoints(for: node, outputBus: AudioNodeBus.main).first, let mixer = point.node else { return }
        MacAmpObjC.disconnectOutput(in: engine, node: node)
        _ = MacAmpObjC.connect(in: engine, from: node, to: mixer, fromBus: AudioNodeBus.main, toBus: point.bus, format: format)
    }

    public func pause() {
        guard status == .playing else { return }
        let duration = fadeOutDuration

        if isStreaming {
            status = .paused
            airPlay?.flush() // live: what is queued would be old by the time it plays on
            playbackTimer?.invalidate()
            playbackTimer = nil
            onTimeUpdate?(streamElapsed)
            let sessionToken = streamSessionToken
            fade(to: 0, duration: duration) { [weak self] finished in
                guard let self, finished, self.status == .paused, self.streamSessionToken == sessionToken else { return }
                // Live radio can't be resumed from where it stopped: drop the connection and reconnect on play()
                if let sp = self.streamPlayer {
                    sp.pause()
                } else {
                    self.streamSessionToken += 1
                    self.icySession?.stop()
                    self.resetStreamNode()
                    self.streamNeedsRestart = true
                }
                self.idleEngineIfQuiet()
            }
            return
        }

        // Keep playbackGeneration unchanged: the scheduled segment stays valid across pause/resume,
        // and its completion handler must still advance to the next track.
        cutCrossfade()
        landPendingSeek()
        let gen = playbackGeneration
        currentTrackTime = currentTime
        status = .paused
        playbackTimer?.invalidate()
        playbackTimer = nil
        onTimeUpdate?(currentTrackTime)

        fade(to: 0, duration: duration) { [weak self] finished in
            guard let self, finished, self.status == .paused, self.playbackGeneration == gen else { return }
            if self.output.oldStylePauseFade || duration <= AppConstants.Audio.fadeInstantThreshold {
                // The node kept playing during the fade; remember where it really stopped
                self.currentTrackTime = self.nodePlaybackTime() ?? self.currentTrackTime
                MacAmpObjC.pause(self.playerNode)
            } else {
                // Resume from where Pause was pressed: the fade doesn't cost the music under it
                self.reposition(to: self.currentTrackTime, fadeIn: nil)
            }
            self.onTimeUpdate?(self.currentTrackTime)
            self.idleEngineIfQuiet()
        }
        // Each pause leaves an AirPlay receiver's start delay in the queue: from the second one on, start afresh from what was heard
        if let airPlay, airPlay.queued > AirPlayStream.lead + AirPlayStream.startDelay * 1.5 { seek(to: heardTime) }
    }

    public func togglePause() {
        if status == .playing {
            pause()
        } else if status == .paused {
            play()
        }
    }

    public var currentTime: TimeInterval {
        if isStreaming {
            return streamElapsed
        }
        if let pendingSeek, pendingSeek.generation == playbackGeneration {
            return pendingSeek.time
        }
        if status == .paused {
            return currentTrackTime
        }
        guard status == .playing else { return 0 }
        return nodePlaybackTime() ?? currentTrackTime
    }

    /// Position of the file player node, in seconds of the file's timeline (unclamped).
    private func rawNodePlaybackTime() -> TimeInterval? {
        var sampleTime: Double = 0
        var rate: Double = 0
        guard MacAmpObjC.playbackTime(for: playerNode, sampleTime: &sampleTime, sampleRate: &rate), rate > 0 else {
            return nil
        }
        // playerTime counts in the node's output rate, which can differ from the file's rate (44.1k file on a 48k device)
        let played = sampleTime / rate
        return Double(startFrameOffset - rangeStartFrame) / sampleRate + played - nodeTimeBase
    }

    /// Position of the file player node, in seconds of the file's timeline.
    private func nodePlaybackTime() -> TimeInterval? {
        guard let calculated = rawNodePlaybackTime() else { return nil }
        return max(0, min(calculated, fileDuration))
    }

    public func stop() {
        stopInternal(fade: true)
    }

    /// Winamp "Stop w/ fadeout" (Shift+V): stops with a long fade instead of the short anti-click one.
    public func stop(fadeOutDuration: TimeInterval) {
        stopInternal(fade: true, duration: fadeOutDuration)
    }

    /// - Parameter fade: fade out before silencing the node (user Stop), or cut immediately (track ended, errors).
    /// - Parameter duration: fade length; defaults to the "Fade out on Pause/Stop" preference.
    func stopInternal(fade shouldFade: Bool, duration: TimeInterval? = nil) {
        let wasPlaying = (status == .playing)
        // After the source stopped (no fade then).
        // shortcut: Stop in the last seconds of the last track, already over for the engine, lets the receiver finish it
        let silencesReceiver = shouldFade && duration == nil && status != .stopped
        defer { if silencesReceiver { airPlay?.flush() } }
        trackChangeStart = false
        stalledRecoveryAttempts = 0
        pausedByStalledOutput = false
        crossfadeArmed = false
        cutCrossfade()
        playbackGeneration += 1
        let gen = playbackGeneration
        finishedWhilePaused = false
        playbackTimer?.invalidate()
        playbackTimer = nil

        let fadeDuration = (shouldFade && wasPlaying) ? (duration ?? fadeOutDuration) : 0

        if isStreaming {
            let nodeToken = streamNodeToken
            // Network and state go away now; the already-queued audio fades out on its own
            reconnectWorkItem?.cancel()
            reconnectWorkItem = nil
            streamSessionToken += 1
            icySession?.stop()
            icySession = nil
            let player = streamPlayer
            streamPlayer = nil
            streamURL = nil
            streamElapsed = 0
            streamNeedsRestart = false
            status = .stopped
            onTimeUpdate?(0)
            fade(to: 0, duration: fadeDuration) { [weak self] _ in
                player?.pause()
                guard let self, self.streamNodeToken == nodeToken else { return }
                self.resetStreamNode()
                self.idleEngineIfQuiet()
            }
            return
        }

        status = .stopped
        startFrameOffset = 0
        currentTrackTime = 0
        onTimeUpdate?(0)

        fade(to: 0, duration: fadeDuration) { [weak self] _ in
            // Skip if play()/seek()/load() already took over the node
            guard let self, self.playbackGeneration == gen else { return }
            self.stopFileNode(self.playerNode)
            self.idleEngineIfQuiet()
        }
    }

    /// - Parameter fading: the user's seek fades (Fade on seek); MacAmp's own repositioning (output recovery, DSP rewiring) doesn't
    public func seek(to time: TimeInterval, fading: Bool = true) {
        guard !isStreaming, audioFile != nil else { return }
        let clampedTime = max(0, min(time, fileDuration))
        crossfadeArmed = false
        cutCrossfade()
        let length = status == .playing && fading && airPlay == nil ? output.fadeLength(.seek) : 0
        // With the next file already queued behind this one (gapless), the seek can't wait: the node may move on to it
        if length > AppConstants.Audio.fadeInstantThreshold, gaplessNext == nil {
            // Fade on seek: the sound goes, the position moves, the sound comes back. A newer seek (an arrow key held)
            // takes over the fade-out from where it is, so a run of seeks doesn't add up
            seekCount += 1
            let id = seekCount, gen = playbackGeneration
            pendingSeek = (clampedTime, gen, id)
            currentTrackTime = clampedTime
            playbackTimer?.invalidate()
            playbackTimer = nil
            fade(to: 0, duration: length) { [weak self] finished in
                guard let self, self.pendingSeek?.id == id, self.playbackGeneration == gen else { return }
                self.pendingSeek = nil
                self.reposition(to: clampedTime, fadeIn: finished ? length : nil)
            }
        } else {
            pendingSeek = nil
            reposition(to: clampedTime, fadeIn: AudioEngine.fadeInDuration, silencesReceiver: fading)
        }
        onTimeUpdate?(clampedTime)
        onSeek?(clampedTime)
    }

    /// A seek still fading out moves now: Pause takes its fade over, or the track ended under the fade (then it fades back in)
    private func landPendingSeek(fadeIn: TimeInterval? = nil) {
        guard let pending = pendingSeek else { return }
        pendingSeek = nil
        if pending.generation == playbackGeneration { reposition(to: pending.time, fadeIn: fadeIn) }
    }

    /// Moves the current file to `time`: playing, it plays on from there (fading in over `fadeIn`); otherwise it waits there
    func reposition(to time: TimeInterval, fadeIn: TimeInterval?, silencesReceiver: Bool = false) {
        guard let file = audioFile else { return }
        currentTrackTime = time
        playbackGeneration += 1
        let gen = playbackGeneration
        finishedWhilePaused = false
        stopFileNode(playerNode)
        if silencesReceiver { airPlay?.flush() }

        let targetFrame = rangeStartFrame + AVAudioFramePosition(time * sampleRate)
        let frameCount = AVAudioFrameCount(clamping: rangeEndFrame - targetFrame)
        startFrameOffset = targetFrame

        if status == .playing, frameCount > 0, !ensureEngineRunning() {
            onStreamEvent?(AppConstants.Audio.outputUnavailableMessage)
            startTimer()
            return
        }

        if status == .playing {
            if frameCount > 0 {
                startFileNode(file: file, from: targetFrame, frames: frameCount, generation: gen)
                if let fadeIn { fade(to: 1.0, duration: fadeIn) }
                startTimer()
            } else {
                handlePlaybackCompletion()
            }
        } else if frameCount > 0 {
            scheduleFileSegment(file, from: targetFrame, frames: frameCount, generation: gen)
        } else {
            finishedWhilePaused = status == .paused
        }
    }

    /// Primes the audio engine in a paused state at a specific timestamp without audible playback.
    /// Used for restoring playback session state across application restarts.
    public func preparePaused(at time: TimeInterval) {
        guard !isStreaming else { return }
        let clampedTime = max(0, min(time, fileDuration > 0 ? fileDuration : time))
        currentTrackTime = clampedTime

        playbackGeneration += 1
        let gen = playbackGeneration
        finishedWhilePaused = false
        crossfadeArmed = false
        cutCrossfade()
        stopFileNode(playerNode)

        if let file = audioFile {
            let targetFrame = rangeStartFrame + AVAudioFramePosition(clampedTime * sampleRate)
            let frameCount = AVAudioFrameCount(clamping: rangeEndFrame - targetFrame)
            startFrameOffset = targetFrame

            if frameCount > 0 {
                scheduleFileSegment(file, from: targetFrame, frames: frameCount, generation: gen)
            }
        }

        sourceMixer.outputVolume = 0
        status = .paused
        playbackTimer?.invalidate()
        playbackTimer = nil
        onTimeUpdate?(clampedTime)
        idleEngineIfQuiet()
    }

    private func handlePlaybackCompletion() {
        if status == .playing, let pending = pendingSeek, pending.generation == playbackGeneration {
            landPendingSeek(fadeIn: output.fadeLength(.seek))
            return
        }
        if followGaplessNext() { return }
        if crossfadeArmed {
            // The early end was already reported and nothing took over: just end quietly
            stopInternal(fade: false)
            return
        }
        if status == .playing {
            beginTrackTransition()
            stopInternal(fade: false)
            trackChangeStart = true
            onPlaybackFinished?()
            DispatchQueue.main.async { [weak self] in
                self?.endTrackTransition()
            }
        } else if status == .paused {
            // Track reached its end during the pause fade-out; advance when the user resumes
            finishedWhilePaused = true
        }
    }

    private func startTimer() {
        playbackTimer?.invalidate()
        var lastSampleTime: AVAudioFramePosition?
        var stalledTicks = 0
        var lastTick = Date()
        let timer = Timer(timeInterval: AppConstants.Audio.playbackTimerInterval, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let now = Date()
            defer { lastTick = now }
            // A network file filling its queue isn't stalled, and hasn't moved
            guard self.status == .playing, !self.remoteWaiting else { return }
            self.totalTimePlayed += now.timeIntervalSince(lastTick)
            let scheduledEnd = self.sampleRate > 0 ? Double(self.rangeEndFrame - self.rangeStartFrame) / self.sampleRate : self.fileDuration
            let endThreshold = max(self.fileDuration, scheduledEnd) + AppConstants.Audio.trackEndGraceSeconds
            if let raw = self.rawNodePlaybackTime(), max(self.fileDuration, scheduledEnd) > 0, raw >= endThreshold {
                self.handlePlaybackCompletion()
                return
            }
            let renderTime = self.playerNode.lastRenderTime
            let sampleTime: AVAudioFramePosition? = (renderTime?.isSampleTimeValid == true) ? renderTime?.sampleTime : nil
            if sampleTime == nil || sampleTime == lastSampleTime {
                stalledTicks += 1
                if stalledTicks >= AppConstants.Audio.stalledTickLimit {
                    stalledTicks = 0
                    self.recoverStalledOutput()
                    return
                }
            } else {
                lastSampleTime = sampleTime
                stalledTicks = 0
                self.stalledRecoveryAttempts = 0
            }
            let cur = self.currentTime
            self.currentTrackTime = cur
            self.onTimeUpdate?(cur)
            self.startCrossfadeIfDue(at: cur)
            self.startEndFadeIfDue(at: cur)
            self.queueGaplessNextIfDue(at: cur)
        }
        timer.tolerance = AppConstants.Audio.playbackTimerTolerance // lets macOS coalesce wakeups
        RunLoop.main.add(timer, forMode: .common)
        playbackTimer = timer
    }

    // MARK: - Gapless

    /// Near the end of a file, with crossfade off, the next local file is queued on the same node right behind it,
    /// so it follows without a gap. A type played from another file (MIDI, a converted one) loads the usual way.
    private func queueGaplessNextIfDue(at time: TimeInterval) {
        guard crossfadeDuration == 0, !output.blocksGapless, gaplessNext == nil, gaplessCheckedGeneration != playbackGeneration,
              let current = audioFile as? AVAudioFile, fileDuration - time <= AppConstants.Audio.gaplessLeadSeconds else { return }
        gaplessCheckedGeneration = playbackGeneration
        guard let url = gaplessNextURL?(), url.isFileURL else { return }
        let localURL = url.withoutPlaybackRange
        guard VideoTracks.audioOverride(for: localURL) == nil, !MIDIRenderer.isMIDI(localURL), !PluginConversion.needsConversion(localURL) else { return }
        let generation = playbackGeneration
        Task { @MainActor [weak self] in
            // The player may have moved on while a slow disk opened the file: then the next track loads the usual way
            guard let file = try? await Self.openFile(localURL), let self, generation == playbackGeneration, status == .playing,
                  gaplessNext == nil, crossfadeDuration == 0, !output.blocksGapless, gaplessNextURL?() == url,
                  file.processingFormat == current.processingFormat else { return }
            let (start, end) = Self.frames(of: url.playbackRange, total: file.length, rate: sampleRate)
            guard end > start else { return }
            gaplessNext = GaplessNext(url: url, file: file, start: start, end: end)
            readAhead(localURL)
            scheduleFileSegment(file, from: start, frames: AVAudioFrameCount(clamping: end - start), generation: generation)
        }
    }

    /// The current track ended and the node already plays the queued one: it becomes current without a stop, and the
    /// player moves on as usual (its load(url:) of that track keeps it playing). False: end the usual way.
    // shortcut: the next track is checked again only here, so a playlist edit in the last second plays a moment of the
    // queued track before the usual stop; check it on every timer tick if that is ever heard.
    private func followGaplessNext() -> Bool {
        guard let next = gaplessNext else { return false }
        gaplessNext = nil
        guard status == .playing, playerNode.isPlaying, !isLoadPending, gaplessNextURL?() == next.url else { return false }
        nodeTimeBase += Double(rangeEndFrame - startFrameOffset) / sampleRate
        audioFile = next.file
        rangeStartFrame = next.start
        rangeEndFrame = next.end
        startFrameOffset = next.start
        fileDuration = Double(next.end - next.start) / sampleRate
        currentTrackTime = 0
        gaplessAdoptedURL = next.url
        gaplessCheckedGeneration = -1 // the new track queues its own next
        beginTrackTransition()
        onPlaybackFinished?()
        DispatchQueue.main.async { [weak self] in self?.endTrackTransition() }
        return true
    }

    private func recoverStalledOutput() {
        let savedTime = currentTrackTime
        stalledRecoveryAttempts += 1
        // A dead output can hang every attempt in AVAudioPlayerNode.play() and keeps the Mac awake: pause until a wake or output change
        guard stalledRecoveryAttempts <= AppConstants.Audio.fastRecoveryAttemptLimit else {
            stalledRecoveryAttempts = 0
            preparePaused(at: savedTime)
            pausedByStalledOutput = true
            onStreamEvent?(AppConstants.Audio.outputUnavailableMessage)
            return
        }
        guard forceRestartEngine() else { return }
        restoreAfterOutputChange(at: savedTime)
    }
}
