// SPDX-License-Identifier: MIT OR Apache-2.0
// Tags, and buffers grouped by them (stereo video's two eyes, for one).
import CoreVideo
import Foundation

extension __CMTagCategory: _CMFormatDescriptionFourCCConvertible {}

/// A category and a value of one of four kinds.
public class CMTag: Equatable, CustomStringConvertible, @unchecked Sendable {
    public typealias RawCategory = FourCharCode

    public enum Value: Sendable, Equatable {
        case int64(Int64)
        case float64(Float64)
        case osType(OSType)
        case flags(UInt64)
    }

    public final let rawCategory: RawCategory
    public final let rawTagValue: Value

    public init(rawCategory: RawCategory, rawTagValue: Value) {
        self.rawCategory = rawCategory
        self.rawTagValue = rawTagValue
    }

    public func value<T: Sendable>(onlyIfMatching category: CMTypedTag<T>.Category) -> T? {
        category.rawCategory == rawCategory ? category.value(for: rawTagValue) : nil
    }

    public static func == (lhs: CMTag, rhs: CMTag) -> Bool { __CMTagEqualToTag(lhs.tag, rhs.tag) }

    public var description: String { __CMTagCopyDescription(nil, tag) as String? ?? "" }

    var tag: __CMTag {
        let category = __CMTagCategory(rawValue: rawCategory)!
        switch rawTagValue {
        case .int64(let value): return __CMTagMakeWithSInt64Value(category, value)
        case .float64(let value): return __CMTagMakeWithFloat64Value(category, value)
        case .osType(let value): return __CMTagMakeWithOSTypeValue(category, value)
        case .flags(let value): return __CMTagMakeWithFlagsValue(category, value)
        }
    }

    init(_ tag: __CMTag) {
        rawCategory = tag.category.rawValue
        switch __CMTagGetValueDataType(tag) {
        case __CMTagDataType.float64: rawTagValue = .float64(__CMTagGetFloat64Value(tag))
        case __CMTagDataType.osType: rawTagValue = .osType(__CMTagGetOSTypeValue(tag))
        case __CMTagDataType.flags: rawTagValue = .flags(__CMTagGetFlagsValue(tag))
        default: rawTagValue = .int64(__CMTagGetSInt64Value(tag))
        }
    }

    static func tags(_ collection: __CMTagCollection) -> [CMTag] {
        let count = __CMTagCollectionGetCount(collection)
        guard count > 0 else { return [] }
        var written = 0
        let tags = [__CMTag](unsafeUninitializedCapacity: count) { buffer, used in
            _ = __CMTagCollectionGetTags(collection, buffer.baseAddress!, count, &written)
            used = written
        }
        return tags.map(CMTag.init)
    }

    static func collection(_ tags: [CMTag]) -> __CMTagCollection {
        let tags = tags.map(\.tag)
        return try! make { __CMTagCollectionCreate(nil, tags, tags.count, &$0) }
    }
}

/// A tag whose value has a Swift type.
public class CMTypedTag<TypedValue: Sendable>: CMTag, @unchecked Sendable {
    public struct Category: Sendable {
        public let rawCategory: RawCategory
        private let fromRaw: @Sendable (CMTag.Value) -> TypedValue?
        private let toRaw: @Sendable (TypedValue) -> CMTag.Value

        public init(rawCategory: RawCategory, valueForTagValue: @escaping @Sendable (CMTag.Value) -> TypedValue?,
                    tagValueForValue: @escaping @Sendable (TypedValue) -> CMTag.Value) {
            self.rawCategory = rawCategory
            fromRaw = valueForTagValue
            toRaw = tagValueForValue
        }

        public func value(for tagValue: CMTag.Value) -> TypedValue? { fromRaw(tagValue) }
        public func tagValue(for value: TypedValue) -> CMTag.Value { toRaw(value) }
    }

    public final let category: Category

    public var value: TypedValue { category.value(for: rawTagValue)! }

    public init(category: Category, value: TypedValue) {
        self.category = category
        super.init(rawCategory: category.rawCategory, rawTagValue: category.tagValue(for: value))
    }
}

extension CMTypedTag.Category {
    private init(_ category: __CMTagCategory, int64: @escaping @Sendable (Int64) -> TypedValue?, _ raw: @escaping @Sendable (TypedValue) -> Int64) {
        self.init(rawCategory: category.rawValue, valueForTagValue: { if case .int64(let v) = $0 { int64(v) } else { nil } }, tagValueForValue: { .int64(raw($0)) })
    }

    private init(_ category: __CMTagCategory, osType: @escaping @Sendable (OSType) -> TypedValue?, _ raw: @escaping @Sendable (TypedValue) -> OSType) {
        self.init(rawCategory: category.rawValue, valueForTagValue: { if case .osType(let v) = $0 { osType(v) } else { nil } }, tagValueForValue: { .osType(raw($0)) })
    }

