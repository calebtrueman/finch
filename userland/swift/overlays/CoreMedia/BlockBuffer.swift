// SPDX-License-Identifier: MIT OR Apache-2.0
// Block buffers, and slices of them.
import Foundation

public protocol CMBlockBufferProtocol {
    var owner: CMBlockBuffer { get }
    var startIndex: Int { get }
    var endIndex: Int { get }
}

extension CMBlockBuffer {
    /// Part of a block buffer.
    public struct Slice {
        fileprivate let buffer: CMBlockBuffer
        fileprivate let bounds: Range<Int>
    }
}

@available(*, unavailable)
extension CMBlockBuffer.Slice: Sendable {}

extension CMBlockBuffer.Slice: CMBlockBufferProtocol {
    public var owner: CMBlockBuffer { buffer }
    public var startIndex: Int { bounds.lowerBound }
    public var endIndex: Int { bounds.upperBound }
}

extension CMBlockBuffer: CMBlockBufferProtocol {
    public var owner: CMBlockBuffer { self }
    public var startIndex: Int { 0 }
    public var endIndex: Int { CMBlockBufferGetDataLength(self) }
}

extension CMBlockBufferProtocol {
    public subscript(bounds: Range<Int>) -> CMBlockBuffer.Slice {
        precondition(bounds.lowerBound >= startIndex && bounds.upperBound <= endIndex, "range out of bounds")
        return .init(buffer: owner, bounds: bounds)
    }

    public subscript(bounds: ClosedRange<Int>) -> CMBlockBuffer.Slice { self[Range(bounds)] }
    public subscript(bounds: PartialRangeUpTo<Int>) -> CMBlockBuffer.Slice { self[startIndex..<bounds.upperBound] }
    public subscript(bounds: PartialRangeThrough<Int>) -> CMBlockBuffer.Slice { self[startIndex..<bounds.upperBound + 1] }
    public subscript(bounds: PartialRangeFrom<Int>) -> CMBlockBuffer.Slice { self[bounds.lowerBound..<endIndex] }
    public subscript(bounds: (UnboundedRange_) -> ()) -> CMBlockBuffer.Slice { self[startIndex..<endIndex] }
}

// MARK: - Making them

/// A block source that calls Swift closures, which it owns until the memory is freed.
private final class BlockSource {
    let allocate: CMBlockBuffer.CustomBlockAllocator?
    let deallocate: CMBlockBuffer.CustomBlockDeallocator

    init(allocate: CMBlockBuffer.CustomBlockAllocator?, deallocate: @escaping CMBlockBuffer.CustomBlockDeallocator) {
        self.allocate = allocate
        self.deallocate = deallocate
    }

    /// The C form. The closures are released once the block is freed.
    var source: CMBlockBufferCustomBlockSource {
        .init(version: kCMBlockBufferCustomBlockSourceVersion,
              AllocateBlock: { context, size in Unmanaged<BlockSource>.fromOpaque(context!).takeUnretainedValue().allocate?(size) },
              FreeBlock: { context, block, size in Unmanaged<BlockSource>.fromOpaque(context!).takeRetainedValue().deallocate(block, size) },
              refCon: Unmanaged.passRetained(self).toOpaque())
    }
}

extension CMBlockBuffer {
    public typealias CustomBlockAllocator = (Int) -> UnsafeMutableRawPointer?
    public typealias CustomBlockDeallocator = (UnsafeMutableRawPointer, Int) -> Void

    public struct Flags: OptionSet, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }

        public static let assureMemoryNow = Self(rawValue: kCMBlockBufferAssureMemoryNowFlag)
        public static let alwaysCopyData = Self(rawValue: kCMBlockBufferAlwaysCopyDataFlag)
        public static let dontOptimizeDepth = Self(rawValue: kCMBlockBufferDontOptimizeDepthFlag)
        public static let permitEmptyReference = Self(rawValue: kCMBlockBufferPermitEmptyReferenceFlag)
    }
}

/// The buffer a slice is of, and its offset and length there.
private func parts(_ slice: Slice<UnsafeMutableRawBufferPointer>) -> (UnsafeMutableRawPointer?, Int, Int, Int) {
    (slice.base.baseAddress, slice.base.count, slice.startIndex, slice.count)
}

public protocol _CMBlockBufferInitTrampoline: _CMInitTrampoline where T == CMBlockBuffer {}

extension _CMBlockBufferInitTrampoline {
    public init(capacity: Int = 0, flags: CMBlockBuffer.Flags = []) throws {
        self.init(referencing: try make {
            CMBlockBufferCreateEmpty(allocator: nil, capacity: UInt32(capacity), flags: flags.rawValue, blockBufferOut: &$0)
        })
    }

    public init(buffer: UnsafeMutableRawBufferPointer, allocator: CFAllocator? = kCFAllocatorDefault, flags: CMBlockBuffer.Flags = []) throws {
        try self.init(buffer: buffer[...], allocator: allocator, flags: flags)
    }

