// SPDX-License-Identifier: MIT OR Apache-2.0
//
// GraphicsContext over CoreGraphics. The transform, clips, filters, opacity and blend mode
// are the context's own state, put on the CoreGraphics context around each drawing call, so
// that a copy's changes stay with the copy. Filters go through QuartzCore's filter drawing
// (userland/QuartzCore/CAFilterDrawing.m): the one added last is applied first, each in the
// space it was added in. Shaders need a Metal function run over pixels, which isn't done:
// a shader's shading draws nothing, and its filters leave the drawing as it is.

public import Foundation
public import OpenCoreGraphicsShims
import OpenAttributeGraphShims
import OpenSwiftUI_SPI

/// QuartzCore's filtered drawing: what `draw` draws goes through the CAFilters.
@_silgen_name("FinchCADrawFiltered")
private func FinchCADrawFiltered(_ context: CGContext, _ filters: NSArray?, _ compositing: AnyObject?, _ alpha: CGFloat,
                                 _ draw: @convention(block) (CGContext) -> Void)

// MARK: - State

struct _FinchGraphicsState {
    enum Clip {
        case path(CGPath, eoFill: Bool, antialiased: Bool, CGAffineTransform)
        /// An image of what shows, in `rect` of the space `transform` takes to the canvas's.
        case mask(CGImage, CGRect, CGAffineTransform)
    }

    struct Filter {
        var filter: GraphicsContext.Filter
        var transform: CGAffineTransform
    }

    var transform = CGAffineTransform.identity
    var opacity = 1.0
    var blendMode = GraphicsContext.BlendMode.normal
    var clips: [Clip] = []
    var filters: [Filter] = []
    var symbols: ((AnyHashable) -> _FinchSymbol?)?
}

/// A canvas's symbol: a view drawn into a context, at its own size from the origin.
package struct _FinchSymbol {
    var size: CGSize
    var draw: (CGContext) -> Void

    package init(size: CGSize, draw: @escaping (CGContext) -> Void) {
        self.size = size
        self.draw = draw
    }
}

indirect enum _FinchShading: @unchecked Sendable {
    case backdrop
    case foreground
    case palette([GraphicsContext.Shading])
    case color(Color)
    case resolved(Color.Resolved)
    case paint(AnyResolvedPaint)
    case style((EnvironmentValues) -> _ShapeStyle_Pack.Style?)
    case gradient(Gradient, Geometry, GraphicsContext.GradientOptions)
    case mesh(MeshGradient)
    case tiled(Image, origin: CGPoint, sourceRect: CGRect, scale: CGFloat)
    case shader(Shader)

    enum Geometry {
        case linear(CGPoint, CGPoint)
        case radial(CGPoint, CGFloat, CGFloat)
        case conic(CGPoint, Angle)
    }
}

@available(OpenSwiftUI_v3_0, *)
extension GraphicsContext {
    /// A context drawing into `cgContext`, whose origin is at the top left, with the view's
    /// environment and symbols (Canvas's, in SwiftUI).
    package init(_finchCGContext cgContext: CGContext, environment: EnvironmentValues,
                 symbols: ((AnyHashable) -> _FinchSymbol?)? = nil) {
        self.init(storage: Storage(cgContext: cgContext, environment: environment))
        storage.state.symbols = symbols
    }

    private init(_ cgContext: CGContext, _ environment: EnvironmentValues, _ state: _FinchGraphicsState) {
        self.init(storage: Storage(cgContext: cgContext, environment: environment))
        storage.state = state
    }

    private var state: _FinchGraphicsState { storage.state }

    /// Changes this context's state and no copy's.
    private mutating func change(_ body: (inout _FinchGraphicsState) -> Void) {
        if !isKnownUniquelyReferenced(&storage) {
            let copy = Storage(cgContext: storage.cgContext, environment: storage.environment)
            copy.state = storage.state
            storage = copy
        }
        body(&storage.state)
    }

    public var opacity: Double {
        get { state.opacity }
        set { change { $0.opacity = newValue } }
    }

    public var blendMode: BlendMode {
        get { state.blendMode }
        set { change { $0.blendMode = newValue } }
    }

    public var environment: EnvironmentValues { storage.environment }

    public var transform: CGAffineTransform {
        get { state.transform }
        set { change { $0.transform = newValue } }
    }

    public mutating func scaleBy(x: CGFloat, y: CGFloat) { change { $0.transform = $0.transform.scaledBy(x: x, y: y) } }

    public mutating func translateBy(x: CGFloat, y: CGFloat) {
        change { $0.transform = $0.transform.translatedBy(x: x, y: y) }
    }

    public mutating func rotate(by angle: Angle) { change { $0.transform = $0.transform.rotated(by: CGFloat(angle.radians)) } }

    public mutating func concatenate(_ matrix: CGAffineTransform) { change { $0.transform = matrix.concatenating($0.transform) } }

    // MARK: Clips

