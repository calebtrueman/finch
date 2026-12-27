/* SPDX-License-Identifier: MIT OR Apache-2.0 */
// CoreAudio's audio objects as Swift classes (macOS 15): each reads and writes its
// object's properties through the C property calls, and throws their status.
@_exported import CoreAudio
import Dispatch
import Foundation
import os

public func PropertyAddress(_ selector: AudioObjectPropertySelector,
                            scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                            element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
}

public protocol PropertyListenerDelegate {
    func propertiesChanged(properties: [AudioObjectPropertyAddress])
}

public struct AudioHardwareError: LocalizedError, Sendable {
    public let error: OSStatus
    let customDescription: String?

    public init(_ err: OSStatus) { self.init(err, description: nil) }
    init(_ err: OSStatus, description: String?) {
        error = err
        customDescription = description
    }

    static func check(_ status: OSStatus) throws {
        if status != noErr { throw AudioHardwareError(status) }
    }

    public var errorDescription: String? {
        if let customDescription { return customDescription }
        switch error {
        case kAudioHardwareNoError: return "No error."
        case kAudioHardwareNotRunningError: return "The audio hardware isn't running."
        case kAudioHardwareUnspecifiedError: return "The audio hardware failed for an unknown reason."
        case kAudioHardwareUnknownPropertyError: return "The audio object has no such property."
        case kAudioHardwareBadPropertySizeError: return "The property's data has a different size."
        case kAudioHardwareIllegalOperationError: return "The audio operation couldn't be done."
        case kAudioHardwareBadObjectError: return "There is no audio object with this ID."
        case kAudioHardwareBadDeviceError: return "There is no audio device with this ID."
        case kAudioHardwareBadStreamError: return "There is no audio stream with this ID."
        case kAudioHardwareUnsupportedOperationError: return "The audio object can't do this."
        case kAudioHardwareNotReadyError: return "The audio object isn't ready yet."
        case kAudioDeviceUnsupportedFormatError: return "The audio stream can't use this format."
        case kAudioDevicePermissionsError: return "This process isn't allowed to do this to the audio device."
        default: return ""
        }
    }
}

public enum AudioHardwareDirection: UInt32, Sendable {
    case output
    case input
}

extension AudioObjectPropertyAddress: @retroactive Hashable {
    public static func == (lhs: AudioObjectPropertyAddress, rhs: AudioObjectPropertyAddress) -> Bool {
        lhs.mSelector == rhs.mSelector && lhs.mScope == rhs.mScope && lhs.mElement == rhs.mElement
    }
    public func hash(into hasher: inout Hasher) {
        hasher.combine(mSelector)
        hasher.combine(mScope)
        hasher.combine(mElement)
    }
}

// MARK: The base class

open class AudioHardwareObject: @unchecked Sendable {
    public final let id: AudioObjectID

    private struct Listener {
        let address: AudioObjectPropertyAddress
        let queue: dispatch_queue_t?
        let block: AudioObjectPropertyListenerBlock
    }
    private let lock = NSLock()
    private var lockedDelegates: [any PropertyListenerDelegate] = []
    private var listeners: [Listener] = []

    public init(id: AudioObjectID) { self.id = id }

    deinit {
        for listener in listeners {
            var address = listener.address
            AudioObjectRemovePropertyListenerBlock(id, &address, listener.queue, listener.block)
        }
    }

    public var delegates: [any PropertyListenerDelegate] {
        get { lock.withLock { lockedDelegates } }
        set(newDelegates) { lock.withLock { lockedDelegates = newDelegates } }
    }

    open var baseClassID: AudioClassID { get throws { try value(kAudioObjectPropertyBaseClass) } }
    open var classID: AudioClassID { get throws { try value(kAudioObjectPropertyClass) } }
    open var owner: AudioHardwareObject? { get throws { try object(kAudioObjectPropertyOwner) } }
    open var name: String { get throws { try string(kAudioObjectPropertyName) } }
    open var modelName: String { get throws { try string(kAudioObjectPropertyModelName) } }
    open var manufacturer: String { get throws { try string(kAudioObjectPropertyManufacturer) } }
    open var ownedObjects: [AudioHardwareObject] { get throws { try objects(kAudioObjectPropertyOwnedObjects) } }
    open var isIdentifying: Bool { get throws { try flag(kAudioObjectPropertyIdentify) } }
    open var serialNumber: String { get throws { try string(kAudioObjectPropertySerialNumber) } }
    open var firmwareVersion: String { get throws { try string(kAudioObjectPropertyFirmwareVersion) } }
    open var creatorBundleID: String { get throws { try string(kAudioObjectPropertyCreator) } }

    open func setName(_ name: String) throws { try setObject(kAudioObjectPropertyName, name as CFString) }
    open func setIsIdentifying(_ isIdentifying: Bool) throws { try setFlag(kAudioObjectPropertyIdentify, isIdentifying) }
    open func setCreatorBundleID(_ ID: String) throws { try setObject(kAudioObjectPropertyCreator, ID as CFString) }

    open func hasProperty(address: AudioObjectPropertyAddress) -> Bool {
        withUnsafePointer(to: address) { AudioObjectHasProperty(id, $0) }
    }

