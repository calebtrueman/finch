// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Text renderers, drawing groups, symbols' variable-value mode, and rounded rectangular
// shapes, to Apple's interface (GraphicsContext itself: GraphicsContextFinch.swift). A text
// renderer is kept but the text draws as it would without one. A drawing group is the view
// itself (Finch already draws views through CoreGraphics).

public import Foundation
import OpenAttributeGraphShims
public import OpenCoreGraphicsShims

// MARK: - Lines of laid-out text

@available(OpenSwiftUI_v5_0, *)
extension GraphicsContext {
    /// A line of laid-out text (from a text renderer): Finch's text renderers aren't given
    /// layouts yet, so there's nothing to draw.
    public func draw(_ line: Text.Layout.Line, options: Text.Layout.DrawingOptions = .init()) {}
}

// MARK: - Text renderers

@available(OpenSwiftUI_v5_0, *)
public protocol TextRenderer: Animatable {
    func draw(layout: Text.Layout, in ctx: inout GraphicsContext)

    @available(OpenSwiftUI_v6_0, *)
    func sizeThatFits(proposal: ProposedViewSize, text: TextProxy) -> CGSize

    @available(OpenSwiftUI_v6_0, *)
    var displayPadding: EdgeInsets { get }
}

@available(OpenSwiftUI_v5_0, *)
extension TextRenderer {
    @available(OpenSwiftUI_v6_0, *)
    public func sizeThatFits(proposal: ProposedViewSize, text: TextProxy) -> CGSize {
        text.sizeThatFits(proposal)
    }

    @available(OpenSwiftUI_v6_0, *)
    public var displayPadding: EdgeInsets { EdgeInsets() }
}

@available(OpenSwiftUI_v5_0, *)
@frozen
public struct _TextRendererViewModifier<Renderer> where Renderer: TextRenderer {
    @usableFromInline
    var renderer: Renderer

    init(renderer: Renderer) {
        self.renderer = renderer
    }

    public typealias Body = Never
}

/// The text draws as it would without the renderer (Finch doesn't hand renderers layouts yet).
@available(OpenSwiftUI_v5_0, *)
extension _TextRendererViewModifier: ViewModifier, PrimitiveViewModifier {
    nonisolated public static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs,
                                             body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        body(_Graph(), inputs)
    }

    nonisolated public static func _makeViewList(modifier: _GraphValue<Self>, inputs: _ViewListInputs,
                                                 body: @escaping (_Graph, _ViewListInputs) -> _ViewListOutputs) -> _ViewListOutputs {
        body(_Graph(), inputs)
    }
}

@available(OpenSwiftUI_v5_0, *)
extension View {
    nonisolated public func textRenderer<T>(_ renderer: T) -> some View where T: TextRenderer {
        modifier(_TextRendererViewModifier(renderer: renderer))
    }
}

// MARK: - Drawing groups

@available(OpenSwiftUI_v1_0, *)
extension View {
    nonisolated public func drawingGroup(opaque: Bool = false, colorMode: ColorRenderingMode = .nonLinear) -> some View {
        self
    }
}

// MARK: - Symbols' variable values

@available(OpenSwiftUI_v7_0, *)
public struct SymbolVariableValueMode: Equatable, Sendable {
    let isDraw: Bool
    public static let color = SymbolVariableValueMode(isDraw: false)
    public static let draw = SymbolVariableValueMode(isDraw: true)
    public static func == (a: SymbolVariableValueMode, b: SymbolVariableValueMode) -> Bool { a.isDraw == b.isDraw }
}
