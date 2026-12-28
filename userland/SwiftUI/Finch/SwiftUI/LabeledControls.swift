// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Where the labels of labelled content and controls go: beside the control, their first lines
// level; in a form of columns at the end of the labels' column; and across from the control in a
// grouped form's rows and a list's.

import AppKit
@_spi(ForOpenSwiftUIOnly)
import SwiftUICore

/// What a labelled control is a row of. (`groupedValue`: what is beside a label in a grouped form,
/// where fields have no bezel.)
enum _FinchLabelLook {
    case none, columns, grouped, groupedValue, list
}

private struct _FinchLabelLookKey: EnvironmentKey {
    static var defaultValue: _FinchLabelLook { .none }
}

extension EnvironmentValues {
    var _finchLabelLook: _FinchLabelLook {
        get { self[_FinchLabelLookKey.self] }
        set { self[_FinchLabelLookKey.self] = newValue }
    }
}

struct _FinchLabeled<Label: View, Content: View>: View {
    var label: Label
    var content: Content
    @Environment(\.labelsVisibility) private var visibility
    @Environment(\._finchLabelLook) private var look

    init(_ label: Label, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        // (what is in the row is not a row itself)
        let content = HStack(spacing: look == .columns ? 0 : look == .grouped ? 10 : nil) { self.content }
            .environment(\._finchLabelLook, look == .grouped || look == .groupedValue ? .groupedValue : .none)
        if visibility == .hidden {
            content
        } else {
            HStack(alignment: look == .none ? .center : .firstTextBaseline, spacing: 8) {
                // (what is left is the content's)
                _FinchLabelTexts(label: label, look: look).environment(\._finchLabelLook, .none)
                    .layoutPriority(1)
                    .alignmentGuide(._finchFormContent) { $0.width + 8 }
                if look == .grouped || look == .list { Spacer(minLength: 0) }
                content
            }
            // (a grouped form is so wide by itself, for a settings window)
            .frame(idealWidth: look == .grouped ? 430 : nil, maxWidth: look == .grouped ? .infinity : nil)
        }
    }
}

/// A label of one view or several: a title with smaller texts under it; in a form of columns, all in
/// its line.
struct _FinchLabelTexts<Label: View>: View {
    var label: Label
    var look = _FinchLabelLook.none

    var body: some View {
        Group(subviews: label) { views in
            if views.count < 2 {
                views
            } else if look == .columns {
                HStack(alignment: .firstTextBaseline, spacing: 0) { views }
            } else {
                VStack(alignment: .leading, spacing: look == .none ? nil : 2) {
                    ForEach(views.indices, id: \._finchPlace) { index in
                        switch index {
                        // (the control is level with the title)
                        case 0: views[0].alignmentGuide(.firstTextBaseline) { $0[.firstTextBaseline] }
                        case 1: views[1].font(.subheadline).foregroundStyle(.secondary)
                        default: views[index].font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

extension View {
    /// For a control without text: a label beside it is level with its middle.
    func _finchLevelWithText() -> some View {
        alignmentGuide(.firstTextBaseline) { $0.height / 2 + 5 }
    }
}

extension HorizontalAlignment {
    private enum FormContent: AlignmentID {
        static func defaultValue(in dimensions: ViewDimensions) -> CGFloat { dimensions[.leading] }
    }

    /// Where a labelled control begins, after its label.
    static let _finchFormContent = HorizontalAlignment(FormContent.self)
}

/// A form's rows, one under another as in a VStack: labels end where their column does, and
/// controls, and rows without a label, begin after it and may take the width that is left.
struct _FinchFormColumns: Layout {
    private func rows(_ proposal: ProposedViewSize, _ subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        let labels = subviews.map { max(0, $0.dimensions(in: ProposedViewSize(width: proposal.width, height: nil))[explicit: ._finchFormContent] ?? 0) }
        let column = labels.max() ?? 0
        let gaps = subviews.indices.map { $0 == 0 ? 0 : subviews[$0 - 1].spacing.distance(to: subviews[$0].spacing, along: .vertical) }
        func size(_ row: Int, _ height: CGFloat?) -> CGSize {
            subviews[row].sizeThatFits(ProposedViewSize(width: proposal.width.map { max(0, $0 - column + labels[row]) }, height: height))
        }
        var sizes = [CGSize](repeating: .zero, count: subviews.count)
        if let height = proposal.height {
            // the height is shared out to the rows, those that can change theirs least first
            let limits = subviews.indices.map { (low: size($0, 0).height, high: size($0, .infinity).height) }
            var left = height - gaps.reduce(0, +)
            let order = subviews.indices.sorted { a, b in
                let (first, second) = (subviews[a].priority, subviews[b].priority)
                return first == second ? limits[a].high - limits[a].low < limits[b].high - limits[b].low : first > second
            }
            for (place, row) in order.enumerated() {
                let rest = order[(place + 1)...]
                let peers = rest.filter { subviews[$0].priority == subviews[row].priority }.count
                let kept = rest.filter { subviews[$0].priority < subviews[row].priority }.reduce(0) { $0 + limits[$1].low }
                sizes[row] = size(row, max(0, (left - kept) / CGFloat(peers + 1)))
                left -= sizes[row].height
            }
        } else {
            for row in subviews.indices { sizes[row] = size(row, nil) }
        }
        var frames: [CGRect] = [], total = CGSize.zero
        for row in subviews.indices {
            let frame = CGRect(origin: CGPoint(x: column - labels[row], y: total.height + gaps[row]), size: sizes[row])
            frames.append(frame)
            total = CGSize(width: max(total.width, frame.maxX), height: frame.maxY)
        }
        return (frames, total)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        rows(proposal, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let proposal = ProposedViewSize(width: bounds.width, height: proposal.height == nil ? nil : bounds.height)
        for (view, frame) in zip(subviews, rows(proposal, subviews).frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}