    public init(buffer: Slice<UnsafeMutableRawBufferPointer>, allocator: CFAllocator? = kCFAllocatorDefault, flags: CMBlockBuffer.Flags = []) throws {
        let (base, length, offset, count) = parts(buffer)
        self.init(referencing: try make {
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: base, blockLength: length, blockAllocator: allocator, customBlockSource: nil,
                                               offsetToData: offset, dataLength: count, flags: flags.rawValue, blockBufferOut: &$0)
        })
    }

    public init(length: Int, allocator: CFAllocator? = kCFAllocatorDefault, range: Range<Int>? = nil, flags: CMBlockBuffer.Flags = []) throws {
        let range = range ?? 0..<length
        self.init(referencing: try make {
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: allocator, customBlockSource: nil,
                                               offsetToData: range.lowerBound, dataLength: range.count, flags: flags.rawValue, blockBufferOut: &$0)
        })
    }

    public init(buffer: UnsafeMutableRawBufferPointer, deallocator: @escaping CMBlockBuffer.CustomBlockDeallocator, flags: CMBlockBuffer.Flags = []) throws {
        try self.init(buffer: buffer[...], deallocator: deallocator, flags: flags)
    }

    public init(buffer: Slice<UnsafeMutableRawBufferPointer>, deallocator: @escaping CMBlockBuffer.CustomBlockDeallocator,
                flags: CMBlockBuffer.Flags = []) throws {
        let (base, length, offset, count) = parts(buffer)
        var source = BlockSource(allocate: nil, deallocate: deallocator).source
        self.init(referencing: try make {
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: base, blockLength: length, blockAllocator: nil, customBlockSource: &source,
                                               offsetToData: offset, dataLength: count, flags: flags.rawValue, blockBufferOut: &$0)
        })
    }

    public init(length: Int, allocator: @escaping CMBlockBuffer.CustomBlockAllocator, deallocator: @escaping CMBlockBuffer.CustomBlockDeallocator,
                range: Range<Int>? = nil, flags: CMBlockBuffer.Flags = []) throws {
        let range = range ?? 0..<length
        var source = BlockSource(allocate: allocator, deallocate: deallocator).source
        self.init(referencing: try make {
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil, customBlockSource: &source,
                                               offsetToData: range.lowerBound, dataLength: range.count, flags: flags.rawValue, blockBufferOut: &$0)
        })
    }

    public init<Reference: CMBlockBufferProtocol>(bufferReference: Reference, flags: CMBlockBuffer.Flags = []) throws {
        self.init(referencing: try make {
            CMBlockBufferCreateWithBufferReference(allocator: nil, referenceBuffer: bufferReference.owner, offsetToData: bufferReference.startIndex,
                                                   dataLength: bufferReference.dataLength, flags: flags.rawValue, blockBufferOut: &$0)
        })
    }
}

extension CMBlockBuffer: _CMBlockBufferInitTrampoline {
    public typealias T = CMBlockBuffer
}

// MARK: - Using them

extension CMBlockBufferProtocol {
    public var dataLength: Int { endIndex - startIndex }
    public var isContiguous: Bool { CMBlockBufferIsRangeContiguous(owner, atOffset: startIndex, length: dataLength) }

    public func makeContiguous(allocator: CFAllocator? = kCFAllocatorDefault, flags: CMBlockBuffer.Flags = []) throws -> CMBlockBuffer {
        try make {
            CMBlockBufferCreateContiguous(allocator: nil, sourceBuffer: owner, blockAllocator: allocator, customBlockSource: nil, offsetToData: startIndex,
                                          dataLength: dataLength, flags: flags.rawValue, blockBufferOut: &$0)
        }
    }

    public func makeContiguous(allocator: @escaping CMBlockBuffer.CustomBlockAllocator, deallocator: @escaping CMBlockBuffer.CustomBlockDeallocator,
                               flags: CMBlockBuffer.Flags = []) throws -> CMBlockBuffer {
        var source = BlockSource(allocate: allocator, deallocate: deallocator).source
        return try make {
            CMBlockBufferCreateContiguous(allocator: nil, sourceBuffer: owner, blockAllocator: nil, customBlockSource: &source, offsetToData: startIndex,
                                          dataLength: dataLength, flags: flags.rawValue, blockBufferOut: &$0)
        }
    }

    /// The bytes where they are, or copied together if they aren't.
    public func withContiguousStorage<R>(_ body: (UnsafeRawBufferPointer) throws -> R) throws -> R {
        let length = dataLength
        let buffer = isContiguous ? nil : try makeContiguous()
        return try withExtendedLifetime(buffer) {
            var available = 0
            var pointer: UnsafeMutablePointer<CChar>?
            try check(CMBlockBufferGetDataPointer(buffer ?? owner, atOffset: buffer == nil ? startIndex : 0, lengthAtOffsetOut: &available,
                                                  totalLengthOut: nil, dataPointerOut: &pointer))
            return try body(UnsafeRawBufferPointer(start: pointer, count: length))
        }
    }

