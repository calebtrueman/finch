// SPDX-License-Identifier: MIT OR Apache-2.0
//
// MeshGradient: a grid of coloured points, each cell a patch whose edges are Bézier curves.
// The patches are cut into small triangles and drawn into a bitmap of the target's resolution.

public import Foundation
public import OpenCoreGraphicsShims
import CoreGraphics

@available(OpenSwiftUI_v6_0, *)
public struct MeshGradient: ShapeStyle, Equatable, Sendable {
    public enum Locations: Equatable, Sendable {
        case points([SIMD2<Float>])
        case bezierPoints([BezierPoint])
    }

    public enum Colors: Equatable, Sendable {
        case colors([Color])
        case resolvedColors([Color.Resolved])
    }

    @frozen
    public struct BezierPoint: Equatable, Sendable {
        public var position: SIMD2<Float>
        public var leadingControlPoint: SIMD2<Float>
        public var topControlPoint: SIMD2<Float>
        public var trailingControlPoint: SIMD2<Float>
        public var bottomControlPoint: SIMD2<Float>

        public init(position: SIMD2<Float>, leadingControlPoint: SIMD2<Float>, topControlPoint: SIMD2<Float>,
                    trailingControlPoint: SIMD2<Float>, bottomControlPoint: SIMD2<Float>) {
            self.position = position
            self.leadingControlPoint = leadingControlPoint
            self.topControlPoint = topControlPoint
            self.trailingControlPoint = trailingControlPoint
            self.bottomControlPoint = bottomControlPoint
        }
    }

    public var width: Int
    public var height: Int
    public var locations: Locations
    public var colors: Colors
    public var background: Color
    public var smoothsColors: Bool
    public var colorSpace: Gradient.ColorSpace

    public init(width: Int, height: Int, locations: Locations, colors: Colors, background: Color = .clear,
                smoothsColors: Bool = true, colorSpace: Gradient.ColorSpace = .device) {
        self.width = width
        self.height = height
        self.locations = locations
        self.colors = colors
        self.background = background
        self.smoothsColors = smoothsColors
        self.colorSpace = colorSpace
    }

    public init(width: Int, height: Int, points: [SIMD2<Float>], colors: [Color], background: Color = .clear,
                smoothsColors: Bool = true, colorSpace: Gradient.ColorSpace = .device) {
        self.init(width: width, height: height, locations: .points(points), colors: .colors(colors),
                  background: background, smoothsColors: smoothsColors, colorSpace: colorSpace)
    }

    public init(width: Int, height: Int, points: [SIMD2<Float>], resolvedColors: [Color.Resolved], background: Color = .clear,
                smoothsColors: Bool = true, colorSpace: Gradient.ColorSpace = .device) {
        self.init(width: width, height: height, locations: .points(points), colors: .resolvedColors(resolvedColors),
                  background: background, smoothsColors: smoothsColors, colorSpace: colorSpace)
    }

    public init(width: Int, height: Int, bezierPoints: [BezierPoint], colors: [Color], background: Color = .clear,
                smoothsColors: Bool = true, colorSpace: Gradient.ColorSpace = .device) {
        self.init(width: width, height: height, locations: .bezierPoints(bezierPoints), colors: .colors(colors),
                  background: background, smoothsColors: smoothsColors, colorSpace: colorSpace)
    }

    public init(width: Int, height: Int, bezierPoints: [BezierPoint], resolvedColors: [Color.Resolved],
                background: Color = .clear, smoothsColors: Bool = true, colorSpace: Gradient.ColorSpace = .device) {
        self.init(width: width, height: height, locations: .bezierPoints(bezierPoints), colors: .resolvedColors(resolvedColors),
                  background: background, smoothsColors: smoothsColors, colorSpace: colorSpace)
    }

    private var firstColor: Color? {
        switch colors {
        case let .colors(colors): colors.first
        case let .resolvedColors(colors): colors.first.map { Color($0) }
        }
    }

    package func paint(in environment: EnvironmentValues) -> _FinchMeshPaint {
        let resolved: [Color.Resolved] = switch colors {
        case let .colors(colors): colors.map { $0.resolve(in: environment) }
        case let .resolvedColors(colors): colors
        }
        return _FinchMeshPaint(width: width, height: height, locations: locations, colors: resolved,
                               background: background.resolve(in: environment), smooth: smoothsColors,
                               perceptual: colorSpace == .perceptual)
    }

