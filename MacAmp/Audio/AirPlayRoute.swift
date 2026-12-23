import AppKit
import AVFoundation
import AVKit

/// AirPlay for MacAmp alone; the rest of the Mac's sound stays where it is. macOS's own list connects a receiver to the
/// routing context of a player of ours, and AudioEngine's sound goes there through AirPlayStream. The receiver asks the
/// app that owns such a context for the song, so it shows what Now Playing shows.
///
/// Reading the context and giving it to a renderer is private API. Every call is checked first, and where one is missing
/// AirPlay isn't offered.
public final class AirPlayRoute: NSObject, AVRoutePickerViewDelegate {
    public static let shared = AirPlayRoute()

    private static let outputContext = NSSelectorFromString("outputContext")
    private static let setOutputContext = NSSelectorFromString("setOutputContext:")
    private static let outputDevices = NSSelectorFromString("outputDevices")
    private static let devicesDidChange = Notification.Name("AVOutputContextOutputDevicesDidChangeNotification")
    private static let volumeNotifications = [Notification.Name("AVOutputContextVolumeDidChangeNotification"),
                                              Notification.Name("AVOutputContextCanSetVolumeDidChangeNotification")]
    private static let canSetVolume = NSSelectorFromString("canSetVolume")
    private static let getVolume = NSSelectorFromString("volume")
    private static let setVolumeSelector = NSSelectorFromString("setVolume:")
    /// The list opens from an invisible button of this size
    private static let anchorSize = NSSize(width: 16, height: 16)

    public static let isAvailable: Bool = {
        guard let contextClass = NSClassFromString("AVOutputContext") else { return false }
        return AVPlayer.instancesRespond(to: outputContext) && AVPlayer.instancesRespond(to: setOutputContext)
            && AVSampleBufferAudioRenderer.instancesRespond(to: setOutputContext) && contextClass.instancesRespond(to: outputDevices)
    }()

    /// Owns the connection and plays nothing: the receiver stays connected as long as this lives
    private var player: AVPlayer?
    private(set) var context: NSObject?
    private var picker: AVRoutePickerView?
    private var anchor: NSWindow?

    /// The connected receiver's name, nil while MacAmp plays through the Mac
    public private(set) var receiver: String?
    /// The receiver's own volume, 0...1, as its remote shows it; nil without a receiver or where it can't be set
    var volume: Double?

    /// macOS's list of receivers, pointing at `point` on the screen (the mouse: the button just clicked)
    @MainActor public func showReceivers(at point: NSPoint = NSEvent.mouseLocation) {
        guard let picker = makePicker() else { return }
        anchor?.setFrameOrigin(NSPoint(x: point.x - Self.anchorSize.width / 2, y: point.y))
        anchor?.orderFrontRegardless()
        _ = picker.accessibilityPerformPress()
    }

