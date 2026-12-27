// SPDX-License-Identifier: MIT OR Apache-2.0
// Sample buffers whose data is ready, as Swift values typed by what they hold. A change
// makes a new CMSampleBuffer, so values can share one.
import CoreAudio
import CoreVideo
import Foundation

extension CMSampleBuffer {
    public enum ContentType: Sendable, Hashable {
        case markerOnly
        case sampleReference
        case dataBuffer
        case pixelBuffer
        case taggedBuffers
    }

    public protocol Content: Sendable {}
    public protocol MultiSampleContent: Content {}
    public protocol ContentWithFormatDescription: Content {}

    public enum DynamicContent: Sendable, MultiSampleContent {
        case markerOnly
        case sampleReference(CMSampleDataReference)
        case dataBuffer(CMReadOnlyDataBlockBuffer)
        case pixelBuffer(CVReadOnlyPixelBuffer)
        case taggedBuffers([CMTaggedDynamicBuffer])

        fileprivate var type: ContentType {
            switch self {
            case .markerOnly: return .markerOnly
            case .sampleReference: return .sampleReference
            case .dataBuffer: return .dataBuffer
            case .pixelBuffer: return .pixelBuffer
            case .taggedBuffers: return .taggedBuffers
            }
        }
    }

    public var contentType: ContentType {
        if numSamples == 0 { return .markerOnly }
        if imageBuffer != nil { return .pixelBuffer }
        if __CMSampleBufferGetTaggedBufferGroup(self) != nil { return .taggedBuffers }
        return dataBuffer != nil ? .dataBuffer : .sampleReference
    }

    fileprivate var reference: CMSampleDataReference {
        let url = attachments[.sampleReferenceURL]?.value as? URL ?? URL(fileURLWithPath: "/")
        return CMSampleDataReference(containerLocation: url, byteOffset: attachments[.sampleReferenceByteOffset]?.value as? Int ?? 0)
    }

    fileprivate var dynamicContent: DynamicContent {
        switch contentType {
        case .markerOnly: return .markerOnly
        case .sampleReference: return .sampleReference(reference)
        case .dataBuffer: return .dataBuffer(.init(unsafeBlockBuffer: unsafely(dataBuffer!)))
        case .pixelBuffer: return .pixelBuffer(.init(unsafeBuffer: unsafely(imageBuffer!)))
        case .taggedBuffers: return .taggedBuffers(taggedBuffers!.map { .init(unsafeBuffer: unsafely($0)) })
        }
    }

    fileprivate var properties: SamplePropertiesCollection {
        get {
            let sizes = try? sampleSizes(), timings = try? sampleTimingInfos()
            var attachments: [SampleAttachments]?
            if let array = CMSampleBufferGetSampleAttachmentsArray(self, createIfNecessary: false) as? [[String: Any]] {
                attachments = array.map { SampleAttachments(unsafeBitCast($0, to: [String: any Sendable].self)) }
            }
            return SamplePropertiesCollection(sampleCount: numSamples, sizes: .init(entries: sizes), timings: .init(entries: timings), attachments: attachments)
        }
    }
}

/// Lets go of the compiler's tracking for an object only read from here on.
private func unsafely<T>(_ value: T) -> sending T {
    nonisolated(unsafe) let value = value
    return value
}

extension CMSampleBuffer.SizePerSample {
    fileprivate init?(entries: [Int]?) {
        guard let entries, let first = entries.first else { return nil }
        self = entries.count == 1 ? .uniform(first) : .distinct(entries)
    }
}

extension CMSampleBuffer.TimingPerSample {
    fileprivate init?(entries: [CMSampleTimingInfo]?) {
        guard let entries, let first = entries.first else { return nil }
        self = entries.count == 1 ? .sequential(startingAt: first) : .distinct(entries)
    }
}

public struct CMSampleDataReference: Sendable, Hashable, CMSampleBuffer.MultiSampleContent, CMSampleBuffer.ContentWithFormatDescription {
    public var containerLocation: URL
    public var byteOffset: Int

