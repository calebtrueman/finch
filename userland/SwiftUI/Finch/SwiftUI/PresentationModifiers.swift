// SPDX-License-Identifier: MIT OR Apache-2.0
//
// What a presentation's content says about it (its background and corners, whether it keeps
// the app from quitting), what surrounds a dialog (icon, severity, suppression checkbox), and
// a question before a window closes. Adaptations, drag indicators, and interactions with what
// is behind are for sheets that slide over a phone's screen: nothing on macOS, as in Apple's.

import AppKit
public import Foundation
public import SwiftUICore

// MARK: - From the content to its presentation

struct _FinchPresentationTraits {
    var background: AnyView?
    var cornerRadius: CGFloat?
    var preventsTermination: Bool?
}

struct _FinchPresentationTraitsKey: PreferenceKey {
    static var defaultValue: _FinchPresentationTraits { .init() }

    static func reduce(value: inout _FinchPresentationTraits, nextValue: () -> _FinchPresentationTraits) {
        let next = nextValue()
        value.background = value.background ?? next.background
        value.cornerRadius = value.cornerRadius ?? next.cornerRadius
        value.preventsTermination = value.preventsTermination ?? next.preventsTermination
    }
}

/// Whether presented content keeps the user from dismissing it by a click elsewhere or the Escape key.
struct _FinchDismissDisabledKey: PreferenceKey {
    static var defaultValue: Bool { false }
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

@available(OpenSwiftUI_v1_0, *)
extension View {
    nonisolated public func interactiveDismissDisabled(_ isDisabled: Bool = true) -> some View {
        transformPreference(_FinchDismissDisabledKey.self) { $0 = $0 || isDisabled }
    }
}

/// Presented content on the background it asks for.
struct _FinchPresented: View {
    var content: AnyView

    var body: some View {
        content.backgroundPreferenceValue(_FinchPresentationTraitsKey.self) { traits in
            if traits.background != nil || traits.cornerRadius != nil {
                (traits.background ?? AnyView(Color(nsColor: .windowBackgroundColor)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: traits.cornerRadius ?? 0))
            }
            _FinchWindowModifier { window in
                if traits.background != nil || traits.cornerRadius != nil {
                    window.isOpaque = false
                    window.backgroundColor = .clear
                }
                if let prevents = traits.preventsTermination { window.preventsApplicationTerminationWhenModal = prevents }
            }
        }
    }
}

@available(macOS 13.3, *)
public struct PresentationAdaptation: Sendable {
    enum Kind { case automatic, none, popover, sheet, fullScreenCover }
    var kind: Kind

    public static var automatic: PresentationAdaptation { .init(kind: .automatic) }
    public static var none: PresentationAdaptation { .init(kind: .none) }
    public static var popover: PresentationAdaptation { .init(kind: .popover) }
    public static var sheet: PresentationAdaptation { .init(kind: .sheet) }
    public static var fullScreenCover: PresentationAdaptation { .init(kind: .fullScreenCover) }
}

@available(macOS 13.3, *)
public struct PresentationBackgroundInteraction: Sendable {
    enum Kind { case automatic, enabled, upThrough(PresentationDetent), disabled }
    var kind: Kind

    public static var automatic: PresentationBackgroundInteraction { .init(kind: .automatic) }
    public static var enabled: PresentationBackgroundInteraction { .init(kind: .enabled) }
    public static func enabled(upThrough detent: PresentationDetent) -> PresentationBackgroundInteraction { .init(kind: .upThrough(detent)) }
    public static var disabled: PresentationBackgroundInteraction { .init(kind: .disabled) }
}

@available(macOS 13.3, *)
public struct PresentationContentInteraction: Equatable, Sendable {
    enum Kind { case automatic, resizes, scrolls }
    var kind: Kind

    public static var automatic: PresentationContentInteraction { .init(kind: .automatic) }
    public static var resizes: PresentationContentInteraction { .init(kind: .resizes) }
    public static var scrolls: PresentationContentInteraction { .init(kind: .scrolls) }
}

@available(macOS 13.0, *)
extension View {
    nonisolated public func presentationDragIndicator(_ visibility: Visibility) -> some View { self }

    nonisolated public func presentationBackgroundInteraction(_ interaction: PresentationBackgroundInteraction) -> some View { self }

    nonisolated public func presentationCompactAdaptation(_ adaptation: PresentationAdaptation) -> some View { self }

    nonisolated public func presentationCompactAdaptation(horizontal horizontalAdaptation: PresentationAdaptation,
                                                          vertical verticalAdaptation: PresentationAdaptation) -> some View { self }

    nonisolated public func presentationContentInteraction(_ behavior: PresentationContentInteraction) -> some View { self }

    nonisolated public func presentationCornerRadius(_ cornerRadius: CGFloat?) -> some View {
        transformPreference(_FinchPresentationTraitsKey.self) { $0.cornerRadius = cornerRadius }
    }

