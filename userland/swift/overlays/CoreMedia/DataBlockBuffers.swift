// SPDX-License-Identifier: MIT OR Apache-2.0
// Block buffers as Swift values: a mutable one with a single owner, and a read-only one
// that can be shared, joined and sliced without copying.
import CoreAudio
import Dispatch
import Foundation

/// A stretch of contiguous bytes in a block buffer, which it keeps alive.
private struct Region {
    let owner: CMBlockBuffer
    let bytes: UnsafeMutableRawBufferPointer
    let start: Int

    /// The regions of a range, numbered from base.
    static func all(_ buffer: CMBlockBuffer, base: Int = 0) -> [Region] {
        var regions: [Region] = []
        var offset = 0
        let length = CMBlockBufferGetDataLength(buffer)
        while offset < length {
            var available = 0
            var pointer: UnsafeMutablePointer<CChar>?
            try! check(CMBlockBufferGetDataPointer(buffer, atOffset: offset, lengthAtOffsetOut: &available, totalLengthOut: nil, dataPointerOut: &pointer))
            regions.append(Region(owner: buffer, bytes: .init(start: pointer, count: available), start: base + offset))
            offset += available
        }
        return regions
    }

    func index(_ position: Int) -> Int {
        precondition(position >= start && position < start + bytes.count, "index out of range")
        return position - start
    }
}

private func emptyBuffer(capacity: Int = 0) -> CMBlockBuffer { try! CMBlockBuffer(capacity: capacity) }

/// The bytes of a range, if they are together.
private func contiguous(_ buffer: CMBlockBuffer, _ range: Range<Int>) -> UnsafeMutableRawBufferPointer? {
    guard !range.isEmpty, CMBlockBufferIsRangeContiguous(buffer, atOffset: range.lowerBound, length: range.count) else { return nil }
    var pointer: UnsafeMutablePointer<CChar>?
    guard CMBlockBufferGetDataPointer(buffer, atOffset: range.lowerBound, lengthAtOffsetOut: nil, totalLengthOut: nil, dataPointerOut: &pointer) == noErr
    else { return nil }
    return .init(start: pointer, count: range.count)
}

private func append(_ other: CMBlockBuffer, _ range: Range<Int>, to buffer: CMBlockBuffer, optimizeDepth: Bool) {
    guard !range.isEmpty else { return }
    try! buffer.append(bufferReference: other[range], flags: optimizeDepth ? [] : .dontOptimizeDepth)
}

public struct CMReadOnlyDataBlockBuffer: Sendable {
    /// Appending makes a new buffer: other values may share this one.
    nonisolated(unsafe) fileprivate(set) var buffer: CMBlockBuffer
    /// Where the bytes are in buffer. A slice keeps its indices.
    private var offset = 0
    public private(set) var startIndex = 0
    public private(set) var endIndex: Int

    public init(unsafeBlockBuffer: sending CMBlockBuffer) {
        buffer = unsafeBlockBuffer
        endIndex = CMBlockBufferGetDataLength(buffer)
    }

    public init(subBlockCapacity: Int = 0) { self.init(unsafeBlockBuffer: emptyBuffer(capacity: subBlockCapacity)) }
    public init(_ source: consuming CMMutableDataBlockBuffer) { self.init(unsafeBlockBuffer: source.buffer) }

    /// Keeps the data, without copying it.
    public init(_ data: Data) {
        guard !data.isEmpty else { self.init(); return }
        let storage = data as NSData
        let bytes = UnsafeMutableRawBufferPointer(start: UnsafeMutableRawPointer(mutating: storage.bytes), count: storage.length)
        self.init(unsafeBlockBuffer: try! CMBlockBuffer(buffer: bytes, deallocator: { _, _ in _ = storage }))
    }

    public init(_ dispatchData: DispatchData) {
        let whole = emptyBuffer(capacity: 0)
        dispatchData.enumerateBytes { bytes, _, _ in
            guard !bytes.isEmpty else { return }
            try! whole.append(buffer: UnsafeMutableRawBufferPointer(mutating: UnsafeRawBufferPointer(bytes)), deallocator: { _, _ in _ = dispatchData })
        }
        self.init(unsafeBlockBuffer: whole)
    }

