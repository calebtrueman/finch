// SPDX-License-Identifier: MIT OR Apache-2.0
// Clocks and timebases, and the protocol both keep time by.
import CoreAudio
import Dispatch
import Foundation

public struct CMSync: Sendable {}

public protocol CMSyncProtocol: Sendable {
    func rate<T: CMSyncProtocol>(relativeTo clockOrTimebase: T) -> Double
    func rateAndAnchorTime<T: CMSyncProtocol>(relativeTo clockOrTimebase: T) throws -> (rate: Double, anchorTime: CMTime, referenceTime: CMTime)
    func convertTime<T: CMSyncProtocol>(_ time: CMTime, to clockOrTimebase: T) -> CMTime
    func mightDrift<T: CMSyncProtocol>(relativeTo clockOrTimebase: T) -> Bool
    var time: CMTime { get }
}

private func rateAndAnchor(_ of: CMClockOrTimebase, _ to: CMClockOrTimebase) throws -> (rate: Double, anchorTime: CMTime, referenceTime: CMTime) {
    var rate = 0.0, anchor = CMTime.invalid, reference = CMTime.invalid
    try check(CMSyncGetRelativeRateAndAnchorTime(of, relativeTo: to, relativeRateOut: &rate, anchorTimeOut: &anchor,
                                                 relativeToAnchorTimeOut: &reference))
    return (rate, anchor, reference)
}

extension CMTimebase: CMSyncProtocol {
    public func rate<T: CMSyncProtocol>(relativeTo relativeToClockOrTimebase: T) -> Double {
        CMSyncGetRelativeRate(self, relativeTo: relativeToClockOrTimebase as CMClockOrTimebase)
    }

    public func rateAndAnchorTime<T: CMSyncProtocol>(relativeTo clockOrTimebase: T) throws
        -> (rate: Double, anchorTime: CMTime, referenceTime: CMTime) {
        try rateAndAnchor(self, clockOrTimebase as CMClockOrTimebase)
    }

    public func convertTime<T: CMSyncProtocol>(_ time: CMTime, to clockOrTimebase: T) -> CMTime {
        CMSyncConvertTime(time, from: self, to: clockOrTimebase as CMClockOrTimebase)
    }

    public func mightDrift<T: CMSyncProtocol>(relativeTo clockOrTimebase: T) -> Bool {
        CMSyncMightDrift(self, clockOrTimebase as CMClockOrTimebase)
    }
}

extension CMClock: CMSyncProtocol {
    public func rate<T: CMSyncProtocol>(relativeTo relativeToClockOrTimebase: T) -> Double {
        CMSyncGetRelativeRate(self, relativeTo: relativeToClockOrTimebase as CMClockOrTimebase)
    }

    public func rateAndAnchorTime<T: CMSyncProtocol>(relativeTo clockOrTimebase: T) throws
        -> (rate: Double, anchorTime: CMTime, referenceTime: CMTime) {
        try rateAndAnchor(self, clockOrTimebase as CMClockOrTimebase)
    }

    public func convertTime<T: CMSyncProtocol>(_ time: CMTime, to clockOrTimebase: T) -> CMTime {
        CMSyncConvertTime(time, from: self, to: clockOrTimebase as CMClockOrTimebase)
    }

    public func mightDrift<T: CMSyncProtocol>(relativeTo clockOrTimebase: T) -> Bool {
        CMSyncMightDrift(self, clockOrTimebase as CMClockOrTimebase)
    }
}

// MARK: - Clocks

extension CMClock {
    public static var typeID: CFTypeID { CMClockGetTypeID() }
    public static var hostTimeClock: CMClock { CMClockGetHostTimeClock() }
    public static func convertHostTimeToSystemUnits(_ hostTime: CMTime) -> UInt64 { CMClockConvertHostTimeToSystemUnits(hostTime) }
    public static func convertSystemUnitsToHostTime(_ systemUnits: UInt64) -> CMTime { CMClockMakeHostTimeFromSystemUnits(systemUnits) }

    public var time: CMTime { CMClockGetTime(self) }

    public func anchorTime() throws -> (anchorTime: CMTime, referenceTime: CMTime) {
        var anchor = CMTime.invalid, reference = CMTime.invalid
        try check(CMClockGetAnchorTime(self, clockTimeOut: &anchor, referenceClockTimeOut: &reference))
        return (anchor, reference)
    }

    public func mightDrift(relativeTo otherClock: CMClock) -> Bool { CMClockMightDrift(self, otherClock: otherClock) }
    public func invalidate() { CMClockInvalidate(self) }
}

/// Clocks that follow an audio device.
public protocol _CMAudioDeviceClockInitTrampoline: _CMInitTrampoline where T == CMClock {}

