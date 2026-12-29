// SPDX-License-Identifier: MIT OR Apache-2.0
//
// What a view has for the Touch Bar, to Apple's interface. The Macs that Finch runs on have none,
// and there, as on macOS, a view with a touch bar is the view as it is without: nothing asks for the
// bar's content, so it is never made.

@_spi(ForOpenSwiftUIOnly) import SwiftUICore

/// A container for a view that you can show in the Touch Bar.
@available(OpenSwiftUI_v1_0, *)
public struct TouchBar<Content> where Content: View {
    var id: String?
    var content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public init(id: String, @ViewBuilder content: () -> Content) {
        self.id = id
        self.content = content()
    }
}

@available(*, unavailable)
extension TouchBar: Sendable {}

/// Whether an item is always in a customized bar, there at first, or only offered.
@available(OpenSwiftUI_v1_0, *)
public enum TouchBarItemPresence: Sendable {
    case required(String)
    case `default`(String)
    case optional(String)
}

@available(OpenSwiftUI_v1_0, *)
public struct _TouchBarModifier<Content>: ViewModifier, MultiViewModifier, PrimitiveViewModifier where Content: View {
    var touchBar: TouchBar<Content>

    nonisolated public static func _makeView(
        modifier: _GraphValue<_TouchBarModifier<Content>>, inputs: _ViewInputs, body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs
    ) -> _ViewOutputs {
        body(_Graph(), inputs)
    }

    public typealias Body = Never
}

@available(*, unavailable)
extension _TouchBarModifier: Sendable {}

@available(OpenSwiftUI_v1_0, *)
extension View {
    /// Sets the content that the Touch Bar displays.
    nonisolated public func touchBar<Content>(_ touchBar: TouchBar<Content>) -> some View where Content: View {
        modifier(_TouchBarModifier(touchBar: touchBar))
    }

    /// Sets the Touch Bar content to be shown in the Touch Bar when applicable.
    nonisolated public func touchBar<Content>(@ViewBuilder content: () -> Content) -> some View where Content: View {
        touchBar(TouchBar(content: content))
    }
}

// MARK: - What an item of a bar says of itself

@available(OpenSwiftUI_v1_0, *)
@usableFromInline
struct TouchBarItemPresenceTraitKey: _ViewTraitKey {
    @inlinable static var defaultValue: TouchBarItemPresence? { nil }
    @usableFromInline typealias Value = TouchBarItemPresence?
}

@available(*, unavailable)
extension TouchBarItemPresenceTraitKey: Sendable {}

@available(OpenSwiftUI_v1_0, *)
@usableFromInline
struct TouchBarItemPrincipalTraitKey: _ViewTraitKey {
    @inlinable static var defaultValue: Bool { false }
    @usableFromInline typealias Value = Bool
}

@available(*, unavailable)
extension TouchBarItemPrincipalTraitKey: Sendable {}

@available(OpenSwiftUI_v1_0, *)
@usableFromInline
struct TouchBarCustomizationLabelTraitKey: _ViewTraitKey {
    @inlinable static var defaultValue: Text { Text("") }
    @usableFromInline typealias Value = Text
}

@available(*, unavailable)
extension TouchBarCustomizationLabelTraitKey: Sendable {}

@available(OpenSwiftUI_v1_0, *)
extension View {
    /// Sets the behavior of the user-customized view.
    @inlinable nonisolated public func touchBarItemPresence(_ presence: TouchBarItemPresence) -> some View {
        _trait(TouchBarItemPresenceTraitKey.self, presence)
    }

    /// Sets principal views that have special significance to this Touch Bar.
    @inlinable nonisolated public func touchBarItemPrincipal(_ principal: Bool = true) -> some View {
        _trait(TouchBarItemPrincipalTraitKey.self, principal)
    }

    /// Sets a user-visible string that identifies the view's functionality.
    @inlinable nonisolated public func touchBarCustomizationLabel(_ label: Text) -> some View {
        _trait(TouchBarCustomizationLabelTraitKey.self, label)
    }
}
