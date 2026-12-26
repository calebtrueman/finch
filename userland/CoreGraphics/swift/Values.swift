// SPDX-License-Identifier: MIT OR Apache-2.0
//
// CoreGraphics' values in Swift: hashing, affine transforms, tolerant comparison and bitmap
// layouts. Members marked @_alwaysEmitIntoClient are inlined into clients, as Apple's are, so
// they have no symbols; the conformances do.

import Darwin

// MARK: Hashing

extension CGPoint: Hashable {
    @_alwaysEmitIntoClient public func hash(into hasher: inout Hasher) {
        hasher.combine(x)
        hasher.combine(y)
    }
    @_alwaysEmitIntoClient public var hashValue: Int {
        var h = Hasher()
        hash(into: &h)
        return h.finalize()
    }
}

extension CGVector: Hashable {
    @_alwaysEmitIntoClient public func hash(into hasher: inout Hasher) {
        hasher.combine(dx)
        hasher.combine(dy)
    }
    @_alwaysEmitIntoClient public var hashValue: Int {
        var h = Hasher()
        hash(into: &h)
        return h.finalize()
    }
}

extension CGAffineTransform: Hashable {
    @_alwaysEmitIntoClient public func hash(into hasher: inout Hasher) {
        for v in [a, b, c, d, tx, ty] { hasher.combine(v) }
    }
    @_alwaysEmitIntoClient public var hashValue: Int {
        var h = Hasher()
        hash(into: &h)
        return h.finalize()
    }
}

extension CGColor: @unchecked Sendable {}
extension CGColorSpace: @unchecked Sendable {}
extension CGImage: @unchecked Sendable {}

// MARK: Geometry

extension CGAffineTransform {
    @_alwaysEmitIntoClient public init(translationX tx: CGFloat, y ty: CGFloat) {
        self.init(a: 1, b: 0, c: 0, d: 1, tx: tx, ty: ty)
    }
    @_alwaysEmitIntoClient public init(scaleX sx: CGFloat, y sy: CGFloat) {
        self.init(a: sx, b: 0, c: 0, d: sy, tx: 0, ty: 0)
    }
    @_alwaysEmitIntoClient public init(rotationAngle angle: CGFloat) { self = CGAffineTransformMakeRotation(angle) }
    @_alwaysEmitIntoClient public init(_ components: CGAffineTransformComponents) {
        self = __CGAffineTransformMakeWithComponents(components)
    }
    @_alwaysEmitIntoClient public init(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat, _ tx: CGFloat,
                                       _ ty: CGFloat) {
        self.init(a: a, b: b, c: c, d: d, tx: tx, ty: ty)
    }
    @_alwaysEmitIntoClient public var isIdentity: Bool { return CGAffineTransformIsIdentity(self) }
    @_alwaysEmitIntoClient public func translatedBy(x tx: CGFloat, y ty: CGFloat) -> CGAffineTransform {
        return CGAffineTransformTranslate(self, tx, ty)
    }
    @_alwaysEmitIntoClient public func scaledBy(x sx: CGFloat, y sy: CGFloat) -> CGAffineTransform {
        return CGAffineTransformScale(self, sx, sy)
    }
    @_alwaysEmitIntoClient public func rotated(by angle: CGFloat) -> CGAffineTransform {
        return CGAffineTransformRotate(self, angle)
    }
    @_alwaysEmitIntoClient public func inverted() -> CGAffineTransform { return CGAffineTransformInvert(self) }
    @_alwaysEmitIntoClient public func decomposed() -> CGAffineTransformComponents {
        return __CGAffineTransformDecompose(self)
    }
    @_alwaysEmitIntoClient public func concatenating(_ t2: CGAffineTransform) -> CGAffineTransform {
        return CGAffineTransformConcat(self, t2)
    }
}

extension CGAffineTransformComponents {
    @_alwaysEmitIntoClient public init(scale: CGSize = .init(width: 1, height: 1), horizontalShear: CGFloat = 0,
                                       rotation: CGFloat = 0, translation: CGVector = .zero) {
        self.init()
        (self.scale, self.horizontalShear) = (scale, horizontalShear)
        (self.rotation, self.translation) = (rotation, translation)
    }
}

extension CGPoint {
    @_alwaysEmitIntoClient public func applying(_ t: CGAffineTransform) -> CGPoint {
        return CGPointApplyAffineTransform(self, t)
    }
    @_alwaysEmitIntoClient public func equalTo(_ point2: CGPoint) -> Bool { return CGPointEqualToPoint(self, point2) }
    @_alwaysEmitIntoClient public var dictionaryRepresentation: CFDictionary {
        return CGPointCreateDictionaryRepresentation(self)
    }
}

