// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Gradients (Gradient, LinearGradient, RadialGradient, EllipticalGradient,
// AngularGradient), to Apple's interface and layouts. As shape styles they resolve to a
// paint that CoreGraphics draws, clipped to the shape, into its layer's contents (shapes
// filled with a color are drawn by layers themselves). Used as a view, a gradient fills
// its frame.

public import OpenCoreGraphicsShims
import CoreGraphics

// MARK: - Gradient

@available(OpenSwiftUI_v1_0, *)
@frozen
public struct Gradient: Equatable {
    @frozen
    public struct Stop: Equatable {
        public var color: Color
        public var location: CGFloat

        public init(color: Color, location: CGFloat) {
            self.color = color
            self.location = location
        }
    }

    public var stops: [Stop]

    public init(stops: [Stop]) {
        self.stops = stops
    }

    /// The colors evenly spaced from 0 to 1.
    public init(colors: [Color]) {
        let last = CGFloat(max(colors.count - 1, 1))
        stops = colors.enumerated().map { Stop(color: $1, location: CGFloat($0) / last) }
    }

    package init(_ resolved: ResolvedGradient) {
        stops = []
    }

    /// The colours in an environment, with those between them that make interpolating in sRGB
    /// look as it does in `space`.
    func resolved(in environment: EnvironmentValues, space: ColorSpace = .perceptual) -> [_FinchGradientPaint.Stop] {
        _FinchGradientPaint.subdivide(stops.sorted { $0.location < $1.location }
            .map { _FinchGradientPaint.Stop(color: $0.color.resolve(in: environment), location: $0.location) }, in: space)
    }
}

@available(OpenSwiftUI_v4_0, *)
extension Gradient {
    public func colorSpace(_ space: ColorSpace) -> AnyGradient {
        AnyGradient(self).colorSpace(space)
    }
}

@available(OpenSwiftUI_v1_0, *)
extension Gradient: Hashable {
    public func hash(into hasher: inout Hasher) { hasher.combine(stops) }

    public var hashValue: Int { _finchHashValue(self) }
}

@available(OpenSwiftUI_v1_0, *)
extension Gradient.Stop: Hashable {
    public func hash(into hasher: inout Hasher) {
        hasher.combine(color)
        hasher.combine(location)
    }

    public var hashValue: Int { _finchHashValue(self) }
}

func _finchHashValue<T: Hashable>(_ value: T) -> Int {
    var hasher = Hasher()
    value.hash(into: &hasher)
    return hasher.finalize()
}

/// As a style, a gradient runs from top to bottom.
@available(OpenSwiftUI_v1_0, *)
extension Gradient: ShapeStyle {
    public func _apply(to shape: inout _ShapeStyle_Shape) {
        AnyGradient(self)._apply(to: &shape)
    }

    @available(OpenSwiftUI_v5_0, *)
    public typealias Resolved = Never
}

// MARK: - Interpolating colours

extension Color.Resolved {
    /// The colour in Oklab (L, a, b, opacity).
    /// The cube roots of the three cones' responses, which Oklab mixes.
    private var _cones: (Float, Float, Float) {
        let r = linearRed, g = linearGreen, b = linearBlue
        return (cbrtf(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b),
                cbrtf(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b),
                cbrtf(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b))
    }

    private init(_cones c: (Float, Float, Float), opacity: Float) {
        let l = c.0 * c.0 * c.0, m = c.1 * c.1 * c.1, s = c.2 * c.2 * c.2
        self.init(linearRed: 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                  linearGreen: -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                  linearBlue: -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s, opacity: opacity)
    }

    /// What colours animate by in programs of macOS 15 and later: premultiplied cone responses.
    package var _finchAnimatable: AnimatablePair<Float, AnimatablePair<Float, AnimatablePair<Float, Float>>> {
        get {
            let (l, m, s) = _cones, scale = opacity * 128
            return .init(l * scale, .init(m * scale, .init(s * scale, scale)))
        }
        set {
            let scale = newValue.second.second.second, by = 1 / (scale == 0 ? 128 : scale)
            self = Color.Resolved(_cones: (newValue.first * by, newValue.second.first * by, newValue.second.second.first * by),
                                  opacity: scale / 128)
        }
    }

