// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Contexts, paths and events in Swift: tone mapping, adaptive bitmap contexts, rendering buffers
// and the path operations, over the C functions.

import Darwin
import Foundation  // for NSError in the onError callback's type alone; nothing of it is linked

// MARK: Paths

extension CGPath {
    public func symmetricDifference(_ other: CGPath, using rule: CGPathFillRule = .winding) -> CGPath {
        return __symmetricDifference(other: other, eoFill: rule == .evenOdd)!
    }
    public func lineSubtracting(_ other: CGPath, using rule: CGPathFillRule = .winding) -> CGPath {
        return __lineSubtracting(other: other, eoFill: rule == .evenOdd)!
    }
    public func lineIntersection(_ other: CGPath, using rule: CGPathFillRule = .winding) -> CGPath {
        return __lineIntersection(other: other, eoFill: rule == .evenOdd)!
    }
    public func normalized(using rule: CGPathFillRule = .winding) -> CGPath {
        return __normalized(eoFill: rule == .evenOdd)!
    }
    public func flattened(threshold: CGFloat) -> CGPath { return __flattened(threshold: threshold)! }
    public func intersects(_ other: CGPath, using rule: CGPathFillRule = .winding) -> Bool {
        return __intersects(other: other, eoFill: rule == .evenOdd)
    }
    public func componentsSeparated(using rule: CGPathFillRule = .winding) -> [CGPath] {
        guard let parts = __componentsSeparated(eoFill: rule == .evenOdd) else { return [] }
        return (0..<CFArrayGetCount(parts)).map {
            unsafeBitCast(CFArrayGetValueAtIndex(parts, $0), to: CGPath.self)
        }
    }
}

// MARK: Events

extension CGEvent {
    public var data: CFData? { return __data(allocator: nil) }
}

// MARK: Tone mapping

extension CGContext {
    public func draw(_ image: CGImage, in rect: CGRect, by toneMapping: CGToneMapping = .default,
                     options: CFDictionary?) -> Bool {
        return __draw(in: rect, image: image, applying: toneMapping, options: options)
    }

    public var contentToneMappingInfo: CGContentToneMappingInfo {
        get { return CGContentToneMappingInfo(__CGContextGetContentToneMappingInfo(self)) }
        set {
            let options = newValue.options
            withExtendedLifetime(options) {
                __CGContextSetContentToneMappingInfo(self, __CGContentToneMappingInfo(
                    method: newValue.id, options: options.map { Unmanaged.passUnretained($0) }))
            }
        }
    }
}

public enum CGContentToneMappingInfo {
    public enum LightLevel: Equatable, Hashable {
        case relative(Float)
        case nits(Int)
    }
    public enum DynamicRange: Equatable, Hashable {
        case high
        case constrained
        case standard
    }
    public struct DefaultOptions: Equatable, Hashable {
        public var contentAverageLightLevel: LightLevel
        public var preferredDynamicRange: DynamicRange
        public init() { (contentAverageLightLevel, preferredDynamicRange) = (.relative(0), .standard) }
        @_alwaysEmitIntoClient public init(contentAverageLightLevel: LightLevel = .relative(0.0),
                                           preferredDynamicRange: DynamicRange = .standard) {
            self.init()
            self.contentAverageLightLevel = contentAverageLightLevel
            self.preferredDynamicRange = preferredDynamicRange
        }
    }
    public struct ITURecommendedOptions: Equatable, Hashable {
        public var skipBoostToHDR: Bool
        public var use100nitsHLGOOTF: Bool
        public var useBT1886ForCoreVideoGamma: Bool
        public var useLegacyHDREcosystem: Bool
        public init() {
            (skipBoostToHDR, use100nitsHLGOOTF) = (true, true)
            (useBT1886ForCoreVideoGamma, useLegacyHDREcosystem) = (true, true)
        }
        @_alwaysEmitIntoClient public init(skipBoostToHDR: Bool = true, use100nitsHLGOOTF: Bool = true,
                                           useBT1886ForCoreVideoGamma: Bool = true,
                                           useLegacyHDREcosystem: Bool = true) {
            self.init()
            self.skipBoostToHDR = skipBoostToHDR
            self.use100nitsHLGOOTF = use100nitsHLGOOTF
            self.useBT1886ForCoreVideoGamma = useBT1886ForCoreVideoGamma
            self.useLegacyHDREcosystem = useLegacyHDREcosystem
        }
    }
    public struct EXRGammaOptions: Equatable, Hashable {
        public var defog: Float
        public var exposure: Float
        public var kneeHigh: Float
        public var kneeLow: Float
        public init() { (defog, exposure, kneeHigh, kneeLow) = (0, 0, 5, 0) }
        @_alwaysEmitIntoClient public init(defog: Float = 0.0, exposure: Float = 0.0, kneeHigh: Float = 5.0,
                                           kneeLow: Float = 0.0) {
            self.init()
            self.defog = defog
            self.exposure = exposure
            self.kneeHigh = kneeHigh
            self.kneeLow = kneeLow
        }
    }
    case `default`(DefaultOptions)
    case imageSpecificLumaScaling(DefaultOptions)
    case referenceWhiteBased(DefaultOptions)
    case ituRecommended(ITURecommendedOptions)
    case exrGamma(EXRGammaOptions)
    case none
}