    private func apply(_ clips: [_FinchGraphicsState.Clip], to cg: CGContext) {
        for clip in clips {
            switch clip {
            case let .path(path, eoFill, antialiased, transform):
                var transform = transform
                guard let path = path.copy(using: &transform) else { continue }
                cg.setShouldAntialias(antialiased)
                cg.addPath(path)
                // (an empty path clips everything away)
                if path.isEmpty { cg.clip(to: .zero) } else { cg.clip(using: eoFill ? .evenOdd : .winding) }
                cg.setShouldAntialias(true)
            case let .mask(image, rect, transform):
                cg.concatenate(transform)
                cg.clip(to: rect, mask: image)
                cg.concatenate(transform.inverted())
            }
        }
    }

    public var clipBoundingRect: CGRect {
        guard let cg = storage.cgContext else { return .zero }
        cg.saveGState()
        defer { cg.restoreGState() }
        apply(state.clips, to: cg)
        cg.concatenate(state.transform)
        return cg.boundingBoxOfClipPath
    }

    public mutating func clip(to path: Path, style: FillStyle = FillStyle(), options: ClipOptions = ClipOptions()) {
        var cgPath = path.cgPath, eoFill = style.isEOFilled
        if options.contains(.inverse) {
            let everything = CGPath(rect: cgPath.boundingBoxOfPath.union(clipBoundingRect).insetBy(dx: -1, dy: -1), transform: nil)
            cgPath = everything.subtracting(cgPath, using: eoFill ? .evenOdd : .winding)
            eoFill = false
        }
        change { $0.clips.append(.path(cgPath, eoFill: eoFill, antialiased: style.isAntialiased, $0.transform)) }
    }

    public mutating func clipToLayer(opacity: Double = 1, options: ClipOptions = ClipOptions(),
                                     content: (inout GraphicsContext) throws -> Void) rethrows {
        guard let cg = storage.cgContext else { return }
        let toDevice = cg.userSpaceToDeviceSpaceTransform
        let rect = cg.convertToDeviceSpace(cg.boundingBoxOfClipPath).integral
        guard rect.width > 0, rect.height > 0, rect.width <= 16384, rect.height <= 16384 else { return }
        let w = Int(rect.width), h = Int(rect.height)
        guard let bitmap = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let pixels = bitmap.data else { return }
        bitmap.translateBy(x: -rect.minX, y: -rect.minY)
        bitmap.concatenate(toDevice)
        var layerState = _FinchGraphicsState()
        layerState.transform = state.transform
        layerState.symbols = state.symbols
        var layer = GraphicsContext(bitmap, environment, layerState)
        try content(&layer)
        // the layer's opacity, as the gray of a mask
        var mask = [UInt8](repeating: 0, count: w * h)
        let rowBytes = bitmap.bytesPerRow, inverse = options.contains(.inverse)
        for y in 0 ..< h {
            let row = pixels.advanced(by: y * rowBytes).assumingMemoryBound(to: UInt8.self)
            for x in 0 ..< w {
                let alpha = inverse ? 255 - row[x * 4 + 3] : row[x * 4 + 3]
                mask[y * w + x] = UInt8(Double(alpha) * min(max(opacity, 0), 1) + 0.5)
            }
        }
        guard let provider = CGDataProvider(data: Data(mask) as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return }
        change { $0.clips.append(.mask(image, rect, toDevice.inverted())) }
    }

    // MARK: Drawing through the state

    /// Calls `body` with the CoreGraphics context in the canvas's space, with the clips, filters,
    /// blend mode and opacity on. `single`: the body draws one thing, that needs no group.
    private func paint(single: Bool, _ body: (CGContext) throws -> Void) rethrows {
        guard let cg = storage.cgContext, state.opacity > 0 else { return }
        cg.saveGState()
        defer { cg.restoreGState() }
        apply(state.clips, to: cg)
        let plain = state.opacity >= 1 && state.blendMode == .normal
        cg.setAlpha(min(state.opacity, 1))
        cg.setBlendMode(CGBlendMode(rawValue: state.blendMode.rawValue) ?? .normal)
        let grouped = !plain && !(single && state.filters.isEmpty)
        if grouped { cg.beginTransparencyLayer(auxiliaryInfo: nil) }
        defer { if grouped { cg.endTransparencyLayer() } }
        try withoutActuallyEscaping(body) { body in try draw(through: state.filters[...], in: cg, body) }
    }

    private func draw(through filters: ArraySlice<_FinchGraphicsState.Filter>, in cg: CGContext,
                      _ body: @escaping (CGContext) throws -> Void) throws {
        guard let filter = filters.first else { return try body(cg) }
        let rest = filters.dropFirst()
        // the filter works in its own space, and what's drawn is in the canvas's
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.concatenate(filter.transform)
        var failure: Error?
        func inner(_ context: CGContext) {
            context.saveGState()
            context.concatenate(filter.transform.inverted())
            do { try draw(through: rest, in: context, body) } catch { failure = error }
            context.restoreGState()
        }
        filter.filter.draw(in: cg, environment: environment, inner)
        if let failure { throw failure }
    }