    var _oklab: SIMD4<Float> {
        let (l, m, s) = _cones
        return SIMD4(0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                     1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                     0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s, opacity)
    }

    init(_oklab c: SIMD4<Float>) {
        self.init(_cones: (c.x + 0.3963377774 * c.y + 0.2158037573 * c.z, c.x - 0.1055613458 * c.y - 0.0638541728 * c.z,
                           c.x - 0.0894841775 * c.y - 1.2914855480 * c.z), opacity: c.w)
    }
}

extension ResolvedGradient.ColorSpace {
    /// Part of the way from one colour to another, premultiplied: a clear colour has no hue.
    func _finchMix(_ a: Color.Resolved, _ b: Color.Resolved, by t: Float) -> Color.Resolved {
        func values(_ c: Color.Resolved) -> SIMD4<Float> {
            var v = switch self {
            case .device: SIMD4(c.red, c.green, c.blue, c.opacity)
            case .linear: SIMD4(c.linearRed, c.linearGreen, c.linearBlue, c.opacity)
            case .perceptual: c._oklab
            }
            v *= SIMD4(c.opacity, c.opacity, c.opacity, 1)
            return v
        }
        let x = values(a), y = values(b)
        var v = x + (y - x) * t
        guard v.w != 0 else { return Color.Resolved(linearRed: 0, linearGreen: 0, linearBlue: 0, opacity: 0) }
        v /= SIMD4(v.w, v.w, v.w, 1)
        return switch self {
        case .device: Color.Resolved(red: v.x, green: v.y, blue: v.z, opacity: v.w)
        case .linear: Color.Resolved(linearRed: v.x, linearGreen: v.y, linearBlue: v.z, opacity: v.w)
        case .perceptual: Color.Resolved(_oklab: v)
        }
    }
}

// MARK: - The paint

// (CoreGraphics' header has no conic gradients for Swift)
@_silgen_name("CGContextDrawConicGradient")
private func finchDrawConicGradient(_ context: CGContext, _ gradient: CGGradient, _ center: CGPoint, _ angle: CGFloat)

/// A paint CoreGraphics draws: into `bounds` (the shape's frame), already clipped to the shape.
package protocol _FinchCGPaint {
    func _finchDraw(in context: CGContext, bounds: CGRect)
}

