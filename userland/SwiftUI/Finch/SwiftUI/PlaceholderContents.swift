// SPDX-License-Identifier: MIT OR Apache-2.0
// What Charts needs and SwiftUI has no public way to do from another framework: an app's view with a
// placeholder of the marks' type, and the drawn marks to stand in its place (transitions and
// animators do this inside SwiftUI), and the foreground style of a plot that nobody gave one.
import OpenAttributeGraphShims
@_spi(ForOpenSwiftUIOnly) import SwiftUICore

private struct _FinchPlaceholderContents<Value>: MultiViewModifier, PrimitiveViewModifier {
    var view: AnyView

    private struct Styled: Rule {
        @Attribute var modifier: _FinchPlaceholderContents
        var value: AnyView { modifier.view }
    }

    nonisolated static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs, body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        var inputs = inputs
        inputs.pushModifierBody(PlaceholderContentView<Value>.self, body: body)
        return AnyView.makeDebuggableView(view: _GraphValue(Styled(modifier: modifier.value)), inputs: inputs)
    }
}

/// `view` and `contents` are AnyViews, and so is what is made at `result`.
@_cdecl("_finch_swiftui_fill_placeholder")
public func _finchFillPlaceholder(_ value: UnsafeRawPointer, _ view: UnsafeRawPointer, _ contents: UnsafeRawPointer, _ result: UnsafeMutableRawPointer) {
    func fill<Value>(_: Value.Type) -> AnyView {
        AnyView(contents.load(as: AnyView.self).modifier(_FinchPlaceholderContents<Value>(view: view.load(as: AnyView.self))))
    }
    result.initializeMemory(as: AnyView.self, to: _openExistential(unsafeBitCast(value, to: Any.Type.self), do: fill))
}

/// `view` is an AnyView, and so is what is made at `result`: with the accent color as its foreground
/// style if it isn't given one, or with none at all, as at the top of a window.
@_cdecl("_finch_swiftui_plot_foreground")
public func _finchPlotForeground(_ view: UnsafeRawPointer, _ isPlot: Bool, _ result: UnsafeMutableRawPointer) {
    let view = view.load(as: AnyView.self)
    result.initializeMemory(as: AnyView.self, to: AnyView(view.transformEnvironment(\.self) {
        if isPlot { $0.defaultForegroundStyle = AnyShapeStyle(Color.accentColor) } else { ($0.foregroundStyle, $0.defaultForegroundStyle) = (nil, nil) }
    }))
}
