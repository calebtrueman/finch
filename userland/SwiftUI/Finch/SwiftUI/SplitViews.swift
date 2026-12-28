// SPDX-License-Identifier: MIT OR Apache-2.0
//
// HSplitView and VSplitView, to Apple's interface: views beside each other with a divider
// between each two, that share the space as a stack's do until a divider is dragged.

import AppKit
import OpenAttributeGraphShims
@_spi(ForOpenSwiftUIOnly)
import SwiftUICore

@available(macOS 10.15, *)
public struct HSplitView<Content> where Content: View {
    var content: Content

    public init(@ViewBuilder content: () -> Content) { self.content = content() }
}

@available(macOS 10.15, *)
extension HSplitView: View, UnaryView, PrimitiveView {
    public typealias Body = Never

    nonisolated public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        Child.Value._makeView(view: _GraphValue(Child(view: view.value)), inputs: inputs)
    }

    private struct Child: Rule {
        @Attribute var view: HSplitView
        var value: _FinchSplitPanes<Content> { _FinchSplitPanes(axis: .horizontal, content: view.content) }
    }
}

@available(*, unavailable) extension HSplitView: Sendable {}

@available(macOS 10.15, *)
public struct VSplitView<Content> where Content: View {
    var content: Content

    public init(@ViewBuilder content: () -> Content) { self.content = content() }
}

@available(macOS 10.15, *)
extension VSplitView: View, UnaryView, PrimitiveView {
    public typealias Body = Never

    nonisolated public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        Child.Value._makeView(view: _GraphValue(Child(view: view.value)), inputs: inputs)
    }

    private struct Child: Rule {
        @Attribute var view: VSplitView
        var value: _FinchSplitPanes<Content> { _FinchSplitPanes(axis: .vertical, content: view.content) }
    }
}

@available(*, unavailable) extension VSplitView: Sendable {}

/// The panes, each followed by its divider but the last.
struct _FinchSplitPanes<Content: View>: View {
    var axis: Axis
    var content: Content
    /// The panes' lengths once a divider was dragged.
    @State private var lengths: [CGFloat]?
    @State private var measured = _FinchPaneLengths()

    var body: some View {
        Group(subviews: content) { panes in
            _FinchSplitLayout(axis: axis, lengths: lengths, measured: measured) {
                ForEach(panes.indices, id: \._finchPlace) { index in
                    // as shown: the layout is also asked about sizes the window doesn't have
                    panes[index].onGeometryChange(for: CGFloat.self, of: { axis == .horizontal ? $0.size.width : $0.size.height }) {
                        measured.now[index] = $0
                    }
                    if index < panes.count - 1 {
                        _FinchDivider(axis: axis) { drag(divider: index, by: $0) } began: { measured.start = panes.indices.map { measured.now[$0] ?? 0 } }
                    }
                }
            }
        }
    }

    /// Gives one side of the divider what the other loses, within what each can be.
    private func drag(divider: Int, by distance: CGFloat) {
        var new = measured.start
        guard divider + 1 < new.count, divider + 1 < measured.limits.count else { return }
        let before = measured.limits[divider], after = measured.limits[divider + 1]
        let low = max(before.lowerBound - new[divider], new[divider + 1] - after.upperBound)
        let high = min(before.upperBound - new[divider], new[divider + 1] - after.lowerBound)
        guard low <= high else { return }
        let moved = min(max(distance, low), high)
        new[divider] += moved
        new[divider + 1] -= moved
        lengths = new
    }
}

private final class _FinchPaneLengths {
    var now: [Int: CGFloat] = [:]
    var start: [CGFloat] = []
    var limits: [ClosedRange<CGFloat>] = []
}

private struct _FinchDivider: View {
    var axis: Axis
    var moved: (CGFloat) -> Void
    var began: () -> Void
    @State private var isDragging = false

    init(axis: Axis, moved: @escaping (CGFloat) -> Void, began: @escaping () -> Void) {
        self.axis = axis
        self.moved = moved
        self.began = began
    }

    var body: some View {
        Color(nsColor: .separatorColor)
            .overlay {
                // easier to take than the line is wide
                Color.clear
                    .frame(width: axis == .horizontal ? 7 : nil, height: axis == .vertical ? 7 : nil)
                    .contentShape(Rectangle())
                    .pointerStyle(axis == .horizontal ? .columnResize : .rowResize)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global).onChanged { value in
                        if !isDragging { began() }
                        isDragging = true
                        moved(axis == .horizontal ? value.translation.width : value.translation.height)
                    }.onEnded { _ in isDragging = false })
            }
            .zIndex(1)
    }
}

private struct _FinchSplitLayout: Layout {
    var axis: Axis
    var lengths: [CGFloat]?
    var measured: _FinchPaneLengths

    static let thickness: CGFloat = 1

    private func length(_ size: CGSize) -> CGFloat { axis == .horizontal ? size.width : size.height }
    private func proposal(_ length: CGFloat?, across: CGFloat?) -> ProposedViewSize {
        axis == .horizontal ? ProposedViewSize(width: length, height: across) : ProposedViewSize(width: across, height: length)
    }

    /// All the space there is; nothing of its own, as Apple's.
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let panes = subviews.indices.filter { $0.isMultiple(of: 2) }.map { subviews[$0] }
        guard !panes.isEmpty else { return }
        let across = axis == .horizontal ? bounds.height : bounds.width
        let space = max(0, length(bounds.size) - Self.thickness * CGFloat(panes.count - 1))
        let limits = panes.map { pane in
            let low = length(pane.sizeThatFits(proposal(0, across: across)))
            return low ... max(low, length(pane.sizeThatFits(proposal(.infinity, across: across))))
        }
        var result: [CGFloat]
        if let lengths, lengths.count == panes.count {
            // the last takes the changes of the window's size, as far as it can
            result = zip(lengths, limits).map { min(max($0, $1.lowerBound), $1.upperBound) }
            var rest = space - result.reduce(0, +)
            for index in result.indices.reversed() where rest != 0 {
                let new = min(max(result[index] + rest, limits[index].lowerBound), limits[index].upperBound)
                rest -= new - result[index]
                result[index] = new
            }
        } else {
            result = share(space, limits)
        }
        measured.limits = limits
        var place = axis == .horizontal ? bounds.minX : bounds.minY
        for index in subviews.indices {
            let isPane = index.isMultiple(of: 2)
            let size = isPane ? result[index / 2] : Self.thickness
            let point = axis == .horizontal ? CGPoint(x: place, y: bounds.minY) : CGPoint(x: bounds.minX, y: place)
            subviews[index].place(at: point, proposal: proposal(size, across: across))
            place += size
        }
    }

    /// Equal shares, the least flexible panes first, as a stack's.
    private func share(_ space: CGFloat, _ limits: [ClosedRange<CGFloat>]) -> [CGFloat] {
        var result = [CGFloat](repeating: 0, count: limits.count), rest = space, left = limits.count
        for index in limits.indices.sorted(by: { limits[$0].upperBound - limits[$0].lowerBound < limits[$1].upperBound - limits[$1].lowerBound }) {
            result[index] = min(max((rest / CGFloat(left)).rounded(), limits[index].lowerBound), limits[index].upperBound)
            rest = max(0, rest - result[index])
            left -= 1
        }
        return result
    }
}
