// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Small modifiers and environment values of SwiftUI's interface: refreshing and renaming,
// find and replace, layout direction, labels' icon column, menus' alternates, writing tools,
// and what only phones, tablets and headsets have, which does nothing on macOS (as Apple's).

public import AppKit
public import Foundation
import OpenAttributeGraphShims
@_spi(ForOpenSwiftUIOnly)
public import SwiftUICore

private struct _FinchSmallOptions {
    var refresh: RefreshAction?
    var rename: RenameAction?
    var writingTools: WritingToolsBehavior?
    var iconWidth: CGFloat?
    var find = FindContext(isPresented: nil, supportsReplace: true)
    var isFindDisabled = false
    var disablesAutocorrection: Bool?
    var headerVisibility = Visibility.automatic
}

private struct _FinchSmallOptionsKey: EnvironmentKey {
    static var defaultValue: _FinchSmallOptions { .init() }
}

extension EnvironmentValues {
    fileprivate var _finchSmall: _FinchSmallOptions {
        get { self[_FinchSmallOptionsKey.self] }
        set { self[_FinchSmallOptionsKey.self] = newValue }
    }
}

// MARK: - Refreshing and renaming

@available(macOS 12.0, *)
public struct RefreshAction: Sendable {
    var action: @Sendable () async -> Void
    public func callAsFunction() async { await action() }
}

@available(macOS 13.0, *)
public struct RenameAction {
    var action: () -> Void
    public func callAsFunction() { action() }
}

@available(*, unavailable) extension RenameAction: Sendable {}

@available(macOS 12.0, *)
extension EnvironmentValues {
    public var refresh: RefreshAction? { _finchSmall.refresh }

    @available(macOS 13.0, *)
    public var rename: RenameAction? {
        _finchSmall.rename ?? RenameAction {
            // the document's own, from its title
            MainActor.assumeIsolated { _ = NSApp?.sendAction(Selector(("renameDocument:")), to: nil, from: nil) }
        }
    }
}

@available(macOS 12.0, *)
extension View {
    /// How the views inside refresh; on macOS nothing asks for it but the views themselves.
    nonisolated public func refreshable(@_inheritActorContext action: @escaping @Sendable () async -> Void) -> some View {
        transformEnvironment(\._finchSmall) { $0.refresh = RefreshAction(action: action) }
    }

    @available(macOS 13.0, *)
    nonisolated public func renameAction(_ isFocused: FocusState<Bool>.Binding) -> some View {
        renameAction { isFocused.wrappedValue = true }
    }

    @available(macOS 13.0, *)
    nonisolated public func renameAction(_ action: @escaping () -> Void) -> some View {
        transformEnvironment(\._finchSmall) { $0.rename = RenameAction(action: action) }
    }
}

// MARK: - Find and replace

@available(macOS 15.0, *)
public struct FindContext: Sendable {
    public var isPresented: Binding<Bool>?
    public var supportsReplace: Bool
}

@available(macOS 15.0, *)
extension EnvironmentValues {
    public var findContext: FindContext? { _finchSmall.isFindDisabled ? nil : _finchSmall.find }
}

/// Shows and hides the find bar of the text view in the content.
private struct _FinchFindBar: NSViewRepresentable {
    var isPresented: Bool

    final class BarView: NSView {
        var isShown = false
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> BarView { BarView() }

    func updateNSView(_ view: BarView, context: Context) {
        guard view.isShown != isPresented else { return }
        view.isShown = isPresented
        let action: NSTextFinder.Action = isPresented ? .showFindInterface : .hideFindInterface
        DispatchQueue.main.async { [weak view] in
            func textView(in view: NSView?) -> NSTextView? {
                if let text = view as? NSTextView { return text }
                for subview in view?.subviews ?? [] { if let text = textView(in: subview) { return text } }
                return nil
            }
            let item = NSMenuItem()
            item.tag = action.rawValue
            textView(in: view?.window?.contentView)?.performTextFinderAction(item)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: BarView, context: Context) -> CGSize? { .zero }
}

@available(macOS 15.0, *)
extension View {
    nonisolated public func findNavigator(isPresented: Binding<Bool>) -> some View {
        background(_FinchFindBar(isPresented: isPresented.wrappedValue))
            .transformEnvironment(\._finchSmall) { $0.find.isPresented = isPresented }
    }

