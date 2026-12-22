import Foundation
import AVFoundation
import MacAmpObjC

extension AudioEngine {
    // MARK: - Visualizer Tap

    public func reinstallMixerTap() {
        if isTapInstalled {
            MacAmpObjC.removeTap(on: visMixer, bus: AudioNodeBus.main)
            isTapInstalled = false
        }
        updateAnalysisTap()
        tapForAirPlay()
    }

    /// Installs the tap only while something is playing and the visualizer needs data: 0% CPU otherwise.
    func updateAnalysisTap() {
        let wanted = isAnalysisEnabled && status == .playing
        if wanted && !isTapInstalled {
            let tapFormat = visMixer.outputFormat(forBus: AudioNodeBus.main)
            guard tapFormat.sampleRate > 0 && tapFormat.channelCount > 0 else { return }
            let frame = visualizerFrame
            let analyzer = fftAnalyzer
            var silentWindows = 0 // tap thread only
            isTapInstalled = MacAmpObjC.installTap(on: visMixer, bus: AudioNodeBus.main, bufferSize: AppConstants.Audio.bufferSize) { [weak self] buffer, _ in
                guard let channels = buffer.floatChannelData else { return }
                let window = analyzer.windowSize
                VisualizerPCMFeed.add(buffer)
                let frameCount = Int(buffer.frameLength)
                let windows = max(1, min(VisualizerFrameBuffer.slotCount / 2, frameCount / window))
                let windowDuration = Double(window) / buffer.format.sampleRate
                for w in 0..<windows {
                    var hasSignal = false
                    let slot = frame.write { spectrum, waveform in
                        hasSignal = analyzer.analyze(channels: channels, channelCount: Int(buffer.format.channelCount),
                                                     startFrame: w * window, frameCount: min(window, frameCount - w * window),
                                                     spectrum: &spectrum, waveform: &waveform)
                    }
                    // Keep delivering ~2 s of silence so falling bars and peaks can finish,
                    // then skip main-thread wakeups entirely until the signal returns
                    silentWindows = hasSignal ? 0 : silentWindows + 1
                    if silentWindows > AppConstants.Audio.silentVisualizerWindowLimit { continue }
                    // Spread the windows over the buffer's duration so the display moves with the audio
                    DispatchQueue.main.asyncAfter(deadline: .now() + Double(w) * windowDuration) {
                        frame.publish(slot: slot)
                        guard let self else { return }
                        self.onVisualizerFrame?(frame)
                    }
                }
            }
        } else if !wanted && isTapInstalled {
            MacAmpObjC.removeTap(on: visMixer, bus: AudioNodeBus.main)
            isTapInstalled = false
            visualizerFrame.clear()
            // One final (zeroed) frame so the display empties instead of freezing
            onVisualizerFrame?(visualizerFrame)
        }
    }

    public var isAnalysisTapInstalled: Bool { isTapInstalled }
}