extension CGSize {
    @_alwaysEmitIntoClient public func applying(_ t: CGAffineTransform) -> CGSize {
        return CGSizeApplyAffineTransform(self, t)
    }
    @_alwaysEmitIntoClient public func equalTo(_ size2: CGSize) -> Bool { return CGSizeEqualToSize(self, size2) }
    @_alwaysEmitIntoClient public var dictionaryRepresentation: CFDictionary {
        return CGSizeCreateDictionaryRepresentation(self)
    }
}

extension CGRect {
    @_alwaysEmitIntoClient public func applying(_ t: CGAffineTransform) -> CGRect {
        return CGRectApplyAffineTransform(self, t)
    }
    @_alwaysEmitIntoClient public var dictionaryRepresentation: CFDictionary {
        return CGRectCreateDictionaryRepresentation(self)
    }
    @_transparent public func __divided(slice: UnsafeMutablePointer<CGRect>, remainder: UnsafeMutablePointer<CGRect>,
                                        atDistance: CGFloat, from: CGRectEdge) {
        __CGRectDivide(self, slice, remainder, atDistance, from)
    }
}

@_alwaysEmitIntoClient public func __CGAffineTransformMake(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat,
                                                           _ tx: CGFloat, _ ty: CGFloat) -> CGAffineTransform {
    return CGAffineTransform(a: a, b: b, c: c, d: d, tx: tx, ty: ty)
}
@_alwaysEmitIntoClient public func __CGPointApplyAffineTransform(_ point: CGPoint, _ t: CGAffineTransform) -> CGPoint {
    return point.applying(t)
}
@_alwaysEmitIntoClient public func __CGSizeApplyAffineTransform(_ size: CGSize, _ t: CGAffineTransform) -> CGSize {
    return size.applying(t)
}

// MARK: Tolerant comparison (C functions implemented in Swift)
//
// Two numbers are nearly equal when they differ by no more than the tolerance times the largest of
// 1 and their magnitudes. The default tolerance is the square root of the ulp of 1.

private let nearly: CGFloat = 0x1p-26

private func near(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat) -> Bool {
    if a == b { return true }
    guard a.isFinite && b.isFinite else { return false }
    return Swift.abs(a - b) <= tolerance * Swift.max(1, Swift.abs(a), Swift.abs(b))
}

@_cdecl("CGFloatNearlyEqualToFloatWithTolerance") @usableFromInline
internal func CGFloatNearlyEqualToFloatWithTolerance(_ lhs: CGFloat, _ rhs: CGFloat, _ tolerance: CGFloat) -> Bool {
    return near(lhs, rhs, tolerance)
}
@_cdecl("CGFloatNearlyEqualToFloat") @usableFromInline
internal func CGFloatNearlyEqualToFloat(_ lhs: CGFloat, _ rhs: CGFloat) -> Bool { return near(lhs, rhs, nearly) }

@_cdecl("CGPointNearlyEqualToPointWithTolerance") @usableFromInline
internal func CGPointNearlyEqualToPointWithTolerance(_ lhs: CGPoint, _ rhs: CGPoint, _ tolerance: CGFloat) -> Bool {
    return near(lhs.x, rhs.x, tolerance) && near(lhs.y, rhs.y, tolerance)
}
@_cdecl("CGPointNearlyEqualToPoint") @usableFromInline
internal func CGPointNearlyEqualToPoint(_ lhs: CGPoint, _ rhs: CGPoint) -> Bool {
    return CGPointNearlyEqualToPointWithTolerance(lhs, rhs, nearly)
}

@_cdecl("CGSizeNearlyEqualToSizeWithTolerance") @usableFromInline
internal func CGSizeNearlyEqualToSizeWithTolerance(_ lhs: CGSize, _ rhs: CGSize, _ tolerance: CGFloat) -> Bool {
    return near(lhs.width, rhs.width, tolerance) && near(lhs.height, rhs.height, tolerance)
}
@_cdecl("CGSizeNearlyEqualToSize") @usableFromInline
internal func CGSizeNearlyEqualToSize(_ lhs: CGSize, _ rhs: CGSize) -> Bool {
    return CGSizeNearlyEqualToSizeWithTolerance(lhs, rhs, nearly)
}

@_cdecl("CGVectorNearlyEqualToVectorWithTolerance") @usableFromInline
internal func CGVectorNearlyEqualToVectorWithTolerance(_ lhs: CGVector, _ rhs: CGVector, _ tolerance: CGFloat) -> Bool {
    return near(lhs.dx, rhs.dx, tolerance) && near(lhs.dy, rhs.dy, tolerance)
}
@_cdecl("CGVectorNearlyEqualToVector") @usableFromInline
internal func CGVectorNearlyEqualToVector(_ lhs: CGVector, _ rhs: CGVector) -> Bool {
    return CGVectorNearlyEqualToVectorWithTolerance(lhs, rhs, nearly)
}