package struct _FinchGradientPaint: ResolvedPaint, _FinchCGPaint {
    package struct Stop: Equatable {
        var color: Color.Resolved
        var location: CGFloat
    }

    enum Kind: Equatable {
        case linear(start: UnitPoint, end: UnitPoint)
        case radial(center: UnitPoint, startRadius: CGFloat, endRadius: CGFloat)
        case elliptical(center: UnitPoint, startFraction: CGFloat, endFraction: CGFloat)
        case angular(center: UnitPoint, start: Double, end: Double)
    }

    var kind: Kind
    var stops: [Stop]

    package static var leafProtobufTag: CodableResolvedPaint.Tag? { nil }

    package func encode(to encoder: inout ProtobufEncoder) throws {}

    package var isClear: Bool { stops.allSatisfy { $0.color.opacity == 0 } }

    package var isCALayerCompatible: Bool { false }

    package func draw(path: Path, style: PathDrawingStyle, in context: GraphicsContext, bounds: CGRect?) {
        // into a graphics context: the gradient's middle color (graphics contexts draw shadings
        // through their own backend, which has none yet)
        if let middle = color(at: 0.5) {
            context.draw(path, with: .color(middle), style: style)
        }
    }

    /// The color at a location, between the stops around it.
    func color(at t: CGFloat) -> Color.Resolved? {
        guard let first = stops.first, let last = stops.last else { return nil }
        if t <= first.location { return first.color }
        if t >= last.location { return last.color }
        for (a, b) in zip(stops, stops.dropFirst()) where t <= b.location {
            let span = b.location - a.location
            let f = Float(span > 0 ? (t - a.location) / span : 0)
            return Color.Resolved(
                linearRed: a.color.linearRed + (b.color.linearRed - a.color.linearRed) * f,
                linearGreen: a.color.linearGreen + (b.color.linearGreen - a.color.linearGreen) * f,
                linearBlue: a.color.linearBlue + (b.color.linearBlue - a.color.linearBlue) * f,
                opacity: a.color.opacity + (b.color.opacity - a.color.opacity) * f)
        }
        return last.color
    }

    /// CoreGraphics interpolates in sRGB, with colours that aren't premultiplied: for another way,
    /// enough stops between for the difference not to show.
    static func subdivide(_ stops: [Stop], in space: Gradient.ColorSpace) -> [Stop] {
        guard let last = stops.last else { return stops }
        let steps = 64
        return zip(stops, stops.dropFirst()).flatMap { a, b -> [Stop] in
            guard a.color != b.color, a.location < b.location,
                  space.base != .device || a.color.opacity != b.color.opacity else { return [a] }
            return (0 ..< steps).map { i in
                let t = CGFloat(i) / CGFloat(steps)
                return Stop(color: i == 0 && a.color.opacity > 0 ? a.color : space.base._finchMix(a.color, b.color, by: max(Float(t), 1e-3)),
                            location: a.location + (b.location - a.location) * t)
            }
        } + [last.color.opacity > 0 || stops.count < 2 ? last
             : Stop(color: space.base._finchMix(last.color, stops[stops.count - 2].color, by: 1e-3), location: last.location)]
    }

    private var cgGradient: CGGradient? {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        return CGGradient(colorsSpace: space, colors: stops.map(\.color.cgColor) as CFArray,
                          locations: stops.map(\.location))
    }

    package func _finchDraw(in context: CGContext, bounds: CGRect) {
        guard !stops.isEmpty else { return }
        func point(_ p: UnitPoint) -> CGPoint {
            CGPoint(x: bounds.minX + p.x * bounds.width, y: bounds.minY + p.y * bounds.height)
        }
        let extend: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        switch kind {
        case let .linear(start, end):
            guard let gradient = cgGradient else { return }
            context.drawLinearGradient(gradient, start: point(start), end: point(end), options: extend)
        case let .radial(center, startRadius, endRadius):
            guard let gradient = cgGradient else { return }
            let c = point(center)
            context.drawRadialGradient(gradient, startCenter: c, startRadius: startRadius, endCenter: c,
                                       endRadius: endRadius, options: extend)
        case let .elliptical(center, startFraction, endFraction):
            // a radial gradient in a space where the frame is a unit square
            guard let gradient = cgGradient, bounds.width > 0, bounds.height > 0 else { return }
            let c = point(center)
            context.saveGState()
            context.translateBy(x: c.x, y: c.y)
            context.scaleBy(x: bounds.width, y: bounds.height)
            context.drawRadialGradient(gradient, startCenter: .zero, startRadius: startFraction, endCenter: .zero,
                                       endRadius: endFraction, options: extend)
            context.restoreGState()
        case let .angular(center, start, end):
            // One turn from the middle of what the gradient leaves out: the first colour is on one
            // side of it, the last on the other. (Of more than a turn, the last one is seen.)
            var stops = stops, start = start, span = end - start
            if span < 0 {
                stops = stops.reversed().map { Stop(color: $0.color, location: 1 - $0.location) }
                (start, span) = (end, -span)
            }
            let turn = 2 * Double.pi, gap = span > turn ? turn - span : (turn - span) / 2
            var around: [Stop] = []
            for stop in stops {
                let next = Stop(color: stop.color, location: CGFloat((gap + Double(stop.location) * span) / turn))
                if let last = around.last, last.location < next.location {
                    func between(_ location: CGFloat) -> Stop {
                        let t = Float((location - last.location) / (next.location - last.location))
                        return Stop(color: ResolvedGradient.ColorSpace.device._finchMix(last.color, next.color, by: t), location: location)
                    }
                    if last.location < 0, next.location >= 0 { around = [between(0)] }
                    if next.location > 1 {
                        around.append(between(1))
                        break
                    }
                }
                if let last = around.last, last.location < 0 { around.removeLast() }
                around.append(next)
            }
            if around.count == 1 { around.append(Stop(color: around[0].color, location: 1)) }
            guard let gradient = _FinchGradientPaint(kind: kind, stops: around).cgGradient else { return }
            finchDrawConicGradient(context, gradient, point(center), CGFloat((start - gap).truncatingRemainder(dividingBy: turn)))
        }
    }

    package static func == (a: _FinchGradientPaint, b: _FinchGradientPaint) -> Bool {
        a.kind == b.kind && a.stops == b.stops
    }
}