    public func withCGContext(content: (CGContext) throws -> Void) rethrows {
        let transform = state.transform
        try paint(single: false) { cg in
            cg.saveGState()
            defer { cg.restoreGState() }
            cg.concatenate(transform)
            try content(cg)
        }
    }

    public func drawLayer(content: (inout GraphicsContext) throws -> Void) rethrows {
        var layerState = _FinchGraphicsState()
        layerState.transform = state.transform
        layerState.symbols = state.symbols
        try paint(single: false) { cg in
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
            defer { cg.endTransparencyLayer() }
            var layer = GraphicsContext(cg, environment, layerState)
            try content(&layer)
        }
    }

    struct ORBLayerFlags: OptionSet {
        let rawValue: UInt32
    }

    func drawLayer(flags: ORBLayerFlags, content: (inout GraphicsContext) throws -> Void) throws {
        try drawLayer(content: content)
    }

    static func renderingTo(cgContext: CGContext, environment: EnvironmentValues, deviceScale: CGFloat?,
                            content: (inout GraphicsContext) -> ()) {
        var context = GraphicsContext(_finchCGContext: cgContext, environment: environment)
        content(&context)
    }

    package func renderMissingPlatformView(size: CGSize) {}

    // MARK: Paths

    public func resolve(_ shading: Shading) -> Shading {
        switch shading.finchShading {
        case let .color(color): Shading(.resolved(color.resolve(in: environment)))
        case let .palette(shadings): Shading(.palette(shadings.map(resolve)))
        case .foreground: foregroundStyle.map(Self.shading) ?? shading
        case let .style(style): style(environment).map(Self.shading) ?? shading
        default: shading
        }
    }

    private static func shading(_ style: _ShapeStyle_Pack.Style) -> Shading {
        switch style.fill {
        case let .paint(paint): Shading(.paint(paint))
        default: Shading(.resolved(style.color?.multiplyingOpacity(by: style.opacity) ?? .clear))
        }
    }

    private var foregroundStyle: _ShapeStyle_Pack.Style? { _FinchShading.resolve(ForegroundStyle(), in: environment) }

    public func fill(_ path: Path, with shading: Shading, style: FillStyle = FillStyle()) {
        draw(path, with: resolve(shading), style: .fill(style))
    }

    public func stroke(_ path: Path, with shading: Shading, style: StrokeStyle) {
        draw(path, with: resolve(shading), style: .stroke(style))
    }

    public func stroke(_ path: Path, with shading: Shading, lineWidth: CGFloat = 1) {
        stroke(path, with: shading, style: StrokeStyle(lineWidth: lineWidth))
    }

    package func draw(_ path: Path, with shading: ResolvedShading, style: PathDrawingStyle) {
        switch shading {
        case let .color(color), let .backdrop(color): draw(path, with: Shading(.resolved(color)), style: style)
        case .sRGBColor: break
        case let .style(packed): draw(path, with: Self.shading(packed), style: style)
        case let .levels(levels): if let first = levels.first { draw(path, with: first, style: style) }
        }
    }

    /// A resolved paint that CoreGraphics draws, in a path.
    package func _finchDraw(_ path: Path, paint: any _FinchCGPaint, style: PathDrawingStyle, bounds: CGRect?) {
        draw(path, style: style) { cg in paint._finchDraw(in: cg, bounds: bounds ?? path.boundingRect) }
    }

    /// Clips to the path (or its outline) in the context's space, and calls `body`.
    private func draw(_ path: Path, style: PathDrawingStyle, _ body: (CGContext) -> Void) {
        let transform = state.transform
        paint(single: false) { cg in
            cg.saveGState()
            defer { cg.restoreGState() }
            cg.concatenate(transform)
            guard !path.isEmpty else { return }
            switch style {
            case let .fill(fill):
                cg.setShouldAntialias(fill.isAntialiased)
                cg.addPath(path.cgPath)
                cg.clip(using: fill.isEOFilled ? .evenOdd : .winding)
            case let .stroke(stroke):
                cg.addPath(path.strokedPath(stroke).cgPath)
                cg.clip()
            }
            body(cg)
        }
    }