extension _CMAudioDeviceClockInitTrampoline {
    public init(audioDeviceUID: String?) throws {
        self.init(referencing: try make { CMAudioDeviceClockCreate(allocator: nil, deviceUID: audioDeviceUID as CFString?, clockOut: &$0) })
    }

    public init(audioDeviceID: AudioDeviceID) throws {
        self.init(referencing: try make { CMAudioDeviceClockCreateFromAudioDeviceID(allocator: nil, deviceID: audioDeviceID, clockOut: &$0) })
    }
}

extension CMClock: _CMAudioDeviceClockInitTrampoline {
    public typealias T = CMClock
}

extension CMClock {
    public func setAudioDeviceUID(_ deviceUID: String?) throws {
        try check(CMAudioDeviceClockSetAudioDeviceUID(self, deviceUID: deviceUID as CFString?))
    }

    public func setAudioDeviceID(_ deviceID: AudioDeviceID) throws { try check(CMAudioDeviceClockSetAudioDeviceID(self, deviceID: deviceID)) }

    public func audioDevice() throws -> (deviceUID: String?, deviceID: AudioDeviceID, trackingDefaultDevice: Bool) {
        var uid: CFString?
        var id = AudioDeviceID(kAudioObjectUnknown)
        var tracking: DarwinBoolean = false
        try check(CMAudioDeviceClockGetAudioDevice(self, deviceUIDOut: &uid, deviceIDOut: &id, trackingDefaultDeviceOut: &tracking))
        return (uid as String?, id, tracking.boolValue)
    }
}

// MARK: - Timebases

public protocol _CMTimebaseInitTrampoline: _CMInitTrampoline where T == CMTimebase {}

extension _CMTimebaseInitTrampoline {
    public init(sourceClock: CMClock) throws {
        self.init(referencing: try make { CMTimebaseCreateWithSourceClock(allocator: nil, sourceClock: sourceClock, timebaseOut: &$0) })
    }

    @available(macOS, introduced: 10.15, deprecated: 12.0, renamed: "init(sourceClock:)")
    public init(masterClock: CMClock) throws { try self.init(sourceClock: masterClock) }

    public init(sourceTimebase: CMTimebase) throws {
        self.init(referencing: try make { CMTimebaseCreateWithSourceTimebase(allocator: nil, sourceTimebase: sourceTimebase, timebaseOut: &$0) })
    }

    @available(macOS, introduced: 10.15, deprecated: 12.0, renamed: "init(sourceTimebase:)")
    public init(masterTimebase: CMTimebase) throws { try self.init(sourceTimebase: masterTimebase) }
}

extension CMTimebase: _CMTimebaseInitTrampoline {
    public typealias T = CMTimebase
}

extension CMTimebase {
    public static var typeID: CFTypeID { CMTimebaseGetTypeID() }

    public var sourceTimebase: CMTimebase? { CMTimebaseCopySourceTimebase(self) }
    @available(macOS, introduced: 10.15, deprecated: 12.0, renamed: "sourceTimebase")
    public var masterTimebase: CMTimebase? { sourceTimebase }

    public var sourceClock: CMClock? { CMTimebaseCopySourceClock(self) }
    @available(macOS, introduced: 10.15, deprecated: 12.0, renamed: "sourceClock")
    public var masterClock: CMClock? { sourceClock }

    /// The clock or timebase this one runs by.
    public var source: any CMSyncProtocol {
        get {
            if let timebase = sourceTimebase { return timebase }
            return sourceClock!
        }
        set {
            let object = newValue as AnyObject
            if CFGetTypeID(object) == CMTimebase.typeID {
                CMTimebaseSetSourceTimebase(self, object as! CMTimebase)
            } else {
                CMTimebaseSetSourceClock(self, object as! CMClock)
            }
        }
    }

    @available(macOS, introduced: 10.15, deprecated: 12.0, renamed: "source")
    public var master: any CMSyncProtocol {
        get { source }
        set { source = newValue }
    }

    public var ultimateSourceClock: CMClock { CMTimebaseCopyUltimateSourceClock(self) }
    @available(macOS, introduced: 10.15, deprecated: 12.0, renamed: "ultimateSourceClock")
    public var ultimateMasterClock: CMClock { ultimateSourceClock }

    public var time: CMTime { CMTimebaseGetTime(self) }

    public func time(withTimescale timescale: CMTimeScale, rounding: CMTimeRoundingMethod = .default) -> CMTime {
        CMTimebaseGetTimeWithTimeScale(self, timescale: timescale, method: rounding)
    }

    public func setTime(_ time: CMTime) throws { try check(CMTimebaseSetTime(self, time: time)) }

