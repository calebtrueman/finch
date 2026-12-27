// SPDX-License-Identifier: MIT OR Apache-2.0
// CoreVideo's buffers in Swift: the protocols, the mutable pixel buffer with one owner, the
// shared read-only one, and pools of them.
import CoreGraphics
import Foundation
import IOSurface

public struct CVImageSize: Hashable, Sendable {
    public var width: Int
    public var height: Int
    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
    public static let zero = CVImageSize(width: 0, height: 0)
}

extension CVImageSize {
    public init(_ size: CGSize, rounded rule: FloatingPointRoundingRule = .down) {
        self.init(width: Int(size.width.rounded(rule)), height: Int(size.height.rounded(rule)))
    }
}

extension CGSize {
    public init(_ size: CVImageSize) { self.init(width: size.width, height: size.height) }
}

public enum CVImageBufferOriginPosition: Hashable, Sendable {
    case topLeft
    case bottomLeft
}

@frozen
public struct CVPixelBufferPlaneProperties: Hashable, Sendable {
    public var size: CVImageSize
    public var bytesPerRow: Int
    public init(size: CVImageSize, bytesPerRow: Int) {
        self.size = size
        self.bytesPerRow = bytesPerRow
    }
}

@frozen
public struct CVPixelBufferPadding: Hashable, Sendable, BitwiseCopyable {
    public var left: Int
    public var right: Int
    public var top: Int
    public var bottom: Int
    public init(left: Int = 0, right: Int = 0, top: Int = 0, bottom: Int = 0) {
        self.left = left
        self.right = right
        self.top = top
        self.bottom = bottom
    }
    public static let zero = CVPixelBufferPadding()
}

extension CVBuffer {
    @available(*, deprecated, renamed: "CVImageBufferOriginPosition")
    public typealias OriginPosition = CVImageBufferOriginPosition
    @available(*, deprecated, renamed: "CVImageSize")
    public typealias Size = CVImageSize
    @available(*, deprecated, renamed: "CVPixelBufferPlaneProperties")
    public typealias PlaneProperties = CVPixelBufferPlaneProperties
    @available(*, deprecated, renamed: "CVPixelBufferPadding")
    public typealias Padding = CVPixelBufferPadding
}

// MARK: - The protocols

public protocol CVBufferRepresentable<Buffer>: ~Copyable {
    associatedtype Buffer: CVBuffer
    func withUnsafeBuffer<R: ~Copyable>(_ body: (Buffer) throws -> sending R) rethrows -> sending R
}

extension CVBufferRepresentable where Self: ~Copyable {
    @inlinable @inline(__always)
    internal var unsafeBuffer: Buffer { withUnsafeBuffer(\.self) }
}

public protocol CVImageBufferRepresentable: CVBufferRepresentable, ~Copyable {}

extension CVImageBufferRepresentable where Self: ~Copyable {
    public var encodedSize: CGSize { withUnsafeBuffer { CVImageBufferGetEncodedSize($0) } }
    public var displaySize: CGSize { withUnsafeBuffer { CVImageBufferGetDisplaySize($0) } }
    public var cleanRect: CGRect { withUnsafeBuffer { CVImageBufferGetCleanRect($0) } }
    public var originPosition: CVImageBufferOriginPosition { withUnsafeBuffer { CVImageBufferIsFlipped($0) } ? .topLeft : .bottomLeft }
    public var colorSpace: CGColorSpace? { withUnsafeBuffer { CVImageBufferGetColorSpace($0)?.takeUnretainedValue() } }
}

public protocol CVPixelBufferRepresentable: CVImageBufferRepresentable, ~Copyable {}

private func properties(_ buffer: CVPixelBuffer) -> [CVPixelBufferPlaneProperties] {
    guard CVPixelBufferIsPlanar(buffer) else {
        return [.init(size: .init(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)),
                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer))]
    }
    return (0..<CVPixelBufferGetPlaneCount(buffer)).map {
        .init(size: .init(width: CVPixelBufferGetWidthOfPlane(buffer, $0), height: CVPixelBufferGetHeightOfPlane(buffer, $0)),
              bytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(buffer, $0))
    }
}