    private func draw(_ path: Path, with shading: Shading, style: PathDrawingStyle) {
        switch shading.finchShading {
        case let .resolved(color):
            let transform = state.transform
            paint(single: true) { cg in
                cg.saveGState()
                defer { cg.restoreGState() }
                cg.concatenate(transform)
                cg.addPath(path.cgPath)
                switch style {
                case let .fill(fill):
                    cg.setShouldAntialias(fill.isAntialiased)
                    cg.setFillColor(color.cgColor)
                    cg.fillPath(using: fill.isEOFilled ? .evenOdd : .winding)
                case let .stroke(stroke):
                    cg.setStrokeColor(color.cgColor)
                    cg.setLineWidth(stroke.lineWidth)
                    cg.setLineCap(stroke.lineCap)
                    cg.setLineJoin(stroke.lineJoin)
                    cg.setMiterLimit(stroke.miterLimit)
                    cg.setLineDash(phase: stroke.dashPhase, lengths: stroke.dash)
                    cg.strokePath()
                }
            }
        case let .palette(shadings):
            if let first = shadings.first { draw(path, with: first, style: style) }
        case let .paint(paint):
            paint.draw(path: path, style: style, in: self, bounds: nil)
        case let .gradient(gradient, geometry, options):
            let stops = gradient.resolved(in: environment, space: .device)
            draw(path, style: style) { cg in
                _FinchShading.draw(stops, geometry, options, in: cg)
            }
        case let .mesh(mesh):
            _finchDraw(path, paint: mesh.paint(in: environment), style: style, bounds: nil)
        case let .tiled(image, origin, sourceRect, scale):
            let image = resolve(image)
            draw(path, style: style) { cg in
                let size = CGSize(width: image.size.width * sourceRect.width * scale, height: image.size.height * sourceRect.height * scale)
                let area = cg.boundingBoxOfClipPath
                guard size.width > 0.1, size.height > 0.1, !area.isNull, !area.isEmpty,
                      area.width / size.width * area.height / size.height < 100_000 else { return }
                var y = origin.y + ((area.minY - origin.y) / size.height).rounded(.down) * size.height
                while y < area.maxY {
                    var x = origin.x + ((area.minX - origin.x) / size.width).rounded(.down) * size.width
                    while x < area.maxX {
                        cg.saveGState()
                        cg.clip(to: CGRect(origin: CGPoint(x: x, y: y), size: size))
                        let whole = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                        image.image.map { draw($0, in: CGRect(x: x - sourceRect.minX * whole.width, y: y - sourceRect.minY * whole.height,
                                                              width: whole.width, height: whole.height), shading: nil, context: cg) }
                        cg.restoreGState()
                        x += size.width
                    }
                    y += size.height
                }
            }
        case .backdrop, .foreground, .style, .shader, .color:
            // what's behind isn't kept to draw with, and shaders aren't run
            break
        }
    }
}

extension _FinchShading {
    /// A shape style's own style in an environment.
    static func resolve<S: ShapeStyle>(_ style: S, in environment: EnvironmentValues) -> _ShapeStyle_Pack.Style? {
        var shape = _ShapeStyle_Shape(operation: .resolveStyle(name: .foreground, levels: 0 ..< 1), environment: environment)
        style._apply(to: &shape)
        guard case let .pack(pack) = shape.result else { return nil }
        return pack[.foreground, 0]
    }

    /// Fills the context's clip with a gradient.
    static func draw(_ stops: [_FinchGradientPaint.Stop], _ geometry: Geometry, _ options: GraphicsContext.GradientOptions, in cg: CGContext) {
        guard !stops.isEmpty else { return }
        let stops = _FinchGradientPaint.subdivide(stops, in: options.contains(.linearColor) ? .linear : .device)
        let area = cg.boundingBoxOfClipPath
        guard !area.isNull, !area.isEmpty else { return }
        let corners = [CGPoint(x: area.minX, y: area.minY), CGPoint(x: area.maxX, y: area.minY),
                       CGPoint(x: area.minX, y: area.maxY), CGPoint(x: area.maxX, y: area.maxY)]
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let extend: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]

        /// The gradient over a range of its locations, repeated or mirrored to fill it.
        func gradient(from low: CGFloat, to high: CGFloat) -> CGGradient? {
            var colors: [CGColor] = [], locations: [CGFloat] = []
            for run in Int(low) ..< Int(high) {
                let flipped = options.contains(.mirror) && run % 2 != 0
                for stop in flipped ? stops.reversed() : stops {
                    colors.append(stop.color.cgColor)
                    locations.append((CGFloat(run) + (flipped ? 1 - stop.location : stop.location) - low) / (high - low))
                }
            }
            return CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations)
        }
        let repeats = options.contains(.repeat) || options.contains(.mirror)

        switch geometry {
        case let .linear(start, end):
            let d = CGPoint(x: end.x - start.x, y: end.y - start.y), length = d.x * d.x + d.y * d.y
            var low: CGFloat = 0, high: CGFloat = 1
            if repeats, length > 0 {
                let along = corners.map { (($0.x - start.x) * d.x + ($0.y - start.y) * d.y) / length }
                low = max(along.min()!.rounded(.down), -500)
                high = min(max(along.max()!.rounded(.up), low + 1), 500)
            }
            guard low < high, let gradient = gradient(from: low, to: high) else { return }
            cg.drawLinearGradient(gradient, start: CGPoint(x: start.x + d.x * low, y: start.y + d.y * low),
                                  end: CGPoint(x: start.x + d.x * high, y: start.y + d.y * high), options: extend)
        case let .radial(center, startRadius, endRadius):
            let span = endRadius - startRadius
            var low: CGFloat = 0, high: CGFloat = 1
            if repeats, span > 0 {
                low = max((-startRadius / span).rounded(.down), -500)
                let farthest = corners.map { hypot($0.x - center.x, $0.y - center.y) }.max()!
                high = min(max(((farthest - startRadius) / span).rounded(.up), 1), 500)
            }
            guard let gradient = gradient(from: low, to: high) else { return }
            cg.drawRadialGradient(gradient, startCenter: center, startRadius: startRadius + span * low, endCenter: center,
                                  endRadius: startRadius + span * high, options: extend)
        case let .conic(center, angle):
            // (an angular gradient's paint is centered on a unit point: a square around the center)
            let reach = corners.map { hypot($0.x - center.x, $0.y - center.y) }.max()! + 1
            _FinchGradientPaint(kind: .angular(center: .center, start: angle.radians, end: angle.radians + 2 * .pi), stops: stops)
                ._finchDraw(in: cg, bounds: CGRect(x: center.x - reach, y: center.y - reach, width: reach * 2, height: reach * 2))
        }
    }
}

