import Foundation
import AVFoundation
import MacAmpObjC

extension AudioEngine {
    // MARK: - Fades

    /// Output ▸ Configure ▸ Fading / Other
    var output: OutputSettings { PersistenceManager.shared.state.output }

    /// Fade on pause/stop (0 = off, also for an AirPlay receiver: it falls silent at once, a fade would be heard later)
    var fadeOutDuration: TimeInterval { airPlay == nil ? output.fadeLength(.pauseStop) : 0 }

    /// Seconds of the current track that play (a CUE range, or up to the silence the remover cuts at the end)
    var playEnd: TimeInterval { sampleRate > 0 ? Double(rangeEndFrame - rangeStartFrame) / sampleRate : fileDuration }

    /// Current source gain used for fades (exposed for tests).
    public var fadeGain: Float { sourceMixer.outputVolume }

    /// Ramps the source gain (independent of the user's volume). A newer fade supersedes an older one,
    /// whose completion is then called with `false`.
    func fade(to target: Float, duration: TimeInterval, completion: ((Bool) -> Void)? = nil) {
        fadeTimer?.invalidate()
        fadeTimer = nil
        let superseded = fadeCompletion
        fadeCompletion = nil
        fadeToken += 1
        superseded?(false)

        guard duration > AppConstants.Audio.fadeInstantThreshold else {
            sourceMixer.outputVolume = target
            completion?(true)
            return
        }

        let token = fadeToken
        let start = sourceMixer.outputVolume
        let begin = Date()
        fadeEndsAt = begin.addingTimeInterval(duration)
        fadeCompletion = completion
        let timer = Timer(timeInterval: AppConstants.Audio.fadeTimerInterval, repeats: true) { [weak self] timer in
            guard let self, self.fadeToken == token else {
                timer.invalidate()
                return
            }
            let progress = min(1.0, Date().timeIntervalSince(begin) / duration)
            // Smoothstep: no slope discontinuity at either end, so no audible "corner"
            let eased = Float(progress * progress * (3 - 2 * progress))
            self.sourceMixer.outputVolume = start + (target - start) * eased
            if progress >= 1.0 {
                timer.invalidate()
                self.fadeTimer = nil
                let done = self.fadeCompletion
                self.fadeCompletion = nil
                done?(true)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        fadeTimer = timer
    }

    /// Short anti-click fade-in from silence when starting a source.
    func fadeInFromSilence() {
        sourceMixer.outputVolume = 0
        fade(to: 1.0, duration: AudioEngine.fadeInDuration)
    }

    func fadeOutAsync(duration: TimeInterval) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            fade(to: 0, duration: duration) { _ in continuation.resume() }
        }
    }

    /// Fade on end of song: the last moments of a track fade out (a crossfade into the next track does it instead)
    func startEndFadeIfDue(at time: TimeInterval) {
        let length = output.fadeLength(.endOfSong)
        guard length > 0, endFadeGeneration != playbackGeneration, !isCrossfading, playEnd > length * 2,
              playEnd - time <= length, crossfadeDuration == 0 || canCrossfadeIntoNext?() != true else { return }
        endFadeGeneration = playbackGeneration
        fade(to: 0, duration: playEnd - time)
    }

    /// ⌘Q: with "Don't abort fadeout when MacAmp is shutting down", the sound fades out (or a fade already running ends)
    /// before MacAmp quits. Returns how long to wait; the status stays as it is, so the session saves it as playing.
    public func fadeOutForQuit() -> TimeInterval {
        guard output.finishFadeOnQuit else { return 0 }
        if fadeTimer != nil { return max(0, fadeEndsAt.timeIntervalSinceNow) }
        guard status == .playing, fadeOutDuration > 0 else { return 0 }
        fade(to: 0, duration: fadeOutDuration)
        return fadeOutDuration
    }

    // MARK: - Silence remover

    /// Silent frames (every channel at or under `cutoffDb`) at the start and at the end of a file, each side looked
    /// for within `maxSeconds`; (0, 0) when the file is silent all through or can't be read
    nonisolated static func silentEdges(of url: URL, cutoffDb: Double, maxSeconds: TimeInterval) -> (lead: AVAudioFramePosition, trail: AVAudioFramePosition) {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0, (try? file.checkReadable()) != nil else { return (0, 0) }
        let format = file.processingFormat
        let window = min(file.length / 2, AVAudioFramePosition(maxSeconds * format.sampleRate))
        let threshold = Float(pow(10, cutoffDb / 20))
        /// Silent frames at the start of the window from `start`, or at its end
        func silentFrames(from start: AVAudioFramePosition, atEnd: Bool) -> AVAudioFramePosition? {
            file.framePosition = start
            guard window > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(window)),
                  (try? file.read(into: buffer, frameCount: AVAudioFrameCount(window))) != nil, let data = buffer.floatChannelData else { return nil }
            let channels = Int(format.channelCount), frames = Int(buffer.frameLength)
            var count = 0
            while count < frames, !(0..<channels).contains(where: { abs(data[$0][atEnd ? frames - 1 - count : count]) > threshold }) { count += 1 }
            return AVAudioFramePosition(count)
        }
        guard let lead = silentFrames(from: 0, atEnd: false), let trail = silentFrames(from: file.length - window, atEnd: true) else { return (0, 0) }
        return lead + trail < file.length ? (lead, trail) : (0, 0)
    }

    // MARK: - Crossfade

    /// Near the end of a file, report it finished early so the next track starts under this one.
    func startCrossfadeIfDue(at time: TimeInterval) {
        guard crossfadeDuration > 0, !crossfadeArmed, !isCrossfading, audioFile != nil,
              playEnd > crossfadeDuration * 2, // short tracks just play out
              playEnd - time <= crossfadeDuration,
              canCrossfadeIntoNext?() == true else { return }
        crossfadeArmed = true
        onPlaybackFinished?()
    }

    /// Equal-power ramp: new track in on `playerNode`, the old one out on `spareNode`, then the old one stops.
    func startCrossfadeRamp(over duration: TimeInterval) {
        crossfadeTimer?.invalidate()
        let outgoing = spareNode
        let incoming = playerNode
        let startOut = outgoing.volume
        let begin = Date()
        let length = max(AppConstants.Audio.crossfadeMinDuration, duration)
        let timer = Timer(timeInterval: AppConstants.Audio.crossfadeTimerInterval, repeats: true) { [weak self] timer in
            let progress = min(1.0, Date().timeIntervalSince(begin) / length)
            incoming.volume = Float(sin(progress * .pi / 2)) * (self?.trackGain ?? 1)
            outgoing.volume = startOut * Float(cos(progress * .pi / 2))
            if progress >= 1.0 {
                timer.invalidate()
                self?.cutCrossfade()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        crossfadeTimer = timer
    }

    /// Ends a crossfade now: the old track stops, the new one plays at its own level.
    func cutCrossfade() {
        crossfadeTimer?.invalidate()
        crossfadeTimer = nil
        if isCrossfading {
            stopFileNode(spareNode)
            isCrossfading = false
        }
        spareNode.volume = 1
        playerNode.volume = trackGain
    }
}
