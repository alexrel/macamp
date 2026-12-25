import Foundation
import CoreAudio
import AudioToolbox
import AVFoundation

public enum AudioDeviceTransportType: String, Codable, CaseIterable {
    case builtIn = "Built-in"
    case bluetooth = "Bluetooth"
    case hdmi = "HDMI / DisplayPort"
    case usb = "USB"
    case airplay = "AirPlay"
    case virtual = "Virtual"
    case other = "Other"
    
    public static func from(rawTransport: UInt32) -> AudioDeviceTransportType {
        switch rawTransport {
        case kAudioDeviceTransportTypeBuiltIn:
            return .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return .bluetooth
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            return .hdmi
        case kAudioDeviceTransportTypeUSB:
            return .usb
        case kAudioDeviceTransportTypeAirPlay:
            return .airplay
        case kAudioDeviceTransportTypeVirtual:
            return .virtual
        default:
            return .other
        }
    }
}

public struct AudioOutputDevice: Identifiable, Equatable {
    public let id: AudioDeviceID
    public let uid: String
    public let name: String
    public let transportType: AudioDeviceTransportType
    public let isDefault: Bool
    public let channelCount: Int
    public let sampleRate: Double
    
    public init(id: AudioDeviceID, uid: String, name: String, transportType: AudioDeviceTransportType, isDefault: Bool, channelCount: Int, sampleRate: Double) {
        self.id = id
        self.uid = uid
        self.name = name
        self.transportType = transportType
        self.isDefault = isDefault
        self.channelCount = channelCount
        self.sampleRate = sampleRate
    }
    
    public var displayName: String {
        "[\(transportType.rawValue)] \(name)"
    }
}

public final class AudioDeviceManager: ObservableObject {
    public static let shared = AudioDeviceManager()
    
    @Published public private(set) var availableDevices: [AudioOutputDevice] = []
    @Published public private(set) var defaultDevice: AudioOutputDevice? = nil
    @Published public private(set) var selectedDeviceUID: String? = nil
    @Published public private(set) var activeDevice: AudioOutputDevice? = nil
    
    public var onDevicesChanged: (([AudioOutputDevice]) -> Void)?
    public var onActiveDeviceChanged: ((AudioOutputDevice?) -> Void)?
    
    private var isListening: Bool = false
    
    public init() {
        self.selectedDeviceUID = PersistenceManager.shared.state.selectedAudioOutputDeviceUID
        refreshDevices()
        registerCoreAudioListeners()
    }
    
    deinit {
        unregisterCoreAudioListeners()
    }
    
    // MARK: - Device Enumeration
    
    public func refreshDevices() {
        let defaultID = AudioDeviceManager.systemDefaultOutputDeviceID()
        let allIDs = fetchAllDeviceIDs()
        
        var outputs: [AudioOutputDevice] = []
        for devID in allIDs {
            let channels = fetchOutputChannelCount(deviceID: devID)
            guard channels > 0 else { continue }
            
            let name = fetchDeviceName(deviceID: devID)
            let uid = fetchDeviceUID(deviceID: devID)
            // Core Audio's private aggregates (e.g. "CADefaultDeviceAggregate-85254-0") and hidden devices
            // are implementation details, not choices for the user
            if uid.hasPrefix("CADefaultDeviceAggregate") || name.hasPrefix("CADefaultDeviceAggregate") || isHidden(deviceID: devID) {
                continue
            }
            let rawTransport = fetchTransportType(deviceID: devID)
            let transport = AudioDeviceTransportType.from(rawTransport: rawTransport)
            let isDef = (devID == defaultID)
            let sampleRate = fetchSampleRate(deviceID: devID)
            
            let device = AudioOutputDevice(
                id: devID,
                uid: uid,
                name: name,
                transportType: transport,
                isDefault: isDef,
                channelCount: channels,
                sampleRate: sampleRate
            )
            outputs.append(device)
        }
        
        self.availableDevices = outputs
        self.defaultDevice = outputs.first(where: { $0.id == defaultID }) ?? outputs.first
        
        // Re-evaluate active device
        updateActiveDevice()
    }
    
    public func updateActiveDevice() {
        if let selUID = selectedDeviceUID, let found = availableDevices.first(where: { $0.uid == selUID }) {
            self.activeDevice = found
        } else {
            // Falls back to system default
            self.activeDevice = defaultDevice
        }
        onActiveDeviceChanged?(self.activeDevice)
    }
    
    // MARK: - Device Selection
    
    @MainActor public func selectDevice(uid: String?) {
        self.selectedDeviceUID = uid
        PersistenceManager.shared.state.selectedAudioOutputDeviceUID = uid
        PersistenceManager.shared.saveSession()
        AirPlayRoute.shared.disconnect()
        
        let targetID: AudioDeviceID?
        if let uid = uid, let found = availableDevices.first(where: { $0.uid == uid }) {
            targetID = found.id
        } else {
            // System Default (nil routes to default in AudioEngine)
            targetID = nil
        }
        
        AudioEngine.shared.setOutputDevice(deviceID: targetID)
        updateActiveDevice()
        MainMenuManager.shared.updateStates()
    }
    