    /// A buffer of just these bytes.
    private var exact: CMBlockBuffer {
        if offset == 0 && count == CMBlockBufferGetDataLength(buffer) { return buffer }
        let part = emptyBuffer()
        CoreMedia.append(buffer, offset..<offset + count, to: part, optimizeDepth: true)
        return part
    }

    public func withUnsafeBlockBuffer<R: ~Copyable>(_ body: (CMBlockBuffer) throws -> sending R) rethrows -> sending R { try body(exact) }

    public var isContiguous: Bool { isEmpty || CMBlockBufferIsRangeContiguous(buffer, atOffset: offset, length: count) }

    /// Nil if the bytes are in several places, or there are none.
    public func withContiguousStorageIfAvailable<R>(_ body: (UnsafeRawBufferPointer) throws -> sending R) rethrows -> sending R? {
        guard let bytes = contiguous(buffer, offset..<offset + count) else { return nil }
        return try withExtendedLifetime(buffer) { try body(UnsafeRawBufferPointer(bytes)) }
    }

    private mutating func join(_ other: CMBlockBuffer, _ range: Range<Int>, optimizeDepth: Bool) {
        let joined = emptyBuffer(capacity: 2)
        CoreMedia.append(buffer, offset..<offset + count, to: joined, optimizeDepth: optimizeDepth)
        CoreMedia.append(other, range, to: joined, optimizeDepth: optimizeDepth)
        self = CMReadOnlyDataBlockBuffer(unsafeBlockBuffer: joined)
    }

    public mutating func append(referenceOf other: CMReadOnlyDataBlockBuffer, optimizeDepth: Bool = true) {
        join(other.buffer, other.offset..<other.offset + other.count, optimizeDepth: optimizeDepth)
    }

    public mutating func append(referenceOf other: consuming CMMutableDataBlockBuffer, optimizeDepth: Bool = true) {
        join(other.buffer, 0..<other.count, optimizeDepth: optimizeDepth)
    }

    public static func + (a: CMReadOnlyDataBlockBuffer, b: CMReadOnlyDataBlockBuffer) -> CMReadOnlyDataBlockBuffer {
        var sum = a
        sum.append(referenceOf: b)
        return sum
    }

    public static func + (a: CMReadOnlyDataBlockBuffer, b: consuming CMMutableDataBlockBuffer) -> CMReadOnlyDataBlockBuffer {
        var sum = a
        sum.append(referenceOf: b)
        return sum
    }

    public static func += (lhs: inout CMReadOnlyDataBlockBuffer, rhs: CMReadOnlyDataBlockBuffer) { lhs.append(referenceOf: rhs) }
    public static func += (lhs: inout CMReadOnlyDataBlockBuffer, rhs: consuming CMMutableDataBlockBuffer) { lhs.append(referenceOf: rhs) }
}

extension CMReadOnlyDataBlockBuffer: DataProtocol {
    public typealias Index = Int
    public typealias Indices = Range<Int>
    public typealias Regions = [BlockRegion]
    public typealias SubSequence = CMReadOnlyDataBlockBuffer

    public var isEmpty: Bool { startIndex == endIndex }
    public var count: Int { endIndex - startIndex }
    public var indices: Range<Int> { startIndex..<endIndex }

    public var regions: [BlockRegion] { Region.all(exact, base: startIndex).map(BlockRegion.init) }

    public subscript(position: Index) -> UInt8 {
        precondition(position >= startIndex && position < endIndex, "index out of range")
        var byte: UInt8 = 0
        try! check(CMBlockBufferCopyDataBytes(buffer, atOffset: offset + position - startIndex, dataLength: 1, destination: &byte))
        return byte
    }

    public subscript(range: Range<Index>) -> CMReadOnlyDataBlockBuffer {
        precondition(range.lowerBound >= startIndex && range.upperBound <= endIndex, "range out of bounds")
        var part = self
        part.offset += range.lowerBound - startIndex
        part.startIndex = range.lowerBound
        part.endIndex = range.upperBound
        return part
    }