    open func isPropertySettable(address: AudioObjectPropertyAddress) throws -> Bool {
        var settable: DarwinBoolean = false
        try AudioHardwareError.check(withUnsafePointer(to: address) { AudioObjectIsPropertySettable(id, $0, &settable) })
        return settable.boolValue
    }

    open func propertyDataSize(address: AudioObjectPropertyAddress, qualifier: Data? = nil) throws -> Int {
        var size: UInt32 = 0
        let bytes = qualifier ?? Data()
        try AudioHardwareError.check(bytes.withUnsafeBytes { q in
            withUnsafePointer(to: address) {
                AudioObjectGetPropertyDataSize(id, $0, UInt32(q.count), q.count == 0 ? nil : q.baseAddress, &size)
            }
        })
        return Int(size)
    }

    open func propertyData(address: AudioObjectPropertyAddress, qualifier: Data? = nil) throws -> Data {
        var data = Data(count: try propertyDataSize(address: address, qualifier: qualifier))
        guard !data.isEmpty else { return data }
        var size = UInt32(data.count)
        let bytes = qualifier ?? Data()
        try AudioHardwareError.check(bytes.withUnsafeBytes { q in
            data.withUnsafeMutableBytes { d in
                withUnsafePointer(to: address) {
                    AudioObjectGetPropertyData(id, $0, UInt32(q.count), q.count == 0 ? nil : q.baseAddress, &size, d.baseAddress!)
                }
            }
        })
        return data.prefix(Int(size))
    }

    open func setPropertyData(address: AudioObjectPropertyAddress, qualifier: Data? = nil, data: Data) throws {
        let bytes = qualifier ?? Data()
        try AudioHardwareError.check(bytes.withUnsafeBytes { q in
            data.withUnsafeBytes { d in
                withUnsafePointer(to: address) { address in
                    withUnsafeBytes(of: UInt64(0)) { nothing in   // (the C call takes no null data)
                        AudioObjectSetPropertyData(id, address, UInt32(q.count), q.count == 0 ? nil : q.baseAddress,
                                                   UInt32(d.count), d.baseAddress ?? nothing.baseAddress!)
                    }
                }
            }
        })
    }

    /// Sets a property, waits for the object to say it changed (a moment at most: setting
    /// the value it has changes nothing), and gives the value it then has in `data`.
    open func setPropertyData(address: AudioObjectPropertyAddress, qualifier: Data? = nil, data: inout Data) async throws {
        if try propertyData(address: address, qualifier: qualifier) == data { return }
        let (changes, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let queue = DispatchQueue(label: "finch.coreaudio.property-change")
        let block: AudioObjectPropertyListenerBlock = { _, _ in continuation.yield() }
        var watched = address
        try AudioHardwareError.check(AudioObjectAddPropertyListenerBlock(id, &watched, queue, block))
        defer { AudioObjectRemovePropertyListenerBlock(id, &watched, queue, block) }
        try setPropertyData(address: address, qualifier: qualifier, data: data)
        queue.asyncAfter(deadline: .now() + 2) { continuation.finish() }
        for await _ in changes { break }
        data = try propertyData(address: address, qualifier: qualifier)
    }

    /// Tells `delegates` when any of the properties changes, on `dispatchQueue`.
    open func addListener(forProperties properties: [AudioObjectPropertyAddress], dispatchQueue: dispatch_queue_t? = nil) throws {
        for property in properties {
            let block: AudioObjectPropertyListenerBlock = { [weak self] count, addresses in
                guard let self else { return }
                let changed = Array(UnsafeBufferPointer(start: addresses, count: Int(count)))
                for delegate in delegates { delegate.propertiesChanged(properties: changed) }
            }
            var address = property
            try AudioHardwareError.check(AudioObjectAddPropertyListenerBlock(id, &address, dispatchQueue, block))
            lock.withLock { listeners.append(Listener(address: property, queue: dispatchQueue, block: block)) }
        }
    }

    open func removeListener(forProperties properties: [AudioObjectPropertyAddress], dispatchQueue: dispatch_queue_t? = nil) throws {
        for property in properties {
            let found: Listener? = lock.withLock {
                guard let i = listeners.firstIndex(where: { $0.address == property && $0.queue === dispatchQueue }) else { return nil }
                return listeners.remove(at: i)
            }
            guard let found else { continue }
            var address = property
            try AudioHardwareError.check(AudioObjectRemovePropertyListenerBlock(id, &address, found.queue, found.block))
        }
    }
}

// MARK: Reading and writing typed properties

extension AudioHardwareObject {
    typealias Selector = AudioObjectPropertySelector
    typealias Scope = AudioObjectPropertyScope