    private init(_ category: __CMTagCategory, flags: @escaping @Sendable (UInt64) -> TypedValue?, _ raw: @escaping @Sendable (TypedValue) -> UInt64) {
        self.init(rawCategory: category.rawValue, valueForTagValue: { if case .flags(let v) = $0 { flags(v) } else { nil } }, tagValueForValue: { .flags(raw($0)) })
    }
}

extension CMTypedTag.Category {
    public static var mediaType: CMTypedTag<CMFormatDescription.MediaType>.Category {
        .init(.mediaType, osType: { .init(rawValue: $0) }, { $0.rawValue })
    }
    public static var mediaSubType: CMTypedTag<CMFormatDescription.MediaSubType>.Category {
        .init(.mediaSubType, osType: { .init(rawValue: $0) }, { $0.rawValue })
    }
    public static var trackID: CMTypedTag<CMPersistentTrackID>.Category { .init(.trackID, int64: { .init(exactly: $0) }, { Int64($0) }) }
    public static var channelID: CMTypedTag<Int64>.Category { .init(.channelID, int64: { $0 }, { $0 }) }
    public static var videoLayerID: CMTypedTag<Int64>.Category { .init(.videoLayerID, int64: { $0 }, { $0 }) }
    public static var pixelFormat: CMTypedTag<OSType>.Category { .init(.pixelFormat, osType: { $0 }, { $0 }) }
    public static var packingType: CMTypedTag<CMPackingType>.Category {
        .init(.packingType, osType: { .init(rawValue: UInt64($0)) }, { OSType($0.rawValue) })
    }
    public static var projectionType: CMTypedTag<CMProjectionType>.Category {
        .init(.projectionType, osType: { .init(rawValue: UInt64($0)) }, { OSType($0.rawValue) })
    }
    public static var stereoView: CMTypedTag<CMStereoViewComponents>.Category { .init(.stereoView, flags: { .init(rawValue: $0) }, { $0.rawValue }) }
    public static var stereoViewInterpretation: CMTypedTag<CMStereoViewInterpretationOptions>.Category {
        .init(.stereoViewInterpretation, flags: { .init(rawValue: $0) }, { $0.rawValue })
    }
}

extension CMTag {
    public static func mediaType(_ value: CMFormatDescription.MediaType) -> CMTypedTag<CMFormatDescription.MediaType> {
        .init(category: .mediaType, value: value)
    }
    public static func mediaSubType(_ value: CMFormatDescription.MediaSubType) -> CMTypedTag<CMFormatDescription.MediaSubType> {
        .init(category: .mediaSubType, value: value)
    }
    public static func trackID(_ value: CMPersistentTrackID) -> CMTypedTag<CMPersistentTrackID> { .init(category: .trackID, value: value) }
    public static func channelID(_ value: Int64) -> CMTypedTag<Int64> { .init(category: .channelID, value: value) }
    public static func videoLayerID(_ value: Int64) -> CMTypedTag<Int64> { .init(category: .videoLayerID, value: value) }
    public static func pixelFormat(_ value: OSType) -> CMTypedTag<OSType> { .init(category: .pixelFormat, value: value) }
    public static func packingType(_ value: CMPackingType) -> CMTypedTag<CMPackingType> { .init(category: .packingType, value: value) }
    public static func projectionType(_ value: CMProjectionType) -> CMTypedTag<CMProjectionType> { .init(category: .projectionType, value: value) }
    public static func stereoView(_ value: CMStereoViewComponents) -> CMTypedTag<CMStereoViewComponents> { .init(category: .stereoView, value: value) }
    public static func stereoViewInterpretation(_ value: CMStereoViewInterpretationOptions) -> CMTypedTag<CMStereoViewInterpretationOptions> {
        .init(category: .stereoViewInterpretation, value: value)
    }
}

extension Sequence where Element: CMTag {
    public func filter<T: Sendable>(matchingCategory category: CMTypedTag<T>.Category) -> [CMTypedTag<T>] {
        compactMap { tag in tag.value(onlyIfMatching: category).map { CMTypedTag(category: category, value: $0) } }
    }

    public func firstValue<T: Sendable>(matchingCategory category: CMTypedTag<T>.Category) -> T? {
        for tag in self { if let value = tag.value(onlyIfMatching: category) { return value } }
        return nil
    }

    public func first<T: Sendable>(matchingCategory category: CMTypedTag<T>.Category) -> CMTypedTag<T>? {
        firstValue(matchingCategory: category).map { CMTypedTag(category: category, value: $0) }
    }
}

// MARK: - Tagged buffers

public struct CMTaggedBuffer: CustomStringConvertible {
    public enum Buffer {
        case sampleBuffer(CMSampleBuffer)
        case pixelBuffer(CVPixelBuffer)
    }

    public let tags: [CMTag]
    public let buffer: Buffer

    public init(tags: [CMTag], buffer: Buffer) {
        self.tags = tags
        self.buffer = buffer
    }

