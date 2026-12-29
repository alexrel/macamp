import Foundation
import AppKit
import AVFoundation
import MacAmpObjC
import OSLog

enum AudioNodeBus {
    static let main: AVAudioNodeBus = 0
    static let filePrimary: AVAudioNodeBus = 0
    static let stream: AVAudioNodeBus = 1
    static let fileCrossfade: AVAudioNodeBus = 2
}

/// Playback engine. Graph:
///
///     playerNode (files)  ─┐
///                          ├─ sourceMixer (fade gain + balance) ─ EQ ─ TimePitch ─ Reverb ─ visMixer ─ mainMixer (volume) ─ output
///     streamNode (radio)  ─┘                                                                └─ tap: spectrum / oscilloscope
///
/// Internet radio is decoded by `StreamDecoder` and played through the same graph, so EQ, DSP and the
/// visualizer work for streams too. Formats the decoder cannot handle (Ogg Vorbis, fMP4 or encrypted HLS) fall back to `AVPlayer`.
///
/// Main-thread confined, except for the mixer tap and the stream decoding queue.
public class AudioEngine {
    public static let shared = AudioEngine()
    static let log = Logger(category: "Audio")

    // AVFoundation Engine
    let engine = AVAudioEngine()
    /// File player for the current track. Crossfading swaps it with `spareNode`, which then plays the
    /// end of the previous track while it fades out.
    var playerNode = AVAudioPlayerNode()
    var spareNode = AVAudioPlayerNode()
    /// What the file players are connected with for local files; a network file changes it to its own (matchConnectionFormat)
    var localFileFormat: AVAudioFormat?
    /// Level of the track on `playerNode` (1 = as recorded); the user's volume stays on the main mixer
    var trackGain: Float = 1
    /// The file `trackGain` belongs to
    var gainPath: String?
    /// Asked for a file's level in dB before it plays (plug-ins answer it); nil or 0 = as recorded
    public var trackGainFor: ((URL) async -> Double)?
    /// Asks a plug-in for the stream of its `plugin://` entry; throws when it has none
    var resolveEntry: ((URL) async throws -> URL)?
    let streamNode = AVAudioPlayerNode()
    let sourceMixer = AVAudioMixerNode()
    let eqNode = AVAudioUnitEQ(numberOfBands: 10)
    let timePitchNode = AVAudioUnitTimePitch()
    let reverbNode = AVAudioUnitReverb()
    let visMixer = AVAudioMixerNode()

    // Analysis
    let fftAnalyzer = FFTAnalyzer(fftSize: Int(AppConstants.Audio.bufferSize))
    public let visualizerFrame = VisualizerFrameBuffer()

    // Playback state (local files, and network files read as they play)
    var audioFile: PlaybackSource?
    /// Network file feeds by player node: stopping a node ends its feed
    var remoteFeeds: [ObjectIdentifier: RemoteAudioFile.Feed] = [:]
    /// A network file's node waits for its feed to queue enough audio (start, seek, network running behind)
    var remoteWaiting = false
    var currentSecurityScopedURL: URL?
    var fileDuration: TimeInterval = 0
    var sampleRate: Double = AppConstants.Audio.defaultSampleRate
    var startFrameOffset: AVAudioFramePosition = 0
    /// CUE track inside the file: frames played are [rangeStartFrame, rangeEndFrame); the whole file otherwise.
    /// `fileDuration` and all times below are relative to the range start.
    var rangeStartFrame: AVAudioFramePosition = 0
    var rangeEndFrame: AVAudioFramePosition = 0
    var currentTrackTime: TimeInterval = 0
    /// Invalidates completion handlers of segments scheduled before a stop/seek/new track.
    var playbackGeneration: Int = 0
    /// Incremented on every load(); lets a superseded concurrent load bail out after its await.
    var loadGeneration: Int = 0
    var readAheadTask: Task<Void, Never>?
    /// The load() on its way, if any; `isLoadPending` is false once it's superseded or cancelled
    var pendingLoad: Int?
    var isLoadPending: Bool { pendingLoad == loadGeneration }
    /// The scheduled segment finished while a pause fade-out was in progress; resume must advance instead.
    var finishedWhilePaused = false
    private var playbackActivity: NSObjectProtocol?
    var activeLoads: Int = 0
    private var transitionCount: Int = 0
    var stalledRecoveryAttempts = 0
    /// Paused by recoverStalledOutput(); the next wake or output change plays on (exposed for tests).
    public internal(set) var pausedByStalledOutput = false