// MARK: - Shadings

@available(OpenSwiftUI_v3_0, *)
extension GraphicsContext.Shading {
    public static var backdrop: GraphicsContext.Shading { .init(.backdrop) }
    public static var foreground: GraphicsContext.Shading { .init(.foreground) }
    public static func palette(_ array: [GraphicsContext.Shading]) -> GraphicsContext.Shading { .init(.palette(array)) }
    public static func color(_ color: Color) -> GraphicsContext.Shading { .init(.color(color)) }

    public static func color(_ colorSpace: Color.RGBColorSpace = .sRGB, red: Double, green: Double, blue: Double,
                             opacity: Double = 1) -> GraphicsContext.Shading {
        .init(.color(Color(colorSpace, red: red, green: green, blue: blue, opacity: opacity)))
    }

    public static func color(_ colorSpace: Color.RGBColorSpace = .sRGB, white: Double, opacity: Double = 1) -> GraphicsContext.Shading {
        .init(.color(Color(colorSpace, white: white, opacity: opacity)))
    }

    @available(OpenSwiftUI_v5_0, *)
    public static func shader(_ shader: Shader, bounds: CGRect = .zero) -> GraphicsContext.Shading { .init(.shader(shader)) }

    @available(OpenSwiftUI_v6_0, *)
    public static func meshGradient(_ mesh: MeshGradient) -> GraphicsContext.Shading { .init(.mesh(mesh)) }

    public static func style<S>(_ style: S) -> GraphicsContext.Shading where S: ShapeStyle {
        .init(.style { _FinchShading.resolve(style, in: $0) })
    }

    public static func linearGradient(_ gradient: Gradient, startPoint: CGPoint, endPoint: CGPoint,
                                      options: GraphicsContext.GradientOptions = GraphicsContext.GradientOptions()) -> GraphicsContext.Shading {
        .init(.gradient(gradient, .linear(startPoint, endPoint), options))
    }

    public static func radialGradient(_ gradient: Gradient, center: CGPoint, startRadius: CGFloat, endRadius: CGFloat,
                                      options: GraphicsContext.GradientOptions = GraphicsContext.GradientOptions()) -> GraphicsContext.Shading {
        .init(.gradient(gradient, .radial(center, startRadius, endRadius), options))
    }

    public static func conicGradient(_ gradient: Gradient, center: CGPoint, angle: Angle = Angle(),
                                     options: GraphicsContext.GradientOptions = GraphicsContext.GradientOptions()) -> GraphicsContext.Shading {
        .init(.gradient(gradient, .conic(center, angle), options))
    }

    public static func tiledImage(_ image: Image, origin: CGPoint = .zero, sourceRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1),
                                  scale: CGFloat = 1) -> GraphicsContext.Shading {
        .init(.tiled(image, origin: origin, sourceRect: sourceRect, scale: scale))
    }
}

// MARK: - Options

@available(OpenSwiftUI_v3_0, *)
extension GraphicsContext {
    @frozen
    public struct ShadowOptions: OptionSet {
        public let rawValue: UInt32
        @inlinable public init(rawValue: UInt32) { self.rawValue = rawValue }
        @inlinable public static var shadowAbove: ShadowOptions { Self(rawValue: 1 << 0) }
        @inlinable public static var shadowOnly: ShadowOptions { Self(rawValue: 1 << 1) }
        @inlinable public static var invertsAlpha: ShadowOptions { Self(rawValue: 1 << 2) }
        @inlinable public static var disablesGroup: ShadowOptions { Self(rawValue: 1 << 3) }
    }

    @frozen
    public struct BlurOptions: OptionSet {
        public let rawValue: UInt32
        @inlinable public init(rawValue: UInt32) { self.rawValue = rawValue }
        @inlinable public static var opaque: BlurOptions { Self(rawValue: 1 << 0) }
        @inlinable public static var dithersResult: BlurOptions { Self(rawValue: 1 << 1) }
    }

