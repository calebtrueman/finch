// SPDX-License-Identifier: MIT OR Apache-2.0
import CoreGraphics
import Foundation

@main
struct CoreGraphicsOverlayTest {
    static func main() {
        var image = Dl_info()
        dladdr(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGContextGetTypeID"), &image)
        print("CoreGraphics Swift overlay:", String(cString: image.dli_fname))
        let a = CGPath(rect: CGRect(x: 0, y: 0, width: 10, height: 10), transform: nil)
        let b = CGPath(rect: CGRect(x: 5, y: 0, width: 10, height: 10), transform: nil)
        let united = a.union(b, using: CGPathFillRule.winding)
        let crossed = a.intersection(b, using: CGPathFillRule.winding)
        let cut = a.subtracting(b, using: CGPathFillRule.winding)
        print("union \(Int(united.boundingBoxOfPath.width.rounded())) \(united.contains(CGPoint(x: 12, y: 5)))")
        print("intersection \(Int(crossed.boundingBoxOfPath.width.rounded())) \(crossed.contains(CGPoint(x: 7, y: 5)))")
        print("subtract \(Int(cut.boundingBoxOfPath.width.rounded())) \(cut.contains(CGPoint(x: 2, y: 5))) \(cut.contains(CGPoint(x: 7, y: 5)))")

        let rects: Set<CGRect> = [CGRect(x: 0, y: 0, width: -2, height: 4), CGRect(x: -2, y: 0, width: 2, height: 4)]
        let sizes: Set<CGSize> = [CGSize(width: 2, height: 3), CGSize(width: 2, height: 3)]
        print("hashable \(rects.count) \(sizes.count)")
        paths(a, b)
        values()
        maths()
        nearlyEqual()
        toneMapping()
        adaptive()
        print("event \(CGEvent(source: nil)?.data.map { CFDataGetLength($0) > 0 } ?? false)")
    }

    static func paths(_ a: CGPath, _ b: CGPath) {
        func bounds(_ p: CGPath) -> String { "\(p.boundingBoxOfPath.integral) \(p.isEmpty)" }
        let line = CGMutablePath()
        line.move(to: CGPoint(x: -5, y: 5))
        line.addLine(to: CGPoint(x: 25, y: 5))
        print("path", bounds(a.symmetricDifference(b)), bounds(line.lineIntersection(a)), bounds(line.lineSubtracting(a)))
        print("path", bounds(a.normalized(using: .evenOdd)), a.intersects(b),
              a.intersects(b.copy(strokingWithWidth: 1, lineCap: .butt, lineJoin: .miter, miterLimit: 1,
                                  transform: CGAffineTransform(translationX: 50, y: 0))))
        let both = CGMutablePath()
        both.addRect(CGRect(x: 0, y: 0, width: 5, height: 5))
        both.addRect(CGRect(x: 9, y: 0, width: 5, height: 5))
        print("components", both.componentsSeparated().map { bounds($0) }.sorted())
        let circle = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 10, height: 10), transform: nil)
        var curves = 0
        circle.flattened(threshold: 0.1).applyWithBlock { if $0.pointee.type == .addCurveToPoint { curves += 1 } }
        print("flattened", curves, circle.flattened(threshold: 0.1).boundingBoxOfPath)
    }

    static func values() {
        print("sets", Set([CGPoint(x: 1, y: 2), CGPoint(x: 1, y: 2)]).count, Set([CGVector(dx: 1, dy: 2)]).count,
              Set([CGAffineTransform.identity, CGAffineTransform(scaleX: 1, y: 1)]).count)
        // (through existentials, to use the frameworks' conformances)
        let hashable: [AnyHashable] = [CGPoint.zero, CGVector.zero, CGAffineTransform.identity]
        print("erased", hashable.contains(AnyHashable(CGVector.zero)), hashable.contains(AnyHashable(CGVector(dx: 1, dy: 0))))
        let debug: [Any] = [CGImageAlphaInfo.last, CGImageByteOrderInfo.order32Big, CGImageComponentInfo.float,
                            CGImagePixelFormatInfo.RGB565,
                            CGBitmapInfo(alpha: .premultipliedFirst, component: .integer, byteOrder: .order32Little)]
        for d in debug { print("debug", String(reflecting: d)) }
        print("cases", CGImageAlphaInfo.allCases.map(\.rawValue), CGImageByteOrderInfo.allCases.map(\.rawValue),
              CGImageComponentInfo.allCases.map(\.rawValue), CGImagePixelFormatInfo.allCases.map(\.rawValue))
    }

    static func maths() {
        // C's functions for CGFloat, by address, so the symbols are called rather than inlined
        let one: [(String, (CGFloat) -> CGFloat)] = [
            ("acos", acos), ("asin", asin), ("atan", atan), ("cos", cos), ("sin", sin), ("tan", tan), ("acosh", acosh),
            ("asinh", asinh), ("atanh", atanh), ("cosh", cosh), ("sinh", sinh), ("tanh", tanh), ("exp", exp),
            ("exp2", exp2), ("expm1", expm1), ("log", log), ("log10", log10), ("log1p", log1p), ("log2", log2),
            ("logb", logb), ("cbrt", cbrt), ("erf", erf), ("erfc", erfc), ("tgamma", tgamma), ("nearbyint", nearbyint),
            ("rint", rint), ("j0", j0), ("j1", j1), ("y0", y0), ("y1", y1)]
        for (name, f) in one { print(name, f(0.3), f(2.5)) }
        let two: [(String, (CGFloat, CGFloat) -> CGFloat)] = [
            ("atan2", atan2), ("hypot", hypot), ("pow", pow), ("copysign", copysign), ("nextafter", nextafter),
            ("fdim", fdim), ("fmax", fmax), ("fmin", fmin)]
        for (name, f) in two { print(name, f(3, 1.5), f(-1, 2)) }
        let n = CGFloat(2.5)
        print("jn", jn(2, n), yn(2, n), "lgamma", lgamma(n), "remquo", remquo(n, 0.75))
    }

    static func nearlyEqual() {
        typealias Two = @convention(c) (CGFloat, CGFloat) -> Bool
        typealias Three = @convention(c) (CGFloat, CGFloat, CGFloat) -> Bool
        typealias Rects = @convention(c) (CGRect, CGRect) -> Bool
        let all = UnsafeMutableRawPointer(bitPattern: -2)
        let two = unsafeBitCast(dlsym(all, "CGFloatNearlyEqualToFloat"), to: Two.self)
        let three = unsafeBitCast(dlsym(all, "CGFloatNearlyEqualToFloatWithTolerance"), to: Three.self)
        let rects = unsafeBitCast(dlsym(all, "CGRectNearlyEqualToRect"), to: Rects.self)
        for base in [0, 1, 100, 1e6, -5] as [CGFloat] {
            print("near", base, (-17...2).map { two(base, base + pow(10, CGFloat($0))) ? "1" : "0" }.joined(),
                  (-6...2).map { three(base, base + pow(10, CGFloat($0)), 0.01) ? "1" : "0" }.joined())
        }
        let inf = CGFloat.infinity, r = CGRect(x: 0, y: 0, width: 10, height: 10)
        print("near", two(inf, inf), two(inf, 1), two(.nan, .nan), three(1, 1, -1), three(1, 2, inf))
        print("near", rects(r, r.offsetBy(dx: 1e-9, dy: 0)), rects(r, r.offsetBy(dx: 0.01, dy: 0)),
              rects(r, CGRect(x: 10, y: 10, width: -10, height: -10)), rects(.null, .null), rects(.null, r))
    }

    static func toneMapping() {
        typealias Tone = CGContentToneMappingInfo
        let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        let c = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 16, bytesPerRow: 0, space: space,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | 0x1100)!
        func show(_ name: String) {
            let info = __CGContextGetContentToneMappingInfo(c)
            let options = info.options.map { ($0.takeUnretainedValue() as NSDictionary).description } ?? "nil"
            print("tone", name, c.contentToneMappingInfo, info.method.rawValue, options)
        }
        show("initial")
        let infos: [Tone] = [
            .none, .default(.init()), .default(.init(contentAverageLightLevel: .relative(0.5), preferredDynamicRange: .high)),
            .imageSpecificLumaScaling(.init(contentAverageLightLevel: .nits(300), preferredDynamicRange: .constrained)),
            .referenceWhiteBased(.init(contentAverageLightLevel: .relative(1))), .ituRecommended(.init()),
            .ituRecommended(.init(skipBoostToHDR: false, useBT1886ForCoreVideoGamma: false)), .exrGamma(.init()),
            .exrGamma(.init(defog: 0.25, exposure: 2, kneeHigh: 3, kneeLow: 1))]
        for info in infos {
            c.contentToneMappingInfo = info
            show("\(info.id.rawValue)")
        }
        print("equal", Tone.none == Tone.none, Tone.exrGamma(.init()) == Tone.exrGamma(.init(defog: 1)),
              Set([Tone.none, Tone.none, .default(.init())]).count)
        let image = c.makeImage()!
        print("draw", c.draw(image, in: CGRect(x: 0, y: 0, width: 8, height: 8), by: .none, options: nil))
    }

    final class Buffer: CGRenderingBufferProvider.Info {
        let bytes: UnsafeMutableRawPointer
        init(_ size: Int) { bytes = calloc(1, size)! }
        deinit { print("buffer freed"); free(bytes) }
        func lock() -> UnsafeMutableRawPointer? { return bytes }
        func unlock(_: UnsafeMutableRawPointer) {}
    }

    static func adaptive() {
        autoreleasepool {
            print("depth", CGContext.AuxiliaryInfo().maximumBitDepth.rawValue)
            let c = CGContext(width: 10, height: 6, auxiliaryInfo: .init(maximumBitDepth: .integer8Bit),
                onResolve: { content, params in
                    print("resolve", content.hasTransparency, params.width, params.height, params.alignedBytesPerRow,
                          params.colorSpace.name.map { $0 as String } ?? "nil")
                    params.layout = .bgra
                    params.hasPremultipliedAlpha = true
                    params.byteOrder = Int(CFByteOrderLittleEndian.rawValue)
                    params.component = .integer8Bit
                    params.bytesPerPixel = 4
                    params.alignedBytesPerRow = 64
                    params.colorSpace = CGColorSpace(name: CGColorSpace.displayP3)!
                    return false
                },
                onAllocate: { _, params in
                    print("allocate", params.alignedBytesPerRow * params.height)
                    let size = params.alignedBytesPerRow * params.height
                    return CGRenderingBufferProvider(info: Buffer(size), size: size)
                },
                onRelease: { provider, _, _ in print("release", provider != nil) },
                onError: { error, _, _ in print("error", error.domain, error.code) })
            c?.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            c?.fill(CGRect(x: 0, y: 0, width: 5, height: 5))
            let image = c?.makeImage()
            print("image", image?.bytesPerRow ?? 0, image?.bitsPerPixel ?? 0,
                  image?.colorSpace?.name.map { $0 as String } ?? "nil")
        }
        print("no size", CGContext(width: 0, height: 6, auxiliaryInfo: .init()) == nil)
    }
}
