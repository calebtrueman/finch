// SPDX-License-Identifier: MIT OR Apache-2.0
//
// The C maths functions for CGFloat, as Swift's historical overlay generated them. They're
// inlined into clients, but each one also has a symbol, which unoptimised code calls.

import Darwin

extension CGFloat {
    @available(*, unavailable, renamed: "leastNormalMagnitude")
    public static var min: CGFloat { fatalError("unavailable") }
    @available(*, unavailable, renamed: "greatestFiniteMagnitude")
    public static var max: CGFloat { fatalError("unavailable") }
}

@available(*, unavailable, renamed: "CGFloat.leastNormalMagnitude")
public var CGFLOAT_MIN: CGFloat { fatalError("unavailable") }
@available(*, unavailable, renamed: "CGFloat.greatestFiniteMagnitude")
public var CGFLOAT_MAX: CGFloat { fatalError("unavailable") }

@available(*, unavailable, message: "Use truncatingRemainder instead")
@_transparent public func % (lhs: CGFloat, rhs: CGFloat) -> CGFloat { fatalError("% is not available.") }
@available(*, unavailable, message: "Use formTruncatingRemainder instead")
@_transparent public func %= (lhs: inout CGFloat, rhs: CGFloat) { fatalError("%= is not available.") }

@_transparent public func acos(_ x: CGFloat) -> CGFloat { return CGFloat(acos(x.native)) }
@_transparent public func asin(_ x: CGFloat) -> CGFloat { return CGFloat(asin(x.native)) }
@_transparent public func atan(_ x: CGFloat) -> CGFloat { return CGFloat(atan(x.native)) }
@_transparent public func cos(_ x: CGFloat) -> CGFloat { return CGFloat(cos(x.native)) }
@_transparent public func sin(_ x: CGFloat) -> CGFloat { return CGFloat(sin(x.native)) }
@_transparent public func tan(_ x: CGFloat) -> CGFloat { return CGFloat(tan(x.native)) }
@_transparent public func acosh(_ x: CGFloat) -> CGFloat { return CGFloat(acosh(x.native)) }
@_transparent public func asinh(_ x: CGFloat) -> CGFloat { return CGFloat(asinh(x.native)) }
@_transparent public func atanh(_ x: CGFloat) -> CGFloat { return CGFloat(atanh(x.native)) }
@_transparent public func cosh(_ x: CGFloat) -> CGFloat { return CGFloat(cosh(x.native)) }
@_transparent public func sinh(_ x: CGFloat) -> CGFloat { return CGFloat(sinh(x.native)) }
@_transparent public func tanh(_ x: CGFloat) -> CGFloat { return CGFloat(tanh(x.native)) }
@_transparent public func exp(_ x: CGFloat) -> CGFloat { return CGFloat(exp(x.native)) }
@_transparent public func exp2(_ x: CGFloat) -> CGFloat { return CGFloat(exp2(x.native)) }
@_transparent public func expm1(_ x: CGFloat) -> CGFloat { return CGFloat(expm1(x.native)) }
@_transparent public func log(_ x: CGFloat) -> CGFloat { return CGFloat(log(x.native)) }
@_transparent public func log10(_ x: CGFloat) -> CGFloat { return CGFloat(log10(x.native)) }
@_transparent public func log1p(_ x: CGFloat) -> CGFloat { return CGFloat(log1p(x.native)) }
@_transparent public func log2(_ x: CGFloat) -> CGFloat { return CGFloat(log2(x.native)) }
@_transparent public func logb(_ x: CGFloat) -> CGFloat { return CGFloat(logb(x.native)) }
@_transparent public func cbrt(_ x: CGFloat) -> CGFloat { return CGFloat(cbrt(x.native)) }
@_transparent public func erf(_ x: CGFloat) -> CGFloat { return CGFloat(erf(x.native)) }
@_transparent public func erfc(_ x: CGFloat) -> CGFloat { return CGFloat(erfc(x.native)) }
@_transparent public func tgamma(_ x: CGFloat) -> CGFloat { return CGFloat(tgamma(x.native)) }
@_transparent public func nearbyint(_ x: CGFloat) -> CGFloat { return CGFloat(nearbyint(x.native)) }
@_transparent public func rint(_ x: CGFloat) -> CGFloat { return CGFloat(rint(x.native)) }
@_transparent public func j0(_ x: CGFloat) -> CGFloat { return CGFloat(j0(x.native)) }
@_transparent public func j1(_ x: CGFloat) -> CGFloat { return CGFloat(j1(x.native)) }
@_transparent public func y0(_ x: CGFloat) -> CGFloat { return CGFloat(y0(x.native)) }
@_transparent public func y1(_ x: CGFloat) -> CGFloat { return CGFloat(y1(x.native)) }