    @frozen
    public struct FilterOptions: OptionSet {
        public let rawValue: UInt32
        @inlinable public init(rawValue: UInt32) { self.rawValue = rawValue }
        @inlinable public static var linearColor: FilterOptions { Self(rawValue: 1 << 0) }
    }

    @frozen
    public struct GradientOptions: OptionSet {
        public let rawValue: UInt32
        @inlinable public init(rawValue: UInt32) { self.rawValue = rawValue }
        @inlinable public static var `repeat`: GradientOptions { Self(rawValue: 1 << 0) }
        @inlinable public static var mirror: GradientOptions { Self(rawValue: 1 << 1) }
        @inlinable public static var linearColor: GradientOptions { Self(rawValue: 1 << 2) }
    }
}

// MARK: - Filters

@available(OpenSwiftUI_v3_0, *)
extension GraphicsContext {
    public struct Filter: Sendable {
        enum Kind: @unchecked Sendable {
            case graphics(GraphicsFilter)
            case multiply(Color)
            case threshold(min: Double, max: Double, Color)
            case shadow(Color, radius: CGFloat, offset: CGSize, BlendMode, ShadowOptions)
            case projection(ProjectionTransform)
            case shader
        }

        var kind: Kind

        public static func projectionTransform(_ matrix: ProjectionTransform) -> Filter { Filter(kind: .projection(matrix)) }

        public static func shadow(color: Color = Color(.sRGBLinear, white: 0, opacity: 0.33), radius: CGFloat, x: CGFloat = 0, y: CGFloat = 0,
                                  blendMode: BlendMode = .normal, options: ShadowOptions = ShadowOptions()) -> Filter {
            Filter(kind: .shadow(color, radius: radius, offset: CGSize(width: x, height: y), blendMode, options))
        }

        public static func colorMultiply(_ color: Color) -> Filter { Filter(kind: .multiply(color)) }
        public static func colorMatrix(_ matrix: ColorMatrix) -> Filter {
            Filter(kind: .graphics(.colorMatrix(_ColorMatrix(matrix), premultiplied: false)))
        }
        public static func hueRotation(_ angle: Angle) -> Filter { Filter(kind: .graphics(.hueRotation(angle))) }
        public static func saturation(_ amount: Double) -> Filter { Filter(kind: .graphics(.saturation(amount))) }
        public static func brightness(_ amount: Double) -> Filter { Filter(kind: .graphics(.brightness(amount))) }
        public static func contrast(_ amount: Double) -> Filter { Filter(kind: .graphics(.contrast(amount))) }

        public static func colorInvert(_ amount: Double = 1) -> Filter {
            var m = ColorMatrix()
            m.r1 = 1 - 2 * Float(amount)
            m.g2 = m.r1
            m.b3 = m.r1
            m.r5 = Float(amount)
            m.g5 = m.r5
            m.b5 = m.r5
            return colorMatrix(m)
        }

        public static func grayscale(_ amount: Double) -> Filter { Filter(kind: .graphics(.grayscale(amount))) }
        public static var luminanceToAlpha: Filter { Filter(kind: .graphics(.luminanceToAlpha)) }

        public static func blur(radius: CGFloat, options: BlurOptions = BlurOptions()) -> Filter {
            Filter(kind: .graphics(.blur(BlurStyle(radius: radius, isOpaque: options.contains(.opaque), dither: options.contains(.dithersResult)))))
        }

        public static func alphaThreshold(min: Double, max: Double = 1, color: Color = Color.black) -> Filter {
            Filter(kind: .threshold(min: min, max: max, color))
        }

        @available(OpenSwiftUI_v5_0, *)
        public static func colorShader(_ shader: Shader) -> Filter { Filter(kind: .shader) }

        @available(OpenSwiftUI_v5_0, *)
        public static func distortionShader(_ shader: Shader, maxSampleOffset: CGSize) -> Filter { Filter(kind: .shader) }

        @available(OpenSwiftUI_v5_0, *)
        public static func layerShader(_ shader: Shader, maxSampleOffset: CGSize) -> Filter { Filter(kind: .shader) }