    nonisolated public func findDisabled(_ isDisabled: Bool = true) -> some View {
        transformEnvironment(\._finchSmall) { $0.isFindDisabled = $0.isFindDisabled || isDisabled }
    }

    nonisolated public func replaceDisabled(_ isDisabled: Bool = true) -> some View {
        transformEnvironment(\._finchSmall) { if isDisabled { $0.find.supportsReplace = false } }
    }
}

// MARK: - Layout direction

@available(macOS 14.0, *)
@frozen
public struct _LayoutDirectionBehaviorEffect: ViewModifier {
    public var behavior: LayoutDirectionBehavior

    @inlinable
    public init(behavior: LayoutDirectionBehavior) { self.behavior = behavior }

    nonisolated public static func _makeView(modifier: _GraphValue<_LayoutDirectionBehaviorEffect>, inputs: _ViewInputs,
                                             body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        Child.Value._makeView(modifier: _GraphValue(Child(modifier: modifier.value)), inputs: inputs, body: body)
    }

    private struct Child: Rule, AsyncAttribute {
        @Attribute var modifier: _LayoutDirectionBehaviorEffect

        var value: _FinchMirrored { _FinchMirrored(behavior: modifier.behavior) }
    }

    public typealias Body = Never
}

/// Mirrors its content while the layout direction is the one the behaviour names.
struct _FinchMirrored: ViewModifier {
    var behavior: LayoutDirectionBehavior
    @Environment(\.layoutDirection) private var direction

    func body(content: Content) -> some View {
        content.scaleEffect(x: behavior == .mirrors(in: direction) ? -1 : 1)
    }
}

@available(macOS 14.0, *)
extension View {
    @inlinable
    nonisolated public func layoutDirectionBehavior(_ behavior: LayoutDirectionBehavior) -> some View {
        modifier(_LayoutDirectionBehaviorEffect(behavior: behavior))
    }
}

// MARK: - Labels

@available(macOS 15.0, *)
extension EnvironmentValues {
    public var labelReservedIconWidth: CGFloat? {
        get { _finchSmall.iconWidth }
        set { _finchSmall.iconWidth = newValue }
    }
}

@available(macOS 15.0, *)
extension View {
    nonisolated public func labelReservedIconWidth(_ value: CGFloat) -> some View { environment(\.labelReservedIconWidth, value) }

    nonisolated public func labelIconToTitleSpacing(_ value: CGFloat) -> some View { environment(\.labelIconToTitleSpacing, value) }
}

// MARK: - Menus and pickers

@available(macOS 15.0, *)
public struct PaletteSelectionEffect: Sendable, Equatable {
    enum Kind: Equatable { case automatic, variant(SymbolVariants), custom }
    var kind: Kind

    public static let automatic = PaletteSelectionEffect(kind: .automatic)
    public static func symbolVariant(_ variant: SymbolVariants) -> PaletteSelectionEffect { .init(kind: .variant(variant)) }
    public static let custom = PaletteSelectionEffect(kind: .custom)
}

@available(macOS 13.3, *)
public struct MenuActionDismissBehavior: Equatable {
    enum Kind { case automatic, enabled }
    var kind: Kind

    public static let automatic = MenuActionDismissBehavior(kind: .automatic)
    public static let enabled = MenuActionDismissBehavior(kind: .enabled)
}

@available(*, unavailable) extension MenuActionDismissBehavior: Sendable {}

@usableFromInline
struct TypeSelectEquivalentKey: _ViewTraitKey {
    @inlinable static var defaultValue: Text? { nil }
    @usableFromInline typealias Value = Text?
}

@available(*, unavailable) extension TypeSelectEquivalentKey: Sendable {}

@available(macOS 10.15, *)
extension View {
    /// AppKit's menus close when an item is chosen, whichever behaviour is asked for.
    @available(macOS 13.3, *)
    nonisolated public func menuActionDismissBehavior(_ behavior: MenuActionDismissBehavior) -> some View { self }

    /// Finch's palettes mark the selected item with a check mark, not with an effect.
    @available(macOS 15.0, *)
    nonisolated public func paletteSelectionEffect(_ effect: PaletteSelectionEffect) -> some View { self }

    /// What typing in a list looks for in the row, in place of its text.
    @available(macOS 14.0, *)
    @inlinable
    nonisolated public func typeSelectEquivalent(_ text: Text?) -> some View { _trait(TypeSelectEquivalentKey.self, text) }

