// SPDX-License-Identifier: MIT OR Apache-2.0
// The attributes a pixel buffer is made from (complete), and those a client can take
// (any of them may be missing). build.sh compiles this file a second time with the names
// changed, as CVBuffer.CreationAttributes and CVBuffer.Attributes, the types' first names.
import CoreGraphics
import Foundation

/// A CFDictionary's entries, as Swift's sendable values. (Sendable has no run-time part.)
func sendable(_ dictionary: [String: Any]) -> [String: any Sendable] {
    unsafeBitCast(dictionary, to: [String: any Sendable].self)
}

private func set(_ raw: inout [String: any Sendable], _ key: CFString, _ value: Int?) {
    raw[key as String] = value.map { NSNumber(value: $0) }
}

private func set(_ raw: inout [String: any Sendable], _ key: CFString, _ value: Bool) {
    raw[key as String] = NSNumber(value: value)
}

private func readSize(_ raw: [String: any Sendable]) -> CVImageSize? {
    guard let width = raw[kCVPixelBufferWidthKey as String] as? Int,
          let height = raw[kCVPixelBufferHeightKey as String] as? Int else { return nil }
    return CVImageSize(width: width, height: height)
}

private func writeSize(_ raw: inout [String: any Sendable], _ size: CVImageSize?) {
    set(&raw, kCVPixelBufferWidthKey, size?.width)
    set(&raw, kCVPixelBufferHeightKey, size?.height)
}

private func readPadding(_ raw: [String: any Sendable]) -> CVPixelBufferPadding? {
    func side(_ key: CFString) -> Int { raw[key as String] as? Int ?? 0 }
    let padding = CVPixelBufferPadding(left: side(kCVPixelBufferExtendedPixelsLeftKey), right: side(kCVPixelBufferExtendedPixelsRightKey),
                                       top: side(kCVPixelBufferExtendedPixelsTopKey), bottom: side(kCVPixelBufferExtendedPixelsBottomKey))
    return padding == .zero ? nil : padding
}

private func writePadding(_ raw: inout [String: any Sendable], _ padding: CVPixelBufferPadding?) {
    set(&raw, kCVPixelBufferExtendedPixelsLeftKey, padding?.left)
    set(&raw, kCVPixelBufferExtendedPixelsRightKey, padding?.right)
    set(&raw, kCVPixelBufferExtendedPixelsTopKey, padding?.top)
    set(&raw, kCVPixelBufferExtendedPixelsBottomKey, padding?.bottom)
}

private func readCompatibility(_ raw: [String: any Sendable]) -> CVPixelFormatDescription.Compatibility {
    var result: CVPixelFormatDescription.Compatibility = []
    if raw[kCVPixelBufferMetalCompatibilityKey as String] as? Bool == true { result.insert(.metalTexture) }
    if raw[kCVPixelBufferCGBitmapContextCompatibilityKey as String] as? Bool == true { result.insert(.cgBitmapContext) }
    if raw[kCVPixelBufferCGImageCompatibilityKey as String] as? Bool == true { result.insert(.cgImage) }
    return result
}

private func writeCompatibility(_ raw: inout [String: any Sendable], _ value: CVPixelFormatDescription.Compatibility) {
    set(&raw, kCVPixelBufferMetalCompatibilityKey, value.contains(.metalTexture))
    set(&raw, kCVPixelBufferCGBitmapContextCompatibilityKey, value.contains(.cgBitmapContext))
    set(&raw, kCVPixelBufferCGImageCompatibilityKey, value.contains(.cgImage))
}

/// The surface properties asked for; nil for a buffer in plain memory.
private func readSurface(_ raw: [String: any Sendable]) -> [String: any Sendable]? {
    (raw[kCVPixelBufferIOSurfacePropertiesKey as String] as? [String: Any]).map(sendable)
}

private func writeSurface(_ raw: inout [String: any Sendable], _ properties: [String: any Sendable]?) {
    raw[kCVPixelBufferIOSurfacePropertiesKey as String] = properties.map { $0 as NSDictionary }
}

private func readFormats(_ raw: [String: any Sendable]) -> [CVPixelFormatType]? {
    let value = raw[kCVPixelBufferPixelFormatTypeKey as String]
    if let one = value as? OSType { return [CVPixelFormatType(rawValue: one)] }
    return (value as? [OSType])?.map(CVPixelFormatType.init(rawValue:))
}

// The keys CoreVideo keeps out of its headers.
private let wiringKey = "IOSurfaceWiringAssertion" as CFString
private let purgeableKey = "IOSurfacePurgeable" as CFString
private let realTimeKey = "PreferRealTimeCacheModeIfEveryoneDoes" as CFString
private let descriptionKey = "PixelFormatDescription"

public struct CVPixelBufferCreationAttributes: Sendable, Equatable {
    public enum Backing: Sendable, Equatable {
        case memory
        case ioSurface
        case ioSurfaceWithProperties([String: any Sendable])