    public func setAnchorTime(_ anchorTime: CMTime, referenceTime: CMTime) throws {
        try check(CMTimebaseSetAnchorTime(self, timebaseTime: anchorTime, immediateSourceTime: referenceTime))
    }

    public var rate: Double { CMTimebaseGetRate(self) }

    public var timeAndRate: (time: CMTime, rate: Double) {
        var time = CMTime.invalid, rate = 0.0
        CMTimebaseGetTimeAndRate(self, timeOut: &time, rateOut: &rate)
        return (time, rate)
    }

    public func setRate(_ rate: Double) throws { try check(CMTimebaseSetRate(self, rate: rate)) }

    public func setRateAndAnchorTime(rate: Double, anchorTime: CMTime, referenceTime: CMTime) throws {
        try check(CMTimebaseSetRateAndAnchorTime(self, rate: rate, anchorTime: anchorTime, immediateSourceTime: referenceTime))
    }

    public var effectiveRate: Double { CMTimebaseGetEffectiveRate(self) }

    public static let veryLongTimeInterval: CFTimeInterval = 256 * 365 * 24 * 60 * 60
    public static let farFuture: CFAbsoluteTime = veryLongTimeInterval

    public func addTimer(_ timer: Timer, on runloop: RunLoop) throws {
        try check(CMTimebaseAddTimer(self, timer: timer as CFRunLoopTimer, runloop: runloop.getCFRunLoop()))
    }

    public func removeTimer(_ timer: Timer) throws { try check(CMTimebaseRemoveTimer(self, timer: timer as CFRunLoopTimer)) }

    public func setTimerNextFireTime(_ timer: Timer, fireTime: CMTime) throws {
        try check(CMTimebaseSetTimerNextFireTime(self, timer: timer as CFRunLoopTimer, fireTime: fireTime, flags: 0))
    }

    public func setTimerToFireImmediately(_ timer: Timer) throws {
        try check(CMTimebaseSetTimerToFireImmediately(self, timer: timer as CFRunLoopTimer))
    }

    public func addTimer<T: DispatchSourceTimer>(_ timer: T) throws {
        try check(CMTimebaseAddTimerDispatchSource(self, timerSource: timer as! DispatchSource))
    }

    public func removeTimer<T: DispatchSourceTimer>(_ timer: T) throws {
        try check(CMTimebaseRemoveTimerDispatchSource(self, timerSource: timer as! DispatchSource))
    }

    public func setTimerNextFireTime<T: DispatchSourceTimer>(_ timer: T, fireTime: CMTime) throws {
        try check(CMTimebaseSetTimerDispatchSourceNextFireTime(self, timerSource: timer as! DispatchSource, fireTime: fireTime, flags: 0))
    }

    public func setTimerToFireImmediately<T: DispatchSourceTimer>(_ timer: T) throws {
        try check(CMTimebaseSetTimerDispatchSourceToFireImmediately(self, timerSource: timer as! DispatchSource))
    }

    public func notificationBarrier() throws { try check(CMTimebaseNotificationBarrier(self)) }

    public static let effectiveRateChanged = NSNotification.Name(rawValue: kCMTimebaseNotification_EffectiveRateChanged as String)
    public static let timeJumped = NSNotification.Name(rawValue: kCMTimebaseNotification_TimeJumped as String)

    public struct NotificationKey: _CMObjectiveCBridgeableWithRawValue, @unchecked Sendable {
        public typealias RawValue = CFString
        public typealias _ObjectiveCType = CFString
        public var rawValue: CFString
        public init(rawValue: CFString) { self.rawValue = rawValue }

        public static let eventTime = Self(rawValue: kCMTimebaseNotificationKey_EventTime)
    }
}

@available(macOS, introduced: 10.8, deprecated: 12.0, renamed: "CMTimebaseSetAnchorTime(_:timebaseTime:immediateSourceTime:)")
@_alwaysEmitIntoClient
public func CMTimebaseSetAnchorTime(_ timebase: CMTimebase, timebaseTime: CMTime, immediateMasterTime: CMTime) {
    CMTimebaseSetAnchorTime(timebase, timebaseTime: timebaseTime, immediateSourceTime: immediateMasterTime)
}

@available(macOS, introduced: 10.8, deprecated: 12.0, renamed: "CMTimebaseSetRateAndAnchorTime(_:rate:anchorTime:immediateSourceTime:)")
@_alwaysEmitIntoClient
public func CMTimebaseSetRateAndAnchorTime(_ timebase: CMTimebase, rate: Double, anchorTime: CMTime, immediateMasterTime: CMTime) {
    CMTimebaseSetRateAndAnchorTime(timebase, rate: rate, anchorTime: anchorTime, immediateSourceTime: immediateMasterTime)
}