    /// The options of a radio group side by side.
    @available(macOS 10.15, *)
    nonisolated public func horizontalRadioGroupLayout() -> some View { environment(\._finchHorizontalRadioGroup, true) }

    @available(macOS 14.0, *)
    nonisolated public func tableColumnHeaders(_ visibility: Visibility) -> some View { environment(\._finchTableHeaders, visibility) }

    /// The content, or the alternate while the modifier keys are down. (Apple's works in
    /// menus only, as AppKit's alternate items; Finch's menus show the content's.)
    @available(macOS 15.0, *)
    nonisolated public func modifierKeyAlternate<V>(_ modifiers: EventModifiers, @ViewBuilder _ alternate: () -> V) -> some View where V: View {
        self
    }
}

private struct _FinchHorizontalRadioGroupKey: EnvironmentKey {
    static var defaultValue: Bool { false }
}

private struct _FinchTableHeadersKey: EnvironmentKey {
    static var defaultValue: Visibility { .automatic }
}

extension EnvironmentValues {
    var _finchHorizontalRadioGroup: Bool {
        get { self[_FinchHorizontalRadioGroupKey.self] }
        set { self[_FinchHorizontalRadioGroupKey.self] = newValue }
    }

    var _finchTableHeaders: Visibility {
        get { self[_FinchTableHeadersKey.self] }
        set { self[_FinchTableHeadersKey.self] = newValue }
    }
}

// MARK: - Text

@available(macOS 15.0, *)
public struct WritingToolsBehavior: Sendable, Hashable {
    enum Value { case automatic, complete, limited, disabled }
    var value: Value

    public static let automatic = WritingToolsBehavior(value: .automatic)
    public static let complete = WritingToolsBehavior(value: .complete)
    public static let limited = WritingToolsBehavior(value: .limited)
    public static let disabled = WritingToolsBehavior(value: .disabled)
}

@available(macOS 15.0, *)
public struct TextInputFormattingControlPlacement: Sendable {
    public struct Set: OptionSet, Sendable {
        public let rawValue: UInt

        public init(rawValue: UInt) { self.rawValue = rawValue }

        public static let accessoryBar = Set(rawValue: 1 << 0)
        public static let contextMenu = Set(rawValue: 1 << 1)
        public static let fontPanel = Set(rawValue: 1 << 3)
        public static let all: Set = [.accessoryBar, .contextMenu, .fontPanel]
        public static let `default`: Set = [.contextMenu]
    }
}

@available(macOS 10.15, *)
extension EnvironmentValues {
    /// How much of the writing tools the views want. Finch has none.
    @available(macOS 15.0, *)
    public var writingToolsBehavior: WritingToolsBehavior? {
        get { _finchSmall.writingTools }
        set { _finchSmall.writingTools = newValue }
    }

    public var disableAutocorrection: Bool? {
        get { _finchSmall.disablesAutocorrection }
        set { _finchSmall.disablesAutocorrection = newValue }
    }
}

@available(macOS 10.15, *)
extension View {
    @available(macOS 15.0, *)
    @MainActor @preconcurrency
    public func writingToolsBehavior(_ behavior: WritingToolsBehavior) -> some View { environment(\.writingToolsBehavior, behavior) }

    @available(macOS 15.0, *)
    @MainActor @preconcurrency
    public func writingToolsAffordanceVisibility(_ visibility: Visibility) -> some View { self }

    /// Finch's text views have no formatting bar to show or hide.
    @available(macOS 15.0, *)
    nonisolated public func textInputFormattingControlVisibility(_ visibility: Visibility,
                                                                 for placement: TextInputFormattingControlPlacement.Set) -> some View { self }

    /// Finch's spoken announcements are queued already.
    @available(macOS 13.0, *)
    nonisolated public func speechAnnouncementsQueued(_ value: Bool = true) -> some View { self }

    nonisolated public func disableAutocorrection(_ disable: Bool?) -> some View { environment(\.disableAutocorrection, disable) }

    @available(macOS 13.0, *)
    nonisolated public func autocorrectionDisabled(_ disable: Bool = true) -> some View { environment(\.disableAutocorrection, disable) }