        /// Draws `content` through the filter, in the context's space.
        fileprivate func draw(in cg: CGContext, environment: EnvironmentValues, _ content: (CGContext) -> Void) {
            func through(_ filters: [Any]?) {
                withoutActuallyEscaping(content) { content in FinchCADrawFiltered(cg, filters as NSArray?, nil, 1) { content($0) } }
            }
            func group(_ body: () -> Void) {
                cg.saveGState()
                cg.beginTransparencyLayer(auxiliaryInfo: nil)
                body()
                cg.endTransparencyLayer()
                cg.restoreGState()
            }
            switch kind {
            case let .graphics(filter):
                through([filter].caFilters())
            case let .multiply(color):
                through([GraphicsFilter.colorMultiply(color.resolve(in: environment))].caFilters())
            case let .threshold(min, max, color):
                let filters = [GraphicsFilter.alphaThreshold(.init(color: color.resolve(in: environment), amount: Float(min)))].caFilters()
                (filters?.first as? NSObject)?.setValue(NSNumber(value: max), forKey: "inputMaximumAmount")
                through(filters)
            case let .projection(matrix):
                // (perspective isn't drawn: only what's affine in the matrix)
                cg.saveGState()
                let w = matrix.m33 == 0 ? 1 : matrix.m33
                cg.concatenate(CGAffineTransform(a: matrix.m11 / w, b: matrix.m12 / w, c: matrix.m21 / w, d: matrix.m22 / w,
                                                 tx: matrix.m31 / w, ty: matrix.m32 / w))
                content(cg)
                cg.restoreGState()
            case .shader:
                content(cg)
            case let .shadow(color, radius, offset, blendMode, options):
                let resolved = color.resolve(in: environment)
                /// The content's shape, blurred, moved, and in the shadow's colour.
                func shadow() {
                    var matrix = _ColorMatrix()
                    matrix.m11 = 0; matrix.m22 = 0; matrix.m33 = 0
                    matrix.m15 = resolved.red; matrix.m25 = resolved.green; matrix.m35 = resolved.blue
                    matrix.m44 = options.contains(.invertsAlpha) ? -resolved.opacity : resolved.opacity
                    matrix.m45 = options.contains(.invertsAlpha) ? resolved.opacity : 0
                    let filters: [GraphicsFilter] = [.colorMatrix(matrix, premultiplied: false), .blur(BlurStyle(radius: radius))]
                    cg.saveGState()
                    cg.setBlendMode(CGBlendMode(rawValue: blendMode.rawValue) ?? .normal)
                    cg.beginTransparencyLayer(auxiliaryInfo: nil)
                    cg.translateBy(x: offset.width, y: offset.height)
                    through(filters.caFilters())
                    cg.endTransparencyLayer()
                    cg.restoreGState()
                }
                if options.contains(.shadowOnly) { return shadow() }
                func both() {
                    if !options.contains(.shadowAbove) { shadow() }
                    content(cg)
                    if options.contains(.shadowAbove) { shadow() }
                }
                if options.contains(.disablesGroup) { both() } else { group(both) }
            }
        }
    }

    public mutating func addFilter(_ filter: Filter, options: FilterOptions = FilterOptions()) {
        change { $0.filters.append(.init(filter: filter, transform: $0.transform)) }
    }
}

// MARK: - Images, text and symbols

@available(OpenSwiftUI_v3_0, *)
extension GraphicsContext {
    public struct ResolvedImage {
        var image: GraphicsImage?
        public var size: CGSize { image?.size ?? .zero }
        public let baseline: CGFloat
        public var shading: Shading?
    }

    public func resolve(_ image: Image) -> ResolvedImage {
        let resolved = image.resolve(in: ImageResolutionContext(environment: environment))
        let graphics = resolved.image
        return ResolvedImage(image: graphics, baseline: graphics.size.height - resolved.baselineOffset,
                             shading: graphics.isTemplate ? .foreground : nil)
    }

