// SPDX-License-Identifier: MIT OR Apache-2.0
// A placeholder in a view that an app made, and what stands in its place; what a plot's foreground is.
import SwiftUI

struct UncheckedView<Content: View>: @unchecked Sendable { let view: Content }

enum Placeholder {
    private typealias Fill = @convention(c) (UnsafeRawPointer, UnsafeRawPointer, UnsafeRawPointer, UnsafeMutableRawPointer) -> Void

    /// SwiftUI has no public call for this: Finch's has one for Charts (Finch/SwiftUI/PlaceholderContents.swift).
    private static let fill = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_finch_swiftui_fill_placeholder").map { unsafeBitCast($0, to: Fill.self) }

    /// The view with `contents` for every PlaceholderContentView<Value> in it.
    @MainActor static func fill(_ value: Any.Type, in view: AnyView, with contents: AnyView) -> AnyView {
        guard let fill else { return contents }
        return withUnsafePointer(to: view) { view in
            withUnsafePointer(to: contents) { contents in
                withUnsafeTemporaryAllocation(of: AnyView.self, capacity: 1) { result in
                    fill(unsafeBitCast(value, to: UnsafeRawPointer.self), view, contents, result.baseAddress!)
                    return result.baseAddress!.move()
                }
            }
        }
    }
}

/// Marks without a style have the chart's foreground style, which is the accent color if nobody gave
/// one. Annotations have neither.
struct PlotForeground: ViewModifier {
    private typealias Change = @convention(c) (UnsafeRawPointer, Bool, UnsafeMutableRawPointer) -> Void
    private static let change = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_finch_swiftui_plot_foreground").map { unsafeBitCast($0, to: Change.self) }

    static let style = change == nil ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.foreground)

    var isPlot: Bool

    func body(content: Content) -> some View {
        guard let change = Self.change else { return AnyView(content) }
        return withUnsafePointer(to: AnyView(content)) { view in
            withUnsafeTemporaryAllocation(of: AnyView.self, capacity: 1) { result in
                change(view, isPlot, result.baseAddress!)
                return result.baseAddress!.move()
            }
        }
    }
}
