// SPDX-License-Identifier: MIT OR Apache-2.0
// The sizes, timings and attachments of a buffer's samples, as values.
import Foundation

extension CMSampleBuffer {
    public struct HEVCTemporalInfo: Equatable, Sendable {
        public var temporalLayerID: Int
        public var profileSpace: Int
        public var tierFlag: Int
        public var profileIndex: Int
        public var profileCompatibilityFlags: Data?
        public var constraintIndicatorFlags: Data?
        public var levelIndex: Int

        public init(temporalLayerID: Int, profileSpace: Int, tierFlag: Int, profileIndex: Int, profileCompatibilityFlags: Data?,
                    constraintIndicatorFlags: Data?, levelIndex: Int) {
            self.temporalLayerID = temporalLayerID
            self.profileSpace = profileSpace
            self.tierFlag = tierFlag
            self.profileIndex = profileIndex
            self.profileCompatibilityFlags = profileCompatibilityFlags
            self.constraintIndicatorFlags = constraintIndicatorFlags
            self.levelIndex = levelIndex
        }

        fileprivate init?(_ d: [String: Any]) {
            func number(_ key: CFString) -> Int { d[key as String] as? Int ?? 0 }
            self.init(temporalLayerID: number(kCMHEVCTemporalLevelInfoKey_TemporalLevel), profileSpace: number(kCMHEVCTemporalLevelInfoKey_ProfileSpace),
                      tierFlag: number(kCMHEVCTemporalLevelInfoKey_TierFlag), profileIndex: number(kCMHEVCTemporalLevelInfoKey_ProfileIndex),
                      profileCompatibilityFlags: d[kCMHEVCTemporalLevelInfoKey_ProfileCompatibilityFlags as String] as? Data,
                      constraintIndicatorFlags: d[kCMHEVCTemporalLevelInfoKey_ConstraintIndicatorFlags as String] as? Data,
                      levelIndex: number(kCMHEVCTemporalLevelInfoKey_LevelIndex))
        }

        fileprivate var dictionary: NSDictionary {
            let d: NSMutableDictionary = [
                kCMHEVCTemporalLevelInfoKey_TemporalLevel: temporalLayerID, kCMHEVCTemporalLevelInfoKey_ProfileSpace: profileSpace,
                kCMHEVCTemporalLevelInfoKey_TierFlag: tierFlag, kCMHEVCTemporalLevelInfoKey_ProfileIndex: profileIndex,
                kCMHEVCTemporalLevelInfoKey_LevelIndex: levelIndex,
            ]
            if let profileCompatibilityFlags { d[kCMHEVCTemporalLevelInfoKey_ProfileCompatibilityFlags] = profileCompatibilityFlags }
            if let constraintIndicatorFlags { d[kCMHEVCTemporalLevelInfoKey_ConstraintIndicatorFlags] = constraintIndicatorFlags }
            return d
        }
    }

    /// One sample's attachments, as a value of their own.
    public struct SampleAttachments: Sendable, Equatable {
        public private(set) var dictionaryRepresentation: [String: any Sendable]

        public init(_ dictionaryRepresentation: [String: any Sendable] = [:]) { self.dictionaryRepresentation = dictionaryRepresentation }

        public static func == (a: SampleAttachments, b: SampleAttachments) -> Bool {
            (a.dictionaryRepresentation as NSDictionary).isEqual(b.dictionaryRepresentation as NSDictionary)
        }

        public subscript(rawAttachment key: String) -> (any Sendable)? {
            get { dictionaryRepresentation[key] }
            set { dictionaryRepresentation[key] = newValue }
        }

        private subscript<Value>(key: CFString) -> Value? {
            get { dictionaryRepresentation[key as String] as? Value }
            set { dictionaryRepresentation[key as String] = newValue }
        }

        private subscript(flag key: CFString) -> Bool? {
            get { dictionaryRepresentation[key as String] as? Bool }
            set { dictionaryRepresentation[key as String] = newValue.map { NSNumber(value: $0) } }
        }

        /// A flag that is false when absent, and absent when false.
        private subscript(set key: CFString) -> Bool {
            get { self[flag: key] ?? false }
            set { self[flag: key] = newValue ? true : nil }
        }

