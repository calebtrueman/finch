// SPDX-License-Identifier: MIT OR Apache-2.0
//
// ImagePaint: a part of an image, tiled from the shape's top left corner.

public import OpenCoreGraphicsShims

@available(OpenSwiftUI_v1_0, *)
@frozen
public struct ImagePaint: ShapeStyle {
    public var image: Image
    /// The part to repeat, in the image's unit space.
    public var sourceRect: CGRect
    public var scale: CGFloat

    public init(image: Image, sourceRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1), scale: CGFloat = 1) {
        self.image = image
        self.sourceRect = sourceRect
        self.scale = scale
    }

    public func _apply(to shape: inout _ShapeStyle_Shape) {
        guard case let .resolveStyle(name, levels) = shape.operation, levels.lowerBound != levels.upperBound else { return }
        let paint = _FinchImagePaint(paint: self, environment: shape.environment)
        shape.stylePack[name, levels.lowerBound] = .init(.paint(_AnyResolvedPaint(paint)))
    }

    nonisolated public static func _makeView<S>(view: _GraphValue<_ShapeView<S, ImagePaint>>, inputs: _ViewInputs) -> _ViewOutputs where S: Shape {
        _ShapeView<S, Self>._makeView(view: view, inputs: inputs)
    }

    public typealias Resolved = Never
}

@available(OpenSwiftUI_v3_0, *)
extension ShapeStyle where Self == ImagePaint {
    public static func image(_ image: Image, sourceRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1), scale: CGFloat = 1) -> ImagePaint {
        .init(image: image, sourceRect: sourceRect, scale: scale)
    }
}

@available(*, unavailable) extension ImagePaint: Sendable {}

private struct _FinchImagePaint: ResolvedPaint, _FinchCGPaint {
    var paint: ImagePaint
    var environment: EnvironmentValues

    static func == (a: _FinchImagePaint, b: _FinchImagePaint) -> Bool {
        a.paint.image == b.paint.image && a.paint.sourceRect == b.paint.sourceRect && a.paint.scale == b.paint.scale
    }

    static var leafProtobufTag: CodableResolvedPaint.Tag? { nil }
    func encode(to encoder: inout ProtobufEncoder) throws {}
    var isCALayerCompatible: Bool { false }

    func draw(path: Path, style: PathDrawingStyle, in context: GraphicsContext, bounds: CGRect?) {
        context._finchDraw(path, paint: self, style: style, bounds: bounds)
    }

    func _finchDraw(in context: CGContext, bounds: CGRect) {
        let graphics = GraphicsContext(_finchCGContext: context, environment: environment)
        graphics.fill(Path(bounds), with: .tiledImage(paint.image, origin: bounds.origin, sourceRect: paint.sourceRect, scale: paint.scale))
    }
}
