import Foundation
import AVFoundation
import MacAmpObjC

extension AudioEngine {
    func setupEQ() {
        let freqs = AppConstants.Equalizer.bandFrequencies
        for (i, freq) in freqs.enumerated() {
            let band = eqNode.bands[i]
            band.frequency = Float(freq)
            band.filterType = .parametric
            band.bandwidth = 1.0
            band.gain = 0.0
            band.bypass = false
        }
        eqNode.globalGain = 0.0
        eqNode.bypass = false
    }

    func setupDSP() {
        timePitchNode.pitch = 0.0
        timePitchNode.rate = 1.0
        reverbNode.loadFactoryPreset(.mediumRoom)
        reverbNode.wetDryMix = 0.0
        updateDSPBypass()
    }

    /// TimePitch and Reverb are only in the signal path when enabled and actually doing something.
    /// A bypassed AVAudioUnitReverb still costs ~2% CPU on an M1, so inactive nodes are unplugged entirely.
    private func updateDSPBypass() {
        let rate = pluginRate ?? (isDspEnabled ? dspRate : 1)
        let rateChanged = rate != timePitchNode.rate
        timePitchNode.rate = rate
        timePitchNode.pitch = isDspEnabled ? dspPitch : 0
        defer { if rateChanged { onRateChange?(Double(rate)) } }
        let neutralTimePitch = abs(timePitchNode.pitch) < AppConstants.Audio.dspNeutralPitchCents
            && abs(timePitchNode.rate - 1.0) < AppConstants.Audio.dspNeutralTolerance
        timePitchNode.bypass = neutralTimePitch
        reverbNode.bypass = !isDspEnabled || reverbNode.wetDryMix <= AppConstants.Audio.dspNeutralTolerance
        rewireDSPChain(timePitch: !timePitchNode.bypass, reverb: !reverbNode.bypass)
    }
    
    private func rewireDSPChain(timePitch: Bool, reverb: Bool) {
        guard timePitch != wiredTimePitch || reverb != wiredReverb || pluginDSP !== wiredPluginDSP else { return }
        let wasRunning = engine.isRunning
        let resumeAt = status == .playing && !isStreaming && audioFile != nil ? currentTime : nil
        if wasRunning { MacAmpObjC.pause(engine) }
        MacAmpObjC.disconnectOutput(in: engine, node: eqNode)
        MacAmpObjC.disconnectOutput(in: engine, node: timePitchNode)
        MacAmpObjC.disconnectOutput(in: engine, node: reverbNode)
        if let wiredPluginDSP { MacAmpObjC.disconnectOutput(in: engine, node: wiredPluginDSP) }
        if let old = wiredPluginDSP, old !== pluginDSP { engine.detach(old) }
        var chain: [AVAudioNode] = [eqNode]
        if timePitch { chain.append(timePitchNode) }
        if reverb { chain.append(reverbNode) }
        if let pluginDSP { chain.append(pluginDSP) }
        chain.append(visMixer)
        for i in 0..<(chain.count - 1) {
            _ = MacAmpObjC.connect(in: engine, from: chain[i], to: chain[i + 1], fromBus: AudioNodeBus.main, toBus: AudioNodeBus.main, format: nil)
        }
        wiredTimePitch = timePitch
        wiredReverb = reverb
        wiredPluginDSP = pluginDSP
        if wasRunning { ensureEngineRunning() }
        // Reconnecting drops what the players had scheduled and leaves them silent: the sound died after the buffered
        // second though the time kept running (Pitch shift moved off 0 while playing). A file is scheduled again from
        // where it was; a station's node starts over and plays again once the next 0.75 s have come in.
        if let resumeAt { seek(to: resumeAt, fading: false) }
        if isStreamDecodedInEngine && status == .playing { resetStreamNode() }
    }
    
    /// Applies persisted DSP settings (called once at startup).
    public func applyDSP(enabled: Bool, pitchSemitones: Double, rate: Double, reverbMix: Double, reverbPreset: Int) {
        setReverbPreset(index: reverbPreset)
        dspPitch = Float(pitchSemitones * AppConstants.Audio.centsPerSemitone)
        dspRate = Self.clampedRate(rate)
        reverbNode.wetDryMix = Float(max(AppConstants.Audio.dspReverbMixRange.lowerBound, min(AppConstants.Audio.dspReverbMixRange.upperBound, reverbMix)))
        isDspEnabled = enabled
        updateDSPBypass()
    }

    // MARK: - DSP/Effect plug-in (audio.process)

    /// A DSP/Effect plug-in asked for the sound: its unit joins the chain, rings are made in `folder`, and `ready` gets
    /// each one (`audio_ready` fields) on the main thread: when the engine starts it and again if the format changes
    func attachPluginDSP(folder: URL, ready: @escaping ([String: Any]) -> Void) {
        MacAmpDSPUnit.register()
        AVAudioUnit.instantiate(with: MacAmpDSPUnit.componentDescription, options: []) { [weak self] unit, _ in
            DispatchQueue.main.async {
                guard let self, let unit, let dsp = unit.auAudioUnit as? MacAmpDSPUnit else { return }
                dsp.ringFolder = folder
                dsp.ringReady = { path, rate, channels, frames, latency in
                    let ring: [String: Any] = ["path": path, "rate": rate, "channels": Int(channels), "format": "f32",
                                               "frames": Int(frames), "latency": Int(latency)]
                    DispatchQueue.main.async { ready(ring) }
                }
                self.engine.attach(unit)
                self.pluginDSP = unit
                self.rewireDSPChain(timePitch: self.wiredTimePitch, reverb: self.wiredReverb)
            }
        }
    }