extension CGContentToneMappingInfo: Equatable, Hashable {}

extension CGContentToneMappingInfo: Identifiable {
    @_alwaysEmitIntoClient public var id: CGToneMapping {
        switch self {
        case .default: return .default
        case .imageSpecificLumaScaling: return .imageSpecificLumaScaling
        case .referenceWhiteBased: return .referenceWhiteBased
        case .ituRecommended: return .ituRecommended
        case .exrGamma: return .exrGamma
        case .none: return .none
        @unknown default: return .none
        }
    }
}

/// An options dictionary under construction. Options at their default value are left out.
private struct Options {
    var dict: CFMutableDictionary?
    mutating func set(_ key: CFString, _ value: CFTypeRef) {
        if dict == nil {
            var keys = kCFTypeDictionaryKeyCallBacks, values = kCFTypeDictionaryValueCallBacks
            dict = CFDictionaryCreateMutable(nil, 0, &keys, &values)
        }
        CFDictionarySetValue(dict, Unmanaged.passUnretained(key).toOpaque(), Unmanaged.passUnretained(value).toOpaque())
    }
    mutating func set(_ key: CFString, _ value: Float, unless normal: Float) {
        var v = value
        if value != normal { set(key, CFNumberCreate(nil, .floatType, &v)) }
    }
    mutating func set(_ key: CFString, _ value: Bool, unless normal: Bool) {
        if value != normal { set(key, value ? kCFBooleanTrue : kCFBooleanFalse) }
    }
}

private func value(_ d: CFDictionary?, _ key: CFString) -> CFTypeRef? {
    guard let d = d, let p = CFDictionaryGetValue(d, Unmanaged.passUnretained(key).toOpaque()) else { return nil }
    return Unmanaged<CFTypeRef>.fromOpaque(p).takeUnretainedValue()
}
private func float(_ d: CFDictionary?, _ key: CFString) -> Float? {
    guard let v = value(d, key), CFGetTypeID(v) == CFNumberGetTypeID() else { return nil }
    var f: Float = 0
    CFNumberGetValue(unsafeDowncast(v, to: CFNumber.self), .floatType, &f)
    return f
}
private func flag(_ d: CFDictionary?, _ key: CFString, _ normal: Bool) -> Bool {
    guard let v = value(d, key) else { return normal }
    if CFGetTypeID(v) == CFBooleanGetTypeID() { return CFBooleanGetValue(unsafeDowncast(v, to: CFBoolean.self)) }
    return float(d, key).map { $0 != 0 } ?? normal
}

extension CGContentToneMappingInfo.DefaultOptions {
    fileprivate init(_ d: CFDictionary?) {
        self.init()
        if let nits = float(d, __kCGContentAverageLightLevelNits) {
            contentAverageLightLevel = .nits(Int(nits))
        } else if let level = float(d, __kCGContentAverageLightLevel) {
            contentAverageLightLevel = .relative(level)
        }
        if let range = value(d, __kCGPreferredDynamicRange) {
            if CFEqual(range, __kCGDynamicRangeHigh) { preferredDynamicRange = .high }
            if CFEqual(range, __kCGDynamicRangeConstrained) { preferredDynamicRange = .constrained }
        }
    }
    fileprivate func write(_ o: inout Options) {
        switch contentAverageLightLevel {
        case .relative(let level): o.set(__kCGContentAverageLightLevel, level, unless: 0)
        case .nits(let nits):
            var n = nits
            o.set(__kCGContentAverageLightLevelNits, CFNumberCreate(nil, .longType, &n))
        }
        switch preferredDynamicRange {
        case .high: o.set(__kCGPreferredDynamicRange, __kCGDynamicRangeHigh)
        case .constrained: o.set(__kCGPreferredDynamicRange, __kCGDynamicRangeConstrained)
        case .standard: break
        }
    }
}