    /// The same list until `disconnect`: a new one gives the player a new context, and `context` would never hear of a
    /// receiver ticked there (#35)
    @MainActor func makePicker() -> AVRoutePickerView? {
        if let picker { return picker }
        guard Self.isAvailable else { return nil }
        let picker = AVRoutePickerView(frame: NSRect(origin: .zero, size: Self.anchorSize))
        picker.alphaValue = 0
        picker.delegate = self
        let player = AVPlayer()
        picker.player = player // creates the context
        guard let context = player.perform(Self.outputContext)?.takeUnretainedValue() as? NSObject else { return nil }
        NotificationCenter.default.addObserver(self, selector: #selector(devicesChanged), name: Self.devicesDidChange, object: context)
        for name in Self.volumeNotifications {
            NotificationCenter.default.addObserver(self, selector: #selector(volumeChanged), name: name, object: context)
        }
        let window = NSWindow(contentRect: picker.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.level = .popUpMenu
        window.contentView?.addSubview(picker)
        self.player = player
        self.context = context
        self.picker = picker
        anchor = window
        return picker
    }

    /// Another output was chosen in MacAmp: let the receiver go
    @MainActor func disconnect() {
        guard let context else { return }
        for name in [Self.devicesDidChange] + Self.volumeNotifications {
            NotificationCenter.default.removeObserver(self, name: name, object: context)
        }
        anchor?.orderOut(nil)
        anchor = nil
        picker = nil
        player = nil
        self.context = nil
        setReceiver(nil)
    }

    /// Plays `target` (a renderer or a player) through the receiver
    func route(_ target: NSObject) {
        guard let context, target.responds(to: Self.setOutputContext) else { return }
        target.perform(Self.setOutputContext, with: context)
    }

    /// On any thread
    @objc private func devicesChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let context = self.context else { return }
            let devices = context.perform(Self.outputDevices)?.takeUnretainedValue() as? [NSObject] ?? []
            self.follow(devices.first.map { $0.responds(to: NSSelectorFromString("name")) ? $0.value(forKey: "name") as? String ?? "AirPlay" : "AirPlay" })
        }
    }

    /// The receiver's remote, Control Center or MacAmp's own slider moved it. On any thread
    @objc private func volumeChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.receiver != nil else { return }
            self.volume = self.readVolume()
            PlayerCoordinator.shared.followReceiverVolume()
        }
    }

    private func readVolume() -> Double? {
        guard let context, [Self.canSetVolume, Self.getVolume, Self.setVolumeSelector].allSatisfy(context.responds(to:)),
              context.value(forKey: "canSetVolume") as? Bool == true else { return nil }
        return (context.value(forKey: "volume") as? Double)?.clamped(to: 0...1)
    }

    /// Only while `volume` isn't nil
    func setVolume(_ value: Double) {
        guard volume != nil, volume != value else { return }
        volume = value
        guard let context else { return }
        typealias SetVolume = @convention(c) (NSObject, Selector, Float) -> Void
        unsafeBitCast(context.method(for: Self.setVolumeSelector), to: SetVolume.self)(context, Self.setVolumeSelector, Float(value))
    }

    /// The receiver macOS reports. One gone by itself (switched off, no Wi-Fi) pauses, or the song would go on from the
    /// Mac's speakers; one let go in macOS's list, open then, plays on there
    @MainActor func follow(_ name: String?) {
        let isLost = receiver != nil && name == nil && anchor?.isVisible != true
        if isLost, AudioEngine.shared.status == .playing { PlayerCoordinator.shared.handlePause() }
        setReceiver(name)
        if isLost { PlayerCoordinator.shared.mainView?.marquee.showTemporaryMessage(AppConstants.Marquee.receiverLostMessage, duration: AppConstants.Marquee.noticeDuration) }
    }

    @MainActor func setReceiver(_ name: String?) {
        guard receiver != name else { return }
        receiver = name
        volume = name == nil ? nil : readVolume()
        AudioEngine.shared.updateAirPlay()
        PlayerCoordinator.shared.followReceiverVolume()
        AudioDeviceManager.shared.updateActiveDevice()
        MainMenuManager.shared.updateStates()
        MediaKeyController.shared.updateNowPlayingInfo()
    }

    public func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
        guard routePickerView.window === anchor else { return }
        anchor?.orderOut(nil)
    }
}

/// The engine's sound on its way to a receiver, a little ahead of what is heard. Buffers come from a tap at the speed they
/// are played; the receiver starts once `lead` seconds are queued. Then only Pause stops it: a TV stopped to empty the queue
/// kept a piece of the old sound and played it before the new one.
final class AirPlayStream: @unchecked Sendable {
    /// Queued before the receiver starts. A TV played 0.25 s without running out; the rest is for a busy Wi-Fi
    static let lead: TimeInterval = 1
    /// A TV starts this long after it is told to, and the queue grows meanwhile
    static let startDelay: TimeInterval = 0.6
    /// After a flush macOS holds a playing receiver for 2 s (its log: maxWaitSecs), and sound due earlier is never heard
    static let restartLead: TimeInterval = 2.2
    /// Less than this in the queue is too late to send: the sound goes on after `restartLead`
    static let minimum: TimeInterval = 0.2
    /// The Mac's and the receiver's clocks differ: beyond this over the usual queue a buffer is dropped
    static let slack: TimeInterval = 1
    /// The engine renders this far before the time stamped on its buffers
    static let renderAhead: TimeInterval = 0.03
    private static let channels = 2

    let renderer = AVSampleBufferAudioRenderer()
    /// New sound is on its way, heard after this many seconds (on a queue of the stream's)
    var onStart: ((TimeInterval) -> Void)?
    private let clock = AVSampleBufferRenderSynchronizer()
    /// Everything below is used only here
    private let queue = DispatchQueue(label: "MacAmp.AirPlayStream")
    private var end: CMTime? // of the queued sound
    private var format: CMAudioFormatDescription?
    private var flushedAt: TimeInterval = 0 // host clock
    private var isPaused = false
    private var isHeld = true // until there is a lead
    private var flushObserver: NSObjectProtocol?

    init() {
        clock.addRenderer(renderer)
        clock.delaysRateChangeUntilHasSufficientMediaData = false // `lead` is what counts here
        // macOS empties the queue when a receiver connects; times counted from before that would be late, and silent
        flushObserver = NotificationCenter.default.addObserver(forName: .AVSampleBufferAudioRendererWasFlushedAutomatically, object: renderer, queue: nil) { [weak self] _ in
            self?.queue.async {
                self?.hold()
                self?.end = nil
            }
        }
    }