    public init(containerLocation: URL, byteOffset: Int) {
        self.containerLocation = containerLocation
        self.byteOffset = byteOffset
    }
}

extension CMReadOnlyDataBlockBuffer: CMSampleBuffer.MultiSampleContent, CMSampleBuffer.ContentWithFormatDescription {}
extension CVReadOnlyPixelBuffer: CMSampleBuffer.ContentWithFormatDescription {}
extension Array: CMSampleBuffer.Content, CMSampleBuffer.ContentWithFormatDescription where Element == CMTaggedDynamicBuffer {}
extension Never: CMSampleBuffer.Content {}

public struct CMReadySampleBuffer<Content: CMSampleBuffer.Content>: Sendable {
    nonisolated(unsafe) fileprivate(set) var buffer: CMSampleBuffer

    fileprivate init(_ buffer: CMSampleBuffer, holding types: CMSampleBuffer.ContentType...) {
        precondition(types.isEmpty || types.contains(buffer.contentType), "the sample buffer holds something else")
        precondition(buffer.isValid && CMSampleBufferDataIsReady(buffer), "the sample buffer's data isn't ready")
        self.buffer = buffer
    }

    public var contentType: CMSampleBuffer.ContentType { buffer.contentType }
    public func withUnsafeSampleBuffer<R: ~Copyable>(_ body: (CMSampleBuffer) throws -> sending R) rethrows -> sending R { try body(buffer) }

    @_disfavoredOverload
    public var formatDescription: CMFormatDescription? { buffer.formatDescription }
    public var duration: CMTime { buffer.duration }
    public var presentationTimeStamp: CMTime { buffer.presentationTimeStamp }
    public var decodeTimeStamp: CMTime { buffer.decodeTimeStamp }
    public var outputDuration: CMTime { buffer.outputDuration }

    public var outputPresentationTimeStamp: CMTime {
        get { buffer.outputPresentationTimeStamp }
        set {
            buffer = try! CMSampleBuffer(copying: buffer)
            try! buffer.setOutputPresentationTimeStamp(newValue)
        }
    }

    public var outputDecodeTimeStamp: CMTime { buffer.outputDecodeTimeStamp }

    /// A new buffer in this one's place, with some of it changed and the rest carried over.
    fileprivate mutating func rebuild(content: CMSampleBuffer.DynamicContent? = nil, format: CMFormatDescription? = nil,
                                      properties: CMSampleBuffer.SamplePropertiesCollection? = nil) {
        let old = buffer
        let content = content ?? old.dynamicContent
        let properties = properties ?? old.properties
        buffer = Self.build(content, format: format ?? old.formatDescription, properties: properties)
        old.propagateAttachments(to: buffer)
        for (key, value) in old.attachments.nonPropagated where buffer.attachments[key] == nil { buffer.attachments[key] = .shouldNotPropagate(value) }
        if old.outputPresentationTimeStamp != old.presentationTimeStamp { try! buffer.setOutputPresentationTimeStamp(old.outputPresentationTimeStamp) }
    }