extension CGContentToneMappingInfo {
    fileprivate init(_ info: __CGContentToneMappingInfo) {
        let d = info.options?.takeUnretainedValue()
        switch info.method {
        case .imageSpecificLumaScaling: self = .imageSpecificLumaScaling(DefaultOptions(d))
        case .referenceWhiteBased: self = .referenceWhiteBased(DefaultOptions(d))
        case .ituRecommended:
            self = .ituRecommended(ITURecommendedOptions(
                skipBoostToHDR: flag(d, kCGSkipBoostToHDR, true),
                use100nitsHLGOOTF: flag(d, kCGUse100nitsHLGOOTF, true),
                useBT1886ForCoreVideoGamma: flag(d, kCGUseBT1886ForCoreVideoGamma, true),
                useLegacyHDREcosystem: flag(d, kCGUseLegacyHDREcosystem, true)))
        case .exrGamma:
            self = .exrGamma(EXRGammaOptions(
                defog: float(d, kCGEXRToneMappingGammaDefog) ?? 0,
                exposure: float(d, kCGEXRToneMappingGammaExposure) ?? 0,
                kneeHigh: float(d, kCGEXRToneMappingGammaKneeHigh) ?? 5,
                kneeLow: float(d, kCGEXRToneMappingGammaKneeLow) ?? 0))
        case .none: self = .none
        default: self = .default(DefaultOptions(d))
        }
    }

    fileprivate var options: CFDictionary? {
        var o = Options()
        switch self {
        case .default(let v), .imageSpecificLumaScaling(let v), .referenceWhiteBased(let v): v.write(&o)
        case .ituRecommended(let v):
            o.set(kCGSkipBoostToHDR, v.skipBoostToHDR, unless: true)
            o.set(kCGUse100nitsHLGOOTF, v.use100nitsHLGOOTF, unless: true)
            o.set(kCGUseBT1886ForCoreVideoGamma, v.useBT1886ForCoreVideoGamma, unless: true)
            o.set(kCGUseLegacyHDREcosystem, v.useLegacyHDREcosystem, unless: true)
        case .exrGamma(let v):
            o.set(kCGEXRToneMappingGammaDefog, v.defog, unless: 0)
            o.set(kCGEXRToneMappingGammaExposure, v.exposure, unless: 0)
            o.set(kCGEXRToneMappingGammaKneeHigh, v.kneeHigh, unless: 5)
            o.set(kCGEXRToneMappingGammaKneeLow, v.kneeLow, unless: 0)
        case .none: break
        }
        return o.dict
    }
}

// MARK: Rendering buffers

public protocol _CGRenderingBufferProviderInit {
    init?<T>(info: T, size: Int) where T: CGRenderingBufferProvider.Info
}

extension CGRenderingBufferProvider: _CGRenderingBufferProviderInit {
    public protocol Info: AnyObject {
        func lock() -> UnsafeMutableRawPointer?
        func unlock(_: UnsafeMutableRawPointer)
    }
}

extension _CGRenderingBufferProviderInit where Self: CGRenderingBufferProvider {
    /// The provider keeps `info` until it's released.
    public init?<T>(info: T, size: Int) where T: CGRenderingBufferProvider.Info {
        let held = Unmanaged.passRetained(info)
        guard let provider = __CGRenderingBufferProviderCreate(
            held.toOpaque(), size,
            { Unmanaged<T>.fromOpaque($0!).takeUnretainedValue().lock() },
            { Unmanaged<T>.fromOpaque($0!).takeUnretainedValue().unlock($1) },
            { Unmanaged<T>.fromOpaque($0!).release() })
        else {
            held.release()
            return nil
        }
        self = unsafeDowncast(provider, to: Self.self)
    }
}

// MARK: Adaptive bitmap contexts

