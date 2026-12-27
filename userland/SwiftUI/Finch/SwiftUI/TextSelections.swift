// SPDX-License-Identifier: MIT OR Apache-2.0
//
// TextSelection, to Apple's interface: a place or places in a string.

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