    fileprivate static func build(_ content: CMSampleBuffer.DynamicContent, format: CMFormatDescription?,
                                  properties: CMSampleBuffer.SamplePropertiesCollection) -> CMSampleBuffer {
        let timings = properties.timings?.entries ?? [], sizes = properties.sizes?.entries ?? []
        let made: CMSampleBuffer
        switch content {
        case .markerOnly:
            made = try! CMSampleBuffer(dataBuffer: nil, formatDescription: format, numSamples: 0, sampleTimings: timings, sampleSizes: [])
        case .sampleReference(let reference):
            made = try! CMSampleBuffer(dataBuffer: nil, formatDescription: format, numSamples: properties.count, sampleTimings: timings, sampleSizes: sizes)
            made.attachments[.sampleReferenceURL] = .shouldNotPropagate(reference.containerLocation as NSURL)
            made.attachments[.sampleReferenceByteOffset] = .shouldNotPropagate(reference.byteOffset as NSNumber)
        case .dataBuffer(let data):
            made = data.withUnsafeBlockBuffer {
                unsafely(try! CMSampleBuffer(dataBuffer: $0, formatDescription: format, numSamples: properties.count, sampleTimings: timings, sampleSizes: sizes))
            }
        case .pixelBuffer(let pixels):
            made = try! CMSampleBuffer(imageBuffer: pixels.unsafe, formatDescription: format ?? CMFormatDescription(pixelBuffer: pixels),
                                       sampleTiming: timings.first ?? CMSampleTimingInfo())
        case .taggedBuffers(let buffers):
            made = CMSampleBuffer(taggedBuffers: CMTaggedDynamicBuffer.tagged(buffers), presentationTimeStamp: timings.first?.presentationTimeStamp ?? .invalid,
                                  duration: timings.first?.duration ?? .invalid, formatDescription: format ?? CMFormatDescription(taggedBuffers: buffers))
        }
        if let attachments = properties.attachments {
            for (index, attachments) in zip(made.sampleAttachments.indices, attachments) {
                for (key, value) in attachments.dictionaryRepresentation { made.sampleAttachments[index][.init(rawValue: key as CFString)] = value }
            }
        }
        return made
    }

    /// Changes the timing of a buffer of one sample.
    fileprivate mutating func retime(_ change: (inout CMSampleTimingInfo) -> Void) {
        var timing = buffer.properties.timings?.entries.first ?? CMSampleTimingInfo()
        change(&timing)
        // (the output time, once there, isn't moved by the presentation time)
        let output = buffer.outputPresentationTimeStamp
        buffer = try! CMSampleBuffer(copying: buffer, withNewTiming: [timing])
        try! buffer.setOutputPresentationTimeStamp(output)
    }

    fileprivate var onlySampleAttachments: CMSampleBuffer.SampleAttachments {
        get { buffer.properties.attachments?.first ?? .init() }
        set {
            var properties = buffer.properties
            properties.attachments = [newValue]
            rebuild(properties: properties)
        }
    }
}

extension CMReadySampleBuffer where Content: CMSampleBuffer.ContentWithFormatDescription {
    public var formatDescription: CMFormatDescription {
        get { buffer.formatDescription! }
        set { rebuild(format: newValue) }
    }
}

extension CMReadySampleBuffer where Content: CMSampleBuffer.MultiSampleContent {
    public var sampleCount: Int { buffer.numSamples }

    /// As many samples as there were must be set.
    public var sampleProperties: CMSampleBuffer.SamplePropertiesCollection {
        get { buffer.properties }
        _modify {
            var properties = buffer.properties
            yield &properties
            precondition(properties.count == buffer.numSamples, "the number of samples can't change")
            rebuild(properties: properties)
        }
    }

    public var totalSampleSize: Int { buffer.totalSampleSize }
    public var outputSampleTimings: CMSampleBuffer.TimingPerSample? { .init(entries: try? buffer.outputSampleTimingInfos()) }

    /// Data whose samples can't be told apart stays in one piece.
    public func splitSamples() -> [CMReadySampleBuffer<Content>] { (try? buffer.singleSampleBuffers().map { CMReadySampleBuffer($0) }) ?? [self] }
}

// MARK: - Any content

extension CMReadySampleBuffer where Content == CMSampleBuffer.DynamicContent {
    public init(unsafeBuffer: sending CMSampleBuffer) { self.init(unsafeBuffer) }
    public init(_ other: CMReadySampleBuffer<some CMSampleBuffer.Content>) { self.init(other.buffer) }

    /// Only content of the same kind can be set.
    public var content: CMSampleBuffer.DynamicContent {
        get { buffer.dynamicContent }
        set {
            precondition(newValue.type == contentType, "the kind of content can't change")
            rebuild(content: newValue)
        }
    }
}