    nonisolated public func presentationBackground<S>(_ style: S) -> some View where S: ShapeStyle {
        presentationBackground { Rectangle().fill(style) }
    }

    nonisolated public func presentationBackground<V>(alignment: Alignment = .center, @ViewBuilder content: () -> V) -> some View where V: View {
        let background = AnyView(content().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment))
        return transformPreference(_FinchPresentationTraitsKey.self) { $0.background = background }
    }

    nonisolated public func presentationPreventsAppTermination(_ prevents: Bool?) -> some View {
        transformPreference(_FinchPresentationTraitsKey.self) { $0.preventsTermination = prevents }
    }
}

// MARK: - Dialogs

@available(macOS 13.0, *)
public struct DialogSeverity: Equatable, Sendable {
    enum Kind { case automatic, critical, standard }
    var kind: Kind

    public static let automatic = DialogSeverity(kind: .automatic)
    public static let critical = DialogSeverity(kind: .critical)
    public static let standard = DialogSeverity(kind: .standard)
}

struct _FinchDialogOptions {
    var icon: Image?
    var severity = DialogSeverity.automatic
    var suppression: (label: Text?, isSuppressed: Binding<Bool>)?
    var preventsTermination: Bool?

    @MainActor
    func apply(to alert: NSAlert, environment: EnvironmentValues) {
        if let icon {
            let renderer = ImageRenderer(content: icon.resizable().scaledToFit().frame(width: 64, height: 64))
            renderer.scale = 2
            if let image = renderer.nsImage { alert.icon = image }
        }
        if severity == .critical { alert.alertStyle = .critical }
        if let suppression {
            alert.showsSuppressionButton = true
            if let title = suppression.label?._resolveText(in: environment) { alert.suppressionButton?.title = title }
            alert.suppressionButton?.state = suppression.isSuppressed.wrappedValue ? .on : .off
        }
        if let preventsTermination { alert.window.preventsApplicationTerminationWhenModal = preventsTermination }
    }

    @MainActor
    func finish(_ alert: NSAlert) {
        guard let suppression, let button = alert.suppressionButton else { return }
        suppression.isSuppressed.wrappedValue = button.state == .on
    }
}

private struct _FinchDialogOptionsKey: EnvironmentKey {
    static var defaultValue: _FinchDialogOptions { .init() }
}

extension EnvironmentValues {
    var _finchDialogOptions: _FinchDialogOptions {
        get { self[_FinchDialogOptionsKey.self] }
        set { self[_FinchDialogOptionsKey.self] = newValue }
    }
}

@available(macOS 13.0, *)
extension View {
    nonisolated public func dialogIcon(_ icon: Image?) -> some View {
        transformEnvironment(\._finchDialogOptions) { $0.icon = icon }
    }

    nonisolated public func dialogSeverity(_ severity: DialogSeverity) -> some View {
        transformEnvironment(\._finchDialogOptions) { $0.severity = severity }
    }

    nonisolated public func dialogPreventsAppTermination(_ prevents: Bool?) -> some View {
        transformEnvironment(\._finchDialogOptions) { $0.preventsTermination = prevents }
    }

    nonisolated public func dialogSuppressionToggle(_ titleKey: LocalizedStringKey, isSuppressed: Binding<Bool>) -> some View {
        dialogSuppressionToggle(Text(titleKey), isSuppressed: isSuppressed)
    }

    @_disfavoredOverload
    nonisolated public func dialogSuppressionToggle(_ titleResource: LocalizedStringResource, isSuppressed: Binding<Bool>) -> some View {
        dialogSuppressionToggle(Text(titleResource), isSuppressed: isSuppressed)
    }

    @_disfavoredOverload
    nonisolated public func dialogSuppressionToggle<S>(_ title: S, isSuppressed: Binding<Bool>) -> some View where S: StringProtocol {
        dialogSuppressionToggle(Text(title), isSuppressed: isSuppressed)
    }

    nonisolated public func dialogSuppressionToggle(_ label: Text, isSuppressed: Binding<Bool>) -> some View {
        transformEnvironment(\._finchDialogOptions) { $0.suppression = (label, isSuppressed) }
    }

    nonisolated public func dialogSuppressionToggle(isSuppressed: Binding<Bool>) -> some View {
        transformEnvironment(\._finchDialogOptions) { $0.suppression = (nil, isSuppressed) }
    }
}

// MARK: - Before a window closes

/// Asks before the view's window closes. The window's delegate stays the delegate for
/// everything else.
private struct _FinchCloseGuard: NSViewRepresentable {
    var title: Text
    var message: Text?
    var shouldPresent: Bool
    var buttons: () -> [_FinchAlertButton]