        var properties: [String: any Sendable]? {
            switch self {
            case .memory: return nil
            case .ioSurface: return [:]
            case .ioSurfaceWithProperties(let properties): return properties
            }
        }

        init(properties: [String: any Sendable]?) {
            guard let properties else { self = .memory; return }
            self = properties.isEmpty ? .ioSurface : .ioSurfaceWithProperties(properties)
        }

        public static func == (lhs: Backing, rhs: Backing) -> Bool {
            switch (lhs, rhs) {
            case (.memory, .memory), (.ioSurface, .ioSurface): return true
            case (.ioSurfaceWithProperties(let a), .ioSurfaceWithProperties(let b)): return (a as NSDictionary).isEqual(b as NSDictionary)
            default: return false
            }
        }
    }

    public var pixelFormatType: CVPixelFormatType
    public var size: CVImageSize
    public var backing: Backing = .ioSurface
    public var compatibility: CVPixelFormatDescription.Compatibility
    public var planeAlignment: Int?
    public var bytesPerRowAlignment: Int?
    public var extendedPixels: CVPixelBufferPadding?
    /// The dictionary these came from, whose other entries are kept.
    private var original = Original()
    public var formatDescription: CVPixelFormatDescription?
    public var preferRealTimeCacheMode = false
    public var takeIOSurfaceWiringAssertion = false
    public var makeIOSurfacePurgeable = false

    private struct Original: Sendable, Equatable {
        var entries: [String: any Sendable] = [:]
        static func == (a: Original, b: Original) -> Bool { (a.entries as NSDictionary).isEqual(b.entries as NSDictionary) }
    }

    public init(pixelFormatType: CVPixelFormatType, size: CVImageSize, compatibility: CVPixelFormatDescription.Compatibility = [],
                bytesPerRowAlignment: Int? = nil, planeAlignment: Int? = nil, extendedPixels: CVPixelBufferPadding? = nil) {
        self.pixelFormatType = pixelFormatType
        self.size = size
        self.compatibility = compatibility
        self.bytesPerRowAlignment = bytesPerRowAlignment
        self.planeAlignment = planeAlignment
        self.extendedPixels = extendedPixels
    }

    /// The first format of those listed. As Apple's, compatibility isn't read back into the
    /// option set: it starts empty.
    public init?(_ attributes: CVPixelBufferAttributes) {
        let raw = attributes.rawAttributes
        guard let format = readFormats(raw)?.first, let size = readSize(raw) else { return nil }
        self.init(pixelFormatType: format, size: size, bytesPerRowAlignment: raw[kCVPixelBufferBytesPerRowAlignmentKey as String] as? Int,
                  planeAlignment: raw[kCVPixelBufferPlaneAlignmentKey as String] as? Int, extendedPixels: readPadding(raw))
        backing = Backing(properties: readSurface(raw))
        original.entries = raw
        if let description = raw[descriptionKey] as? [String: Any] { formatDescription = CVPixelFormatDescription(dictionary: description) }
        preferRealTimeCacheMode = raw[realTimeKey as String] as? Bool ?? false
        takeIOSurfaceWiringAssertion = raw[wiringKey as String] as? Bool ?? false
        makeIOSurfacePurgeable = raw[purgeableKey as String] as? Bool ?? false
    }

    var entries: [String: any Sendable] {
        var raw = original.entries
        raw[kCVPixelBufferPixelFormatTypeKey as String] = NSNumber(value: pixelFormatType.rawValue)
        writeSize(&raw, size)
        writeSurface(&raw, backing.properties)
        writeCompatibility(&raw, compatibility)
        set(&raw, kCVPixelBufferPlaneAlignmentKey, planeAlignment)
        set(&raw, kCVPixelBufferBytesPerRowAlignmentKey, bytesPerRowAlignment)
        writePadding(&raw, extendedPixels)
        raw[descriptionKey] = formatDescription.map { $0.dictionary as NSDictionary }
        set(&raw, realTimeKey, preferRealTimeCacheMode)
        set(&raw, wiringKey, takeIOSurfaceWiringAssertion)
        set(&raw, purgeableKey, makeIOSurfacePurgeable)
        return raw
    }

    public var dictionaryRepresentation: CFDictionary { entries as CFDictionary }
}

@dynamicMemberLookup
public struct CVPixelBufferAttributes: Sendable {
    public private(set) var rawAttributes: [String: any Sendable]

    public init(rawAttributes: [String: any Sendable]) { self.rawAttributes = rawAttributes }

    public init(dictionaryRepresentation: CFDictionary) { rawAttributes = sendable(dictionaryRepresentation as? [String: Any] ?? [:]) }

    public init(_ attributes: CVPixelBufferCreationAttributes) { rawAttributes = attributes.entries }