    public func activeOutputDeviceID() -> AudioDeviceID? {
        if let selUID = selectedDeviceUID, let found = availableDevices.first(where: { $0.uid == selUID }) {
            return found.id
        }
        return nil // System Default
    }
    
    public func device(for uid: String) -> AudioOutputDevice? {
        availableDevices.first(where: { $0.uid == uid })
    }
    
    public func device(for id: AudioDeviceID) -> AudioOutputDevice? {
        availableDevices.first(where: { $0.id == id })
    }
    
    // MARK: - CoreAudio Property Listeners
    
    private func registerCoreAudioListeners() {
        guard !isListening else { return }
        
        var devicesAddress = Self.address(kAudioHardwarePropertyDevices)
        
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &devicesAddress,
            DispatchQueue.main
        ) { [weak self] _, _ in
            guard let self = self else { return }
            self.refreshDevices()
            self.onDevicesChanged?(self.availableDevices)
            
            // Re-apply route if needed
            let targetID = self.activeOutputDeviceID()
            AudioEngine.shared.setOutputDevice(deviceID: targetID)
        }
        
        var defaultDeviceAddress = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultDeviceAddress,
            DispatchQueue.main
        ) { [weak self] _, _ in
            guard let self = self else { return }
            self.refreshDevices()
            
            // If following system default, update output unit
            if self.selectedDeviceUID == nil {
                AudioEngine.shared.setOutputDevice(deviceID: nil)
            }
        }
        
        isListening = true
    }
    
    private func unregisterCoreAudioListeners() {
        // Observers run for application lifecycle
        isListening = false
    }
    
    // MARK: - CoreAudio Low-Level Helpers
    
    private nonisolated static func address(_ selector: AudioObjectPropertySelector,
                                            scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    
    /// One value of an audio object; nil when it has none. `empty` gives the type (a CFString comes back retained)
    private nonisolated static func value<T>(_ selector: AudioObjectPropertySelector, of object: AudioObjectID, empty: T) -> T? {
        var address = address(selector)
        var value = empty
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
        return status == noErr ? value : nil
    }
    
    private func fetchAllDeviceIDs() -> [AudioDeviceID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = Self.address(kAudioHardwarePropertyDevices)
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &dataSize) == noErr, dataSize > 0 else { return [] }
        
        var deviceIDs = [AudioDeviceID](repeating: 0, count: Int(dataSize) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &dataSize, &deviceIDs) == noErr else { return [] }
        return deviceIDs
    }
    
    private func isHidden(deviceID: AudioDeviceID) -> Bool {
        Self.value(kAudioDevicePropertyIsHidden, of: deviceID, empty: UInt32(0)) ?? 0 != 0
    }
    
    /// The output device macOS Sound settings currently use (0 if none).
    public nonisolated static func systemDefaultOutputDeviceID() -> AudioDeviceID {
        value(kAudioHardwarePropertyDefaultOutputDevice, of: AudioObjectID(kAudioObjectSystemObject), empty: AudioDeviceID(0)) ?? 0
    }
    
    private func fetchDeviceName(deviceID: AudioDeviceID) -> String {
        Self.value(kAudioObjectPropertyName, of: deviceID, empty: CFString?.none).flatMap { $0 as String? } ?? "Audio Device #\(deviceID)"
    }
    
    private func fetchDeviceUID(deviceID: AudioDeviceID) -> String {
        Self.value(kAudioDevicePropertyDeviceUID, of: deviceID, empty: CFString?.none).flatMap { $0 as String? } ?? "device_\(deviceID)"
    }
    
    private func fetchTransportType(deviceID: AudioDeviceID) -> UInt32 {
        Self.value(kAudioDevicePropertyTransportType, of: deviceID, empty: UInt32(0)) ?? 0
    }
    
    private func fetchOutputChannelCount(deviceID: AudioDeviceID) -> Int {
        var address = Self.address(kAudioDevicePropertyStreamConfiguration, scope: kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        
        // `size` is in bytes: the list has as many buffers as the device has streams
        let list = UnsafeMutableRawPointer.allocate(byteCount: max(Int(size), MemoryLayout<AudioBufferList>.size),
                                                    alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { list.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, list) == noErr else { return 0 }
        return UnsafeMutableAudioBufferListPointer(list.assumingMemoryBound(to: AudioBufferList.self)).reduce(0) { $0 + Int($1.mNumberChannels) }
    }
    
    private func fetchSampleRate(deviceID: AudioDeviceID) -> Double {
        Self.value(kAudioDevicePropertyNominalSampleRate, of: deviceID, empty: Float64(0)) ?? AppConstants.Audio.defaultSampleRate
    }
}
