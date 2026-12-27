// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Traits of rows and sections that apps' inlined code sets by name: whether a row can be
// selected, a section's letter in an index, and a touch bar item's place.

public import SwiftUICore

@available(macOS 14.0, *)
@usableFromInline
struct IsSelectionEnabledTraitKey: _ViewTraitKey {
    @usableFromInline static let defaultValue = true
    @usableFromInline typealias Value = Bool
}

@available(*, unavailable) extension IsSelectionEnabledTraitKey: Sendable {}

extension View {
    @available(macOS 14.0, *)
    @inlinable
    nonisolated public func selectionDisabled(_ isDisabled: Bool = true) -> some View {
        _trait(IsSelectionEnabledTraitKey.self, !isDisabled)
    }
}

@available(macOS 15.0, *)
@usableFromInline
enum SectionIndexLabel {
    case text(Text)
    case image(Image)
}

@available(*, unavailable) extension SectionIndexLabel: Sendable {}

@available(macOS 15.0, *)
@usableFromInline
struct SectionIndexLabelKey: _ViewTraitKey {
    @usableFromInline static var defaultValue: SectionIndexLabel? { nil }
    @usableFromInline typealias Value = SectionIndexLabel?
}

@available(*, unavailable) extension SectionIndexLabelKey: Sendable {}

/// (A list on macOS shows no index: the label is kept with the section.)
@available(macOS 26.0, *)
extension View {
    @inlinable
    nonisolated public func sectionIndexLabel(_ label: Text?) -> some View {
        _trait(SectionIndexLabelKey.self, label.map { .text($0) })
    }

    @inlinable
    nonisolated public func sectionIndexLabel<S>(_ label: S?) -> some View where S: StringProtocol {
        _trait(SectionIndexLabelKey.self, label.map { .text(Text($0)) })
    }
}