        public var isNotSync: Bool {
            get { self[set: kCMSampleAttachmentKey_NotSync] }
            set { self[set: kCMSampleAttachmentKey_NotSync] = newValue }
        }
        public var isPartialSync: Bool {
            get { self[set: kCMSampleAttachmentKey_PartialSync] }
            set { self[set: kCMSampleAttachmentKey_PartialSync] = newValue }
        }
        public var hasRedundantCoding: Bool? {
            get { self[flag: kCMSampleAttachmentKey_HasRedundantCoding] }
            set { self[flag: kCMSampleAttachmentKey_HasRedundantCoding] = newValue }
        }
        public var isDependedOnByOthers: Bool? {
            get { self[flag: kCMSampleAttachmentKey_IsDependedOnByOthers] }
            set { self[flag: kCMSampleAttachmentKey_IsDependedOnByOthers] = newValue }
        }
        public var dependsOnOthers: Bool? {
            get { self[flag: kCMSampleAttachmentKey_DependsOnOthers] }
            set { self[flag: kCMSampleAttachmentKey_DependsOnOthers] = newValue }
        }
        public var earlierDisplayTimesAllowed: Bool? {
            get { self[flag: kCMSampleAttachmentKey_EarlierDisplayTimesAllowed] }
            set { self[flag: kCMSampleAttachmentKey_EarlierDisplayTimesAllowed] = newValue }
        }
        public var displayImmediately: Bool {
            get { self[set: kCMSampleAttachmentKey_DisplayImmediately] }
            set { self[set: kCMSampleAttachmentKey_DisplayImmediately] = newValue }
        }
        public var doNotDisplay: Bool {
            get { self[set: kCMSampleAttachmentKey_DoNotDisplay] }
            set { self[set: kCMSampleAttachmentKey_DoNotDisplay] = newValue }
        }
        public var hevcTemporalInfo: HEVCTemporalInfo? {
            get { (self[kCMSampleAttachmentKey_HEVCTemporalLevelInfo] as [String: Any]?).flatMap(HEVCTemporalInfo.init) }
            set { self[kCMSampleAttachmentKey_HEVCTemporalLevelInfo] = newValue?.dictionary }
        }
        public var hevcTemporalSubLayerAccess: Bool {
            get { self[set: kCMSampleAttachmentKey_HEVCTemporalSubLayerAccess] }
            set { self[set: kCMSampleAttachmentKey_HEVCTemporalSubLayerAccess] = newValue }
        }
        public var hevcStepwiseTemporalSubLayerAccess: Bool {
            get { self[set: kCMSampleAttachmentKey_HEVCStepwiseTemporalSubLayerAccess] }
            set { self[set: kCMSampleAttachmentKey_HEVCStepwiseTemporalSubLayerAccess] = newValue }
        }
        public var hevcSyncSampleNALUnitType: Int? {
            get { self[kCMSampleAttachmentKey_HEVCSyncSampleNALUnitType] }
            set { self[kCMSampleAttachmentKey_HEVCSyncSampleNALUnitType] = newValue }
        }
        public var audioIndependentSampleDecoderRefreshCount: Int? {
            get { self[kCMSampleAttachmentKey_AudioIndependentSampleDecoderRefreshCount] }
            set { self[kCMSampleAttachmentKey_AudioIndependentSampleDecoderRefreshCount] = newValue }
        }
        public var cryptorSubsampleAuxiliaryData: Data? {
            get { self[kCMSampleAttachmentKey_CryptorSubsampleAuxiliaryData] }
            set { self[kCMSampleAttachmentKey_CryptorSubsampleAuxiliaryData] = newValue.map { $0 as NSData } }
        }
        public var hdr10PlusPerFrameData: Data? {
            get { self[kCMSampleAttachmentKey_HDR10PlusPerFrameData] }
            set { self[kCMSampleAttachmentKey_HDR10PlusPerFrameData] = newValue.map { $0 as NSData } }
        }
        public var postDecodeProcessingMetadata: [String: any Sendable]? {
            get { (self[kCMSampleAttachmentKey_PostDecodeProcessingMetadata] as [String: Any]?).map { unsafeBitCast($0, to: [String: any Sendable].self) } }
            set { dictionaryRepresentation[kCMSampleAttachmentKey_PostDecodeProcessingMetadata as String] = newValue }
        }
    }

    public struct SampleProperties: Sendable, Equatable {
        public var size: Int?
        public var timing: CMSampleTimingInfo
        public var attachments: SampleAttachments

        public init(size: Int? = nil, timing: CMSampleTimingInfo, attachments: SampleAttachments = .init()) {
            self.size = size
            self.timing = timing
            self.attachments = attachments
        }
    }

    public enum SizePerSample: Sendable {
        case distinct([Int])
        case uniform(Int)
    }

    public enum TimingPerSample: Sendable {
        case distinct([CMSampleTimingInfo])
        case sequential(startingAt: CMSampleTimingInfo)

        @inlinable
        public static func sequential(presentationTimeOfFirstSample: CMTime, uniformDuration: CMTime, decodeTimeOfFirstSample: CMTime = .invalid) -> TimingPerSample {
            let first = CMSampleTimingInfo(duration: uniformDuration, presentationTimeStamp: presentationTimeOfFirstSample, decodeTimeStamp: decodeTimeOfFirstSample)
            return .sequential(startingAt: first)
        }
    }

    /// The properties of a buffer's samples. What all samples share is kept once, as sample
    /// buffers keep it.
    public struct SamplePropertiesCollection: Sendable, RandomAccessCollection, MutableCollection {
        public typealias Index = Int
        public typealias Indices = Range<Int>
        public typealias Element = SampleProperties

        public private(set) var count: Int
        public var sizes: SizePerSample? { didSet { checkCounts() } }
        public var timings: TimingPerSample? { didSet { checkCounts() } }
        public var attachments: [SampleAttachments]? { didSet { checkCounts() } }