    final class Delegate: NSObject, NSWindowDelegate {
        weak var original: (any NSWindowDelegate)?
        var ask: ((NSWindow) -> Bool)?

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            if let ask, ask(sender) { return false }
            return original?.windowShouldClose?(sender) ?? true
        }

        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || original?.responds(to: selector) == true
        }

        override func forwardingTarget(for selector: Selector!) -> Any? {
            original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
        }
    }

    final class GuardView: NSView {
        let delegate = Delegate()

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow new: NSWindow?) {
            super.viewWillMove(toWindow: new)
            if let window, window.delegate === delegate { window.delegate = delegate.original }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, window.delegate !== delegate else { return }
            delegate.original = window.delegate
            window.delegate = delegate
        }
    }

    func makeNSView(context: Context) -> GuardView { GuardView() }

    func updateNSView(_ view: GuardView, context: Context) {
        let environment = context.environment, guardian = self
        view.delegate.ask = !shouldPresent ? nil : { window in
            guard window.attachedSheet == nil else { return true }
            let alert = NSAlert(), options = environment._finchDialogOptions
            alert.messageText = guardian.title._resolveText(in: environment)
            alert.informativeText = guardian.message?._resolveText(in: environment) ?? ""
            var buttons = guardian.buttons()
            if !buttons.contains(where: \.isCancel) { buttons.append(_FinchAlertButton(fallback: "Cancel", isCancel: true)) }
            let ordered = buttons.filter { !$0.isCancel } + buttons.filter(\.isCancel)
            for button in ordered {
                let added = alert.addButton(withTitle: button.title?._resolveText(in: environment) ?? button.fallback)
                if button.isCancel { added.keyEquivalent = "\u{1b}" }
                added.hasDestructiveAction = button.isDestructive
            }
            options.apply(to: alert, environment: environment)
            alert.beginSheetModal(for: window) { response in
                MainActor.assumeIsolated {
                    options.finish(alert)
                    let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
                    guard ordered.indices.contains(index) else { return }
                    ordered[index].action()
                    // any answer but Cancel closes the window
                    if !ordered[index].isCancel { window.close() }
                }
            }
            return true
        }
    }
}

@available(macOS 15.0, *)
extension View {
    nonisolated private func _finchDismissalDialog<A: View>(_ title: Text, _ shouldPresent: Bool, _ actions: A, _ message: Any? = nil) -> some View {
        background(_FinchCloseGuard(title: title, message: message.flatMap(_finchMessageText), shouldPresent: shouldPresent,
                                    buttons: { _FinchAlertButton.of(actions) }))
    }

    nonisolated public func dismissalConfirmationDialog<A>(_ titleKey: LocalizedStringKey, shouldPresent: Bool,
                                                           @ViewBuilder actions: () -> A) -> some View where A: View {
        _finchDismissalDialog(Text(titleKey), shouldPresent, actions())
    }

    @_disfavoredOverload
    nonisolated public func dismissalConfirmationDialog<A>(_ titleResource: LocalizedStringResource, shouldPresent: Bool,
                                                           @ViewBuilder actions: () -> A) -> some View where A: View {
        _finchDismissalDialog(Text(titleResource), shouldPresent, actions())
    }

    @_disfavoredOverload
    nonisolated public func dismissalConfirmationDialog<S, A>(_ title: S, shouldPresent: Bool,
                                                              @ViewBuilder actions: () -> A) -> some View where S: StringProtocol, A: View {
        _finchDismissalDialog(Text(title), shouldPresent, actions())
    }

    nonisolated public func dismissalConfirmationDialog<A>(_ title: Text, shouldPresent: Bool,
                                                           @ViewBuilder actions: () -> A) -> some View where A: View {
        _finchDismissalDialog(title, shouldPresent, actions())
    }

    nonisolated public func dismissalConfirmationDialog<A, M>(_ titleKey: LocalizedStringKey, shouldPresent: Bool, @ViewBuilder actions: () -> A,
                                                              @ViewBuilder message: () -> M) -> some View where A: View, M: View {
        _finchDismissalDialog(Text(titleKey), shouldPresent, actions(), message())
    }

    @_disfavoredOverload
    nonisolated public func dismissalConfirmationDialog<A, M>(_ titleResource: LocalizedStringResource, shouldPresent: Bool,
                                                              @ViewBuilder actions: () -> A,
                                                              @ViewBuilder message: () -> M) -> some View where A: View, M: View {
        _finchDismissalDialog(Text(titleResource), shouldPresent, actions(), message())
    }

    @_disfavoredOverload
    nonisolated public func dismissalConfirmationDialog<S, A, M>(_ title: S, shouldPresent: Bool, @ViewBuilder actions: () -> A,
                                                                 @ViewBuilder message: () -> M) -> some View
        where S: StringProtocol, A: View, M: View {
        _finchDismissalDialog(Text(title), shouldPresent, actions(), message())
    }

    nonisolated public func dismissalConfirmationDialog<A, M>(_ title: Text, shouldPresent: Bool, @ViewBuilder actions: () -> A,
                                                              @ViewBuilder message: () -> M) -> some View where A: View, M: View {
        _finchDismissalDialog(title, shouldPresent, actions(), message())
    }
}
