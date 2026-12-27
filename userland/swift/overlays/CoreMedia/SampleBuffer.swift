// SPDX-License-Identifier: MIT OR Apache-2.0
// Sample buffers: making them, their timing, sizes, readiness and per-sample attachments.
import CoreAudio
import CoreVideo
import Foundation

public protocol _CMSampleBufferInitTrampoline: _CMInitTrampoline where T == CMSampleBuffer {}

extension _CMSampleBufferInitTrampoline {
    public init(dataBuffer: CMBlockBuffer?, formatDescription: CMFormatDescription?, numSamples: CMItemCount, sampleTimings: [CMSampleTimingInfo],
                sampleSizes: [Int]) throws {
        self.init(referencing: try make {
            CMSampleBufferCreateReady(allocator: nil, dataBuffer: dataBuffer, formatDescription: formatDescription, sampleCount: numSamples,
                                      sampleTimingEntryCount: sampleTimings.count, sampleTimingArray: sampleTimings,
                                      sampleSizeEntryCount: sampleSizes.count, sampleSizeArray: sampleSizes, sampleBufferOut: &$0)
        })
    }

    public init(dataBuffer: CMBlockBuffer?, dataReady: Bool = false, formatDescription: CMFormatDescription?, numSamples: CMItemCount,
                sampleTimings: [CMSampleTimingInfo], sampleSizes: [Int], makeDataReadyHandler: @escaping CMSampleBufferMakeDataReadyHandler) throws {
        self.init(referencing: try make {
            CMSampleBufferCreateWithMakeDataReadyHandler(
                nil, dataBuffer, dataReady, formatDescription, numSamples,
                sampleTimings.count, sampleTimings, sampleSizes.count,
                sampleSizes, &$0, makeDataReadyHandler)
        })
    }

    public init(dataBuffer: CMBlockBuffer?, formatDescription: CMFormatDescription, numSamples: CMItemCount, presentationTimeStamp: CMTime,
                packetDescriptions: [AudioStreamPacketDescription]) throws {
        let packets = packetDescriptions.isEmpty ? nil : packetDescriptions
        self.init(referencing: try make {
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: nil, dataBuffer: dataBuffer!, formatDescription: formatDescription, sampleCount: numSamples,
                presentationTimeStamp: presentationTimeStamp, packetDescriptions: packets, sampleBufferOut: &$0)
        })
    }

    public init(dataBuffer: CMBlockBuffer?, dataReady: Bool = false, formatDescription: CMFormatDescription, numSamples: CMItemCount,
                presentationTimeStamp: CMTime, packetDescriptions: [AudioStreamPacketDescription],
                makeDataReadyHandler: @escaping CMSampleBufferMakeDataReadyHandler) throws {
        let packets = packetDescriptions.isEmpty ? nil : packetDescriptions
        self.init(referencing: try make {
            CMAudioSampleBufferCreateWithPacketDescriptionsAndMakeDataReadyHandler(
                nil, dataBuffer, dataReady, formatDescription, numSamples,
                presentationTimeStamp, packets, &$0,
                makeDataReadyHandler)
        })
    }

    public init(imageBuffer: CVImageBuffer, formatDescription: CMVideoFormatDescription, sampleTiming: CMSampleTimingInfo) throws {
        var timing = sampleTiming
        self.init(referencing: try make {
            CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: imageBuffer, formatDescription: formatDescription,
                                                     sampleTiming: &timing, sampleBufferOut: &$0)
        })
    }

    public init(taggedBuffers: [CMTaggedBuffer], presentationTimeStamp: CMTime, duration: CMTime,
                formatDescription: CMTaggedBufferGroupFormatDescription) {
        self.init(referencing: try! make {
            __CMSampleBufferCreateForTaggedBufferGroup(nil, CMTaggedBuffer.group(taggedBuffers), presentationTimeStamp, duration, formatDescription, &$0)
        })
    }

    public init(imageBuffer: CVImageBuffer, dataReady: Bool = false, formatDescription: CMVideoFormatDescription, sampleTiming: CMSampleTimingInfo,
                makeDataReadyHandler: @escaping CMSampleBufferMakeDataReadyHandler) throws {
        var timing = sampleTiming
        self.init(referencing: try make {
            CMSampleBufferCreateForImageBufferWithMakeDataReadyHandler(
                nil, imageBuffer, dataReady, formatDescription, &timing,
                &$0, makeDataReadyHandler)
        })
    }

    public init(copying sampleBuffer: CMSampleBuffer) throws {
        self.init(referencing: try make { CMSampleBufferCreateCopy(allocator: nil, sampleBuffer: sampleBuffer, sampleBufferOut: &$0) })
    }

    public init(copying sampleBuffer: CMSampleBuffer, withNewTiming sampleTimings: [CMSampleTimingInfo]) throws {
        self.init(referencing: try make {
            CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sampleBuffer, sampleTimingEntryCount: sampleTimings.count,
                                                  sampleTimingArray: sampleTimings, sampleBufferOut: &$0)
        })
    }

    public init(copying sampleBuffer: CMSampleBuffer, forRange range: Range<Int>) throws {
        self.init(referencing: try make {
            CMSampleBufferCopySampleBufferForRange(allocator: nil, sampleBuffer: sampleBuffer,
                                                   sampleRange: CFRange(location: range.lowerBound, length: range.count), sampleBufferOut: &$0)
        })
    }
}