    /// A fixed-size value (a number or a C structure).
    func value<T: BitwiseCopyable>(_ selector: Selector, _ scope: Scope = kAudioObjectPropertyScopeGlobal, qualifier: Data? = nil) throws -> T {
        let data = try propertyData(address: PropertyAddress(selector, scope: scope), qualifier: qualifier)
        guard data.count >= MemoryLayout<T>.size else { throw AudioHardwareError(kAudioHardwareBadPropertySizeError) }
        return data.withUnsafeBytes { $0.loadUnaligned(as: T.self) }
    }
    func integer(_ selector: Selector, _ scope: Scope = kAudioObjectPropertyScopeGlobal) throws -> Int {
        Int(try value(selector, scope) as UInt32)
    }
    func flag(_ selector: Selector, _ scope: Scope = kAudioObjectPropertyScopeGlobal) throws -> Bool {
        try value(selector, scope) as UInt32 != 0
    }
    func array<T: BitwiseCopyable>(_ selector: Selector, _ scope: Scope = kAudioObjectPropertyScopeGlobal) throws -> [T] {
        try propertyData(address: PropertyAddress(selector, scope: scope)).withUnsafeBytes { bytes in
            (0..<bytes.count / MemoryLayout<T>.stride).map {
                bytes.loadUnaligned(fromByteOffset: $0 * MemoryLayout<T>.stride, as: T.self)
            }
        }
    }
    /// A CF object the caller is given a reference to.
    func reference(_ selector: Selector, _ scope: Scope = kAudioObjectPropertyScopeGlobal, qualifier: Data? = nil) throws -> AnyObject? {
        let bits: UInt = try value(selector, scope, qualifier: qualifier)
        return UnsafeRawPointer(bitPattern: bits).map { Unmanaged<AnyObject>.fromOpaque($0).takeRetainedValue() }
    }
    func string(_ selector: Selector, _ scope: Scope = kAudioObjectPropertyScopeGlobal, qualifier: Data? = nil) throws -> String {
        try reference(selector, scope, qualifier: qualifier) as? String ?? ""
    }
    /// Another audio object, or nil for kAudioObjectUnknown.
    func object<T: AudioHardwareObject>(_ selector: Selector, qualifier: Data? = nil) throws -> T? {
        let id: AudioObjectID = try value(selector, qualifier: qualifier)
        return id == kAudioObjectUnknown ? nil : (T.self as AudioHardwareObject.Type).make(id) as? T
    }
    /// The object a translating property gives for a string (a UID or a bundle identifier).
    func object<T: AudioHardwareObject>(_ selector: Selector, for key: String) throws -> T? {
        let string = key as CFString
        return try withExtendedLifetime(string) {
            try object(selector, qualifier: bytes(of: UInt(bitPattern: Unmanaged.passUnretained(string).toOpaque())))
        }
    }
    func objects<T: AudioHardwareObject>(_ selector: Selector, _ scope: Scope = kAudioObjectPropertyScopeGlobal) throws -> [T] {
        (try array(selector, scope) as [AudioObjectID]).compactMap { (T.self as AudioHardwareObject.Type).make($0) as? T }
    }

    func bytes<T: BitwiseCopyable>(of value: T) -> Data { withUnsafeBytes(of: value) { Data($0) } }

    func set<T: BitwiseCopyable>(_ selector: Selector, _ value: T, in scope: Scope = kAudioObjectPropertyScopeGlobal) throws {
        try setPropertyData(address: PropertyAddress(selector, scope: scope), data: bytes(of: value))
    }
    func setFlag(_ selector: Selector, _ value: Bool, in scope: Scope = kAudioObjectPropertyScopeGlobal) throws {
        try set(selector, UInt32(value ? 1 : 0), in: scope)
    }
    func setArray<T: BitwiseCopyable>(_ selector: Selector, _ values: [T], in scope: Scope = kAudioObjectPropertyScopeGlobal) throws {
        try setPropertyData(address: PropertyAddress(selector, scope: scope), data: values.withUnsafeBytes { Data($0) })
    }
    func setObject(_ selector: Selector, _ object: CFTypeRef) throws {
        try withExtendedLifetime(object) {
            try set(selector, UInt(bitPattern: Unmanaged.passUnretained(object as AnyObject).toOpaque()))
        }
    }

    /// The Swift object of an ID, of the class it is asked as.
    fileprivate class func make(_ id: AudioObjectID) -> AudioHardwareObject {
        switch self {
        case is AudioHardwareAggregateDevice.Type: return AudioHardwareAggregateDevice(id: id)
        case is AudioHardwareDevice.Type: return AudioHardwareDevice(id: id)
        case is AudioHardwareClock.Type: return AudioHardwareClock(id: id)
        case is AudioHardwareStream.Type: return AudioHardwareStream(id: id)
        case is AudioHardwareControl.Type: return AudioHardwareControl(id: id)
        case is AudioHardwareBox.Type: return AudioHardwareBox(id: id)
        case is AudioHardwarePlugin.Type: return AudioHardwarePlugin(id: id)
        case is AudioHardwareProcess.Type: return AudioHardwareProcess(id: id)
        case is AudioHardwareTap.Type: return AudioHardwareTap(id: id)
        default: return AudioHardwareObject(id: id)
        }
    }
}

// MARK: The system object

open class AudioHardwareSystem: AudioHardwareObject, @unchecked Sendable {
    public static let shared = AudioHardwareSystem(id: AudioObjectID(kAudioObjectSystemObject))

    public override init(id: AudioObjectID) { super.init(id: id) }