    public func dataBytes() throws -> Data {
        var data = Data(count: dataLength)
        if !data.isEmpty { try data.withUnsafeMutableBytes { try copyDataBytes(to: $0) } }
        return data
    }

    public func copyDataBytes(to destination: UnsafeMutableRawBufferPointer) throws {
        guard let base = destination.baseAddress else { throw CMBlockBuffer.Error.badPointerParameter }
        try check(CMBlockBufferCopyDataBytes(owner, atOffset: startIndex, dataLength: min(destination.count, dataLength), destination: base))
    }

    public func replaceDataBytes(with sourceBytes: UnsafeRawBufferPointer) throws {
        guard let base = sourceBytes.baseAddress else { throw CMBlockBuffer.Error.badPointerParameter }
        try check(CMBlockBufferReplaceDataBytes(with: base, blockBuffer: owner, offsetIntoDestination: startIndex, dataLength: min(sourceBytes.count, dataLength)))
    }

    public func fillDataBytes(with fillByte: UInt8) throws {
        try check(CMBlockBufferFillDataBytes(with: CChar(bitPattern: fillByte), blockBuffer: owner, offsetIntoDestination: startIndex, dataLength: dataLength))
    }
}

extension CMBlockBuffer {
    public class var typeID: CFTypeID { CMBlockBufferGetTypeID() }
    public var isEmpty: Bool { CMBlockBufferIsEmpty(self) }

    public func append(length: Int, allocator: CFAllocator? = kCFAllocatorDefault, range: Range<Int>? = nil, flags: Flags = []) throws {
        let range = range ?? 0..<length
        try check(CMBlockBufferAppendMemoryBlock(self, memoryBlock: nil, length: length, blockAllocator: allocator, customBlockSource: nil,
                                                 offsetToData: range.lowerBound, dataLength: range.count, flags: flags.rawValue))
    }

    public func append(buffer: UnsafeMutableRawBufferPointer, allocator: CFAllocator? = kCFAllocatorDefault, flags: Flags = []) throws {
        try append(buffer: buffer[...], allocator: allocator, flags: flags)
    }

    public func append(buffer: Swift.Slice<UnsafeMutableRawBufferPointer>, allocator: CFAllocator? = kCFAllocatorDefault, flags: Flags = []) throws {
        let (base, length, offset, count) = parts(buffer)
        try check(CMBlockBufferAppendMemoryBlock(self, memoryBlock: base, length: length, blockAllocator: allocator, customBlockSource: nil,
                                                 offsetToData: offset, dataLength: count, flags: flags.rawValue))
    }

    public func append(length: Int, allocator: @escaping CustomBlockAllocator, deallocator: @escaping CustomBlockDeallocator, range: Range<Int>? = nil,
                       flags: Flags = []) throws {
        let range = range ?? 0..<length
        var source = BlockSource(allocate: allocator, deallocate: deallocator).source
        try check(CMBlockBufferAppendMemoryBlock(self, memoryBlock: nil, length: length, blockAllocator: nil, customBlockSource: &source,
                                                 offsetToData: range.lowerBound, dataLength: range.count, flags: flags.rawValue))
    }

    public func append(buffer: UnsafeMutableRawBufferPointer, deallocator: @escaping CustomBlockDeallocator, flags: Flags = []) throws {
        try append(buffer: buffer[...], deallocator: deallocator, flags: flags)
    }

    public func append(buffer: Swift.Slice<UnsafeMutableRawBufferPointer>, deallocator: @escaping CustomBlockDeallocator, flags: Flags = []) throws {
        let (base, length, offset, count) = parts(buffer)
        var source = BlockSource(allocate: nil, deallocate: deallocator).source
        try check(CMBlockBufferAppendMemoryBlock(self, memoryBlock: base, length: length, blockAllocator: nil, customBlockSource: &source,
                                                 offsetToData: offset, dataLength: count, flags: flags.rawValue))
    }

    public func append<Reference: CMBlockBufferProtocol>(bufferReference: Reference, flags: Flags = []) throws {
        try check(CMBlockBufferAppendBufferReference(self, targetBBuf: bufferReference.owner, offsetToData: bufferReference.startIndex,
                                                     dataLength: bufferReference.dataLength, flags: flags.rawValue))
    }

    public func assureBlockMemory() throws { try check(CMBlockBufferAssureBlockMemory(self)) }

    /// The contiguous bytes from an offset on.
    public func withUnsafeMutableBytes<R>(atOffset offset: Int = 0, _ body: (UnsafeMutableRawBufferPointer) throws -> R) throws -> R {
        var available = 0
        var pointer: UnsafeMutablePointer<CChar>?
        try check(CMBlockBufferGetDataPointer(self, atOffset: offset, lengthAtOffsetOut: &available, totalLengthOut: nil, dataPointerOut: &pointer))
        return try body(UnsafeMutableRawBufferPointer(start: pointer, count: available))
    }
}