    /// The store of the content's AppStorage values.
    @available(macOS 11.0, *)
    nonisolated public func defaultAppStorage(_ store: UserDefaults) -> some View { environment(\._finchDefaultStore, store) }
}

private struct _FinchDefaultStoreKey: EnvironmentKey {
    static var defaultValue: UserDefaults { .standard }
}

extension EnvironmentValues {
    var _finchDefaultStore: UserDefaults {
        get { self[_FinchDefaultStoreKey.self] }
        set { self[_FinchDefaultStoreKey.self] = newValue }
    }
}

// MARK: - Not on a Mac

@available(macOS 15.0, *)
public struct HandGestureShortcut: Sendable, Equatable {
    enum Kind { case primaryAction }
    var kind: Kind
    public static let primaryAction = HandGestureShortcut(kind: .primaryAction)
}

@available(macOS 14.0, *)
public struct PencilHoverPose: Hashable {
    public let location: CGPoint
    public let anchor: UnitPoint
    public let zDistance: CGFloat
    public let altitude: Angle
    public let azimuth: Angle
    public let roll: Angle
}

@available(*, unavailable) extension PencilHoverPose: Sendable {}

@available(macOS 14.0, *)
public struct PencilDoubleTapGestureValue: Hashable {
    public let hoverPose: PencilHoverPose?
}

@available(*, unavailable) extension PencilDoubleTapGestureValue: Sendable {}

@available(macOS 14.0, *)
public struct PencilSqueezeGestureValue: Hashable {
    public let hoverPose: PencilHoverPose?
}

@available(*, unavailable) extension PencilSqueezeGestureValue: Sendable {}

@available(macOS 14.0, *)
@frozen
public enum PencilSqueezeGesturePhase: Equatable {
    case active(PencilSqueezeGestureValue)
    case ended(PencilSqueezeGestureValue)
    case failed
}

@available(*, unavailable) extension PencilSqueezeGesturePhase: Sendable {}

@available(macOS 14.0, *)
public struct PencilPreferredAction: Hashable {
    enum Guts { case switchEraser, switchPrevious, showColorPalette, showInkAttributes, showContextualPalette, runSystemShortcut, ignore }
    var guts: Guts

    public static let switchEraser = PencilPreferredAction(guts: .switchEraser)
    public static let switchPrevious = PencilPreferredAction(guts: .switchPrevious)
    public static let showColorPalette = PencilPreferredAction(guts: .showColorPalette)
    public static let showInkAttributes = PencilPreferredAction(guts: .showInkAttributes)
    public static let showContextualPalette = PencilPreferredAction(guts: .showContextualPalette)
    public static let runSystemShortcut = PencilPreferredAction(guts: .runSystemShortcut)
    public static let ignore = PencilPreferredAction(guts: .ignore)
}

@available(*, unavailable) extension PencilPreferredAction: Sendable {}

@available(macOS 14.0, *)
extension EnvironmentValues {
    public var preferredPencilDoubleTapAction: PencilPreferredAction { .switchEraser }
    public var preferredPencilSqueezeAction: PencilPreferredAction { .showContextualPalette }
}

@available(macOS 13.0, *)
extension View {
    /// Double pinches on a watch.
    @available(macOS 15.0, *)
    nonisolated public func handGestureShortcut(_ shortcut: HandGestureShortcut, isEnabled: Bool = true) -> some View { self }

    /// A Mac has no pencil to tap or squeeze.
    nonisolated public func onPencilDoubleTap(perform action: @escaping (_ value: PencilDoubleTapGestureValue) -> Void) -> some View { self }

    nonisolated public func onPencilSqueeze(perform action: @escaping (_ phase: PencilSqueezeGesturePhase) -> Void) -> some View { self }

    /// Icons for Assistive Access, a phone's and a tablet's mode.
    @available(macOS 15.0, *)
    nonisolated public func assistiveAccessNavigationIcon(_ icon: Image) -> some View { self }

    @available(macOS 15.0, *)
    nonisolated public func assistiveAccessNavigationIcon(systemImage: String) -> some View { self }

    /// Marks what a widget redraws while an intent runs; widgets aren't drawn from views here.
    nonisolated public func invalidatableContent(_ invalidatable: Bool = true) -> some View { self }

    /// For the app's own activity tracking: Finch keeps none.
    @available(macOS 13.0, *)
    nonisolated public func interactionActivityTrackingTag(_ tag: String) -> some View { self }
}
