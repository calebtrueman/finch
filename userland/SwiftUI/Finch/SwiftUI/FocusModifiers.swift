// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Which view gets the keyboard first, arrow keys as commands, and objects as focused values,
// to Apple's interface.

import AppKit
public import Combine
public import Observation
public import SwiftUICore

// MARK: - The default focus

@available(macOS 13.0, *)
extension View {
    /// The view of the state's value gets the keyboard when its window first has it.
    nonisolated public func defaultFocus<V>(_ binding: FocusState<V>.Binding, _ value: V,
                                            priority: DefaultFocusEvaluationPriority = .automatic) -> some View where V: Hashable {
        modifier(DefaultFocusStateModifier(binding: binding, value: value, priority: priority))
            .background(_FinchDefaultFocus { binding.wrappedValue = value })
    }
}

/// Marks where a default focus is, and gives it: native controls have the focus through their
/// focus state.
private struct _FinchDefaultFocus: NSViewRepresentable {
    var action: () -> Void

    init(_ action: @escaping () -> Void) { self.action = action }

    final class Marker: NSView {
        var action: () -> Void = {}
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) { view.action = action }
}

/// The namespaces of focus scopes, and which want the view first.
private struct _FinchPreferredFocus: ViewModifier {
    var prefers: Bool
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        if prefers {
            content.focused($isFocused).background(_FinchDefaultFocus { isFocused = true })
        } else {
            content
        }
    }
}

@available(macOS 12.0, *)
extension View {
    /// The first of its scope's views to get the keyboard.
    nonisolated public func prefersDefaultFocus(_ prefersDefaultFocus: Bool = true, in namespace: Namespace.ID) -> some View {
        modifier(_FinchPreferredFocus(prefers: prefersDefaultFocus))
    }

    /// A part of the window in which a default focus counts. Finch has one for a window: the
    /// first view that prefers it.
    nonisolated public func focusScope(_ namespace: Namespace.ID) -> some View { self }

    /// A part of the window that arrow keys move the focus into as a whole; on macOS that is
    /// for keyboards with full access only, and Finch moves by the Tab key's order.
    @available(macOS 13.0, *)
    nonisolated public func focusSection() -> some View { self }
}

@available(macOS 11.0, *)
public struct ResetFocusAction {
    var action: () -> Void

    /// Gives the keyboard to the scope's default again.
    public func callAsFunction(in namespace: Namespace.ID) { action() }
}

@available(*, unavailable) extension ResetFocusAction: Sendable {}

@available(macOS 11.0, *)
extension EnvironmentValues {
    public var resetFocus: ResetFocusAction {
        ResetFocusAction {
            MainActor.assumeIsolated {
                NSApp.keyWindow?._finchFocusDefault()
            }
        }
    }
}

extension NSView {
    fileprivate var _finchFocusHost: (any FinchFocusHosting)? {
        if let host = self as? any FinchFocusHosting { return host }
        for view in subviews {
            if let host = view._finchFocusHost { return host }
        }
        return nil
    }
}

extension NSWindow {
    /// Gives the keyboard to the content's default, as the window opens with nothing having it.
    func _finchFocusDefaultIfNone() {
        if firstResponder == nil || firstResponder === self { _finchFocusDefault() }
    }

    /// To the first default focus, else the first text field, else the first focusable view.
    func _finchFocusDefault() {
        guard let content = contentView else { return }
        if let marker = content._finchFirst(where: { $0 is _FinchDefaultFocus.Marker }) as? _FinchDefaultFocus.Marker { return marker.action() }
        if let field = content._finchFirst(where: { ($0 as? NSTextField)?.isEditable == true && $0.acceptsFirstResponder }) {
            makeFirstResponder(field)
        } else {
            content._finchFocusHost?.focusBridge.focusDefault()
        }
    }
}

extension NSView {
    fileprivate func _finchFirst(where matches: (NSView) -> Bool) -> NSView? {
        if isHidden { return nil }
        if matches(self) { return self }
        for view in subviews {
            if let found = view._finchFirst(where: matches) { return found }
        }
        return nil
    }
}

extension FocusBridge {
    /// Moves the focus to where it goes by default.
    @MainActor
    fileprivate func focusDefault() {
        guard let responder = finchHost?.responderNode, let item = FinchFocusBridgeSupport.defaultFocusItem(for: responder) else { return }
        FinchFocusBridgeSupport.moveFocus(self, to: item, designatedPlatformResponder: nil)
    }
}

// MARK: - Arrow keys

@available(macOS 10.15, *)
public enum MoveCommandDirection: Sendable {
    case up
    case down
    case left
    case right
}

@available(macOS 10.15, *)
extension View {
    /// Tells of arrow keys pressed while the view, or one in it, has the keyboard.
    nonisolated public func onMoveCommand(perform action: ((MoveCommandDirection) -> Void)?) -> some View {
        onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
            guard let action, press.modifiers.intersection([.command, .option, .control, .shift]).isEmpty else { return .ignored }
            switch press.key {
            case .upArrow: action(.up)
            case .downArrow: action(.down)
            case .leftArrow: action(.left)
            default: action(.right)
            }
            return .handled
        }
    }
}

// MARK: - Focused objects

/// The key of an object as a focused value: its type.
private struct _FinchFocusedObject<T>: FocusedValueKey {
    typealias Value = T
}

private struct _FinchFocusedType<T>: Hashable {}

extension FocusedValues {
    fileprivate subscript<T>(type: _FinchFocusedType<T>) -> T? {
        get { self[_FinchFocusedObject<T>.self] }
        set { self[_FinchFocusedObject<T>.self] = newValue }
    }
}

extension ObservableObject {
    @usableFromInline
    static var focusedValueKey: WritableKeyPath<FocusedValues, Self?> { \FocusedValues[_FinchFocusedType<Self>()] }
}

@available(macOS 14.0, *)
extension Observable {
    @usableFromInline
    static var focusedValueKey: WritableKeyPath<FocusedValues, Self?> { \FocusedValues[_FinchFocusedType<Self>()] }
}

@available(macOS 13.0, *)
extension View {
    @inlinable
    nonisolated public func focusedObject<T>(_ object: T) -> some View where T: ObservableObject { focusedValue(T.focusedValueKey, object) }

    @inlinable
    nonisolated public func focusedObject<T>(_ object: T?) -> some View where T: ObservableObject { focusedValue(T.focusedValueKey, object) }

    @inlinable
    nonisolated public func focusedSceneObject<T>(_ object: T) -> some View where T: ObservableObject {
        focusedSceneValue(T.focusedValueKey, object)
    }

    @inlinable
    nonisolated public func focusedSceneObject<T>(_ object: T?) -> some View where T: ObservableObject {
        focusedSceneValue(T.focusedValueKey, object)
    }
}

@available(macOS 14.0, *)
extension View {
    nonisolated public func focusedValue<T>(_ object: T?) -> some View where T: AnyObject, T: Observable {
        focusedValue(T.focusedValueKey, object)
    }

    nonisolated public func focusedSceneValue<T>(_ object: T?) -> some View where T: AnyObject, T: Observable {
        focusedSceneValue(T.focusedValueKey, object)
    }
}

extension FocusedValue {
    /// The object of a type that `focusedValue(_:)` put in focus.
    @available(macOS 14.0, *)
    public init(_ objectType: Value.Type) where Value: AnyObject, Value: Observable { self.init(Value.focusedValueKey) }
}