    public init(tags: [CMTag], sampleBuffer: CMSampleBuffer) { self.init(tags: tags, buffer: .sampleBuffer(sampleBuffer)) }
    public init(tags: [CMTag], pixelBuffer: CVPixelBuffer) { self.init(tags: tags, buffer: .pixelBuffer(pixelBuffer)) }

    public var description: String { "tags: \(tags), buffer: \(buffer)" }

    static func group(_ buffers: [CMTaggedBuffer]) -> __CMTaggedBufferGroup {
        let collections = buffers.map { CMTag.collection($0.tags) } as CFArray
        let contents = buffers.map { tagged -> AnyObject in
            switch tagged.buffer {
            case .sampleBuffer(let buffer): return buffer
            case .pixelBuffer(let buffer): return buffer
            }
        } as CFArray
        return try! make { __CMTaggedBufferGroupCreate(nil, collections, contents, &$0) }
    }

    static func buffers(_ group: __CMTaggedBufferGroup) -> [CMTaggedBuffer] {
        (0..<__CMTaggedBufferGroupGetCount(group)).compactMap { index in
            let tags = __CMTaggedBufferGroupGetTagCollectionAtIndex(group, index).map(CMTag.tags) ?? []
            if let buffer = __CMTaggedBufferGroupGetCVPixelBufferAtIndex(group, index) { return CMTaggedBuffer(tags: tags, pixelBuffer: buffer) }
            return __CMTaggedBufferGroupGetCMSampleBufferAtIndex(group, index).map { CMTaggedBuffer(tags: tags, sampleBuffer: $0) }
        }
    }
}

@available(*, unavailable)
extension CMTaggedBuffer: Sendable {}
@available(*, unavailable)
extension CMTaggedBuffer.Buffer: Sendable {}

/// A tagged buffer that can be sent between concurrency domains.
public struct CMTaggedDynamicBuffer: Sendable {
    public enum Content: Sendable {
        case pixelBuffer(CVReadOnlyPixelBuffer)
        case pixelSampleBuffer(CMReadySampleBuffer<CVReadOnlyPixelBuffer>)
        case dataSampleBuffer(CMReadySampleBuffer<CMReadOnlyDataBlockBuffer>)
    }

    public var tags: [CMTag]
    public var content: Content

    public init(tags: [CMTag], content: Content) {
        self.tags = tags
        self.content = content
    }

    public init(tags: [CMTag], content: CVReadOnlyPixelBuffer) { self.init(tags: tags, content: .pixelBuffer(content)) }
    public init(tags: [CMTag], content: CMReadySampleBuffer<CVReadOnlyPixelBuffer>) { self.init(tags: tags, content: .pixelSampleBuffer(content)) }
    public init(tags: [CMTag], content: CMReadySampleBuffer<CMReadOnlyDataBlockBuffer>) { self.init(tags: tags, content: .dataSampleBuffer(content)) }

    /// The sample buffer, if it is one, must hold a pixel buffer or data.
    public init(unsafeBuffer: sending CMTaggedBuffer) {
        tags = unsafeBuffer.tags
        switch unsafeBuffer.buffer {
        case .pixelBuffer(let buffer):
            nonisolated(unsafe) let buffer = buffer
            content = .pixelBuffer(CVReadOnlyPixelBuffer(unsafeBuffer: buffer))
        case .sampleBuffer(let buffer):
            nonisolated(unsafe) let buffer = buffer
            if buffer.contentType == .pixelBuffer {
                content = .pixelSampleBuffer(CMReadySampleBuffer(unsafeWithPixelBuffer: buffer))
            } else {
                content = .dataSampleBuffer(CMReadySampleBuffer(unsafeWithDataBuffer: buffer))
            }
        }
    }

    private var tagged: CMTaggedBuffer {
        switch content {
        case .pixelBuffer(let buffer): return CMTaggedBuffer(tags: tags, pixelBuffer: buffer.unsafe)
        case .pixelSampleBuffer(let buffer): return CMTaggedBuffer(tags: tags, sampleBuffer: buffer.buffer)
        case .dataSampleBuffer(let buffer): return CMTaggedBuffer(tags: tags, sampleBuffer: buffer.buffer)
        }
    }

    static func tagged(_ buffers: [CMTaggedDynamicBuffer]) -> [CMTaggedBuffer] { buffers.map(\.tagged) }

    public func withUnsafeTaggedBuffer<R>(_ body: (CMTaggedBuffer) throws -> sending R) rethrows -> sending R { try body(tagged) }
}

extension Array where Element == CMTaggedDynamicBuffer {
    public func withUnsafeTaggedBuffers<R: ~Copyable>(_ body: ([CMTaggedBuffer]) throws -> sending R) rethrows -> sending R {
        try body(CMTaggedDynamicBuffer.tagged(self))
    }
}

extension CVReadOnlyPixelBuffer {
    /// The buffer itself, for CoreMedia's C calls, which only read it.
    var unsafe: CVPixelBuffer {
        withUnsafeBuffer { buffer in
            nonisolated(unsafe) let buffer = buffer
            return buffer
        }
    }
}