@dynamicMemberLookup public struct CGBitmapParameters {
    @usableFromInline internal var params: UnsafeMutablePointer<__CGBitmapParameters>

    @_alwaysEmitIntoClient public subscript<T>(dynamicMember keyPath: KeyPath<__CGBitmapParameters, T>) -> T {
        return params.pointee[keyPath: keyPath]
    }
    @_alwaysEmitIntoClient public subscript<T>(dynamicMember keyPath: WritableKeyPath<__CGBitmapParameters, T>) -> T {
        get { return params.pointee[keyPath: keyPath] }
        _modify { yield &params.pointee[keyPath: keyPath] }
    }
    @_alwaysEmitIntoClient public var colorSpace: CGColorSpace {
        get { return params.pointee.colorSpace.takeUnretainedValue() }
        set {
            let old = params.pointee.colorSpace
            params.pointee.colorSpace = Unmanaged.passRetained(newValue)
            old.release()
        }
    }
}

public protocol _CGContextInit {
    init?(width: Int, height: Int, auxiliaryInfo: CGContext.AuxiliaryInfo,
          onResolve: ((CGContentInfo, inout CGBitmapParameters) -> Bool)?,
          onAllocate: ((CGContentInfo, CGBitmapParameters) -> CGRenderingBufferProvider?)?,
          onRelease: ((CGRenderingBufferProvider?, CGContentInfo, CGBitmapParameters) -> Void)?,
          onError: ((NSError, CGContentInfo, CGBitmapParameters) -> Void)?)
    init?(width: Int, height: Int, auxiliaryInfo: CGContext.AuxiliaryInfo,
          onResolve: ((CGContentInfo, inout CGBitmapParameters) -> Bool)?)
}

extension CGContext: _CGContextInit {
    public struct AuxiliaryInfo: Equatable, Hashable, Sendable {
        public var maximumBitDepth: CGComponent
        public init() { maximumBitDepth = .float16Bit }
        @_alwaysEmitIntoClient public init(maximumBitDepth: CGComponent = .float16Bit) {
            self.init()
            self.maximumBitDepth = maximumBitDepth
        }
    }
}

extension _CGContextInit where Self: CGContext {
    public init?(width: Int, height: Int, auxiliaryInfo: CGContext.AuxiliaryInfo = CGContext.AuxiliaryInfo(),
                 onResolve: ((CGContentInfo, inout CGBitmapParameters) -> Bool)? = nil,
                 onAllocate: ((CGContentInfo, CGBitmapParameters) -> CGRenderingBufferProvider?)? = nil,
                 onRelease: ((CGRenderingBufferProvider?, CGContentInfo, CGBitmapParameters) -> Void)? = nil,
                 onError: ((NSError, CGContentInfo, CGBitmapParameters) -> Void)? = nil) {
        // The parameters the read-only callbacks get are never written through.
        func fixed(_ p: UnsafePointer<__CGBitmapParameters>) -> CGBitmapParameters {
            return CGBitmapParameters(params: UnsafeMutablePointer(mutating: p))
        }
        var options = Options()
        var depth = Int32(bitPattern: auxiliaryInfo.maximumBitDepth.rawValue)
        options.set(__kCGAdaptiveMaximumBitDepth, CFNumberCreate(nil, .sInt32Type, &depth))
        guard let context = __CGBitmapContextCreateAdaptive(
            width, height, options.dict,
            onResolve.map { resolve in
                { content, params in
                    var p = CGBitmapParameters(params: params)
                    return resolve(content.pointee, &p)
                }
            },
            onAllocate.map { allocate in
                { content, params in
                    allocate(content.pointee, fixed(params)).map { Unmanaged.passRetained($0) }
                }
            },
            onRelease.map { release in { release($0, $1.pointee, fixed($2)) } },
            onError.map { report in { report(unsafeBitCast($0, to: NSError.self), $1.pointee, fixed($2)) } })
        else { return nil }
        self = unsafeDowncast(context, to: Self.self)
    }

    public init?(width: Int, height: Int, auxiliaryInfo: CGContext.AuxiliaryInfo,
                 onResolve: ((CGContentInfo, inout CGBitmapParameters) -> Bool)? = nil) {
        self.init(width: width, height: height, auxiliaryInfo: auxiliaryInfo, onResolve: onResolve,
                  onAllocate: nil, onRelease: nil, onError: nil)
    }
}