/// Each plane's properties and visible rows; the buffer's memory must be locked.
private func planes(_ buffer: CVPixelBuffer) -> [(properties: CVPixelBufferPlaneProperties, bytes: UnsafeMutableRawBufferPointer)] {
    let planar = CVPixelBufferIsPlanar(buffer)
    return properties(buffer).enumerated().map { index, plane in
        let base = planar ? CVPixelBufferGetBaseAddressOfPlane(buffer, index) : CVPixelBufferGetBaseAddress(buffer)
        return (plane, UnsafeMutableRawBufferPointer(start: base, count: base == nil ? 0 : plane.bytesPerRow * plane.size.height))
    }
}

extension CVPixelBufferRepresentable where Self: ~Copyable {
    private var pixels: CVPixelBuffer { unsafeBitCast(unsafeBuffer, to: CVPixelBuffer.self) }

    public var creationAttributes: CVPixelBufferCreationAttributes {
        let buffer = pixels
        let made = CVPixelBufferAttributes(dictionaryRepresentation: CVPixelBufferCopyCreationAttributes(buffer))
        if let attributes = CVPixelBufferCreationAttributes(made) { return attributes }
        // (a buffer over the caller's memory may not say)
        var attributes = CVPixelBufferCreationAttributes(pixelFormatType: pixelFormatType, size: size)
        if CVPixelBufferGetIOSurface(buffer) == nil { attributes.backing = .memory }
        return attributes
    }

    public var pixelFormatType: CVPixelFormatType { .init(rawValue: CVPixelBufferGetPixelFormatType(pixels)) }
    public var size: CVImageSize { .init(width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels)) }

    public var extendedPixels: CVPixelBufferPadding {
        var left = 0, right = 0, top = 0, bottom = 0
        CVPixelBufferGetExtendedPixels(pixels, &left, &right, &top, &bottom)
        return .init(left: left, right: right, top: top, bottom: bottom)
    }

    /// A buffer that isn't planar has one plane here.
    public var planeCount: Int { isPlanar ? CVPixelBufferGetPlaneCount(pixels) : 1 }
    public var isPlanar: Bool { CVPixelBufferIsPlanar(pixels) }
    public var planeProperties: [CVPixelBufferPlaneProperties] { properties(pixels) }

    public func accessUnsafeRawPlaneBytes<R>(
        _ block: ([(properties: CVPixelBufferPlaneProperties, bytes: UnsafeRawBufferPointer)]) throws -> sending R
    ) rethrows -> sending R {
        let buffer = pixels
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        return try block(planes(buffer).map { ($0.properties, UnsafeRawBufferPointer($0.bytes)) })
    }

    public func isCompatibleWith(_ attributes: CVPixelBufferCreationAttributes) -> Bool {
        CVPixelBufferIsCompatibleWithAttributes(pixels, attributes.dictionaryRepresentation)
    }

    public func isCompatibleWith(_ attributes: CVPixelBufferAttributes) -> Bool {
        CVPixelBufferIsCompatibleWithAttributes(pixels, attributes.dictionaryRepresentation)
    }

    public func withUnsafeBackingIOSurfaceIfPresent<R>(_ block: (IOSurface) throws -> sending R) rethrows -> sending R? {
        guard let surface = CVPixelBufferGetIOSurface(pixels)?.takeUnretainedValue() else { return nil }
        return try block(unsafeBitCast(surface, to: IOSurface.self))
    }
}

// MARK: - The buffers

public final class CVReadOnlyPixelBuffer: CVPixelBufferRepresentable, Sendable {
    nonisolated(unsafe) private let buffer: CVPixelBuffer

    public init(_ mutableBuffer: consuming CVMutablePixelBuffer) { buffer = mutableBuffer.buffer }
    public init(unsafeBuffer: sending CVPixelBuffer) { buffer = unsafeBuffer }

    public func withUnsafeBuffer<R: ~Copyable>(_ body: (CVPixelBuffer) throws -> sending R) rethrows -> sending R { try body(buffer) }
    @_disfavoredOverload
    public func withUnsafeBuffer<R>(_ body: (CVPixelBuffer) throws -> sending R) rethrows -> sending R { try body(buffer) }
}

public struct CVMutablePixelBuffer: ~Copyable, Sendable, CVPixelBufferRepresentable {
    nonisolated(unsafe) fileprivate let buffer: CVPixelBuffer

    public init(unsafeBuffer: sending CVPixelBuffer) { buffer = unsafeBuffer }