/// Puts a gradient's paint in the style pack (and its first color where one color is asked for).
func _finchPaint(_ paint: @autoclosure () -> _FinchGradientPaint, gradient: Gradient,
                         to shape: inout _ShapeStyle_Shape) {
    switch shape.operation {
    case let .resolveStyle(name, levels):
        guard !levels.isEmpty else { break }
        let paint = paint()
        for level in levels {
            // (a level past the first is the gradient fainter)
            var levelled = paint
            if level > 0 {
                let opacity = shape.environment.systemColorDefinition.base.opacity(at: level, environment: shape.environment)
                for i in levelled.stops.indices { levelled.stops[i].color.opacity *= opacity }
            }
            shape.stylePack[name, level] = .init(.paint(_AnyResolvedPaint(levelled)))
        }
    case .fallbackColor:
        if let color = gradient.stops.first?.color { shape.result = .color(color) }
    case .prepareText:
        if let color = gradient.stops.first?.color { shape.result = .preparedText(.foregroundColor(color)) }
    default:
        break
    }
}

// MARK: - The gradient styles

@available(OpenSwiftUI_v1_0, *)
@frozen
public struct LinearGradient: ShapeStyle, View, Sendable {
    package var gradient: Gradient
    package var startPoint: UnitPoint
    package var endPoint: UnitPoint

    public init(gradient: Gradient, startPoint: UnitPoint, endPoint: UnitPoint) {
        self.gradient = gradient
        self.startPoint = startPoint
        self.endPoint = endPoint
    }

    public init(colors: [Color], startPoint: UnitPoint, endPoint: UnitPoint) {
        self.init(gradient: Gradient(colors: colors), startPoint: startPoint, endPoint: endPoint)
    }

    public init(stops: [Gradient.Stop], startPoint: UnitPoint, endPoint: UnitPoint) {
        self.init(gradient: Gradient(stops: stops), startPoint: startPoint, endPoint: endPoint)
    }

    public func _apply(to shape: inout _ShapeStyle_Shape) {
        _finchApply(to: &shape, in: .perceptual)
    }

    func _finchApply(to shape: inout _ShapeStyle_Shape, in space: Gradient.ColorSpace) {
        let gradient = gradient, start = startPoint, end = endPoint, environment = shape.environment
        _finchPaint(_FinchGradientPaint(kind: .linear(start: start, end: end), stops: gradient.resolved(in: environment, space: space)),
                         gradient: gradient, to: &shape)
    }

    public var body: _ShapeView<Rectangle, LinearGradient> {
        _ShapeView(shape: Rectangle(), style: self)
    }

    public typealias Resolved = Never
}

@available(OpenSwiftUI_v1_0, *)
@frozen
public struct RadialGradient: ShapeStyle, View, Sendable {
    package var gradient: Gradient
    package var center: UnitPoint
    package var startRadius: CGFloat
    package var endRadius: CGFloat

    public init(gradient: Gradient, center: UnitPoint, startRadius: CGFloat, endRadius: CGFloat) {
        self.gradient = gradient
        self.center = center
        self.startRadius = startRadius
        self.endRadius = endRadius
    }

    public init(colors: [Color], center: UnitPoint, startRadius: CGFloat, endRadius: CGFloat) {
        self.init(gradient: Gradient(colors: colors), center: center, startRadius: startRadius, endRadius: endRadius)
    }

    public init(stops: [Gradient.Stop], center: UnitPoint, startRadius: CGFloat, endRadius: CGFloat) {
        self.init(gradient: Gradient(stops: stops), center: center, startRadius: startRadius, endRadius: endRadius)
    }

    public func _apply(to shape: inout _ShapeStyle_Shape) {
        _finchApply(to: &shape, in: .perceptual)
    }

    func _finchApply(to shape: inout _ShapeStyle_Shape, in space: Gradient.ColorSpace) {
        let paint = _FinchGradientPaint(kind: .radial(center: center, startRadius: startRadius, endRadius: endRadius),
                                        stops: gradient.resolved(in: shape.environment, space: space))
        _finchPaint(paint, gradient: gradient, to: &shape)
    }

    public var body: _ShapeView<Rectangle, RadialGradient> {
        _ShapeView(shape: Rectangle(), style: self)
    }