    deinit {
        if let flushObserver { NotificationCenter.default.removeObserver(flushObserver) }
        clock.rate = 0
        renderer.flush()
    }

    func pause() {
        queue.async { [self] in
            isPaused = true
            hold()
        }
    }

    func resume() {
        queue.async { [self] in
            isPaused = false
            startIfReady()
        }
    }

    /// Stop, a seek, another track: what is queued isn't heard. After the engine's source stopped, so nothing of it follows
    func flush() {
        let now = AVAudioTime.seconds(forHostTime: mach_absolute_time())
        queue.async { [self] in
            flushedAt = now + Self.renderAhead
            renderer.flush()
            end = nil
        }
    }

    func add(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) {
        let host = time.isHostTimeValid ? AVAudioTime.seconds(forHostTime: time.hostTime) : .infinity
        queue.async { [self] in
            let rate = buffer.format.sampleRate
            let skip = Self.framesToSkip(host: host, flushedAt: flushedAt, rate: rate, count: Int(buffer.frameLength))
            let now = clock.currentTime().seconds
            guard skip < Int(buffer.frameLength), let start = Self.start(after: end?.seconds, now: now, isHeld: isHeld) else { return }
            if !isHeld, start != end?.seconds { onStart?(start - now) }
            // Right behind the queued sound, to the sample
            let time = end.flatMap { $0.seconds == start ? $0 : nil } ?? CMTime(seconds: start, preferredTimescale: CMTimeScale(rate))
            guard let sample = sampleBuffer(buffer, from: skip, at: time) else { return }
            renderer.enqueue(sample)
            end = time + CMTime(value: CMTimeValue(Int(buffer.frameLength) - skip), timescale: CMTimeScale(rate))
            startIfReady()
        }
    }

    private func hold() {
        isHeld = true
        clock.rate = 0
    }

    private func startIfReady() {
        guard isHeld, !isPaused, queuedNow >= Self.lead else { return }
        isHeld = false
        clock.rate = 1
        onStart?(Self.startDelay)
    }

    private var queuedNow: TimeInterval { end.map { max(0, $0.seconds - clock.currentTime().seconds) } ?? 0 }

    /// Seconds sent and not heard yet
    var queued: TimeInterval { queue.sync { queuedNow } }
    var isRunning: Bool { queue.sync { !isHeld } }

    /// When the next buffer plays: behind the queued sound; with none, or too little, after a lead (at once while the
    /// receiver is held, it waits for the lead then); nil (not at all) if too much is queued
    static func start(after end: TimeInterval?, now: TimeInterval, isHeld: Bool) -> TimeInterval? {
        if isHeld { return max(end ?? now, now) }
        guard let end, end >= now + minimum else { return now + restartLead }
        return end > now + restartLead + slack ? nil : end
    }

    /// Frames at a buffer's start that were rendered before the last flush
    static func framesToSkip(host: TimeInterval, flushedAt: TimeInterval, rate: Double, count: Int) -> Int {
        Int((max(0, min(flushedAt - host, Double(count) / rate)) * rate).rounded())
    }

    /// Stereo, interleaved: mono goes to both sides, of more channels the first two are used
    private func sampleBuffer(_ buffer: AVAudioPCMBuffer, from skip: Int, at time: CMTime) -> CMSampleBuffer? {
        guard let source = buffer.floatChannelData, buffer.format.channelCount > 0 else { return nil }
        let rate = buffer.format.sampleRate, frames = Int(buffer.frameLength) - skip
        let frameBytes = Self.channels * MemoryLayout<Float>.size
        if format?.audioStreamBasicDescription?.mSampleRate != rate {
            var description = AudioStreamBasicDescription(
                mSampleRate: rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                mBytesPerPacket: UInt32(frameBytes), mFramesPerPacket: 1, mBytesPerFrame: UInt32(frameBytes),
                mChannelsPerFrame: UInt32(Self.channels), mBitsPerChannel: 32, mReserved: 0)
            format = nil
            CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                           magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        }
        guard let format else { return nil }
        let step = buffer.stride
        let left = source[0], right = source[min(1, Int(buffer.format.channelCount) - 1)]
        var samples = [Float](repeating: 0, count: frames * Self.channels)
        for i in 0..<frames {
            samples[i * 2] = left[(skip + i) * step]
            samples[i * 2 + 1] = right[(skip + i) * step]
        }
        var block: CMBlockBuffer?
        let size = frames * frameBytes
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: size, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr, let block,
              CMBlockBufferReplaceDataBytes(with: samples, blockBuffer: block, offsetIntoDestination: 0, dataLength: size) == noErr else { return nil }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: frames,
                                                             presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &sample)
        return sample
    }
}