@_cdecl("CGRectNearlyEqualToRectWithTolerance") @usableFromInline
internal func CGRectNearlyEqualToRectWithTolerance(_ lhs: CGRect, _ rhs: CGRect, _ tolerance: CGFloat) -> Bool {
    let a = lhs.standardized, b = rhs.standardized
    return CGPointNearlyEqualToPointWithTolerance(a.origin, b.origin, tolerance)
        && CGSizeNearlyEqualToSizeWithTolerance(a.size, b.size, tolerance)
}
@_cdecl("CGRectNearlyEqualToRect") @usableFromInline
internal func CGRectNearlyEqualToRect(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
    return CGRectNearlyEqualToRectWithTolerance(lhs, rhs, nearly)
}

// MARK: Bitmap layouts

extension CGImageAlphaInfo: CaseIterable {
    public static let allCases: [CGImageAlphaInfo] = [
        .none, .premultipliedLast, .premultipliedFirst, .last, .first, .noneSkipLast, .noneSkipFirst, .alphaOnly,
    ]
}
extension CGImageAlphaInfo: CustomDebugStringConvertible {
    @_alwaysEmitIntoClient public var debugDescription: String {
        let names = ["none", "premultipliedLast", "premultipliedFirst", "last", "first", "noneSkipLast",
                     "noneSkipFirst", "alphaOnly"]
        return rawValue < 8 ? names[Int(rawValue)] : "init(rawValue: \(rawValue))"
    }
}

extension CGImageComponentInfo: CaseIterable {
    public static let allCases: [CGImageComponentInfo] = [.integer, .float]
}
extension CGImageComponentInfo: CustomDebugStringConvertible {
    @_alwaysEmitIntoClient public var debugDescription: String {
        switch self {
        case .integer: return "integer"
        case .float: return "float"
        default: return "init(rawValue: \(rawValue))"
        }
    }
}

extension CGImageByteOrderInfo: CaseIterable {
    public static let allCases: [CGImageByteOrderInfo] = [
        .orderDefault, .order16Little, .order32Little, .order16Big, .order32Big,
    ]
}
extension CGImageByteOrderInfo: CustomDebugStringConvertible {
    @_alwaysEmitIntoClient public var debugDescription: String {
        let names = ["orderDefault", "order16Little", "order32Little", "order16Big", "order32Big"]
        let i = Int(rawValue >> 12)
        return rawValue & 0xfff == 0 && i < 5 ? names[i] : "init(rawValue: \(rawValue))"
    }
}

extension CGImagePixelFormatInfo: CaseIterable {
    public static let allCases: [CGImagePixelFormatInfo] = [.packed, .RGB555, .RGB565, .RGB101010, .RGBCIF10]
}
extension CGImagePixelFormatInfo: CustomDebugStringConvertible {
    @_alwaysEmitIntoClient public var debugDescription: String {
        let names = ["packed", "RGB555", "RGB565", "RGB101010", "RGBCIF10"]
        let i = Int(rawValue >> 16)
        return rawValue & 0xffff == 0 && i < 5 ? names[i] : "init(rawValue: \(rawValue))"
    }
}

extension CGBitmapInfo {
    @_alwaysEmitIntoClient public init(alpha: CGImageAlphaInfo = .none, component: CGImageComponentInfo = .integer,
                                       byteOrder: CGImageByteOrderInfo = .orderDefault,
                                       pixelFormat: CGImagePixelFormatInfo = .packed) {
        self.init(rawValue: alpha.rawValue | component.rawValue | byteOrder.rawValue | pixelFormat.rawValue)
    }
    @_alwaysEmitIntoClient public init(alpha: CGImageAlphaInfo = .none, component: CGImageComponentInfo = .integer,
                                       byteOrder: CGImageByteOrderInfo = .orderDefault) {
        self.init(rawValue: alpha.rawValue | component.rawValue | byteOrder.rawValue)
    }

    /// The bits under one of the masks.
    @_alwaysEmitIntoClient internal func field(_ mask: CGBitmapInfo) -> UInt32 { return rawValue & mask.rawValue }
    @_alwaysEmitIntoClient internal mutating func setField(_ mask: CGBitmapInfo, _ value: UInt32) {
        self = CGBitmapInfo(rawValue: rawValue & ~mask.rawValue | value)
    }

    @_alwaysEmitIntoClient public var alpha: CGImageAlphaInfo {
        get { return CGImageAlphaInfo(rawValue: field(.__alphaInfoMask))! }
        set { setField(.__alphaInfoMask, newValue.rawValue) }
    }
    @_alwaysEmitIntoClient public var component: CGImageComponentInfo {
        get { return CGImageComponentInfo(rawValue: field(.__componentInfoMask))! }
        set { setField(.__componentInfoMask, newValue.rawValue) }
    }
    @_alwaysEmitIntoClient public var byteOrder: CGImageByteOrderInfo {
        get { return CGImageByteOrderInfo(rawValue: field(.__byteOrderInfoMask))! }
        set { setField(.__byteOrderInfoMask, newValue.rawValue) }
    }
    @_alwaysEmitIntoClient public var pixelFormat: CGImagePixelFormatInfo {
        get { return CGImagePixelFormatInfo(rawValue: field(.__pixelFormatInfoMask))! }
        set { setField(.__pixelFormatInfoMask, newValue.rawValue) }
    }
}

