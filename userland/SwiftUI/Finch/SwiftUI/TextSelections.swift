// SPDX-License-Identifier: MIT OR Apache-2.0
//
// TextSelection, to Apple's interface: a place or places in a string.

import AppKit
public import SwiftUICore

@available(macOS 15.0, *)
public enum TextSelectionAffinity: Equatable, Hashable {
    case automatic
    case upstream
    case downstream
}

@available(*, unavailable) extension TextSelectionAffinity: Sendable {}

@available(macOS 15.0, *)
public struct TextSelection: Equatable, Hashable {
    public enum Indices: Equatable, Hashable {
        case selection(Range<String.Index>)
        case multiSelection(RangeSet<String.Index>)

        public func hash(into hasher: inout Hasher) {
            switch self {
            case let .selection(range): hasher.combine(range)
            case let .multiSelection(ranges): for range in ranges.ranges { hasher.combine(range) }
            }
        }
    }

    public var indices: TextSelection.Indices
    var _affinity = TextSelectionAffinity.automatic
    public var affinity: TextSelectionAffinity { _affinity }

    public init(range: Range<String.Index>) { indices = .selection(range) }

    public init(ranges: RangeSet<String.Index>) { indices = .multiSelection(ranges) }

    public init(insertionPoint: String.Index) { indices = .selection(insertionPoint ..< insertionPoint) }

    /// Whether the selection is only a place to type at.
    public var isInsertion: Bool {
        switch indices {
        case let .selection(range): range.isEmpty
        case .multiSelection: false
        }
    }
}

@available(*, unavailable) extension TextSelection: Sendable {}
@available(*, unavailable) extension TextSelection.Indices: Sendable {}

/// Text selections as a text view has them.
@available(macOS 15.0, *)
enum _FinchTextSelection {
    static func ranges(of selection: TextSelection, in text: String) -> [NSRange] {
        let ranges = switch selection.indices {
        case let .selection(range): [range]
        case let .multiSelection(set): Array(set.ranges)
        }
        // an index past the end of a text that has since got shorter
        return ranges.filter { $0.upperBound <= text.endIndex }.map { NSRange($0, in: text) }
    }

    @MainActor
    static func apply(_ selection: TextSelection?, to view: NSTextView) {
        guard let selection else { return }
        let ranges = ranges(of: selection, in: view.string)
        guard !ranges.isEmpty, ranges != view.selectedRanges.map(\.rangeValue) else { return }
        view.setSelectedRanges(ranges.map { NSValue(range: $0) }, affinity: .downstream, stillSelecting: false)
    }

    @MainActor
    static func report(_ view: NSTextView, to binding: Binding<TextSelection?>?) {
        guard let binding else { return }
        let text = view.string, ranges = view.selectedRanges.compactMap { Range($0.rangeValue, in: text) }
        guard let first = ranges.first else { return }
        let selection = ranges.count > 1 ? TextSelection(ranges: RangeSet(ranges)) : TextSelection(range: first)
        if binding.wrappedValue != selection { binding.wrappedValue = selection }
    }
}

private struct _FinchTextSelectionAffinityKey: EnvironmentKey {
    static var defaultValue: TextSelectionAffinity { .automatic }
}

@available(macOS 15.0, *)
extension EnvironmentValues {
    public var textSelectionAffinity: TextSelectionAffinity {
        get { self[_FinchTextSelectionAffinityKey.self] }
        set { self[_FinchTextSelectionAffinityKey.self] = newValue }
    }
}

@available(macOS 15.0, *)
extension View {
    nonisolated public func textSelectionAffinity(_ affinity: TextSelectionAffinity) -> some View {
        environment(\.textSelectionAffinity, affinity)
    }
}