    open var devices: [AudioHardwareDevice] { get throws { try objects(kAudioHardwarePropertyDevices) } }
    open var plugins: [AudioHardwarePlugin] { get throws { try objects(kAudioHardwarePropertyPlugInList) } }
    open var boxes: [AudioHardwareBox] { get throws { try objects(kAudioHardwarePropertyBoxList) } }
    open var clocks: [AudioHardwareClock] { get throws { try objects(kAudioHardwarePropertyClockDeviceList) } }
    open var processes: [AudioHardwareProcess] { get throws { try objects(kAudioHardwarePropertyProcessObjectList) } }
    open var taps: [AudioHardwareTap] { get throws { try objects(kAudioHardwarePropertyTapList) } }
    open var defaultInputDevice: AudioHardwareDevice? { get throws { try object(kAudioHardwarePropertyDefaultInputDevice) } }
    open var defaultOutputDevice: AudioHardwareDevice? { get throws { try object(kAudioHardwarePropertyDefaultOutputDevice) } }
    open var defaultSoundEffectsDevice: AudioHardwareDevice? { get throws { try object(kAudioHardwarePropertyDefaultSystemOutputDevice) } }
    open var shouldMixStereoToMono: Bool { get throws { try flag(kAudioHardwarePropertyMixStereoToMono) } }
    open var isInitializingOrExiting: Bool { get throws { try flag(kAudioHardwarePropertyIsInitingOrExiting) } }
    open var isProcessInputMuted: Bool { get throws { try flag(kAudioHardwarePropertyProcessInputMute) } }
    open var allowsSleeping: Bool { get throws { try flag(kAudioHardwarePropertySleepingIsAllowed) } }
    open var allowsUnloading: Bool { get throws { try flag(kAudioHardwarePropertyUnloadingIsAllowed) } }
    open var allowsHogMode: Bool { get throws { try flag(kAudioHardwarePropertyHogModeIsAllowed) } }
    open var powerHint: AudioHardwarePowerHint {
        get throws { AudioHardwarePowerHint(rawValue: try value(kAudioHardwarePropertyPowerHint)) ?? .none }
    }

    open func setDefaultInputDevice(_ device: AudioHardwareDevice) throws { try set(kAudioHardwarePropertyDefaultInputDevice, device.id) }
    open func setDefaultOutputDevice(_ device: AudioHardwareDevice) throws { try set(kAudioHardwarePropertyDefaultOutputDevice, device.id) }
    open func setDefaultSoundEffectsDevice(_ device: AudioHardwareDevice) throws {
        try set(kAudioHardwarePropertyDefaultSystemOutputDevice, device.id)
    }
    open func setShouldMixStereoToMono(_ doMix: Bool) throws { try setFlag(kAudioHardwarePropertyMixStereoToMono, doMix) }
    open func setIsProcessInputMuted(_ muted: Bool) throws { try setFlag(kAudioHardwarePropertyProcessInputMute, muted) }
    open func setAllowsSleeping(_ allowed: Bool) throws { try setFlag(kAudioHardwarePropertySleepingIsAllowed, allowed) }
    open func setAllowsUnloading(_ allowed: Bool) throws { try setFlag(kAudioHardwarePropertyUnloadingIsAllowed, allowed) }
    open func setAllowsHogMode(_ allowed: Bool) throws { try setFlag(kAudioHardwarePropertyHogModeIsAllowed, allowed) }
    open func setPowerHint(_ hint: AudioHardwarePowerHint) throws { try set(kAudioHardwarePropertyPowerHint, hint.rawValue) }
    open func unload() throws { try AudioHardwareError.check(AudioHardwareUnload()) }

    open func makeAggregateDevice(description: [String: Any]) throws -> AudioHardwareAggregateDevice? {
        var device = AudioObjectID(kAudioObjectUnknown)
        try AudioHardwareError.check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &device))
        return device == kAudioObjectUnknown ? nil : AudioHardwareAggregateDevice(id: device)
    }
    open func destroyAggregateDevice(_ device: AudioHardwareAggregateDevice) throws {
        try AudioHardwareError.check(AudioHardwareDestroyAggregateDevice(device.id))
    }
    open func makeProcessTap(description: CATapDescription) throws -> AudioHardwareTap? {
        var tap = AudioObjectID(kAudioObjectUnknown)
        try AudioHardwareError.check(AudioHardwareCreateProcessTap(description, &tap))
        return tap == kAudioObjectUnknown ? nil : AudioHardwareTap(id: tap)
    }
    open func destroyProcessTap(_ tap: AudioHardwareTap) throws {
        try AudioHardwareError.check(AudioHardwareDestroyProcessTap(tap.id))
    }

    open func device(forUID UID: String) throws -> AudioHardwareDevice? { try object(kAudioHardwarePropertyTranslateUIDToDevice, for: UID) }
    open func clock(forUID UID: String) throws -> AudioHardwareClock? { try object(kAudioHardwarePropertyTranslateUIDToClockDevice, for: UID) }
    open func box(forUID UID: String) throws -> AudioHardwareBox? { try object(kAudioHardwarePropertyTranslateUIDToBox, for: UID) }
    open func tap(forUID UID: String) throws -> AudioHardwareTap? { try object(kAudioHardwarePropertyTranslateUIDToTap, for: UID) }
    open func plugin(forBundleID ID: String) throws -> AudioHardwarePlugin? { try object(kAudioHardwarePropertyTranslateBundleIDToPlugIn, for: ID) }
    open func process(for PID: pid_t) throws -> AudioHardwareProcess? {
        try object(kAudioHardwarePropertyTranslatePIDToProcessObject, qualifier: bytes(of: PID))
    }
}

// MARK: Clocks, devices and aggregate devices

open class AudioHardwareClock: AudioHardwareObject, @unchecked Sendable {
    public override init(id: AudioObjectID) { super.init(id: id) }

