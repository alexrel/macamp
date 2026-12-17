import Foundation
import AVFoundation
import AudioToolbox

extension AudioEngine {
    // MARK: - Output Device Selection & Routing
    @discardableResult
    public func setOutputDevice(deviceID: AudioDeviceID?) -> Bool {
        stalledRecoveryAttempts = 0
        let savedTime = currentTime
        guard let changed = applyOutputDevice(deviceID) else { return false }
        if changed { restoreAfterOutputChange(at: savedTime) }
        return true
    }

    /// Returns whether the HAL route changed, or nil if the requested route could not be applied.
    func applyOutputDevice(_ deviceID: AudioDeviceID?, force: Bool = false) -> Bool? {
        guard let audioUnit = engine.outputNode.audioUnit else { return nil }
        // "System Default" = the device macOS uses right now (device 0 would mean no output at all);
        // AudioDeviceManager calls this again when the macOS default changes
        var devID: AudioDeviceID = deviceID ?? AudioDeviceManager.systemDefaultOutputDeviceID()
        guard devID != 0 else { return nil }
        var currentID: AudioDeviceID = 0
        let deviceIDSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        var size = deviceIDSize
        let read = AudioUnitGetProperty(audioUnit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &currentID, &size)
        let changed = read != noErr || currentID != devID
        if force || changed {
            let err = AudioUnitSetProperty(audioUnit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &devID, deviceIDSize)
            guard err == noErr else {
                print("AudioEngine: AudioUnitSetProperty failed for device \(devID), status: \(err)")
                return nil
            }
        }
        currentOutputDeviceID = deviceID
        silenceIfTestRun()
        return changed
    }
}

extension AudioEngine {
    /// Output ▸ Configure ▸ Status, as DirectSound output v2.2.6 shows it: "Not active." when stopped, else the device,
    /// the formats and the position; always the time played since launch
    public var outputStatusText: String {
        func clock(_ seconds: TimeInterval) -> String {
            let ms = Int((max(0, seconds) * 1000).rounded())
            return String(format: "%d:%02d.%03d", ms / 60_000, ms / 1000 % 60, ms % 1000)
        }
        func describe(_ format: AVAudioFormat?) -> String {
            guard let format, format.sampleRate > 0 else { return "-" }
            return "\(Int(format.sampleRate)) Hz, \(format.channelCount) channel\(format.channelCount == 1 ? "" : "s")"
        }
        var lines: [String]
        if status == .stopped {
            lines = ["Not active."]
        } else {
            let source = isStreaming ? streamFormat : audioFile?.processingFormat
            lines = ["Device: \(AudioDeviceManager.shared.activeDevice?.name ?? "-")",
                     "Output format: \(describe(engine.outputNode.outputFormat(forBus: AudioNodeBus.main)))",
                     "Source format: \(describe(source))",
                     "State: \(status == .paused ? "paused" : "playing")",
                     "Position: \(clock(currentTime))"]
        }
        lines += ["", "Total time played: \(clock(totalTimePlayed))"]
        return lines.joined(separator: "\n")
    }
}