    @_disfavoredOverload
    public func withContiguousStorageIfAvailable<R>(_ body: (UnsafeBufferPointer<UInt8>) throws -> R) rethrows -> R? {
        guard let bytes = contiguous(buffer, offset..<offset + count) else { return nil }
        return try withExtendedLifetime(buffer) { try body(UnsafeBufferPointer(bytes.bindMemory(to: UInt8.self))) }
    }

    /// Contiguous bytes of the buffer, indexed as in it.
    public struct BlockRegion: DataProtocol, ContiguousBytes {
        public typealias Index = CMReadOnlyDataBlockBuffer.Index
        public typealias Indices = CMReadOnlyDataBlockBuffer.Indices
        public typealias Regions = CollectionOfOne<BlockRegion>

        private let region: Region
        public let startIndex: Int
        public var endIndex: Int { startIndex + region.bytes.count }
        public var count: Int { region.bytes.count }

        fileprivate init(_ region: Region) {
            self.region = region
            startIndex = region.start
        }

        public subscript(position: Index) -> UInt8 { region.bytes[region.index(position)] }
        public var regions: CollectionOfOne<BlockRegion> { CollectionOfOne(self) }

        public func withUnsafeBytes<ResultType>(_ body: (UnsafeRawBufferPointer) throws -> ResultType) rethrows -> ResultType {
            try withExtendedLifetime(region.owner) { try body(UnsafeRawBufferPointer(region.bytes)) }
        }

        public func withContiguousStorageIfAvailable<R>(_ body: (UnsafeBufferPointer<UInt8>) throws -> R) rethrows -> R? {
            try withExtendedLifetime(region.owner) { try body(UnsafeBufferPointer(region.bytes.bindMemory(to: UInt8.self))) }
        }
    }
}

@available(*, unavailable)
extension CMReadOnlyDataBlockBuffer.BlockRegion: Sendable {}

public struct CMMutableDataBlockBuffer: ~Copyable, Sendable {
    nonisolated(unsafe) fileprivate(set) var buffer: CMBlockBuffer
    /// Where memory added later comes from.
    private let source: BlockSource?

    public init(unsafeBlockBuffer: sending CMBlockBuffer) {
        buffer = unsafeBlockBuffer
        source = nil
    }

    public struct BlockSource: Sendable {
        public var allocate: @Sendable (Int) -> UnsafeMutableRawBufferPointer
        public var deallocate: @Sendable (UnsafeMutableRawBufferPointer) -> Void

        public init(allocate: @escaping @Sendable (Int) -> UnsafeMutableRawBufferPointer,
                    deallocate: @escaping @Sendable (UnsafeMutableRawBufferPointer) -> Void) {
            self.allocate = allocate
            self.deallocate = deallocate
        }
    }

    public init(count: Int = 0, blockSource: BlockSource? = nil) {
        precondition(count >= 0, "a buffer can't have fewer than no bytes")
        buffer = emptyBuffer()
        source = blockSource
        extend(by: count)
    }

    public init(subBlockCapacity: Int, blockSource: BlockSource? = nil) {
        buffer = emptyBuffer(capacity: subBlockCapacity)
        source = blockSource
    }

    /// The buffers' bytes, one after the other.
    public init(copying audioBuffers: UnsafePointer<AudioBufferList>, blockSource: BlockSource? = nil) {
        self.init(count: Self.size(audioBuffers), blockSource: blockSource)
        copy(audioBuffers)
    }

