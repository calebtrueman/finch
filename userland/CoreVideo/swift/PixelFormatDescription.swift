// SPDX-License-Identifier: MIT OR Apache-2.0
// Pixel format descriptions in Swift, over the dictionaries CoreVideo registers.
import CoreGraphics
import Foundation

public struct CVPixelFormatType: RawRepresentable, Sendable, Hashable {
    public var rawValue: OSType
    public init(rawValue: OSType) { self.rawValue = rawValue }
    public var isCompressionAvailable: Bool { Self.compressed.contains(rawValue) && CVIsCompressedPixelFormatAvailable(rawValue) }

    /// The compressed formats' codes start with '&', '-' or '|' (kCVPixelFormatType_Lossless_... and Lossy_...).
    private static let compressed: Set<OSType> = {
        let all = CVPixelFormatDescriptionArrayCreateWithAllPixelFormatTypes(nil) as? [OSType] ?? []
        return Set(all.filter { [0x26, 0x2d, 0x7c].contains($0 >> 24) })
    }()
}

public struct CVPixelFormatDescription: Sendable, Equatable {
    public struct Dimensions: Hashable, Sendable {
        public var horizontal: Int
        public var vertical: Int
        public init(horizontal: Int, vertical: Int) {
            self.horizontal = horizontal
            self.vertical = vertical
        }
    }

    public struct Components: OptionSet, Hashable, Sendable {
        public var rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let rgb = Components(rawValue: 1)
        public static let yCbCr = Components(rawValue: 2)
        public static let grayscale = Components(rawValue: 4)
        public static let alpha = Components(rawValue: 8)
        public static let senselArray = Components(rawValue: 16)
    }

    public struct Compatibility: OptionSet, Hashable, Sendable {
        public var rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let metalTexture = Compatibility(rawValue: 1)
        public static let cgBitmapContext = Compatibility(rawValue: 2)
        public static let cgImage = Compatibility(rawValue: 4)
        public static let ioSurfaceCoreAnimation = Compatibility(rawValue: 8)
    }

    public enum ComponentRange: Hashable, Sendable {
        case video
        case full
        case wide
    }

    public struct PixelLayout: Sendable, Equatable {
        public var blockSize: CVImageSize
        public var bitsPerBlock: Int
        public var bitsPerComponent: Int?
        public var blockAlignment: Dimensions
        public var subsampling: Dimensions
        public var blackBlock: Data?
        public var fillExtendedPixels: (@Sendable (inout CVMutablePixelBuffer) -> Void)?
        public var cgBitmapInfo: CGBitmapInfo?

        public init(blockSize: CVImageSize = .init(width: 1, height: 1), bitsPerBlock: Int, bitsPerComponent: Int? = nil,
                    blockAlignment: Dimensions = .init(horizontal: 1, vertical: 1), subsampling: Dimensions = .init(horizontal: 1, vertical: 1),
                    blackBlock: Data? = nil, fillExtendedPixels: (@Sendable (inout CVMutablePixelBuffer) -> Void)? = nil,
                    cgBitmapInfo: CGBitmapInfo? = nil) {
            self.blockSize = blockSize
            self.bitsPerBlock = bitsPerBlock
            self.bitsPerComponent = bitsPerComponent
            self.blockAlignment = blockAlignment
            self.subsampling = subsampling
            self.blackBlock = blackBlock
            self.fillExtendedPixels = fillExtendedPixels
            self.cgBitmapInfo = cgBitmapInfo
        }

        /// Fill functions can't be compared: two layouts with one each differ.
        public static func == (lhs: PixelLayout, rhs: PixelLayout) -> Bool {
            lhs.blockSize == rhs.blockSize && lhs.bitsPerBlock == rhs.bitsPerBlock && lhs.bitsPerComponent == rhs.bitsPerComponent
                && lhs.blockAlignment == rhs.blockAlignment && lhs.subsampling == rhs.subsampling && lhs.blackBlock == rhs.blackBlock
                && lhs.fillExtendedPixels == nil && rhs.fillExtendedPixels == nil && lhs.cgBitmapInfo == rhs.cgBitmapInfo
        }

        init?(_ d: [String: Any]) {
            guard let bits = d[kCVPixelFormatBitsPerBlock as String] as? Int else { return nil }
            func one(_ key: CFString) -> Int { d[key as String] as? Int ?? 1 }
            self.init(blockSize: .init(width: one(kCVPixelFormatBlockWidth), height: one(kCVPixelFormatBlockHeight)), bitsPerBlock: bits,
                      bitsPerComponent: d[kCVPixelFormatBitsPerComponent as String] as? Int,
                      blockAlignment: .init(horizontal: one(kCVPixelFormatBlockHorizontalAlignment), vertical: one(kCVPixelFormatBlockVerticalAlignment)),
                      subsampling: .init(horizontal: one(kCVPixelFormatHorizontalSubsampling), vertical: one(kCVPixelFormatVerticalSubsampling)),
                      blackBlock: d[kCVPixelFormatBlackBlock as String] as? Data,
                      cgBitmapInfo: (d[kCVPixelFormatCGBitmapInfo as String] as? UInt32).map(CGBitmapInfo.init(rawValue:)))
        }