    /// The image in a rectangle, filled with the shading if it's a template.
    fileprivate func draw(_ image: GraphicsImage, in rect: CGRect, shading: Shading?, context cg: CGContext) {
        guard rect.width != 0, rect.height != 0 else { return }
        if case let .color(color) = image.contents {
            cg.setFillColor(color.cgColor)
            cg.fill(rect)
            return
        }
        guard let picture = image.render(at: rect.size, prefersMask: image.isTemplate) else { return }
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.interpolationQuality = switch image.interpolation {
        case .none: .none
        case .medium: .medium
        case .high: .high
        default: .low
        }
        cg.setShouldAntialias(image.isAntialiased)
        // the unit square, upright, with the image's orientation undone
        cg.translateBy(x: rect.minX, y: rect.minY)
        cg.scaleBy(x: rect.width, y: rect.height)
        let turn: CGAffineTransform = switch image.orientation {
        case .up: .identity
        case .upMirrored: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 1, ty: 0)
        case .down: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 1, ty: 1)
        case .downMirrored: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 1)
        case .left: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 1)
        case .leftMirrored: CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case .right: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1, ty: 0)
        case .rightMirrored: CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: 1, ty: 1)
        }
        cg.concatenate(turn)
        cg.translateBy(x: 0, y: 1)
        cg.scaleBy(x: 1, y: -1)
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard image.isTemplate || shading != nil else {
            cg.draw(picture, in: unit)
            return
        }
        // the picture's shape, filled
        cg.beginTransparencyLayer(auxiliaryInfo: nil)
        cg.draw(picture, in: unit)
        cg.setBlendMode(.sourceIn)
        let resolved = shading.map { resolve($0) } ?? resolve(.foreground)
        var color = image.maskColor ?? .clear
        if case let .resolved(shaded) = resolved.finchShading { color = shaded }
        cg.setFillColor(color.cgColor)
        cg.fill(unit)
        cg.endTransparencyLayer()
    }

    package func draw(_ image: GraphicsImage, in rect: CGRect, style: FillStyle, shading: Shading?) {
        let transform = state.transform
        paint(single: false) { cg in
            cg.saveGState()
            defer { cg.restoreGState() }
            cg.concatenate(transform)
            draw(image, in: rect, shading: shading, context: cg)
        }
    }

    public func draw(_ image: ResolvedImage, in rect: CGRect, style: FillStyle = FillStyle()) {
        guard let graphics = image.image else { return }
        draw(graphics, in: rect, style: style, shading: image.shading)
    }

    public func draw(_ image: ResolvedImage, at point: CGPoint, anchor: UnitPoint = .center) {
        draw(image, in: Self.rect(image.size, at: point, anchor))
    }

    public func draw(_ image: Image, in rect: CGRect, style: FillStyle = FillStyle()) { draw(resolve(image), in: rect, style: style) }
    public func draw(_ image: Image, at point: CGPoint, anchor: UnitPoint = .center) { draw(resolve(image), at: point, anchor: anchor) }

    private static func rect(_ size: CGSize, at point: CGPoint, _ anchor: UnitPoint) -> CGRect {
        CGRect(x: point.x - size.width * anchor.x, y: point.y - size.height * anchor.y, width: size.width, height: size.height)
    }

    public struct ResolvedText {
        var source: Text
        var text: ResolvedStyledText
        /// Fills the text's own foreground (glyphs with a colour of their own keep it).
        public var shading: Shading

        public func measure(in size: CGSize) -> CGSize { text.sizeThatFits(_ProposedSize(width: size.width, height: size.height)) }
        public func firstBaseline(in size: CGSize) -> CGFloat {
            text.explicitAlignment(VerticalAlignment.firstTextBaseline.key, at: size) ?? 0
        }
        public func lastBaseline(in size: CGSize) -> CGFloat {
            text.explicitAlignment(VerticalAlignment.lastTextBaseline.key, at: size) ?? 0
        }
    }

    public func resolve(_ text: Text) -> ResolvedText {
        ResolvedText(source: text, text: Self.styled(text, in: environment), shading: .foreground)
    }

    private static func styled(_ text: Text, in environment: EnvironmentValues) -> ResolvedStyledText {
        .styledText(storage: text.resolveAttributedString(in: environment, options: []), environment: environment, writingMode: nil)
    }

    public func draw(_ text: ResolvedText, in rect: CGRect) {
        let transform = state.transform
        var styled = text.text
        if case .foreground = text.shading.finchShading {} else if case let .resolved(color) = resolve(text.shading).finchShading {
            var environment = environment
            environment.foregroundStyle = AnyShapeStyle(Color(color))
            styled = Self.styled(text.source, in: environment)
        }
        paint(single: false) { cg in
            cg.saveGState()
            cg.concatenate(transform)
            let current = CoreGraphicsContext(cgContext: cg)
            current.push()
            styled.draw(in: rect, with: styled.sizeThatFits(_ProposedSize(width: rect.width, height: rect.height)))
            current.pop()
            cg.restoreGState()
        }
    }

    public func draw(_ text: ResolvedText, at point: CGPoint, anchor: UnitPoint = .center) {
        draw(text, in: Self.rect(text.text.sizeThatFits(.unspecified), at: point, anchor))
    }

    public func draw(_ text: Text, in rect: CGRect) { draw(resolve(text), in: rect) }
    public func draw(_ text: Text, at point: CGPoint, anchor: UnitPoint = .center) { draw(resolve(text), at: point, anchor: anchor) }

    public struct ResolvedSymbol {
        var symbol: _FinchSymbol
        public var size: CGSize { symbol.size }
    }

    public func resolveSymbol<ID>(id: ID) -> ResolvedSymbol? where ID: Hashable {
        state.symbols?(AnyHashable(id)).map { ResolvedSymbol(symbol: $0) }
    }

    public func draw(_ symbol: ResolvedSymbol, in rect: CGRect) {
        guard symbol.size.width > 0, symbol.size.height > 0 else { return }
        let transform = state.transform
        paint(single: false) { cg in
            cg.saveGState()
            defer { cg.restoreGState() }
            cg.concatenate(transform)
            cg.translateBy(x: rect.minX, y: rect.minY)
            cg.scaleBy(x: rect.width / symbol.size.width, y: rect.height / symbol.size.height)
            symbol.symbol.draw(cg)
        }
    }

    public func draw(_ symbol: ResolvedSymbol, at point: CGPoint, anchor: UnitPoint = .center) {
        draw(symbol, in: Self.rect(symbol.size, at: point, anchor))
    }
}

@available(*, unavailable) extension GraphicsContext: Sendable {}
@available(*, unavailable) extension GraphicsContext.ResolvedImage: Sendable {}
@available(*, unavailable) extension GraphicsContext.ResolvedText: Sendable {}
@available(*, unavailable) extension GraphicsContext.ResolvedSymbol: Sendable {}