    static func size(_ audioBuffers: UnsafePointer<AudioBufferList>) -> Int {
        UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: audioBuffers)).reduce(0) { $0 + Int($1.mDataByteSize) }
    }

    mutating func copy(_ audioBuffers: UnsafePointer<AudioBufferList>) {
        var offset = 0
        for audio in UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: audioBuffers)) where audio.mDataByteSize > 0 {
            let bytes = UnsafeRawBufferPointer(start: audio.mData, count: Int(audio.mDataByteSize))
            replaceSubrange(offset..<offset + bytes.count, with: bytes)
            offset += bytes.count
        }
    }

    public func withUnsafeBlockBuffer<R: ~Copyable>(_ body: (CMBlockBuffer) throws -> sending R) rethrows -> sending R { try body(buffer) }

    public var isEmpty: Bool { count == 0 }
    public var count: Int { CMBlockBufferGetDataLength(buffer) }
    public var isContiguous: Bool { isRangeContiguous(0..<count) }
    public func isRangeContiguous(_ range: Range<Int>) -> Bool {
        range.isEmpty || CMBlockBufferIsRangeContiguous(buffer, atOffset: range.lowerBound, length: range.count)
    }

    public func withContiguousStorageIfAvailable<R>(in range: Range<Int>? = nil, _ body: (UnsafeRawBufferPointer) throws -> sending R) rethrows -> sending R? {
        guard let bytes = contiguous(buffer, range ?? 0..<count) else { return nil }
        return try body(UnsafeRawBufferPointer(bytes))
    }

    public mutating func withContiguousMutableStorageIfAvailable<R>(in range: Range<Int>? = nil,
                                                                    _ body: (UnsafeMutableRawBufferPointer) throws -> sending R) rethrows -> sending R? {
        guard let bytes = contiguous(buffer, range ?? 0..<count) else { return nil }
        return try body(bytes)
    }

    public func withUnsafeBlockRegions<R>(_ body: ([CMReadOnlyDataBlockBuffer.BlockRegion]) throws -> sending R) rethrows -> sending R {
        try body(Region.all(buffer).map(CMReadOnlyDataBlockBuffer.BlockRegion.init))
    }

    public mutating func withUnsafeMutableBlockRegions<R>(_ body: ([BlockRegion]) throws -> sending R) rethrows -> sending R {
        try body(Region.all(buffer).map(BlockRegion.init))
    }

    /// The destination must have room for all of the range.
    public func copyBytes<R: RangeExpression>(to destination: UnsafeMutableRawBufferPointer, from range: R) where R.Bound == Int {
        let range = range.relative(to: 0..<count)
        precondition(destination.count >= range.count, "the destination is too small")
        guard !range.isEmpty else { return }
        try! check(CMBlockBufferCopyDataBytes(buffer, atOffset: range.lowerBound, dataLength: range.count, destination: destination.baseAddress!))
    }

    public func copyBytes(to destination: UnsafeMutableRawBufferPointer) { copyBytes(to: destination, from: 0..<count) }

    public mutating func append(referenceOf other: consuming CMMutableDataBlockBuffer, range: Range<Int>? = nil, optimizeDepth: Bool = true) {
        CoreMedia.append(other.buffer, range ?? 0..<other.count, to: buffer, optimizeDepth: optimizeDepth)
    }

    public static func += (lhs: inout CMMutableDataBlockBuffer, rhs: consuming CMMutableDataBlockBuffer) { lhs.append(referenceOf: rhs) }

    public mutating func extend(by count: Int) {
        guard count > 0 else { return }
        if let source {
            let block = source.allocate(count)
            precondition(block.count >= count, "the block source gave less memory than it was asked for")
            try! buffer.append(buffer: block[0..<count], deallocator: { _, _ in source.deallocate(block) })
        } else {
            try! buffer.append(length: count, flags: .assureMemoryNow)
        }
    }

    /// The bytes must be as many as the range has.
    public mutating func replaceSubrange(_ range: Range<Int>, with bytes: UnsafeRawBufferPointer) {
        precondition(bytes.count == range.count, "a range is replaced by as many bytes")
        guard !range.isEmpty else { return }
        try! check(CMBlockBufferReplaceDataBytes(with: bytes.baseAddress!, blockBuffer: buffer, offsetIntoDestination: range.lowerBound, dataLength: range.count))
    }

    public mutating func replaceAll(with bytes: UnsafeRawBufferPointer) { replaceSubrange(0..<count, with: bytes) }

    public mutating func replaceSubrange(_ range: Range<Int>, with bytes: some DataProtocol) {
        precondition(bytes.count == range.count, "a range is replaced by as many bytes")
        var offset = range.lowerBound
        for region in bytes.regions {
            region.withUnsafeBytes { replaceSubrange(offset..<offset + $0.count, with: $0) }
            offset += region.count
        }
    }

    public mutating func replaceAll(with bytes: some DataProtocol) { replaceSubrange(0..<count, with: bytes) }

    public mutating func replaceSubrange(_ range: Range<Int>, repeating byte: UInt8) {
        guard !range.isEmpty else { return }
        try! check(CMBlockBufferFillDataBytes(with: CChar(bitPattern: byte), blockBuffer: buffer, offsetIntoDestination: range.lowerBound, dataLength: range.count))
    }

    public mutating func replaceAll(repeating byte: UInt8) { replaceSubrange(0..<count, repeating: byte) }
}