    public func _apply(to shape: inout _ShapeStyle_Shape) {
        switch shape.operation {
        case let .resolveStyle(name, levels):
            guard levels.lowerBound != levels.upperBound else { break }
            shape.stylePack[name, levels.lowerBound] = .init(.paint(_AnyResolvedPaint(paint(in: shape.environment))))
        case .fallbackColor:
            if let color = firstColor { shape.result = .color(color) }
        case .prepareText:
            if let color = firstColor { shape.result = .preparedText(.foregroundColor(color)) }
        default:
            break
        }
    }

    public typealias Resolved = Never
}

@available(OpenSwiftUI_v6_0, *)
extension MeshGradient: View {
    public var body: _ShapeView<Rectangle, MeshGradient> { _ShapeView(shape: Rectangle(), style: self) }
}

@available(OpenSwiftUI_v6_0, *)
package struct _FinchMeshPaint: ResolvedPaint, _FinchCGPaint {
    var width: Int
    var height: Int
    var locations: MeshGradient.Locations
    var colors: [Color.Resolved]
    var background: Color.Resolved
    var smooth: Bool
    var perceptual: Bool

    package static var leafProtobufTag: CodableResolvedPaint.Tag? { nil }
    package func encode(to encoder: inout ProtobufEncoder) throws {}
    package var isCALayerCompatible: Bool { false }

    package func draw(path: Path, style: PathDrawingStyle, in context: GraphicsContext, bounds: CGRect?) {
        context._finchDraw(path, paint: self, style: style, bounds: bounds)
    }

    /// The colour as the four numbers that are interpolated: sRGB, or Oklab.
    private func components(_ color: Color.Resolved) -> SIMD4<Float> {
        guard perceptual else { return SIMD4(color.red, color.green, color.blue, color.opacity) }
        return color._oklab
    }

    private func color(_ c: SIMD4<Float>) -> SIMD4<Float> {
        guard perceptual else { return c }
        let rgb = Color.Resolved(_oklab: c)
        return SIMD4(rgb.red, rgb.green, rgb.blue, c.w)
    }

    package func _finchDraw(in context: CGContext, bounds: CGRect) {
        if background.opacity > 0 {
            context.setFillColor(background.cgColor)
            context.fill(bounds)
        }
        let count: Int = switch locations {
        case let .points(points): points.count
        case let .bezierPoints(points): points.count
        }
        guard width > 1, height > 1, count == width * height, colors.count == count, bounds.width > 0, bounds.height > 0 else { return }
        let device = context.userSpaceToDeviceSpaceTransform
        let scale = max(1, sqrt(abs(device.a * device.d - device.b * device.c)))
        let w = Int(min((bounds.width * scale).rounded(.up), 4096)), h = Int(min((bounds.height * scale).rounded(.up), 4096))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = bitmap.data else { return }
        let raster = _FinchTriangles(data: data.assumingMemoryBound(to: UInt8.self), width: w, height: h, rowBytes: bitmap.bytesPerRow)
        for row in 0 ..< height - 1 {
            for column in 0 ..< width - 1 { drawPatch(column, row, into: raster) }
        }
        guard let image = bitmap.makeImage() else { return }
        context.saveGState()
        context.translateBy(x: bounds.minX, y: bounds.maxY)
        context.scaleBy(x: 1, y: -1)
        // (the bitmap's rows go down from the bounds' top)
        context.draw(image, in: CGRect(origin: .zero, size: bounds.size))
        context.restoreGState()
    }

    /// A cell's four edges as cubics, leading to trailing and top to bottom.
    private func edges(_ x: Int, _ y: Int) -> (top: [SIMD2<Float>], bottom: [SIMD2<Float>], leading: [SIMD2<Float>], trailing: [SIMD2<Float>]) {
        switch locations {
        case let .points(p):
            func line(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> [SIMD2<Float>] { [a, a + (b - a) / 3, b - (b - a) / 3, b] }
            let a = p[y * width + x], b = p[y * width + x + 1], c = p[(y + 1) * width + x], d = p[(y + 1) * width + x + 1]
            return (line(a, b), line(c, d), line(a, c), line(b, d))
        case let .bezierPoints(p):
            let a = p[y * width + x], b = p[y * width + x + 1], c = p[(y + 1) * width + x], d = p[(y + 1) * width + x + 1]
            return ([a.position, a.trailingControlPoint, b.leadingControlPoint, b.position],
                    [c.position, c.trailingControlPoint, d.leadingControlPoint, d.position],
                    [a.position, a.bottomControlPoint, c.topControlPoint, c.position],
                    [b.position, b.bottomControlPoint, d.topControlPoint, d.position])
        }
    }

    private func drawPatch(_ x: Int, _ y: Int, into raster: _FinchTriangles) {
        let e = edges(x, y)
        func bezier(_ p: [SIMD2<Float>], _ t: Float) -> SIMD2<Float> {
            let s = 1 - t
            let a = s * s * s, b = 3 * s * s * t, c = 3 * s * t * t, d = t * t * t
            var r = a * p[0] + b * p[1]
            r += c * p[2]
            r += d * p[3]
            return r
        }
        /// A Coons patch between the edges.
        func position(_ u: Float, _ v: Float) -> SIMD2<Float> {
            let across = (1 - v) * bezier(e.top, u) + v * bezier(e.bottom, u)
            let down = (1 - u) * bezier(e.leading, v) + u * bezier(e.trailing, v)
            let top = (1 - u) * e.top[0] + u * e.top[3], bottom = (1 - u) * e.bottom[0] + u * e.bottom[3]
            return across + down - ((1 - v) * top + v * bottom)
        }
        func corner(_ i: Int, _ j: Int) -> SIMD4<Float> { components(colors[j * width + i]) }
        /// Colours: straight between points, or (smoothed) a cubic with the neighbours' slope at
        /// each point, level at the mesh's own edges.
        func along(_ t: Float, _ i: Int, _ count: Int, _ value: (Int) -> SIMD4<Float>) -> SIMD4<Float> {
            let a = value(i), b = value(i + 1)
            guard smooth else { return a + (b - a) * t }
            let m0 = i > 0 ? (b - value(i - 1)) / 2 : .zero, m1 = i + 2 < count ? (value(i + 2) - a) / 2 : .zero
            let t2 = t * t, t3 = t2 * t
            let wa: Float = 2 * t3 - 3 * t2 + 1, wb: Float = 3 * t2 - 2 * t3
            var r = a * wa + b * wb
            r += m0 * (t3 - 2 * t2 + t)
            r += m1 * (t3 - t2)
            return r
        }
        let size = SIMD2(Float(raster.width), Float(raster.height))
        var extent: Float = 0
        for edge in [e.top, e.bottom, e.leading, e.trailing] {
            let d = (edge[3] - edge[0]) * size
            extent = max(extent, abs(d.x), abs(d.y))
        }
        let n = Int(min(max(extent / 6, 8), 64))
        var points: [SIMD2<Float>] = [], values: [SIMD4<Float>] = []
        for j in 0 ... n {
            let v = Float(j) / Float(n)
            for i in 0 ... n {
                let u = Float(i) / Float(n)
                points.append(position(u, v) * size)
                let value = along(v, y, height) { row in along(u, x, width) { corner($0, row) } }
                values.append(color(value).clamped(lowerBound: .zero, upperBound: .one))
            }
        }
        for j in 0 ..< n {
            for i in 0 ..< n {
                let a = j * (n + 1) + i, b = a + 1, c = a + n + 1, d = c + 1
                raster.fill(points[a], points[b], points[c], values[a], values[b], values[c])
                raster.fill(points[b], points[d], points[c], values[b], values[d], values[c])
            }
        }
    }
}

/// Triangles with a colour at each corner, into premultiplied RGBA.
struct _FinchTriangles {
    let data: UnsafeMutablePointer<UInt8>
    let width: Int, height: Int, rowBytes: Int

    func fill(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>, _ ca: SIMD4<Float>, _ cb: SIMD4<Float>, _ cc: SIMD4<Float>) {
        let area = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        guard abs(area) > 1e-6, area.isFinite else { return }
        let low = pointwiseMin(pointwiseMin(a, b), c), high = pointwiseMax(pointwiseMax(a, b), c)
        let x0 = max(0, Int(max(low.x, 0))), x1 = min(width - 1, Int(min(high.x, Float(width))))
        let y0 = max(0, Int(max(low.y, 0))), y1 = min(height - 1, Int(min(high.y, Float(height))))
        guard x0 <= x1, y0 <= y1 else { return }
        for y in y0 ... y1 {
            for x in x0 ... x1 {
                let p = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
                let u = ((b.x - p.x) * (c.y - p.y) - (b.y - p.y) * (c.x - p.x)) / area
                let v = ((c.x - p.x) * (a.y - p.y) - (c.y - p.y) * (a.x - p.x)) / area
                let w = 1 - u - v
                guard u >= -1e-4, v >= -1e-4, w >= -1e-4 else { continue }
                var color = ca * u + cb * v
                color += cc * w
                let q = data + y * rowBytes + x * 4
                let alpha = color.w * 255
                q[0] = UInt8(max(0, min(255, color.x * alpha + 0.5)))
                q[1] = UInt8(max(0, min(255, color.y * alpha + 0.5)))
                q[2] = UInt8(max(0, min(255, color.z * alpha + 0.5)))
                q[3] = UInt8(max(0, min(255, alpha + 0.5)))
            }
        }
    }
}