    public init(pixelFormatTypes: [CVPixelFormatType]? = nil, size: CVImageSize? = nil, compatibility: CVPixelFormatDescription.Compatibility = [],
                bytesPerRowAlignment: Int? = nil, planeAlignment: Int? = nil, extendedPixels: CVPixelBufferPadding? = nil) {
        rawAttributes = [:]
        self.pixelFormatTypes = pixelFormatTypes
        writeSize(&rawAttributes, size)
        writeSurface(&rawAttributes, [:])
        writeCompatibility(&rawAttributes, compatibility)
        set(&rawAttributes, kCVPixelBufferBytesPerRowAlignmentKey, bytesPerRowAlignment)
        set(&rawAttributes, kCVPixelBufferPlaneAlignmentKey, planeAlignment)
        writePadding(&rawAttributes, extendedPixels)
    }

    /// What satisfies all of the values; nil when nothing can.
    public init?(merging values: [CVPixelBufferAttributes]) {
        var merged: CFDictionary?
        guard CVPixelBufferCreateResolvedAttributesDictionary(nil, values.map(\.dictionaryRepresentation) as CFArray, &merged) == kCVReturnSuccess,
              let merged else { return nil }
        self.init(dictionaryRepresentation: merged)
    }

    public var dictionaryRepresentation: CFDictionary { rawAttributes as CFDictionary }

    public var pixelFormatTypes: [CVPixelFormatType]? {
        get { readFormats(rawAttributes) }
        set { rawAttributes[kCVPixelBufferPixelFormatTypeKey as String] = newValue.map { $0.map { NSNumber(value: $0.rawValue) } as NSArray } }
    }

    public subscript(dynamicMember keyPath: WritableKeyPath<CVPixelBufferCreationAttributes, CVPixelFormatType>) -> CVPixelFormatType? {
        get { readFormats(rawAttributes)?.first }
        set { rawAttributes[kCVPixelBufferPixelFormatTypeKey as String] = newValue.map { NSNumber(value: $0.rawValue) } }
    }

    public subscript(dynamicMember keyPath: WritableKeyPath<CVPixelBufferCreationAttributes, CVImageSize>) -> CVImageSize? {
        get { readSize(rawAttributes) }
        set { writeSize(&rawAttributes, newValue) }
    }

    public subscript(dynamicMember keyPath: WritableKeyPath<CVPixelBufferCreationAttributes, CVPixelBufferCreationAttributes.Backing>)
        -> CVPixelBufferCreationAttributes.Backing {
        get { CVPixelBufferCreationAttributes.Backing(properties: readSurface(rawAttributes)) }
        set { writeSurface(&rawAttributes, newValue.properties) }
    }

    public subscript(dynamicMember keyPath: WritableKeyPath<CVPixelBufferCreationAttributes, CVPixelFormatDescription.Compatibility>)
        -> CVPixelFormatDescription.Compatibility {
        get { readCompatibility(rawAttributes) }
        set { writeCompatibility(&rawAttributes, newValue) }
    }

    public subscript(dynamicMember keyPath: WritableKeyPath<CVPixelBufferCreationAttributes, CVPixelBufferPadding?>) -> CVPixelBufferPadding? {
        get { readPadding(rawAttributes) }
        set { writePadding(&rawAttributes, newValue) }
    }

    public subscript(dynamicMember keyPath: WritableKeyPath<CVPixelBufferCreationAttributes, CVPixelFormatDescription?>) -> CVPixelFormatDescription? {
        get { (rawAttributes[descriptionKey] as? [String: Any]).flatMap(CVPixelFormatDescription.init(dictionary:)) }
        set { rawAttributes[descriptionKey] = newValue.map { $0.dictionary as NSDictionary } }
    }

    private static func key(_ keyPath: WritableKeyPath<CVPixelBufferCreationAttributes, Int?>) -> CFString {
        keyPath == \.planeAlignment ? kCVPixelBufferPlaneAlignmentKey : kCVPixelBufferBytesPerRowAlignmentKey
    }

    public subscript(dynamicMember keyPath: WritableKeyPath<CVPixelBufferCreationAttributes, Int?>) -> Int? {
        get { rawAttributes[Self.key(keyPath) as String] as? Int }
        set { set(&rawAttributes, Self.key(keyPath), newValue) }
    }

    private static func key(_ keyPath: WritableKeyPath<CVPixelBufferCreationAttributes, Bool>) -> CFString {
        if keyPath == \.preferRealTimeCacheMode { return realTimeKey }
        return keyPath == \.takeIOSurfaceWiringAssertion ? wiringKey : purgeableKey
    }

    public subscript(dynamicMember keyPath: WritableKeyPath<CVPixelBufferCreationAttributes, Bool>) -> Bool? {
        get { rawAttributes[Self.key(keyPath) as String] as? Bool }
        set { rawAttributes[Self.key(keyPath) as String] = newValue.map { NSNumber(value: $0) } }
    }
}