        public init() { count = 0 }

        public init(sampleCount: Int, sizes: SizePerSample?, timings: TimingPerSample?, attachments: [SampleAttachments]? = nil) {
            count = sampleCount
            self.sizes = sizes
            self.timings = timings
            self.attachments = attachments
            checkCounts()
        }

        public init(_ elements: some Collection<Element>) {
            count = elements.count
            sizes = SizePerSample(packing: elements.map(\.size))
            timings = TimingPerSample(packing: elements.map(\.timing))
            let attachments = elements.map(\.attachments)
            self.attachments = attachments.contains { !$0.dictionaryRepresentation.isEmpty } ? attachments : nil
        }

        private func checkCounts() {
            if case .distinct(let sizes) = sizes { precondition(sizes.count == count, "one size for each sample") }
            if case .distinct(let timings) = timings { precondition(timings.count == count, "one timing for each sample") }
            if let attachments { precondition(attachments.count == count, "attachments for each sample") }
        }

        public var startIndex: Int { 0 }
        public var endIndex: Int { count }

        public subscript(position: Int) -> SampleProperties {
            get {
                precondition(position >= 0 && position < count, "index out of range")
                return SampleProperties(size: sizes?[position] == 0 ? nil : sizes?[position], timing: timings?[position] ?? CMSampleTimingInfo(),
                                        attachments: attachments?[position] ?? SampleAttachments())
            }
            set {
                let old = self[position]
                if newValue.size != old.size {
                    var each = (0..<count).map { sizes?[$0] }
                    each[position] = newValue.size
                    sizes = SizePerSample(packing: each)
                }
                if newValue.timing != old.timing {
                    var each = (0..<count).map { timings?[$0] ?? CMSampleTimingInfo() }
                    each[position] = newValue.timing
                    timings = TimingPerSample(packing: each)
                }
                if newValue.attachments != old.attachments {
                    var each = attachments ?? Array(repeating: SampleAttachments(), count: count)
                    each[position] = newValue.attachments
                    attachments = each
                }
            }
        }
    }
}

extension CMSampleBuffer.SizePerSample: ExpressibleByArrayLiteral, Equatable {
    public init(arrayLiteral elements: Int...) { self = .distinct(elements) }

    /// Nil when no sample says its size; those that don't among others that do count as 0.
    init?(packing sizes: [Int?]) {
        let known = sizes.compactMap { $0 }
        guard let first = known.first else { return nil }
        self = sizes.allSatisfy { $0 == first } ? .uniform(first) : .distinct(sizes.map { $0 ?? 0 })
    }

    subscript(sample: Int) -> Int {
        switch self {
        case .distinct(let sizes): return sizes[sample]
        case .uniform(let size): return size
        }
    }

    /// As sample buffers take them: a single entry stands for every sample.
    var entries: [Int] {
        switch self {
        case .distinct(let sizes): return sizes
        case .uniform(let size): return [size]
        }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.distinct(let a), .distinct(let b)): return a == b
        case (.uniform(let a), .uniform(let b)): return a == b
        case (.distinct(let sizes), .uniform(let size)), (.uniform(let size), .distinct(let sizes)): return sizes.allSatisfy { $0 == size }
        }
    }
}

extension CMSampleBuffer.TimingPerSample: ExpressibleByArrayLiteral, Equatable {
    public init(arrayLiteral elements: CMSampleTimingInfo...) { self = .distinct(elements) }

    init?(packing timings: [CMSampleTimingInfo]) {
        guard let first = timings.first else { return nil }
        let run = Self.sequential(startingAt: first)
        self = timings.indices.allSatisfy { timings[$0] == run[$0] } ? run : .distinct(timings)
    }

    /// A run's samples follow each other; only the first has the decode time given.
    subscript(sample: Int) -> CMSampleTimingInfo {
        switch self {
        case .distinct(let timings): return timings[sample]
        case .sequential(let first):
            guard sample > 0 else { return first }
            let start = first.presentationTimeStamp + CMTimeMultiply(first.duration, multiplier: Int32(sample))
            return CMSampleTimingInfo(duration: first.duration, presentationTimeStamp: start, decodeTimeStamp: .invalid)
        }
    }

    var entries: [CMSampleTimingInfo] {
        switch self {
        case .distinct(let timings): return timings
        case .sequential(let first): return [first]
        }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.distinct(let a), .distinct(let b)): return a == b
        case (.sequential(let a), .sequential(let b)): return a == b
        case (.distinct(let timings), .sequential), (.sequential, .distinct(let timings)):
            let run = if case .sequential = lhs { lhs } else { rhs }
            return timings.indices.allSatisfy { timings[$0] == run[$0] }
        }
    }
}

extension CMSampleBuffer.SamplePropertiesCollection: ExpressibleByArrayLiteral, Equatable {
    public typealias ArrayLiteralElement = Element

    @inlinable
    public init(arrayLiteral elements: Element...) { self.init(elements) }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.count == rhs.count && lhs.elementsEqual(rhs) }
}