// MARK: - Markers

extension CMReadySampleBuffer where Content == Never {
    public init(unsafeMarkerOnlySampleBuffer unsafeBuffer: sending CMSampleBuffer) { self.init(unsafeBuffer, holding: .markerOnly) }

    public init?(_ other: CMReadySampleBuffer<CMSampleBuffer.DynamicContent>) {
        guard other.contentType == .markerOnly else { return nil }
        self.init(other.buffer)
    }

    public init(markerAt markerTime: CMTime, duration: CMTime = .invalid) { self.init(Self.marker(markerTime, duration)) }

    /// A buffer without samples gets its time as its output time.
    private static func marker(_ time: CMTime, _ duration: CMTime) -> CMSampleBuffer {
        let timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        return try! CMSampleBuffer(dataBuffer: nil, formatDescription: nil, numSamples: 0, sampleTimings: [timing], sampleSizes: [])
    }

    public var markerTimeStamp: CMTime {
        get { buffer.presentationTimeStamp }
        set { retime { $0.presentationTimeStamp = newValue } }
    }

    public var duration: CMTime {
        get { buffer.duration }
        set { retime { $0.duration = newValue } }
    }
}

// MARK: - Pixel buffers

extension CMReadySampleBuffer where Content == CVReadOnlyPixelBuffer {
    public init(unsafeWithPixelBuffer unsafeBuffer: sending CMSampleBuffer) { self.init(unsafeBuffer, holding: .pixelBuffer) }

    public init?(_ other: CMReadySampleBuffer<CMSampleBuffer.DynamicContent>) {
        guard other.contentType == .pixelBuffer else { return nil }
        self.init(other.buffer)
    }

    public init(pixelBuffer content: Content, formatDescription: CMVideoFormatDescription? = nil, presentationTimeStamp: CMTime, duration: CMTime = .invalid) {
        let timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: presentationTimeStamp, decodeTimeStamp: .invalid)
        self.init(Self.build(.pixelBuffer(content), format: formatDescription, properties: .init(sampleCount: 1, sizes: nil, timings: .sequential(startingAt: timing))))
    }

    public var content: CVReadOnlyPixelBuffer {
        get { CVReadOnlyPixelBuffer(unsafeBuffer: unsafely(buffer.imageBuffer!)) }
        set { rebuild(content: .pixelBuffer(newValue)) }
    }

    public var presentationTimeStamp: CMTime {
        get { buffer.presentationTimeStamp }
        set { retime { $0.presentationTimeStamp = newValue } }
    }

    public var duration: CMTime {
        get { buffer.duration }
        set { retime { $0.duration = newValue } }
    }

    public var sampleAttachments: CMSampleBuffer.SampleAttachments {
        get { onlySampleAttachments }
        set { onlySampleAttachments = newValue }
    }
}

// MARK: - Tagged buffers

extension CMReadySampleBuffer where Content == [CMTaggedDynamicBuffer] {
    public init(unsafeWithTaggedBuffers unsafeBuffer: sending CMSampleBuffer) { self.init(unsafeBuffer, holding: .taggedBuffers) }

    public init?(_ other: CMReadySampleBuffer<CMSampleBuffer.DynamicContent>) {
        guard other.contentType == .taggedBuffers else { return nil }
        self.init(other.buffer)
    }

    public init(taggedBuffers content: Content, formatDescription: CMTaggedBufferGroupFormatDescription? = nil, presentationTimeStamp: CMTime,
                duration: CMTime = .invalid) {
        let timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: presentationTimeStamp, decodeTimeStamp: .invalid)
        self.init(Self.build(.taggedBuffers(content), format: formatDescription, properties: .init(sampleCount: 1, sizes: nil, timings: .sequential(startingAt: timing))))
    }

    public var content: [CMTaggedDynamicBuffer] {
        get { buffer.taggedBuffers!.map { .init(unsafeBuffer: unsafely($0)) } }
        set { rebuild(content: .taggedBuffers(newValue)) }
    }

    public var presentationTimeStamp: CMTime {
        get { buffer.presentationTimeStamp }
        set { retime { $0.presentationTimeStamp = newValue } }
    }

    public var duration: CMTime {
        get { buffer.duration }
        set { retime { $0.duration = newValue } }
    }

    public var sampleAttachments: CMSampleBuffer.SampleAttachments {
        get { onlySampleAttachments }
        set { onlySampleAttachments = newValue }
    }
}