    public typealias Resolved = Never
}

@available(OpenSwiftUI_v3_0, *)
@frozen
public struct EllipticalGradient: ShapeStyle, View, Sendable {
    package var gradient: Gradient
    package var center: UnitPoint
    package var startRadiusFraction: CGFloat
    package var endRadiusFraction: CGFloat

    public init(gradient: Gradient, center: UnitPoint = .center, startRadiusFraction: CGFloat = 0,
                endRadiusFraction: CGFloat = 0.5) {
        self.gradient = gradient
        self.center = center
        self.startRadiusFraction = startRadiusFraction
        self.endRadiusFraction = endRadiusFraction
    }

    public init(colors: [Color], center: UnitPoint = .center, startRadiusFraction: CGFloat = 0,
                endRadiusFraction: CGFloat = 0.5) {
        self.init(gradient: Gradient(colors: colors), center: center, startRadiusFraction: startRadiusFraction,
                  endRadiusFraction: endRadiusFraction)
    }

    public init(stops: [Gradient.Stop], center: UnitPoint = .center, startRadiusFraction: CGFloat = 0,
                endRadiusFraction: CGFloat = 0.5) {
        self.init(gradient: Gradient(stops: stops), center: center, startRadiusFraction: startRadiusFraction,
                  endRadiusFraction: endRadiusFraction)
    }

    public func _apply(to shape: inout _ShapeStyle_Shape) {
        _finchApply(to: &shape, in: .perceptual)
    }

    func _finchApply(to shape: inout _ShapeStyle_Shape, in space: Gradient.ColorSpace) {
        let paint = _FinchGradientPaint(kind: .elliptical(center: center, startFraction: startRadiusFraction,
                                                          endFraction: endRadiusFraction),
                                        stops: gradient.resolved(in: shape.environment, space: space))
        _finchPaint(paint, gradient: gradient, to: &shape)
    }

    public var body: _ShapeView<Rectangle, EllipticalGradient> {
        _ShapeView(shape: Rectangle(), style: self)
    }

    public typealias Resolved = Never
}

@available(OpenSwiftUI_v1_0, *)
@frozen
public struct AngularGradient: ShapeStyle, View, Sendable {
    package var gradient: Gradient
    package var center: UnitPoint
    package var startAngle: Angle
    package var endAngle: Angle

    public init(gradient: Gradient, center: UnitPoint, startAngle: Angle = .zero, endAngle: Angle = .zero) {
        self.gradient = gradient
        self.center = center
        self.startAngle = startAngle
        self.endAngle = endAngle
    }

    public init(colors: [Color], center: UnitPoint, startAngle: Angle, endAngle: Angle) {
        self.init(gradient: Gradient(colors: colors), center: center, startAngle: startAngle, endAngle: endAngle)
    }

    public init(stops: [Gradient.Stop], center: UnitPoint, startAngle: Angle, endAngle: Angle) {
        self.init(gradient: Gradient(stops: stops), center: center, startAngle: startAngle, endAngle: endAngle)
    }

    /// A full turn from an angle (a conic gradient).
    public init(gradient: Gradient, center: UnitPoint, angle: Angle = .zero) {
        self.init(gradient: gradient, center: center, startAngle: angle, endAngle: angle + .degrees(360))
    }

    public init(colors: [Color], center: UnitPoint, angle: Angle = .zero) {
        self.init(gradient: Gradient(colors: colors), center: center, angle: angle)
    }

    public init(stops: [Gradient.Stop], center: UnitPoint, angle: Angle = .zero) {
        self.init(gradient: Gradient(stops: stops), center: center, angle: angle)
    }

    public func _apply(to shape: inout _ShapeStyle_Shape) {
        _finchApply(to: &shape, in: .perceptual)
    }

    func _finchApply(to shape: inout _ShapeStyle_Shape, in space: Gradient.ColorSpace) {
        let paint = _FinchGradientPaint(kind: .angular(center: center, start: startAngle.radians, end: endAngle.radians),
                                        stops: gradient.resolved(in: shape.environment, space: space))
        _finchPaint(paint, gradient: gradient, to: &shape)
    }

    public var body: _ShapeView<Rectangle, AngularGradient> {
        _ShapeView(shape: Rectangle(), style: self)
    }

    public typealias Resolved = Never
}