    public init(_ attributes: CVPixelBufferCreationAttributes) throws {
        var made: CVPixelBuffer?
        try CVError.check(CVPixelBufferCreate(nil, attributes.size.width, attributes.size.height, attributes.pixelFormatType.rawValue,
                                              attributes.dictionaryRepresentation, &made))
        guard let made else { throw CVError.allocationFailed }
        buffer = made
    }

    public init(unsafeBacking ioSurface: IOSurface, matching attributes: CVPixelBufferCreationAttributes) throws {
        var made: Unmanaged<CVPixelBuffer>?
        try CVError.check(CVPixelBufferCreateWithIOSurface(nil, unsafeBitCast(ioSurface, to: IOSurfaceRef.self), attributes.dictionaryRepresentation, &made))
        guard let made else { throw CVError.allocationFailed }
        buffer = made.takeRetainedValue()
    }

    public func withUnsafeBuffer<R: ~Copyable>(_ body: (CVPixelBuffer) throws -> sending R) rethrows -> sending R { try body(buffer) }
    @_disfavoredOverload
    public func withUnsafeBuffer<R>(_ body: (CVPixelBuffer) throws -> sending R) rethrows -> sending R { try body(buffer) }

    public mutating func accessUnsafeMutableRawPlaneBytes<R>(
        _ block: ([(properties: CVPixelBufferPlaneProperties, bytes: UnsafeMutableRawBufferPointer)]) throws -> sending R
    ) rethrows -> sending R {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        return try block(planes(buffer))
    }

    /// False if the format has no way to fill them.
    @discardableResult
    public mutating func fillExtendedPixels() -> Bool {
        if let fill = CVPixelFormatDescription.Registry.shared[pixelFormatType]?.fill {
            fill(&self)
            return true
        }
        return CVPixelBufferFillExtendedPixels(buffer) == kCVReturnSuccess
    }

    public final class Pool: Sendable {
        public struct Configuration: Equatable, Sendable {
            public var name: String?
            public var ageOutDuration: TimeInterval
            public var minimumBufferCount: Int
            public var prefetchOnAllocation = false
            public init(ageOutDuration: TimeInterval = 1, minimumBufferCount: Int = 0) {
                self.ageOutDuration = ageOutDuration
                self.minimumBufferCount = minimumBufferCount
            }
        }

        public struct AllocationAttributes: Equatable, Sendable {
            public var allocationThreshold: Int?
            public init(allocationThreshold: Int? = nil) { self.allocationThreshold = allocationThreshold }
        }

        nonisolated(unsafe) private let pool: CVPixelBufferPool

        public init(unsafePool: sending CVPixelBufferPool) { pool = unsafePool }

        public init(pixelBufferAttributes attributes: CVPixelBufferCreationAttributes, configuration: Configuration = .init()) throws {
            let options: [CFString: Any] = [kCVPixelBufferPoolMinimumBufferCountKey: configuration.minimumBufferCount,
                                            kCVPixelBufferPoolMaximumBufferAgeKey: configuration.ageOutDuration]
            var made: CVPixelBufferPool?
            try CVError.check(CVPixelBufferPoolCreate(nil, options as CFDictionary, attributes.dictionaryRepresentation, &made))
            guard let made else { throw CVError.poolAllocationFailed }
            pool = made
        }

        public var pixelBufferAttributes: CVPixelBufferCreationAttributes {
            let attributes = CVPixelBufferPoolGetPixelBufferAttributes(pool) ?? [:] as CFDictionary
            guard let result = CVPixelBufferCreationAttributes(CVPixelBufferAttributes(dictionaryRepresentation: attributes)) else {
                preconditionFailure("the pool's attributes don't describe one kind of pixel buffer")
            }
            return result
        }

        public func makeMutablePixelBuffer(_ attributes: AllocationAttributes = .init()) throws -> CVMutablePixelBuffer {
            let options = attributes.allocationThreshold.map { [kCVPixelBufferPoolAllocationThresholdKey: $0] as CFDictionary }
            var made: CVPixelBuffer?
            try CVError.check(CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, options, &made))
            guard let made else { throw CVError.poolAllocationFailed }
            return CVMutablePixelBuffer(taking: made)
        }

        public func flush(agedOutOnly: Bool = true) { CVPixelBufferPoolFlush(pool, agedOutOnly ? [] : .excessBuffers) }
    }

    private init(taking buffer: CVPixelBuffer) { self.buffer = buffer }
}