    // (a device answers its own selector for its UID, a clock device another)
    open var uid: String {
        get throws {
            let own = kAudioClockDevicePropertyDeviceUID
            return try string(hasProperty(address: PropertyAddress(own)) ? own : kAudioDevicePropertyDeviceUID)
        }
    }
    open var transportType: UInt32 { get throws { try value(kAudioDevicePropertyTransportType) } }
    open var clockDomain: UInt32 { get throws { try value(kAudioDevicePropertyClockDomain) } }
    open var isAlive: Bool { get throws { try flag(kAudioDevicePropertyDeviceIsAlive) } }
    open var isRunning: Bool { get throws { try flag(kAudioDevicePropertyDeviceIsRunning) } }
    open var inputLatency: Int { get throws { try integer(kAudioDevicePropertyLatency, kAudioObjectPropertyScopeInput) } }
    open var outputLatency: Int { get throws { try integer(kAudioDevicePropertyLatency, kAudioObjectPropertyScopeOutput) } }
    open var controls: [AudioHardwareControl] { get throws { try objects(kAudioObjectPropertyControlList) } }
    open var nominalSampleRate: Double { get throws { try value(kAudioDevicePropertyNominalSampleRate) } }
    open var availableNominalSampleRates: [AudioValueRange] { get throws { try array(kAudioDevicePropertyAvailableNominalSampleRates) } }

    open func setNominalSampleRate(_ sampleRate: Double) throws { try set(kAudioDevicePropertyNominalSampleRate, sampleRate) }
}

open class AudioHardwareDevice: AudioHardwareClock, @unchecked Sendable {
    public override init(id: AudioObjectID) { super.init(id: id) }

    open var configurationApplication: String { get throws { try string(kAudioDevicePropertyConfigurationApplication) } }
    open var modelUID: String { get throws { try string(kAudioDevicePropertyModelUID) } }
    open var relatedDevices: [AudioHardwareDevice] { get throws { try objects(kAudioDevicePropertyRelatedDevices) } }
    open var canBeDefaultInputDevice: Bool {
        get throws { try flag(kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeInput) }
    }
    open var canBeDefaultOutputDevice: Bool {
        get throws { try flag(kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeOutput) }
    }
    open var canBeDefaultSoundEffectsDevice: Bool {
        get throws { try flag(kAudioDevicePropertyDeviceCanBeDefaultSystemDevice, kAudioObjectPropertyScopeOutput) }
    }
    open var streams: [AudioHardwareStream] { get throws { try objects(kAudioDevicePropertyStreams) } }
    open var inputSafetyOffset: Int { get throws { try integer(kAudioDevicePropertySafetyOffset, kAudioObjectPropertyScopeInput) } }
    open var outputSafetyOffset: Int { get throws { try integer(kAudioDevicePropertySafetyOffset, kAudioObjectPropertyScopeOutput) } }
    open var icon: URL? {
        get throws {
            guard hasProperty(address: PropertyAddress(kAudioDevicePropertyIcon)) else { return nil }
            return try reference(kAudioDevicePropertyIcon) as? URL
        }
    }
    open var isHidden: Bool { get throws { try flag(kAudioDevicePropertyIsHidden) } }
    open var preferredInputChannelsForStereo: [UInt32] {
        get throws { try array(kAudioDevicePropertyPreferredChannelsForStereo, kAudioObjectPropertyScopeInput) }
    }
    open var preferredOutputChannelsForStereo: [UInt32] {
        get throws { try array(kAudioDevicePropertyPreferredChannelsForStereo, kAudioObjectPropertyScopeOutput) }
    }
    open var isRunningInAProcess: Bool { get throws { try flag(kAudioDevicePropertyDeviceIsRunningSomewhere) } }
    open var hogModePID: pid_t { get throws { try value(kAudioDevicePropertyHogMode) } }
    open var bufferFrameSize: Int { get throws { try integer(kAudioDevicePropertyBufferFrameSize) } }
    open var bufferFrameSizeRange: AudioValueRange { get throws { try value(kAudioDevicePropertyBufferFrameSizeRange) } }
    // (a device with fixed buffers doesn't have the property at all)
    open var usesVariableBufferFrameSizes: Bool {
        get throws { try value(kAudioDevicePropertyUsesVariableBufferFrameSizes) as UInt32 != 0 }
    }
    open var largestVariableBufferFrameSize: Int { get throws { try integer(kAudioDevicePropertyUsesVariableBufferFrameSizes) } }
    open var ioCycleUsage: Float { get throws { try value(kAudioDevicePropertyIOCycleUsage) } }
    open var inputStreamConfiguration: [AudioBuffer] { get throws { try buffers(kAudioObjectPropertyScopeInput) } }
    open var outputStreamConfiguration: [AudioBuffer] { get throws { try buffers(kAudioObjectPropertyScopeOutput) } }
    open var actualSampleRate: Double { get throws { try value(kAudioDevicePropertyActualSampleRate) } }
    open var clock: AudioHardwareClock {
        get throws {
            guard let uid = try reference(kAudioDevicePropertyClockDevice) as? String,
                  let clock = try AudioHardwareSystem.shared.clock(forUID: uid)
            else { throw AudioHardwareError(kAudioHardwareIllegalOperationError, description: "The device has no clock device.") }
            return clock
        }
    }
    open var workgroup: WorkGroup {
        get throws {
            guard let group = try reference(kAudioDevicePropertyIOThreadOSWorkgroup) as? WorkGroup
            else { throw AudioHardwareError(kAudioHardwareUnspecifiedError) }
            return group
        }
    }
    open var isProcessInputMuted: Bool { get throws { try flag(kAudioDevicePropertyProcessMute, kAudioObjectPropertyScopeInput) } }
    open var isProcessOutputMuted: Bool { get throws { try flag(kAudioDevicePropertyProcessMute, kAudioObjectPropertyScopeOutput) } }
    open var currentTime: AudioTimeStamp {
        get throws {
            var time = AudioTimeStamp()
            time.mFlags = [.sampleTimeValid, .hostTimeValid, .rateScalarValid]
            try AudioHardwareError.check(AudioDeviceGetCurrentTime(id, &time))
            return time
        }
    }