// MARK: - References to samples in a file

extension CMReadySampleBuffer where Content == CMSampleDataReference {
    public init(unsafeSampleDataReferenceBuffer unsafeBuffer: sending CMSampleBuffer) { self.init(unsafeBuffer, holding: .sampleReference) }

    public init(sampleDataReference content: Content, formatDescription: CMFormatDescription, sampleProperties: CMSampleBuffer.SamplePropertiesCollection) {
        self.init(Self.build(.sampleReference(content), format: formatDescription, properties: sampleProperties))
    }

    public var content: CMSampleDataReference {
        get { buffer.reference }
        set {
            buffer = try! CMSampleBuffer(copying: buffer)
            buffer.attachments[.sampleReferenceURL] = .shouldNotPropagate(newValue.containerLocation as NSURL)
            buffer.attachments[.sampleReferenceByteOffset] = .shouldNotPropagate(newValue.byteOffset as NSNumber)
        }
    }
}

// MARK: - Data

extension CMReadySampleBuffer where Content == CMReadOnlyDataBlockBuffer {
    public init(unsafeWithDataBuffer unsafeBuffer: sending CMSampleBuffer) { self.init(unsafeBuffer, holding: .dataBuffer) }

    public init?(_ other: CMReadySampleBuffer<CMSampleBuffer.DynamicContent>) {
        guard other.contentType == .dataBuffer else { return nil }
        self.init(other.buffer)
    }

    public init(dataBuffer content: Content, formatDescription: CMFormatDescription, sampleProperties: CMSampleBuffer.SamplePropertiesCollection) {
        self.init(Self.build(.dataBuffer(content), format: formatDescription, properties: sampleProperties))
    }

    public init(audioDataBuffer content: Content, formatDescription: CMAudioFormatDescription, sampleCount: Int, presentationTimeStamp: CMTime) {
        self.init(compressedAudio: content, formatDescription, sampleCount, presentationTimeStamp, [])
    }

    public init(compressedAudioDataBuffer content: Content, formatDescription: CMAudioFormatDescription, presentationTimeStamp: CMTime,
                packetDescriptions: [AudioStreamPacketDescription]) {
        self.init(compressedAudio: content, formatDescription, packetDescriptions.count, presentationTimeStamp, packetDescriptions)
    }

    private init(compressedAudio content: Content, _ format: CMAudioFormatDescription, _ count: Int, _ time: CMTime, _ packets: [AudioStreamPacketDescription]) {
        self.init(content.withUnsafeBlockBuffer {
            unsafely(try! CMSampleBuffer(dataBuffer: $0, formatDescription: format, numSamples: count, presentationTimeStamp: time, packetDescriptions: packets))
        })
    }

    public var content: CMReadOnlyDataBlockBuffer {
        get { CMReadOnlyDataBlockBuffer(unsafeBlockBuffer: unsafely(buffer.dataBuffer!)) }
        set { rebuild(content: .dataBuffer(newValue)) }
    }

    /// Nil for audio whose packets are all alike.
    public var audioStreamPacketDescriptions: [AudioStreamPacketDescription]? {
        guard let packets = try? buffer.audioStreamPacketDescriptions(), !packets.isEmpty else { return nil }
        return packets
    }

    public func copyPCMData(fromRange range: Range<Int>, into bufferList: UnsafeMutablePointer<AudioBufferList>) throws {
        try buffer.copyPCMData(fromRange: range, into: bufferList)
    }
}
