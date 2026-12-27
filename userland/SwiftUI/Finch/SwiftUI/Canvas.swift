// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Canvas, to Apple's interface: an AppKit view whose drawing runs the canvas's renderer in
// the view's CoreGraphics context (flipped to SwiftUI's top-left origin), through a
// GraphicsContext over that context (Finch/SwiftUICore/GraphicsContextFinch.swift). A symbol
// is the symbols' view with that tag, in a hosting view of its own, drawn when it's asked for.

public import AppKit
import OpenAttributeGraphShims
@_spi(ForOpenSwiftUIOnly)
import SwiftUICore

@available(OpenSwiftUI_v3_0, *)
public struct Canvas<Symbols> where Symbols: View {
    public var symbols: Symbols
    public var renderer: (inout GraphicsContext, CGSize) -> Void
    public var isOpaque: Bool
    public var colorMode: ColorRenderingMode
    public var rendersAsynchronously: Bool

    public init(opaque: Bool = false, colorMode: ColorRenderingMode = .nonLinear, rendersAsynchronously: Bool = false,
                renderer: @escaping (inout GraphicsContext, CGSize) -> Void, @ViewBuilder symbols: () -> Symbols) {
        self.symbols = symbols()
        self.renderer = renderer
        isOpaque = opaque
        self.colorMode = colorMode
        self.rendersAsynchronously = rendersAsynchronously
    }

    nonisolated public static func _makeView(view: _GraphValue<Canvas<Symbols>>, inputs: _ViewInputs) -> _ViewOutputs {
        _FinchCanvasView._makeView(view: _GraphValue(Child(canvas: view.value)), inputs: inputs)
    }

    public typealias Body = Never

    private struct Child: Rule {
        @Attribute var canvas: Canvas<Symbols>
        var value: _FinchCanvasView {
            let canvas = canvas
            let symbols = canvas.symbols
            return _FinchCanvasView(isOpaque: canvas.isOpaque, renderer: canvas.renderer,
                                    symbols: Symbols.self == EmptyView.self ? nil : { AnyView(_FinchCanvasSymbol(symbols: symbols, id: $0)) })
        }
    }
}

@available(OpenSwiftUI_v3_0, *)
extension Canvas: View, UnaryView, PrimitiveView {}

@available(OpenSwiftUI_v3_0, *)
extension Canvas where Symbols == EmptyView {
    public init(opaque: Bool = false, colorMode: ColorRenderingMode = .nonLinear, rendersAsynchronously: Bool = false,
                renderer: @escaping (inout GraphicsContext, CGSize) -> Void) {
        self.init(opaque: opaque, colorMode: colorMode, rendersAsynchronously: rendersAsynchronously, renderer: renderer) { EmptyView() }
    }
}

@available(*, unavailable) extension Canvas: Sendable {}

/// The canvas's drawing: an AppKit view whose draw(_:) runs the renderer in the view's
/// CoreGraphics context, flipped to SwiftUI's top-left origin.
struct _FinchCanvasView: View {
    var isOpaque: Bool
    var renderer: (inout GraphicsContext, CGSize) -> Void
    var symbols: ((AnyHashable) -> AnyView)?
    @Environment(\.self) private var environment

    var body: some View {
        _FinchCanvasRepresentable(isOpaque: isOpaque, renderer: renderer, symbols: symbols, environment: environment)
    }
}

/// The one of a canvas's symbols with a tag (and an empty view when none has it).
struct _FinchCanvasSymbol<Symbols: View>: View {
    var symbols: Symbols
    var id: AnyHashable

    var body: some View {
        _VariadicView.Tree(Root(id: id)) { symbols }
    }

    struct Root: _VariadicView.UnaryViewRoot {
        var id: AnyHashable
        func body(children: _VariadicView.Children) -> some View {
            if let child = children.first(where: { _finchTag($0, is: id) }) { child }
        }
    }
}

struct _FinchCanvasRepresentable: NSViewRepresentable {
    var isOpaque: Bool
    var renderer: (inout GraphicsContext, CGSize) -> Void
    var symbols: ((AnyHashable) -> AnyView)?
    var environment: EnvironmentValues

    func makeNSView(context: Context) -> _FinchCanvasNSView { _FinchCanvasNSView() }

    func updateNSView(_ view: _FinchCanvasNSView, context: Context) {
        view.renderer = renderer
        view.symbols = symbols
        view.environment = environment
        view.drawsOpaque = isOpaque
        view.needsDisplay = true
    }
}

final class _FinchCanvasNSView: NSView {
    var renderer: ((inout GraphicsContext, CGSize) -> Void)?
    var symbols: ((AnyHashable) -> AnyView)?
    var environment = EnvironmentValues()
    var drawsOpaque = false

    override var isFlipped: Bool { true }
    override var isOpaque: Bool {
        get { drawsOpaque }
        set { drawsOpaque = newValue }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let renderer, let cg = NSGraphicsContext.current?.cgContext else { return }
        cg.saveGState()
        defer { cg.restoreGState() }
        var context = GraphicsContext(_finchCGContext: cg, environment: environment, symbols: symbol)
        renderer(&context, bounds.size)
    }

    private func symbol(_ id: AnyHashable) -> _FinchSymbol? {
        guard let view = symbols?(id) else { return nil }
        let environment = environment
        let host = NSHostingView(rootView: view.environment(\.self, environment))
        let size = host.fittingSize
        guard size.width > 0, size.height > 0 else { return nil }
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        return _FinchSymbol(size: size) { cg in
            host.displayIgnoringOpacity(host.bounds, in: NSGraphicsContext(cgContext: cg, flipped: true))
        }
    }
}

/// Whether a view was given a tag with this value (of the value's own type).
func _finchTag(_ child: _VariadicView.Children.Element, is id: AnyHashable) -> Bool {
    guard let value = id.base as? any Hashable else { return false }
    return _finchTag(child, matching: value)
}

private func _finchTag<ID: Hashable>(_ child: _VariadicView.Children.Element, matching id: ID) -> Bool {
    if case let .tagged(tag) = child[TagValueTraitKey<ID>.self] { return tag == id }
    return false
}