    /// True while a ProcessInfo user-initiated playback assertion is held (exposed for tests).
    public var isHoldingPlaybackActivity: Bool { playbackActivity != nil }

    public func beginTrackTransition() {
        transitionCount += 1
        updatePlaybackActivity()
    }

    public func endTrackTransition() {
        transitionCount = max(0, transitionCount - 1)
        updatePlaybackActivity()
        idleEngineIfQuiet()
    }

    func updatePlaybackActivity() {
        let shouldHold = status == .playing || activeLoads > 0 || transitionCount > 0
        if shouldHold {
            if playbackActivity == nil {
                playbackActivity = ProcessInfo.processInfo.beginActivity(
                    options: .userInitiated,
                    reason: AppConstants.Audio.playbackActivityReason
                )
            }
        } else if let playbackActivity {
            ProcessInfo.processInfo.endActivity(playbackActivity)
            self.playbackActivity = nil
        }
    }

    public internal(set) var status: PlayerStatus = .stopped {
        didSet {
            if oldValue != status {
                updatePlaybackActivity()
                updateAnalysisTap()
                if status == .paused { airPlay?.pause() } else { airPlay?.resume() }
                onStatusUpdate?(status)
            }
        }
    }
    public internal(set) var currentMetadata: TrackMetadata?

    // Callbacks
    public var onStatusUpdate: ((PlayerStatus) -> Void)?
    public var onTimeUpdate: ((TimeInterval) -> Void)?
    public var onSeek: ((TimeInterval) -> Void)?
    public var onVolumeUpdate: ((Double) -> Void)?
    public var onPlaybackFinished: (() -> Void)?
    
    /// Crossfade length in seconds (0 = off). The next track starts this long before the current one ends.
    public var crossfadeDuration: TimeInterval = 0
    /// Asked near a track's end: true when another file will follow (so ending early is safe).
    public var canCrossfadeIntoNext: (() -> Bool)?
    /// Early end reported; the next load overlaps instead of cutting the track.
    var crossfadeArmed = false
    var crossfadeTimer: Timer?
    /// True while the previous track is still audible under the new one (exposed for tests).
    public internal(set) var isCrossfading = false
    /// Asked near a track's end with crossfade off: the URL that plays next, or nil (gapless)
    public var gaplessNextURL: (() -> URL?)?
    /// The next file, queued on playerNode right behind the current one
    var gaplessNext: GaplessNext?
    /// The track the node moved on to at a gapless boundary; load(url:) of it keeps it playing
    var gaplessAdoptedURL: URL?
    /// load(url:) kept the adopted track playing; the play() after it has nothing to start
    var gaplessContinues = false
    var gaplessCheckedGeneration = -1
    /// Seconds the node played before the current track began (one node runs across gapless tracks)
    var nodeTimeBase: TimeInterval = 0
    /// Main thread, one per 1024-frame analysis window (~43 fps at 44.1 kHz); nothing while silent.
    /// Read the frame with `frame.read(spectrum:waveform:)`.
    public var onVisualizerFrame: ((VisualizerFrameBuffer) -> Void)?
    public var onMetadataUpdate: ((_ artist: String, _ title: String, _ bitrate: Int?, _ sampleRate: Int?, _ isSong: Bool) -> Void)?
    /// Short user-facing messages for buffering, reconnects and audio output errors.
    public var onStreamEvent: ((String) -> Void)?