        var dictionary: [String: Any] {
            var d: [String: Any] = [
                kCVPixelFormatBlockWidth as String: blockSize.width, kCVPixelFormatBlockHeight as String: blockSize.height,
                kCVPixelFormatBitsPerBlock as String: bitsPerBlock,
                kCVPixelFormatBlockHorizontalAlignment as String: blockAlignment.horizontal,
                kCVPixelFormatBlockVerticalAlignment as String: blockAlignment.vertical,
                kCVPixelFormatHorizontalSubsampling as String: subsampling.horizontal,
                kCVPixelFormatVerticalSubsampling as String: subsampling.vertical,
            ]
            d[kCVPixelFormatBitsPerComponent as String] = bitsPerComponent
            d[kCVPixelFormatBlackBlock as String] = blackBlock.map { $0 as NSData }
            d[kCVPixelFormatCGBitmapInfo as String] = cgBitmapInfo?.rawValue
            return d
        }
    }

    public enum PlaneConfiguration: Sendable, Equatable {
        case nonPlanar(PixelLayout)
        case planar([PixelLayout])
    }

    public var pixelFormatType: CVPixelFormatType
    public var name: String
    public var components: Components
    public var componentRange: ComponentRange?
    public var planeConfiguration: PlaneConfiguration

    public init(pixelFormatType: CVPixelFormatType, name: String, components: Components, componentRange: ComponentRange? = nil,
                planeConfiguration: PlaneConfiguration) {
        self.pixelFormatType = pixelFormatType
        self.name = name
        self.components = components
        self.componentRange = componentRange
        self.planeConfiguration = planeConfiguration
    }

    private static let componentKeys: [(CFString, Components)] = [
        (kCVPixelFormatContainsRGB, .rgb), (kCVPixelFormatContainsYCbCr, .yCbCr), (kCVPixelFormatContainsGrayscale, .grayscale),
        (kCVPixelFormatContainsAlpha, .alpha), (kCVPixelFormatContainsSenselArray, .senselArray),
    ]
    private static let ranges: [(CFString, ComponentRange)] = [
        (kCVPixelFormatComponentRange_VideoRange, .video), (kCVPixelFormatComponentRange_FullRange, .full),
        (kCVPixelFormatComponentRange_WideRange, .wide),
    ]

    /// Only descriptions with a name have a Swift form; CoreVideo's own formats have none.
    init?(dictionary d: [String: Any]) {
        guard let type = d[kCVPixelFormatConstant as String] as? OSType, let name = d[kCVPixelFormatName as String] as? String else { return nil }
        var components: Components = []
        for (key, component) in Self.componentKeys where d[key as String] as? Bool == true { components.insert(component) }
        let configuration: PlaneConfiguration
        if let planes = d[kCVPixelFormatPlanes as String] as? [[String: Any]] {
            configuration = .planar(planes.compactMap(PixelLayout.init))
        } else {
            guard let layout = PixelLayout(d) else { return nil }
            configuration = .nonPlanar(layout)
        }
        let range = d[kCVPixelFormatComponentRange as String] as? String
        self.init(pixelFormatType: .init(rawValue: type), name: name, components: components,
                  componentRange: Self.ranges.first { $0.0 as String == range }?.1, planeConfiguration: configuration)
    }

    var dictionary: [String: Any] {
        var d: [String: Any]
        switch planeConfiguration {
        case .nonPlanar(let layout): d = layout.dictionary
        case .planar(let layouts): d = [kCVPixelFormatPlanes as String: layouts.map(\.dictionary)]
        }
        d[kCVPixelFormatConstant as String] = pixelFormatType.rawValue
        d[kCVPixelFormatName as String] = name
        for (key, component) in Self.componentKeys where components.contains(component) { d[key as String] = NSNumber(value: 1) }
        if let componentRange { d[kCVPixelFormatComponentRange as String] = Self.ranges.first { $0.1 == componentRange }?.0 }
        return d
    }

    var fill: (@Sendable (inout CVMutablePixelBuffer) -> Void)? {
        guard case .nonPlanar(let layout) = planeConfiguration else { return nil }
        return layout.fillExtendedPixels
    }

    public final class Registry: Sendable {
        public static let shared = Registry()
        /// Descriptions registered from Swift, whose fill functions a dictionary can't hold.
        nonisolated(unsafe) private var registered: [OSType: CVPixelFormatDescription] = [:]
        private let lock = NSLock()

        init() {}

        public func register(_ formatDescription: CVPixelFormatDescription) {
            let type = formatDescription.pixelFormatType.rawValue
            lock.withLock { registered[type] = formatDescription }
            CVPixelFormatDescriptionRegisterDescriptionWithPixelFormatType(formatDescription.dictionary as CFDictionary, type)
        }

        public var formatDescriptions: [CVPixelFormatDescription] {
            let all = CVPixelFormatDescriptionArrayCreateWithAllPixelFormatTypes(nil) as? [OSType] ?? []
            return all.compactMap { self[CVPixelFormatType(rawValue: $0)] }
        }

        public subscript(pixelFormatType: CVPixelFormatType) -> CVPixelFormatDescription? {
            if let mine = lock.withLock({ registered[pixelFormatType.rawValue] }) { return mine }
            guard let d = CVPixelFormatDescriptionCreateWithPixelFormatType(nil, pixelFormatType.rawValue) as? [String: Any] else { return nil }
            return CVPixelFormatDescription(dictionary: d)
        }
    }
}