    private func buffers(_ scope: Scope) throws -> [AudioBuffer] {
        let data = try propertyData(address: PropertyAddress(kAudioDevicePropertyStreamConfiguration, scope: scope))
        guard data.count >= MemoryLayout<UInt32>.size else { return [] }
        return data.withUnsafeBytes { bytes in
            let first = MemoryLayout<AudioBufferList>.offset(of: \AudioBufferList.mBuffers)!, stride = MemoryLayout<AudioBuffer>.stride
            let count = min(Int(bytes.loadUnaligned(as: UInt32.self)), max(0, (bytes.count - first) / stride))
            return (0..<count).map { bytes.loadUnaligned(fromByteOffset: first + $0 * stride, as: AudioBuffer.self) }
        }
    }

    open func setPreferredInputChannelsForStereo(_ channels: [UInt32]) throws {
        try setArray(kAudioDevicePropertyPreferredChannelsForStereo, channels, in: kAudioObjectPropertyScopeInput)
    }
    open func setPreferredOutputChannelsForStereo(_ channels: [UInt32]) throws {
        try setArray(kAudioDevicePropertyPreferredChannelsForStereo, channels, in: kAudioObjectPropertyScopeOutput)
    }
    open func setBufferFrameSize(_ size: Int) throws {
        guard let size = UInt32(exactly: size) else { throw AudioHardwareError(kAudioHardwareIllegalOperationError) }
        try set(kAudioDevicePropertyBufferFrameSize, size)
    }
    open func setIOCycleUsage(_ usage: Float) throws { try set(kAudioDevicePropertyIOCycleUsage, usage) }
    open func setClock(_ clock: AudioHardwareClock) throws {
        try setObject(kAudioDevicePropertyClockDevice, clock.uid as CFString)
    }
    open func setIsProcessInputMuted(_ muted: Bool) throws {
        try setFlag(kAudioDevicePropertyProcessMute, muted, in: kAudioObjectPropertyScopeInput)
    }
    open func setIsProcessOutputMuted(_ muted: Bool) throws {
        try setFlag(kAudioDevicePropertyProcessMute, muted, in: kAudioObjectPropertyScopeOutput)
    }
    /// Takes the device for this process alone, or gives it back: the owner afterwards.
    open func toggleHogMode() throws -> pid_t {
        try set(kAudioDevicePropertyHogMode, getpid())
        return try hogModePID
    }

    open func translateTime(_ timestamp: AudioTimeStamp) throws -> AudioTimeStamp {
        var translated = AudioTimeStamp()
        translated.mFlags = [.sampleTimeValid, .hostTimeValid, .rateScalarValid]
        try AudioHardwareError.check(withUnsafePointer(to: timestamp) { AudioDeviceTranslateTime(id, $0, &translated) })
        return translated
    }
    open func nearestStartTime(atTime timestamp: AudioTimeStamp, withFlags flags: UInt32 = 0) throws -> AudioTimeStamp {
        var time = timestamp
        try AudioHardwareError.check(AudioDeviceGetNearestStartTime(id, &time, flags))
        return time
    }
    open func start(IOProcID: AudioDeviceIOProcID? = nil) throws {
        try AudioHardwareError.check(AudioDeviceStart(id, IOProcID))
    }
    open func start(at time: AudioTimeStamp, flags: UInt32 = 0, IOProcID: AudioDeviceIOProcID? = nil) throws -> AudioTimeStamp? {
        var start = time
        try AudioHardwareError.check(AudioDeviceStartAtTime(id, IOProcID, &start, flags))
        return start
    }
    open func stop(IOProcID: AudioDeviceIOProcID? = nil) throws {
        try AudioHardwareError.check(AudioDeviceStop(id, IOProcID))
    }
}

open class AudioHardwareAggregateDevice: AudioHardwareDevice, @unchecked Sendable {
    public override init(id: AudioObjectID) { super.init(id: id) }

    /// The devices of a list of UIDs that are there now.
    private func members<T: AudioHardwareObject>(_ selector: Selector, _ find: (String) throws -> T?) throws -> [T] {
        try (reference(selector) as? [String] ?? []).compactMap(find)
    }