    /// When false (visualizer off, windows hidden/minimized) the spectrum tap is removed entirely.
    public var isAnalysisEnabled: Bool = true {
        didSet { if oldValue != isAnalysisEnabled { updateAnalysisTap() } }
    }

    // Streaming state
    public internal(set) var icySession: RadioStreamSession?
    var streamURL: URL?
    /// AVPlayer fallback for formats StreamDecoder can't decode (no EQ/DSP/visualizer there).
    var streamPlayer: AVPlayer?
    public var isStreaming: Bool { streamURL != nil }
    /// True when the current stream is decoded in-engine (EQ/DSP/visualizer apply); false for the AVPlayer fallback.
    public var isStreamDecodedInEngine: Bool { isStreaming && streamPlayer == nil }
    var streamElapsed: TimeInterval = 0
    /// Bumped whenever the network session is replaced; drops deliveries from an old session.
    var streamSessionToken: Int = 0
    /// Bumped whenever streamNode is stopped; drops completion handlers of its old buffers.
    var streamNodeToken: Int = 0
    var streamFormat: AVAudioFormat?
    /// Seconds of decoded audio scheduled on streamNode and not yet played back.
    public internal(set) var streamBufferedSeconds: Double = 0
    var isStreamNodeStarted = false
    /// Paused/interrupted stream: the next play() opens a fresh connection (live radio can't resume).
    var streamNeedsRestart = false
    var reconnectAttempts = 0
    var reconnectWorkItem: DispatchWorkItem?
    public static let streamPrebufferSeconds: Double = 0.75
    public static let maxReconnectAttempts = 3
    public static var reconnectDelay: TimeInterval = 2.0

    // Fades
    var fadeTimer: Timer?
    var fadeToken: Int = 0
    var fadeCompletion: ((Bool) -> Void)?
    static let fadeInDuration: TimeInterval = 0.03
    /// When the running fade reaches its target (a quit waits for it)
    var fadeEndsAt = Date.distantPast
    /// The next play() follows a track change (the last one ended, or a new one was loaded while playing): no "first start" fade
    var trackChangeStart = false
    /// A seek waiting for its fade-out: where it lands, in the playback generation it belongs to
    var pendingSeek: (time: TimeInterval, generation: Int, id: Int)?
    var seekCount = 0
    /// Playback generation whose end-of-song fade has started
    var endFadeGeneration = -1
    /// Leading silence the silence remover skips in the current track
    var silenceLead: TimeInterval = 0
    /// Output ▸ Configure ▸ Status: seconds heard since launch
    public internal(set) var totalTimePlayed: TimeInterval = 0

    // Progress tracking timer
    var playbackTimer: Timer?
    var isTapInstalled: Bool = false
    /// Carries the sound while an AirPlay receiver is connected (AirPlayRoute)
    var airPlay: AirPlayStream?
    public internal(set) var currentOutputDeviceID: AudioDeviceID? = nil
    /// The HAL output unit (exposed for tests).
    public var engineOutputUnit: AudioUnit? { engine.outputNode.audioUnit }