    /// The plug-in unsubscribed, quit or crashed: the chain goes back to the built-in effects
    func detachPluginDSP() {
        guard pluginDSP != nil else { return }
        pluginDSP = nil
        rewireDSPChain(timePitch: wiredTimePitch, reverb: wiredReverb)
    }

    /// A seek: what the plug-in still holds of the old position isn't played
    func flushPluginDSP() { (pluginDSP?.auAudioUnit as? MacAmpDSPUnit)?.flush() }

    var pluginDSPUnit: MacAmpDSPUnit? { pluginDSP?.auAudioUnit as? MacAmpDSPUnit }

    // MARK: - Volume / Balance
    public var volume: Double {
        AirPlayRoute.shared.volume ?? Double(engine.mainMixerNode.outputVolume)
    }

    public func setVolume(_ volume: Double) {
        let v = Float(max(0.0, min(1.0, volume)))
        // An AirPlay receiver's own volume changes at once; the engine's would only be heard with the sound queued now
        AirPlayRoute.shared.setVolume(Double(v))
        let gain = AirPlayRoute.shared.volume == nil ? v : 1
        engine.mainMixerNode.outputVolume = gain
        streamPlayer?.volume = gain
        onVolumeUpdate?(Double(v))
    }

    /// Sets the level of the loaded file in dB; a running crossfade picks it up on its next step.
    public func setTrackGain(_ decibels: Double, forPath path: String) {
        guard path == gainPath else { return }
        trackGain = Self.gainFactor(decibels)
        if !isCrossfading { playerNode.volume = trackGain }
    }

    /// A player node's volume above 1 boosts: quiet recordings come up. Keeping clear of clipping is the plug-in's
    /// call (it knows the peaks); MacAmp only caps the boost so a faulty answer can't blast the speakers.
    static func gainFactor(_ decibels: Double) -> Float {
        decibels.isFinite ? Float(pow(10, min(AppConstants.Audio.trackGainBoostLimit, decibels) / 20)) : 1
    }

    /// Balance is applied on sourceMixer: AVAudioMixing.pan has no effect on mainMixerNode,
    /// whose output goes to the output node rather than into a mixer.
    public func setBalance(_ balance: Double) {
        sourceMixer.pan = Float(max(-1.0, min(1.0, balance)))
    }

    public var balance: Double {
        Double(sourceMixer.pan)
    }

    // MARK: - Equalizer
    public func setEqEnabled(_ enabled: Bool) {
        eqNode.bypass = !enabled
    }

    public func setPreamp(gainDb: Float) {
        eqNode.globalGain = gainDb
    }

    public func setEQBand(index: Int, gainDb: Float) {
        guard index >= 0, index < eqNode.bands.count else { return }
        eqNode.bands[index].gain = gainDb
    }

    // MARK: - DSP Effects (Pitch, Rate, Reverb)
    public func setDspEnabled(_ enabled: Bool) {
        isDspEnabled = enabled
        updateDSPBypass()
    }

    public func setPitchSemitones(_ semitones: Double) {
        dspPitch = Float(semitones * AppConstants.Audio.centsPerSemitone)
        updateDSPBypass()
    }

    public func setPlaybackRate(_ rate: Double) {
        dspRate = Self.clampedRate(rate)
        updateDSPBypass()
    }

    /// `player.speed`: nil gives the speed back to Preferences
    func setPluginRate(_ rate: Double?) {
        pluginRate = rate.map(Self.clampedRate)
        updateDSPBypass()
    }

    /// The speed files play at now
    var effectiveRate: Double { Double(timePitchNode.rate) }

    private static func clampedRate(_ rate: Double) -> Float {
        Float(max(AppConstants.Audio.dspRateRange.lowerBound, min(AppConstants.Audio.dspRateRange.upperBound, rate)))
    }

    public func setReverbMix(_ percent: Double) {
        let mix = Float(max(AppConstants.Audio.dspReverbMixRange.lowerBound, min(AppConstants.Audio.dspReverbMixRange.upperBound, percent)))
        reverbNode.wetDryMix = mix
        updateDSPBypass()
    }
    
    public func setReverbPreset(index: Int) {
        let presets: [AVAudioUnitReverbPreset] = [
            .smallRoom,
            .mediumRoom,
            .largeRoom,
            .mediumHall,
            .largeHall,
            .plate,
            .cathedral
        ]
        if index >= 0 && index < presets.count {
            reverbNode.loadFactoryPreset(presets[index])
        }
    }

    public func resetDSP() {
        setPitchSemitones(0)
        setPlaybackRate(1.0)
        setReverbMix(0)
        setReverbPreset(index: AppConstants.Audio.defaultReverbPresetIndex)
        setDspEnabled(false)
    }

    public var currentPitchSemitones: Double {
        Double(dspPitch / Float(AppConstants.Audio.centsPerSemitone))
    }
    public var currentPlaybackRate: Double {
        Double(dspRate)
    }
    public var currentReverbMix: Double {
        Double(reverbNode.wetDryMix)
    }
    public var isDspTimePitchBypassed: Bool {
        timePitchNode.bypass
    }
}