    open var subdevices: [AudioHardwareClock] {
        get throws {
            try members(kAudioAggregateDevicePropertyFullSubDeviceList) {
                try AudioHardwareSystem.shared.device(forUID: $0) ?? AudioHardwareSystem.shared.clock(forUID: $0)
            }
        }
    }
    open var activeSubdevices: [AudioHardwareClock] { get throws { try objects(kAudioAggregateDevicePropertyActiveSubDeviceList) } }
    open var subtaps: [AudioHardwareTap] {
        get throws { try members(kAudioAggregateDevicePropertyTapList) { try AudioHardwareSystem.shared.tap(forUID: $0) } }
    }
    open var activeSubtaps: [AudioHardwareTap] { get throws { try objects(kAudioAggregateDevicePropertySubTapList) } }
    open var clockSource: AudioHardwareObject? {
        get throws {
            guard let uid = try reference(kAudioAggregateDevicePropertyMainSubDevice) as? String else { return nil }
            let system = AudioHardwareSystem.shared
            return try system.device(forUID: uid) ?? system.clock(forUID: uid) ?? system.tap(forUID: uid)
        }
    }
    open var composition: [String: Any] {
        get throws { try reference(kAudioAggregateDevicePropertyComposition) as? [String: Any] ?? [:] }
    }

    open func setSubdevices(_ devices: [AudioHardwareClock]) throws {
        try setObject(kAudioAggregateDevicePropertyFullSubDeviceList, devices.map { try $0.uid } as CFArray)
    }
    open func setSubtaps(_ taps: [AudioHardwareTap]) throws {
        try setObject(kAudioAggregateDevicePropertyTapList, taps.map { try $0.uid } as CFArray)
    }
    open func setClockSource(_ object: AudioHardwareObject) throws {
        let uid: String
        switch object {
        case let clock as AudioHardwareClock: uid = try clock.uid
        case let tap as AudioHardwareTap: uid = try tap.uid
        default: throw AudioHardwareError(kAudioHardwareIllegalOperationError)
        }
        try setObject(kAudioAggregateDevicePropertyMainSubDevice, uid as CFString)
    }
    open func setComposition(_ composition: [String: Any]) throws {
        try setObject(kAudioAggregateDevicePropertyComposition, composition as CFDictionary)
    }
}

// MARK: Streams, controls, boxes, plug-ins, processes and taps

open class AudioHardwareStream: AudioHardwareObject, @unchecked Sendable {
    public override init(id: AudioObjectID) { super.init(id: id) }

    open var isActive: Bool { get throws { try flag(kAudioStreamPropertyIsActive) } }
    open var direction: AudioHardwareDirection { get throws { try flag(kAudioStreamPropertyDirection) ? .input : .output } }
    open var terminalType: UInt32 { get throws { try value(kAudioStreamPropertyTerminalType) } }
    open var startingChannel: Int { get throws { try integer(kAudioStreamPropertyStartingChannel) } }
    open var latency: Int { get throws { try integer(kAudioStreamPropertyLatency) } }
    open var virtualFormat: AudioStreamBasicDescription { get throws { try value(kAudioStreamPropertyVirtualFormat) } }
    open var availableVirtualFormats: [AudioStreamRangedDescription] { get throws { try array(kAudioStreamPropertyAvailableVirtualFormats) } }
    open var physicalFormat: AudioStreamBasicDescription { get throws { try value(kAudioStreamPropertyPhysicalFormat) } }
    open var availablePhysicalFormats: [AudioStreamRangedDescription] { get throws { try array(kAudioStreamPropertyAvailablePhysicalFormats) } }

    open func setIsActive(_ active: Bool) throws { try setFlag(kAudioStreamPropertyIsActive, active) }
    open func setVirtualFormat(_ format: AudioStreamBasicDescription) throws { try set(kAudioStreamPropertyVirtualFormat, format) }
    open func setPhysicalFormat(_ format: AudioStreamBasicDescription) throws { try set(kAudioStreamPropertyPhysicalFormat, format) }
}

open class AudioHardwareControl: AudioHardwareObject, @unchecked Sendable {
    public override init(id: AudioObjectID) { super.init(id: id) }

    open var sliderValue: UInt32 { get throws { try value(kAudioSliderControlPropertyValue) } }
    open var sliderRange: [UInt32] { get throws { try array(kAudioSliderControlPropertyRange) } }
    open var volumeScalarValue: Float { get throws { try value(kAudioLevelControlPropertyScalarValue) } }
    open var volumeDecibelValue: Float { get throws { try value(kAudioLevelControlPropertyDecibelValue) } }
    open var volumeDecibelRange: AudioValueRange { get throws { try value(kAudioLevelControlPropertyDecibelRange) } }
    open var booleanValue: Bool { get throws { try flag(kAudioBooleanControlPropertyValue) } }
    open var selectedItems: [UInt32] { get throws { try array(kAudioSelectorControlPropertyCurrentItem) } }
    open var availableItems: [UInt32] { get throws { try array(kAudioSelectorControlPropertyAvailableItems) } }
    open var stereoPanValue: Float { get throws { try value(kAudioStereoPanControlPropertyValue) } }
    open var stereoPanChannels: [UInt32] { get throws { try array(kAudioStereoPanControlPropertyPanningChannels) } }

    open func setSliderValue(_ value: UInt32) throws { try set(kAudioSliderControlPropertyValue, value) }
    open func setVolumeScalarValue(_ value: Float) throws { try set(kAudioLevelControlPropertyScalarValue, value) }
    open func setVolumeDecibelValue(_ value: Float) throws { try set(kAudioLevelControlPropertyDecibelValue, value) }
    open func setBooleanValue(_ value: Bool) throws { try setFlag(kAudioBooleanControlPropertyValue, value) }
    open func setSelectedItems(_ items: [UInt32]) throws { try setArray(kAudioSelectorControlPropertyCurrentItem, items) }
    open func setStereoPanValue(_ value: Float) throws { try set(kAudioStereoPanControlPropertyValue, value) }