extension CMSampleBuffer: _CMSampleBufferInitTrampoline {
    public typealias T = CMSampleBuffer
}

extension CMSampleBuffer {
    public struct Flags: OptionSet, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }

        public static let audioBufferListAssure16ByteAlignment = Self(rawValue: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment)
    }

    public static var typeID: CFTypeID { CMSampleBufferGetTypeID() }

    // MARK: Contents

    public func setDataBuffer(_ dataBuffer: CMBlockBuffer) throws { try check(CMSampleBufferSetDataBuffer(self, newValue: dataBuffer)) }
    public var dataBuffer: CMBlockBuffer? { CMSampleBufferGetDataBuffer(self) }
    public var imageBuffer: CVImageBuffer? { CMSampleBufferGetImageBuffer(self) }
    public var taggedBuffers: [CMTaggedBuffer]? { __CMSampleBufferGetTaggedBufferGroup(self).map(CMTaggedBuffer.buffers) }

    public func setDataBuffer(fromAudioBufferList bufferList: UnsafePointer<AudioBufferList>, blockBufferMemoryAllocator: CFAllocator? = kCFAllocatorDefault,
                              flags: Flags = []) throws {
        try check(CMSampleBufferSetDataBufferFromAudioBufferList(self, blockBufferAllocator: nil, blockBufferMemoryAllocator: blockBufferMemoryAllocator,
                                                                 flags: flags.rawValue, bufferList: bufferList))
    }

    /// The samples as audio buffers. The block buffer that holds them lasts as long as the body.
    public func withAudioBufferList<R>(blockBufferMemoryAllocator: CFAllocator? = kCFAllocatorDefault, flags: Flags = [],
                                       body: (UnsafeMutableAudioBufferListPointer, CMBlockBuffer) throws -> R) throws -> R {
        var size = 0
        try check(CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            self, bufferListSizeNeededOut: &size, bufferListOut: nil, bufferListSize: 0, blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil, flags: flags.rawValue, blockBufferOut: nil))
        let memory = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { memory.deallocate() }
        let list = memory.bindMemory(to: AudioBufferList.self, capacity: 1)
        let block: CMBlockBuffer = try make {
            CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
                self, bufferListSizeNeededOut: nil, bufferListOut: list, bufferListSize: size, blockBufferAllocator: nil,
                blockBufferMemoryAllocator: blockBufferMemoryAllocator, flags: flags.rawValue, blockBufferOut: &$0)
        }
        return try withExtendedLifetime(block) { try body(UnsafeMutableAudioBufferListPointer(list), block) }
    }

    public func audioStreamPacketDescriptions() throws -> [AudioStreamPacketDescription] { try withUnsafeAudioStreamPacketDescriptions(Array.init) }

    public func withUnsafeAudioStreamPacketDescriptions<R>(_ body: (UnsafeBufferPointer<AudioStreamPacketDescription>) throws -> R) throws -> R {
        var pointer: UnsafePointer<AudioStreamPacketDescription>?
        var size = 0
        try check(CMSampleBufferGetAudioStreamPacketDescriptionsPtr(self, packetDescriptionsPointerOut: &pointer, sizeOut: &size))
        return try body(UnsafeBufferPointer(start: pointer, count: pointer == nil ? 0 : size / MemoryLayout<AudioStreamPacketDescription>.stride))
    }

    public func copyPCMData(fromRange range: Range<Int>, into bufferList: UnsafeMutablePointer<AudioBufferList>) throws {
        try check(CMSampleBufferCopyPCMDataIntoAudioBufferList(self, at: Int32(range.lowerBound), frameCount: Int32(range.count), into: bufferList))
    }

    // MARK: Readiness

    public enum DataReadiness: Hashable, Sendable {
        case notReady
        case ready
        case failed(OSStatus)
    }

    public var dataReadiness: DataReadiness {
        var status = noErr
        if CMSampleBufferHasDataFailed(self, statusOut: &status) { return .failed(status) }
        return CMSampleBufferDataIsReady(self) ? .ready : .notReady
    }

    public func setDataReadiness(_ newValue: DataReadiness) throws {
        switch newValue {
        case .notReady: throw NSError(domain: NSOSStatusErrorDomain, code: Int(kCMSampleBufferError_RequiredParameterMissing))
        case .ready: try check(CMSampleBufferSetDataReady(self))
        case .failed(let status): try check(CMSampleBufferSetDataFailed(self, status: status))
        }
    }

    public func makeDataReady() throws { try check(CMSampleBufferMakeDataReady(self)) }
    public func trackDataReadiness(_ sampleBufferToTrack: CMSampleBuffer) throws {
        try check(CMSampleBufferTrackDataReadiness(self, sampleBufferToTrack: sampleBufferToTrack))
    }

    public func invalidate() throws { try check(CMSampleBufferInvalidate(self)) }

    public func setInvalidateHandler(_ body: @escaping (CMSampleBuffer) throws -> Void) throws {
        try check(CMSampleBufferSetInvalidateHandler(self) { buffer in try? body(buffer) })
    }

    public var isValid: Bool { CMSampleBufferIsValid(self) }

    // MARK: Timing and sizes

    public var numSamples: Int { CMSampleBufferGetNumSamples(self) }
    public var duration: CMTime { CMSampleBufferGetDuration(self) }
    public var presentationTimeStamp: CMTime { CMSampleBufferGetPresentationTimeStamp(self) }
    public var decodeTimeStamp: CMTime { CMSampleBufferGetDecodeTimeStamp(self) }
    public var outputDuration: CMTime { CMSampleBufferGetOutputDuration(self) }
    public var outputPresentationTimeStamp: CMTime { CMSampleBufferGetOutputPresentationTimeStamp(self) }
    public func setOutputPresentationTimeStamp(_ pts: CMTime) throws { try check(CMSampleBufferSetOutputPresentationTimeStamp(self, newValue: pts)) }
    public var outputDecodeTimeStamp: CMTime { CMSampleBufferGetOutputDecodeTimeStamp(self) }

    /// One for each sample, or a single one for all.
    public func sampleTimingInfos() throws -> [CMSampleTimingInfo] {
        var count = 0
        try check(CMSampleBufferGetSampleTimingInfoArray(self, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count))
        var infos = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        try check(CMSampleBufferGetSampleTimingInfoArray(self, entryCount: count, arrayToFill: &infos, entriesNeededOut: nil))
        return infos
    }

    public func outputSampleTimingInfos() throws -> [CMSampleTimingInfo] {
        var count = 0
        try check(CMSampleBufferGetOutputSampleTimingInfoArray(self, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count))
        var infos = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        try check(CMSampleBufferGetOutputSampleTimingInfoArray(self, entryCount: count, arrayToFill: &infos, entriesNeededOut: nil))
        return infos
    }

    public func sampleTimingInfo(at sampleIndex: CMItemIndex) throws -> CMSampleTimingInfo {
        var info = CMSampleTimingInfo()
        try check(CMSampleBufferGetSampleTimingInfo(self, at: sampleIndex, timingInfoOut: &info))
        return info
    }

    /// One for each sample, or a single one for all.
    public func sampleSizes() throws -> [Int] {
        var count = 0
        try check(CMSampleBufferGetSampleSizeArray(self, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count))
        var sizes = [Int](repeating: 0, count: count)
        try check(CMSampleBufferGetSampleSizeArray(self, entryCount: count, arrayToFill: &sizes, entriesNeededOut: nil))
        return sizes
    }

    public func sampleSize(at sampleIndex: Int) -> Int { CMSampleBufferGetSampleSize(self, at: sampleIndex) }
    public var totalSampleSize: Int { CMSampleBufferGetTotalSampleSize(self) }
    public var formatDescription: CMFormatDescription? { CMSampleBufferGetFormatDescription(self) }

    // MARK: Per-sample attachments

    /// One sample's attachments. Changes go to the sample buffer.
    public struct PerSampleAttachmentsDictionary: Sequence {
        public struct Key: _CMObjectiveCBridgeableWithRawValue, @unchecked Sendable {
            public typealias _ObjectiveCType = CFString
            public typealias RawValue = CFString
            public var rawValue: CFString
            public init(rawValue: CFString) { self.rawValue = rawValue }

            public static let notSync = Self(rawValue: kCMSampleAttachmentKey_NotSync)
            public static let partialSync = Self(rawValue: kCMSampleAttachmentKey_PartialSync)
            public static let hasRedundantCoding = Self(rawValue: kCMSampleAttachmentKey_HasRedundantCoding)
            public static let isDependedOnByOthers = Self(rawValue: kCMSampleAttachmentKey_IsDependedOnByOthers)
            public static let dependsOnOthers = Self(rawValue: kCMSampleAttachmentKey_DependsOnOthers)
            public static let earlierDisplayTimesAllowed = Self(rawValue: kCMSampleAttachmentKey_EarlierDisplayTimesAllowed)
            public static let displayImmediately = Self(rawValue: kCMSampleAttachmentKey_DisplayImmediately)
            public static let doNotDisplay = Self(rawValue: kCMSampleAttachmentKey_DoNotDisplay)
            public static let hevcTemporalLevelInfo = Self(rawValue: kCMSampleAttachmentKey_HEVCTemporalLevelInfo)
            public static let hevcTemporalSubLayerAccess = Self(rawValue: kCMSampleAttachmentKey_HEVCTemporalSubLayerAccess)
            public static let hevcStepwiseTemporalSubLayerAccess = Self(rawValue: kCMSampleAttachmentKey_HEVCStepwiseTemporalSubLayerAccess)
            public static let hevcSyncSampleNALUnitType = Self(rawValue: kCMSampleAttachmentKey_HEVCSyncSampleNALUnitType)
            public static let audioIndependentSampleDecoderRefreshCount = Self(rawValue: kCMSampleAttachmentKey_AudioIndependentSampleDecoderRefreshCount)
        }

        public typealias Element = (key: Key, value: Any)

        fileprivate let dictionary: NSMutableDictionary

        public struct Iterator: IteratorProtocol {
            fileprivate var entries: IndexingIterator<[(Key, Any)]>
            public mutating func next() -> (key: Key, value: Any)? { entries.next().map { (key: $0.0, value: $0.1) } }
        }

        public func makeIterator() -> Iterator {
            Iterator(entries: dictionary.compactMap { entry in (entry.key as? String).map { (Key(rawValue: $0 as CFString), entry.value) } }.makeIterator())
        }

        public subscript(key: Key) -> Any? {
            get { dictionary[key.rawValue as String] }
            set {
                if let newValue { dictionary[key.rawValue as String] = newValue } else { dictionary.removeObject(forKey: key.rawValue as String) }
            }
        }
    }

    /// Every sample's attachments; empty for a buffer without samples.
    public struct SampleAttachmentsArray: Collection {
        fileprivate let dictionaries: [NSMutableDictionary]
        public var startIndex: Int
        public var endIndex: Int
        public typealias Index = Int
        public typealias Element = PerSampleAttachmentsDictionary

        fileprivate init(_ dictionaries: [NSMutableDictionary]) {
            self.dictionaries = dictionaries
            startIndex = 0
            endIndex = dictionaries.count
        }

        public func index(after i: Int) -> Int { i + 1 }

        public subscript(sample: Int) -> PerSampleAttachmentsDictionary {
            get { PerSampleAttachmentsDictionary(dictionary: dictionaries[sample]) }
            _modify {
                var attachments = PerSampleAttachmentsDictionary(dictionary: dictionaries[sample])
                yield &attachments
            }
        }
    }

    public var sampleAttachments: SampleAttachmentsArray {
        get { SampleAttachmentsArray(CMSampleBufferGetSampleAttachmentsArray(self, createIfNecessary: true) as? [NSMutableDictionary] ?? []) }
        _modify {
            var attachments = self.sampleAttachments
            yield &attachments
        }
    }

    // MARK: Samples one at a time

    /// The buffer divided into buffers of one sample, as CMSampleBufferCallForEachSample gives them.
    public struct SingleSampleBuffers: Sequence {
        public typealias Element = CMSampleBuffer
        fileprivate let buffers: [CMSampleBuffer]

        public struct Iterator: IteratorProtocol {
            fileprivate var remaining: IndexingIterator<[CMSampleBuffer]>
            public mutating func next() -> CMSampleBuffer? { remaining.next() }
        }

        public func makeIterator() -> Iterator { Iterator(remaining: buffers.makeIterator()) }
    }

    public func singleSampleBuffers() throws -> SingleSampleBuffers {
        var buffers: [CMSampleBuffer] = []
        try check(CMSampleBufferCallBlockForEachSample(self) { buffer, _ in
            buffers.append(buffer)
            return noErr
        })
        return SingleSampleBuffers(buffers: buffers)
    }

    // MARK: Names

    public struct AttachmentKey: _CMObjectiveCBridgeableWithRawValue, @unchecked Sendable {
        public typealias RawValue = CFString
        public typealias _ObjectiveCType = CFString
        public var rawValue: CFString
        public init(rawValue: CFString) { self.rawValue = rawValue }

        public static let resetDecoderBeforeDecoding = Self(rawValue: kCMSampleBufferAttachmentKey_ResetDecoderBeforeDecoding)
        public static let drainAfterDecoding = Self(rawValue: kCMSampleBufferAttachmentKey_DrainAfterDecoding)
        public static let postNotificationWhenConsumed = Self(rawValue: kCMSampleBufferAttachmentKey_PostNotificationWhenConsumed)
        public static let resumeOutput = Self(rawValue: kCMSampleBufferAttachmentKey_ResumeOutput)
        public static let transitionID = Self(rawValue: kCMSampleBufferAttachmentKey_TransitionID)
        public static let trimDurationAtStart = Self(rawValue: kCMSampleBufferAttachmentKey_TrimDurationAtStart)
        public static let trimDurationAtEnd = Self(rawValue: kCMSampleBufferAttachmentKey_TrimDurationAtEnd)
        public static let speedMultiplier = Self(rawValue: kCMSampleBufferAttachmentKey_SpeedMultiplier)
        public static let reverse = Self(rawValue: kCMSampleBufferAttachmentKey_Reverse)
        public static let fillDiscontinuitiesWithSilence = Self(rawValue: kCMSampleBufferAttachmentKey_FillDiscontinuitiesWithSilence)
        public static let emptyMedia = Self(rawValue: kCMSampleBufferAttachmentKey_EmptyMedia)
        public static let permanentEmptyMedia = Self(rawValue: kCMSampleBufferAttachmentKey_PermanentEmptyMedia)
        public static let displayEmptyMediaImmediately = Self(rawValue: kCMSampleBufferAttachmentKey_DisplayEmptyMediaImmediately)
        public static let endsPreviousSampleDuration = Self(rawValue: kCMSampleBufferAttachmentKey_EndsPreviousSampleDuration)
        public static let sampleReferenceURL = Self(rawValue: kCMSampleBufferAttachmentKey_SampleReferenceURL)
        public static let sampleReferenceByteOffset = Self(rawValue: kCMSampleBufferAttachmentKey_SampleReferenceByteOffset)
        public static let gradualDecoderRefresh = Self(rawValue: kCMSampleBufferAttachmentKey_GradualDecoderRefresh)
        public static let droppedFrameReason = Self(rawValue: kCMSampleBufferAttachmentKey_DroppedFrameReason)
        public static let droppedFrameReasonInfo = Self(rawValue: kCMSampleBufferAttachmentKey_DroppedFrameReasonInfo)
        public static let stillImageLensStabilizationInfo = Self(rawValue: kCMSampleBufferAttachmentKey_StillImageLensStabilizationInfo)
        public static let cameraIntrinsicMatrix = Self(rawValue: kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix)
        public static let forceKeyFrame = Self(rawValue: kCMSampleBufferAttachmentKey_ForceKeyFrame)
    }

    public struct NotificationKey: _CMObjectiveCBridgeableWithRawValue, @unchecked Sendable {
        public typealias RawValue = CFString
        public typealias _ObjectiveCType = CFString
        public var rawValue: CFString
        public init(rawValue: CFString) { self.rawValue = rawValue }

        public static let status = Self(rawValue: kCMSampleBufferNotificationParameter_OSStatus)
    }

    public static let dataBecameReady = NSNotification.Name(rawValue: kCMSampleBufferNotification_DataBecameReady as String)
    public static let dataFailed = NSNotification.Name(rawValue: kCMSampleBufferNotification_DataFailed as String)
}

@available(*, unavailable)
extension CMSampleBuffer.PerSampleAttachmentsDictionary: Sendable {}
@available(*, unavailable)
extension CMSampleBuffer.PerSampleAttachmentsDictionary.Iterator: Sendable {}
@available(*, unavailable)
extension CMSampleBuffer.SampleAttachmentsArray: Sendable {}
@available(*, unavailable)
extension CMSampleBuffer.SingleSampleBuffers: Sendable {}
@available(*, unavailable)
extension CMSampleBuffer.SingleSampleBuffers.Iterator: Sendable {}

extension CMSampleTimingInfo: @unchecked Sendable, Equatable {
    public static func == (lhs: CMSampleTimingInfo, rhs: CMSampleTimingInfo) -> Bool {
        lhs.presentationTimeStamp == rhs.presentationTimeStamp && lhs.duration == rhs.duration && lhs.decodeTimeStamp == rhs.decodeTimeStamp
    }
}