    private init() {
        setupGraph()
        setupEQ()
        setupDSP()
        setupNotifications()

        // Restore custom output device if saved in persistence
        if let savedUID = PersistenceManager.shared.state.selectedAudioOutputDeviceUID,
           let found = AudioDeviceManager.shared.availableDevices.first(where: { $0.uid == savedUID }) {
            setOutputDevice(deviceID: found.id)
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        currentSecurityScopedURL?.stopAccessingSecurityScopedResource()
    }

    private func setupNotifications() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleEngineConfigurationChange(_:)),
            name: .AVAudioEngineConfigurationChange,
            object: engine
        )
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceCenter.addObserver(
            self,
            selector: #selector(handleSystemOrDisplayWake(_:)),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        workspaceCenter.addObserver(
            self,
            selector: #selector(handleSystemOrDisplayWake(_:)),
            name: NSWorkspace.screensDidWakeNotification,
            object: nil
        )
    }

    @objc private func handleEngineConfigurationChange(_ notification: Notification) {
        // AVFoundation stops the engine and posts this from its own internal queue.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.engine.isRunning else { return }
            self.stalledRecoveryAttempts = 0
            let savedTime = self.currentTrackTime
            let devices = AudioDeviceManager.shared
            devices.refreshDevices()
            _ = self.applyOutputDevice(devices.activeOutputDeviceID())
            if self.pausedByStalledOutput {
                self.resumeAfterStalledOutput()
                return
            }
            if self.status == .playing {
                guard self.ensureEngineRunning() else { return }
            }
            self.restoreAfterOutputChange(at: savedTime)
        }
    }

    @objc private func handleSystemOrDisplayWake(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.pausedByStalledOutput {
                self.resumeAfterStalledOutput()
                return
            }
            guard self.status == .playing else { return }
            self.stalledRecoveryAttempts = 0
            let nodeStopped = (!self.isStreaming && !self.remoteWaiting && !self.playerNode.isPlaying)
                || (self.isStreamDecodedInEngine && self.isStreamNodeStarted && !self.streamNode.isPlaying)
            guard !self.engine.isRunning || nodeStopped else { return }
            let savedTime = self.currentTrackTime
            guard self.forceRestartEngine() else { return }
            self.restoreAfterOutputChange(at: savedTime)
        }
    }

    /// Plays on after recoverStalledOutput() paused; stays armed while the output is still unavailable.
    private func resumeAfterStalledOutput() {
        play()
        if status != .playing { pausedByStalledOutput = true }
    }

    func restoreAfterOutputChange(at savedTime: TimeInterval) {
        reinstallMixerTap()
        if status == .playing {
            resumeAfterRouteChange(at: savedTime)
        } else if status == .paused, audioFile != nil {
            preparePaused(at: savedTime)
        }
    }

    /// The engine drops scheduled buffers on a route change; restart whatever was playing.
    private func resumeAfterRouteChange(at savedTime: TimeInterval) {
        if isStreaming {
            if let sp = streamPlayer {
                sp.play()
            } else {
                resetStreamNode()
                startStreamSession()
            }
            startStreamTimer()
        } else if audioFile != nil {
            // seek() reschedules from savedTime and restarts the node because status is .playing
            seek(to: savedTime, fading: false)
        }
    }


    private func setupGraph() {
        engine.attach(playerNode)
        engine.attach(spareNode)
        engine.attach(streamNode)
        engine.attach(sourceMixer)
        engine.attach(eqNode)
        engine.attach(timePitchNode)
        engine.attach(reverbNode)
        engine.attach(visMixer)
        visMixer.outputVolume = 1.0

        engine.connect(playerNode, to: sourceMixer, fromBus: AudioNodeBus.main, toBus: AudioNodeBus.filePrimary, format: nil)
        engine.connect(spareNode, to: sourceMixer, fromBus: AudioNodeBus.main, toBus: AudioNodeBus.fileCrossfade, format: nil)
        localFileFormat = playerNode.outputFormat(forBus: AudioNodeBus.main)
        // streamNode is connected to bus 1 once the stream's decoded format is known
        engine.connect(sourceMixer, to: eqNode, format: nil)
        // EQ -> [TimePitch] -> [Reverb] -> visMixer -> mainMixer: DSP nodes are wired in only while active (see rewireDSPChain)
        engine.connect(eqNode, to: visMixer, format: nil)
        engine.connect(visMixer, to: engine.mainMixerNode, format: nil)

        // Started on first play, paused again when idle: a running engine renders silence through
        // EQ/TimePitch/Reverb non-stop (~5% CPU on Apple Silicon) even with nothing playing.
        engine.prepare()
    }
    
    /// The file's real bitrate in kbps (MP3 320, FLAC ~900, CD / WAV 1411), as Core Audio reports it; else size / length
    nonisolated static func fileBitrate(_ url: URL, duration: TimeInterval) -> Int {
        var fileID: AudioFileID?
        if AudioFileOpenURL(url as CFURL, .readPermission, 0, &fileID) == noErr, let fileID {
            defer { AudioFileClose(fileID) }
            var rate: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioFileGetProperty(fileID, kAudioFilePropertyBitRate, &size, &rate) == noErr, rate > 0 { return Int(rate / 1000) }
        }
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return duration > 0 && bytes > 0 ? Int(Double(bytes) * 8 / duration / 1000) : 0
    }

    /// Test runs (./build.sh test sets MACAMP_TEST_HOME) play into a muted output unit: volume, fades and the
    /// visualizer tap work as usual before it, but nothing reaches the speakers.
    static let isTestRun = ProcessInfo.processInfo.environment["MACAMP_TEST_HOME"] != nil

    /// Mutes the output unit in test runs and while an AirPlay receiver plays the sound; again after every start and
    /// device change, which can reset it
    func muteOutputIfNeeded() {
        guard AudioEngine.isTestRun || airPlay != nil, let unit = engine.outputNode.audioUnit else { return }
        AudioUnitSetParameter(unit, kHALOutputParam_Volume, kAudioUnitScope_Global, 0, 0, 0)
    }

    private func startEngineOnce() -> Bool {
        MacAmpObjC.start(engine)
    }

    @discardableResult
    func forceRestartEngine() -> Bool {
        if isTapInstalled {
            MacAmpObjC.removeTap(on: visMixer, bus: AudioNodeBus.main)
            isTapInstalled = false
        }
        if airPlay != nil { MacAmpObjC.removeTap(on: engine.mainMixerNode, bus: AudioNodeBus.main) }
        MacAmpObjC.stop(engine)
        let devices = AudioDeviceManager.shared
        devices.refreshDevices()
        _ = applyOutputDevice(devices.activeOutputDeviceID(), force: true)
        MacAmpObjC.prepare(engine)
        if startEngineOnce() {
            muteOutputIfNeeded()
            updateAnalysisTap()
            tapForAirPlay()
            return true
        }
        // Sample rate or channel layout may have changed while sleeping; reset the graph state and retry once.
        MacAmpObjC.reset(engine)
        _ = applyOutputDevice(devices.activeOutputDeviceID(), force: true)
        MacAmpObjC.prepare(engine)
        if startEngineOnce() {
            muteOutputIfNeeded()
            updateAnalysisTap()
            tapForAirPlay()
            return true
        }
        Self.log.error("The audio engine did not restart")
        return false
    }

    @discardableResult
    func ensureEngineRunning() -> Bool {
        muteOutputIfNeeded()
        if engine.isRunning { return true }
        if startEngineOnce() {
            muteOutputIfNeeded()
            return true
        }
        return forceRestartEngine()
    }
    
    /// Pauses the audio I/O while nothing is audible, so a paused/stopped player uses 0% CPU.
    func idleEngineIfQuiet() {
        guard status != .playing, activeLoads == 0, transitionCount == 0, engine.isRunning else { return }
        MacAmpObjC.pause(engine)
    }
    
    public var isEngineRunning: Bool { engine.isRunning }


    /// DSP "Enable" switch from Preferences
    var isDspEnabled = false
    /// Preferences' pitch (cents) and speed; timePitchNode has what applies now (`updateDSPBypass`)
    var dspPitch: Float = 0
    var dspRate: Float = 1
    /// A plug-in's speed (`player.speed`) in place of Preferences', with their effects on or off; nil: none asked
    var pluginRate: Float?
    /// The speed files play at changed
    var onRateChange: ((Double) -> Void)?
    
    /// DSP nodes currently wired into the graph
    var wiredTimePitch = false
    var wiredReverb = false
    /// A DSP/Effect plug-in's unit (`audio.process`): in the chain after the built-in effects while one is subscribed
    var pluginDSP: AVAudioUnit?
    var wiredPluginDSP: AVAudioUnit?
}