extension CMMutableDataBlockBuffer {
    public typealias Index = Int
    public typealias Indices = Range<Int>
    public var startIndex: Int { 0 }
    public var endIndex: Int { count }
    public var indices: Indices { 0..<count }

    public subscript(position: Int) -> UInt8 {
        get {
            var byte: UInt8 = 0
            try! check(CMBlockBufferCopyDataBytes(buffer, atOffset: position, dataLength: 1, destination: &byte))
            return byte
        }
        set { replaceSubrange(position..<position + 1, repeating: newValue) }
    }

    /// Contiguous bytes of the buffer that can be changed, indexed as in it.
    public struct BlockRegion: DataProtocol, ContiguousBytes {
        public typealias Index = CMMutableDataBlockBuffer.Index
        public typealias Indices = CMMutableDataBlockBuffer.Indices
        public typealias Regions = CollectionOfOne<BlockRegion>

        private let region: Region
        public let startIndex: Int
        public var endIndex: Int { startIndex + region.bytes.count }
        public var count: Int { region.bytes.count }

        fileprivate init(_ region: Region) {
            self.region = region
            startIndex = region.start
        }

        public subscript(position: Index) -> UInt8 {
            get { region.bytes[region.index(position)] }
            set { region.bytes[region.index(position)] = newValue }
        }

        public var regions: CollectionOfOne<BlockRegion> { CollectionOfOne(self) }

        public func withUnsafeBytes<ResultType>(_ body: (UnsafeRawBufferPointer) throws -> ResultType) rethrows -> ResultType {
            try withExtendedLifetime(region.owner) { try body(UnsafeRawBufferPointer(region.bytes)) }
        }

        public func withUnsafeMutableBytes<ResultType>(_ body: (UnsafeMutableRawBufferPointer) throws -> ResultType) rethrows -> ResultType {
            try withExtendedLifetime(region.owner) { try body(region.bytes) }
        }
    }

    /// Reuses the memory of the buffers it made, once they are gone.
    public final class MemoryPool: Sendable {
        nonisolated(unsafe) private let pool: CMMemoryPool

        public init(ageOutDuration: TimeInterval = 0.5) {
            pool = CMMemoryPoolCreate(options: [kCMMemoryPoolOption_AgeOutPeriod: ageOutDuration] as CFDictionary)
        }

        deinit { CMMemoryPoolInvalidate(pool) }

        public func makeBlockBuffer(count: Int) -> CMMutableDataBlockBuffer {
            guard count > 0 else { return CMMutableDataBlockBuffer() }
            return CMMutableDataBlockBuffer(unsafeBlockBuffer: try! CMBlockBuffer(length: count, allocator: CMMemoryPoolGetAllocator(pool), flags: .assureMemoryNow))
        }

        public func makeBlockBuffer(copying audioBuffers: UnsafePointer<AudioBufferList>) -> CMMutableDataBlockBuffer {
            var made = makeBlockBuffer(count: CMMutableDataBlockBuffer.size(audioBuffers))
            made.copy(audioBuffers)
            return made
        }

        public func flush() { CMMemoryPoolFlush(pool) }
    }
}

@available(*, unavailable)
extension CMMutableDataBlockBuffer.BlockRegion: Sendable {}