    /// A conversion property reads its argument from the buffer it answers in.
    private func converted(_ selector: Selector, _ argument: Float) throws -> Float {
        var result = argument, size = UInt32(MemoryLayout<Float>.size)
        try AudioHardwareError.check(withUnsafePointer(to: PropertyAddress(selector)) {
            AudioObjectGetPropertyData(id, $0, 0, nil, &size, &result)
        })
        return result
    }
    open func convertToDecibels(fromScalar scalar: Float) throws -> Float {
        try converted(kAudioLevelControlPropertyConvertScalarToDecibels, scalar)
    }
    open func convertToScalar(fromDecibels decibels: Float) throws -> Float {
        try converted(kAudioLevelControlPropertyConvertDecibelsToScalar, decibels)
    }
    open func selectorItemName(fromID ID: UInt32) throws -> String {
        try string(kAudioSelectorControlPropertyItemName, qualifier: bytes(of: ID))
    }
    open func selectorItemKind(fromID ID: UInt32) throws -> UInt32 {
        try value(kAudioSelectorControlPropertyItemKind, qualifier: bytes(of: ID))
    }
}

open class AudioHardwareBox: AudioHardwareObject, @unchecked Sendable {
    public override init(id: AudioObjectID) { super.init(id: id) }

    open var uid: String { get throws { try string(kAudioBoxPropertyBoxUID) } }
    open var transportType: UInt32 { get throws { try value(kAudioBoxPropertyTransportType) } }
    open var hasAudio: Bool { get throws { try flag(kAudioBoxPropertyHasAudio) } }
    open var hasVideo: Bool { get throws { try flag(kAudioBoxPropertyHasVideo) } }
    open var hasMIDI: Bool { get throws { try flag(kAudioBoxPropertyHasMIDI) } }
    open var isProtected: Bool { get throws { try flag(kAudioBoxPropertyIsProtected) } }
    open var enabled: Bool { get throws { try flag(kAudioBoxPropertyAcquired) } }
    open var devices: [AudioHardwareDevice] { get throws { try objects(kAudioBoxPropertyDeviceList) } }
    open var clocks: [AudioHardwareClock] { get throws { try objects(kAudioBoxPropertyClockDeviceList) } }

    open func enable() throws { try setFlag(kAudioBoxPropertyAcquired, true) }
    open func disable() throws { try setFlag(kAudioBoxPropertyAcquired, false) }
}

open class AudioHardwarePlugin: AudioHardwareObject, @unchecked Sendable {
    public override init(id: AudioObjectID) { super.init(id: id) }

    open var bundleID: String { get throws { try string(kAudioPlugInPropertyBundleID) } }
    open var devices: [AudioHardwareDevice] { get throws { try objects(kAudioPlugInPropertyDeviceList) } }
    open var boxes: [AudioHardwareBox] { get throws { try objects(kAudioPlugInPropertyBoxList) } }
    open var clocks: [AudioHardwareClock] { get throws { try objects(kAudioPlugInPropertyClockDeviceList) } }

    open func device(forUID UID: String) throws -> AudioHardwareDevice? { try object(kAudioPlugInPropertyTranslateUIDToDevice, for: UID) }
    open func box(forUID UID: String) throws -> AudioHardwareBox? { try object(kAudioPlugInPropertyTranslateUIDToBox, for: UID) }
    open func clock(forUID UID: String) throws -> AudioHardwareClock? { try object(kAudioPlugInPropertyTranslateUIDToClockDevice, for: UID) }
}

open class AudioHardwareProcess: AudioHardwareObject, @unchecked Sendable {
    public override init(id: AudioObjectID) { super.init(id: id) }

    open var pid: pid_t { get throws { try value(kAudioProcessPropertyPID) } }
    open var bundleID: String? { get throws { try reference(kAudioProcessPropertyBundleID) as? String } }
    open var devices: [AudioHardwareDevice] { get throws { try objects(kAudioProcessPropertyDevices) } }
    open var isRunning: Bool { get throws { try flag(kAudioProcessPropertyIsRunning) } }
    open var isRunningInput: Bool { get throws { try flag(kAudioProcessPropertyIsRunningInput) } }
    open var isRunningOutput: Bool { get throws { try flag(kAudioProcessPropertyIsRunningOutput) } }
}

open class AudioHardwareTap: AudioHardwareObject, @unchecked Sendable {
    public override init(id: AudioObjectID) { super.init(id: id) }

    open var uid: String { get throws { try string(kAudioTapPropertyUID) } }
    open var description: CATapDescription {
        get throws {
            guard let description = try reference(kAudioTapPropertyDescription) as? CATapDescription
            else { throw AudioHardwareError(kAudioHardwareUnspecifiedError) }
            return description
        }
    }
    open var format: AudioStreamBasicDescription { get throws { try value(kAudioTapPropertyFormat) } }

    open func setDescription(_ description: CATapDescription) throws { try setObject(kAudioTapPropertyDescription, description) }
}
