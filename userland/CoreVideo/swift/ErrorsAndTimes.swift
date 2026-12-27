// SPDX-License-Identifier: MIT OR Apache-2.0
// CVReturn as a Swift error, and Swift's initializers and option sets for CoreVideo's times.
import Foundation

@frozen
public struct CVError: Error, RawRepresentable, Hashable, CustomStringConvertible, BitwiseCopyable {
    public var rawValue: CVReturn

    /// Nil for success.
    public init?(rawValue: CVReturn) {
        guard rawValue != kCVReturnSuccess else { return nil }
        self.rawValue = rawValue
    }

    private init(_ code: CVReturn) { rawValue = code }

    public static func check(_ status: CVReturn) throws(CVError) {
        if let error = CVError(rawValue: status) { throw error }
    }

    public var description: String { "\(Self.names[rawValue] ?? "Unknown") (\(rawValue))" }
    public var errorDescription: String? { NSError(domain: NSOSStatusErrorDomain, code: Int(rawValue)).localizedDescription }

    private static let names: [CVReturn: String] = [
        kCVReturnError: "kCVReturnError", kCVReturnInvalidArgument: "kCVReturnInvalidArgument",
        kCVReturnAllocationFailed: "kCVReturnAllocationFailed", kCVReturnUnsupported: "kCVReturnUnsupported",
        kCVReturnInvalidDisplay: "kCVReturnInvalidDisplay", kCVReturnDisplayLinkAlreadyRunning: "kCVReturnDisplayLinkAlreadyRunning",
        kCVReturnDisplayLinkNotRunning: "kCVReturnDisplayLinkNotRunning",
        kCVReturnDisplayLinkCallbacksNotSet: "kCVReturnDisplayLinkCallbacksNotSet", kCVReturnInvalidPixelFormat: "kCVReturnInvalidPixelFormat",
        kCVReturnInvalidSize: "kCVReturnInvalidSize", kCVReturnInvalidPixelBufferAttributes: "kCVReturnInvalidPixelBufferAttributes",
        kCVReturnPixelBufferNotOpenGLCompatible: "kCVReturnPixelBufferNotOpenGLCompatible",
        kCVReturnPixelBufferNotMetalCompatible: "kCVReturnPixelBufferNotMetalCompatible",
        kCVReturnWouldExceedAllocationThreshold: "kCVReturnWouldExceedAllocationThreshold",
        kCVReturnPoolAllocationFailed: "kCVReturnPoolAllocationFailed", kCVReturnInvalidPoolAttributes: "kCVReturnInvalidPoolAttributes",
        kCVReturnRetry: "kCVReturnRetry",
    ]

    public static let internalError = CVError(kCVReturnError)
    public static let invalidArgument = CVError(kCVReturnInvalidArgument)
    public static let allocationFailed = CVError(kCVReturnAllocationFailed)
    public static let unsupported = CVError(kCVReturnUnsupported)
    public static let invalidPixelFormat = CVError(kCVReturnInvalidPixelFormat)
    public static let invalidSize = CVError(kCVReturnInvalidSize)
    public static let invalidPixelBufferAttributes = CVError(kCVReturnInvalidPixelBufferAttributes)
    public static let pixelBufferNotMetalCompatible = CVError(kCVReturnPixelBufferNotMetalCompatible)
    public static let wouldExceedAllocationThreshold = CVError(kCVReturnWouldExceedAllocationThreshold)
    public static let poolAllocationFailed = CVError(kCVReturnPoolAllocationFailed)
    public static let invalidPoolAttributes = CVError(kCVReturnInvalidPoolAttributes)
    public static let retry = CVError(kCVReturnRetry)
}

extension CVTime {
    public init(timeValue: Int64, timeScale: Int32) {
        precondition(timeScale > 0 || timeValue == 0, "a time needs a time scale")
        self.init(timeValue: timeValue, timeScale: timeScale, flags: 0)
    }

    public var flagOptions: CVTimeFlags {
        get { CVTimeFlags(rawValue: flags) }
        set { flags = newValue.rawValue }
    }

    public static var zero: CVTime { kCVZeroTime }
    public static var indefinite: CVTime { kCVIndefiniteTime }
}

extension CVSMPTETime {
    public init(subframes: Int16, subframeDivisor: Int16, counter: UInt32, type: CVSMPTETimeType, flags: CVSMPTETimeFlags = .valid,
                hours: Int16, minutes: Int16, seconds: Int16, frames: Int16) {
        self.init()
        (self.subframes, self.subframeDivisor, self.counter) = (subframes, subframeDivisor, counter)
        (self.hours, self.minutes, self.seconds, self.frames) = (hours, minutes, seconds, frames)
        typeOptions = type
        flagOptions = flags
    }

    public var typeOptions: CVSMPTETimeType {
        get { CVSMPTETimeType(rawValue: type)! }
        set { type = newValue.rawValue }
    }

    public var flagOptions: CVSMPTETimeFlags {
        get { CVSMPTETimeFlags(rawValue: flags) }
        set { flags = newValue.rawValue }
    }
}

extension CVTimeStamp {
    /// Each part given is marked valid.
    public init(videoTime: CVTime? = nil, hostTime: UInt64? = nil, rateScaler: Double? = nil, videoRefreshPeriod: Int64? = nil,
                smpteTime: CVSMPTETime? = nil, topField: Bool = false, bottomField: Bool = false) {
        self.init()
        var valid: CVTimeStampFlags = []
        if let videoTime { (self.videoTime, videoTimeScale) = (videoTime.timeValue, videoTime.timeScale); valid.insert(.videoTimeValid) }
        if let hostTime { self.hostTime = hostTime; valid.insert(.hostTimeValid) }
        if let rateScaler { rateScalar = rateScaler; valid.insert(.rateScalarValid) }
        if let videoRefreshPeriod { self.videoRefreshPeriod = videoRefreshPeriod; valid.insert(.videoRefreshPeriodValid) }
        if let smpteTime { self.smpteTime = smpteTime; valid.insert(.smpteTimeValid) }
        if topField { valid.insert(.topField) }
        if bottomField { valid.insert(.bottomField) }
        flagOptions = valid
    }

    public var flagOptions: CVTimeStampFlags {
        get { CVTimeStampFlags(rawValue: flags) }
        set { flags = newValue.rawValue }
    }
}
