import Foundation
import AVFoundation
import MacAmpObjC

extension AudioEngine {
    // MARK: - Fades

    var fadeOutDuration: TimeInterval {
        max(0, PersistenceManager.shared.state.audioFadeOutDurationMs) / 1000.0
    }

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

    // MARK: - Crossfade

    /// Near the end of a file, report it finished early so the next track starts under this one.
    func startCrossfadeIfDue(at time: TimeInterval) {
        guard crossfadeDuration > 0, !crossfadeArmed, !isCrossfading, audioFile != nil,
              fileDuration > crossfadeDuration * 2, // short tracks just play out
              fileDuration - time <= crossfadeDuration,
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
            MacAmpObjC.stop(spareNode)
            isCrossfading = false
        }
        spareNode.volume = 1
        playerNode.volume = trackGain
    }
}