@_transparent public func atan2(_ lhs: CGFloat, _ rhs: CGFloat) -> CGFloat {
    return CGFloat(atan2(lhs.native, rhs.native))
}
@_transparent public func hypot(_ lhs: CGFloat, _ rhs: CGFloat) -> CGFloat {
    return CGFloat(hypot(lhs.native, rhs.native))
}
@_transparent public func pow(_ lhs: CGFloat, _ rhs: CGFloat) -> CGFloat {
    return CGFloat(pow(lhs.native, rhs.native))
}
@_transparent public func copysign(_ lhs: CGFloat, _ rhs: CGFloat) -> CGFloat {
    return CGFloat(copysign(lhs.native, rhs.native))
}
@_transparent public func nextafter(_ lhs: CGFloat, _ rhs: CGFloat) -> CGFloat {
    return CGFloat(nextafter(lhs.native, rhs.native))
}
@_transparent public func fdim(_ lhs: CGFloat, _ rhs: CGFloat) -> CGFloat {
    return CGFloat(fdim(lhs.native, rhs.native))
}
@_transparent public func fmax(_ lhs: CGFloat, _ rhs: CGFloat) -> CGFloat {
    return CGFloat(fmax(lhs.native, rhs.native))
}
@_transparent public func fmin(_ lhs: CGFloat, _ rhs: CGFloat) -> CGFloat {
    return CGFloat(fmin(lhs.native, rhs.native))
}
@_transparent public func jn(_ n: Int, _ x: CGFloat) -> CGFloat { return CGFloat(jn(n, x.native)) }
@_transparent public func yn(_ n: Int, _ x: CGFloat) -> CGFloat { return CGFloat(yn(n, x.native)) }

@available(*, unavailable, message: "use the floatingPointClass property.")
@_transparent public func fpclassify(_ x: CGFloat) -> Int { fatalError("unavailable") }
@available(*, unavailable, message: "use the isNormal property.")
public func isnormal(_ value: CGFloat) -> Bool { fatalError("unavailable") }
@available(*, unavailable, message: "use the isFinite property.")
public func isfinite(_ value: CGFloat) -> Bool { fatalError("unavailable") }
@available(*, unavailable, message: "use the isInfinite property.")
public func isinf(_ value: CGFloat) -> Bool { fatalError("unavailable") }
@available(*, unavailable, message: "use the isNaN property.")
public func isnan(_ value: CGFloat) -> Bool { fatalError("unavailable") }
@available(*, unavailable, message: "use the sign property.")
public func signbit(_ value: CGFloat) -> Int { fatalError("unavailable") }

@available(swift, deprecated: 4.2, renamed: "scalbn")
@_transparent public func ldexp(_ x: CGFloat, _ n: Int) -> CGFloat { return CGFloat(ldexp(x.native, n)) }
@available(swift, deprecated: 4.2, message: "use the exponent property.")
@_transparent public func ilogb(_ x: CGFloat) -> Int { return Int(x.exponent) }
@_transparent public func lgamma(_ x: CGFloat) -> (CGFloat, Int) {
    let (value, sign) = lgamma(x.native)
    return (CGFloat(value), sign)
}
@_transparent public func remquo(_ x: CGFloat, _ y: CGFloat) -> (CGFloat, Int) {
    let (rem, quo) = remquo(x.native, y.native)
    return (CGFloat(rem), quo)
}
@available(swift, deprecated: 4.2, message: "use CGFloat(nan: CGFloat.RawSignificand) instead.")
@_transparent public func nan(_ tag: String) -> CGFloat { return CGFloat(nan(tag) as Double) }