extension CGBitmapInfo: CustomDebugStringConvertible, CustomReflectable {
    @_alwaysEmitIntoClient public var debugDescription: String {
        return "CGBitmapInfo(alpha: .\(alpha), component: .\(component), byteOrder: .\(byteOrder), "
            + "pixelFormat: .\(pixelFormat))"
    }
    @_alwaysEmitIntoClient public var customMirror: Mirror {
        return Mirror(self, children: ["alpha": alpha, "component": component, "byteOrder": byteOrder,
                                       "pixelFormat": pixelFormat], displayStyle: .struct)
    }
}

// The option set CGBitmapInfo used to be.
extension CGBitmapInfo {
    @_alwaysEmitIntoClient public static var alphaInfoMask: CGBitmapInfo { return .__alphaInfoMask }
    @_alwaysEmitIntoClient public static var floatInfoMask: CGBitmapInfo { return .__componentInfoMask }
    @_alwaysEmitIntoClient public static var byteOrderMask: CGBitmapInfo { return .__byteOrderInfoMask }
    @_disfavoredOverload @_alwaysEmitIntoClient public init(arrayLiteral: CGBitmapInfo...) {
        self.init(rawValue: arrayLiteral.reduce(0) { $0 | $1.rawValue })
    }
    @_alwaysEmitIntoClient public init(_ sequence: some Sequence<CGBitmapInfo>) {
        self.init(rawValue: sequence.reduce(0) { $0 | $1.rawValue })
    }
    @_alwaysEmitIntoClient public var isEmpty: Bool { return rawValue == 0 }
    @_alwaysEmitIntoClient public func union(_ other: CGBitmapInfo) -> CGBitmapInfo {
        return CGBitmapInfo(rawValue: rawValue | other.rawValue)
    }
    @_alwaysEmitIntoClient public func intersection(_ other: CGBitmapInfo) -> CGBitmapInfo {
        return CGBitmapInfo(rawValue: rawValue & other.rawValue)
    }
    @_alwaysEmitIntoClient public func symmetricDifference(_ other: CGBitmapInfo) -> CGBitmapInfo {
        return CGBitmapInfo(rawValue: rawValue ^ other.rawValue)
    }
    @_alwaysEmitIntoClient public func subtracting(_ other: CGBitmapInfo) -> CGBitmapInfo {
        return CGBitmapInfo(rawValue: rawValue & ~other.rawValue)
    }
    @_alwaysEmitIntoClient public mutating func formUnion(_ other: CGBitmapInfo) { self = union(other) }
    @_alwaysEmitIntoClient public mutating func formIntersection(_ other: CGBitmapInfo) { self = intersection(other) }
    @_alwaysEmitIntoClient public mutating func formSymmetricDifference(_ other: CGBitmapInfo) {
        self = symmetricDifference(other)
    }
    @_alwaysEmitIntoClient public mutating func subtract(_ other: CGBitmapInfo) { self = subtracting(other) }
    @_alwaysEmitIntoClient public func contains(_ member: CGBitmapInfo) -> Bool { return member.isSubset(of: self) }
    @_alwaysEmitIntoClient public func isSubset(of other: CGBitmapInfo) -> Bool { return subtracting(other).isEmpty }
    @_alwaysEmitIntoClient public func isSuperset(of other: CGBitmapInfo) -> Bool { return other.isSubset(of: self) }
    @_alwaysEmitIntoClient public func isDisjoint(with other: CGBitmapInfo) -> Bool {
        return intersection(other).isEmpty
    }
    @discardableResult @_alwaysEmitIntoClient
    public mutating func insert(_ newMember: CGBitmapInfo) -> (inserted: Bool, memberAfterInsert: CGBitmapInfo) {
        if contains(newMember) { return (false, intersection(newMember)) }
        formUnion(newMember)
        return (true, newMember)
    }
    @discardableResult @_alwaysEmitIntoClient public mutating func remove(_ member: CGBitmapInfo) -> CGBitmapInfo? {
        let gone = intersection(member)
        subtract(member)
        return gone.isEmpty ? nil : gone
    }
    @discardableResult @_alwaysEmitIntoClient
    public mutating func update(with newMember: CGBitmapInfo) -> CGBitmapInfo? {
        let had = intersection(newMember)
        formUnion(newMember)
        return had.isEmpty ? nil : had
    }
}
