// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Button styles, to Apple's interface: `buttonStyle(_:)` for primitive and plain styles, and
// the system styles as they look on macOS. The automatic style is the bordered push button;
// bordered and prominent buttons draw their bezel with AppKit's button cell, so they look as
// Finch's push buttons do. A style's `Button(configuration)` is the button as the styles
// around it make it, as Apple's is: each style is applied with the ones outside it in force.

import AppKit
@_spi(ForOpenSwiftUIOnly) import SwiftUICore

// MARK: - Styles in the environment

/// A button style, primitive or not, as the button applies it.
struct _FinchAnyButtonStyle: @unchecked Sendable {
    let body: (PrimitiveButtonStyleConfiguration) -> AnyView

    init<S: PrimitiveButtonStyle>(primitive style: S) {
        body = { AnyView(_FinchStyleView(style: style, configuration: $0) { $0.makeBody(configuration: $1) }) }
    }

    init<S: ButtonStyle>(_ style: S) {
        body = { AnyView(_FinchButtonStyleHost(style: style, configuration: $0)) }
    }
}

private struct _FinchButtonStylesKey: EnvironmentKey {
    static var defaultValue: [_FinchAnyButtonStyle] { [] }
}

private struct _FinchShortcutAnsweredKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Inside a button whose keyboard shortcut is answered already.
    var _finchShortcutAnswered: Bool {
        get { self[_FinchShortcutAnsweredKey.self] }
        set { self[_FinchShortcutAnsweredKey.self] = newValue }
    }

    /// The button styles in force, innermost last.
    var _finchButtonStyles: [_FinchAnyButtonStyle] {
        get { self[_FinchButtonStylesKey.self] }
        set { self[_FinchButtonStylesKey.self] = newValue }
    }
}

@available(OpenSwiftUI_v1_0, *)
extension View {
    nonisolated public func buttonStyle<S>(_ style: S) -> some View where S: PrimitiveButtonStyle {
        transformEnvironment(\._finchButtonStyles) { $0.append(_FinchAnyButtonStyle(primitive: style)) }
    }

    nonisolated public func buttonStyle<S>(_ style: S) -> some View where S: ButtonStyle {
        transformEnvironment(\._finchButtonStyles) { $0.append(_FinchAnyButtonStyle(style)) }
    }
}

/// A button as its innermost style makes it, with the styles outside that one in force (for
/// the style's own `Button(configuration)`).
struct _FinchStyledButton<Label: View>: View {
    var configuration: PrimitiveButtonStyleConfiguration
    var label: Label
    @Environment(\._finchButtonStyles) private var styles

    @Environment(\.keyboardShortcut) private var shortcut
    @Environment(\._finchShortcutAnswered) private var answered

    var body: some View {
        let style = styles.last ?? _FinchAnyButtonStyle(primitive: DefaultButtonStyle())
        style.body(configuration)
            .environment(\._finchButtonStyles, Array(styles.dropLast()))
            // (a style's own Button(configuration) is a styled button inside this one: the
            // outermost answers the shortcut)
            .environment(\._finchShortcutAnswered, answered || shortcut != nil)
            .viewAlias(PrimitiveButtonStyleConfiguration.Label.self) { label }
            .background {
                if let shortcut, !answered {
                    _FinchShortcutResponder(shortcut: shortcut, action: configuration.trigger)
                }
            }
    }
}

/// A `ButtonStyle` as a primitive one: the style's view, pressed while the mouse is down on
/// it, and the action when the mouse goes up over it.
struct _FinchButtonStyleHost<Style: ButtonStyle>: View {
    var style: Style
    var configuration: PrimitiveButtonStyleConfiguration
    /// Whether the room around what is drawn is pressed too.
    var hasRoom = false
    @State private var isPressed = false
    @State private var drawn = _FinchDrawnContent()
    @Environment(\.self) private var environment
    @Environment(\.buttonRepeatBehavior) private var repeatBehavior

    var body: some View {
        // the style's own environment properties read the button's environment
        EnvironmentValues._finchReading(environment) {
            _FinchStyleView(style: style, configuration: ButtonStyleConfiguration(isPressed: isPressed, role: configuration.role)) {
            $0.makeBody(configuration: $1)
        }
        }
            .viewAlias(ButtonStyleConfiguration.Label.self) { configuration.label }
            .transformPreference(ViewRespondersKey.self) { [drawn] in drawn.responders = $0.map { WeakBox($0) } }
            .overlay(_FinchPressTracker(isPressed: $isPressed, action: configuration.trigger,
                                        repeats: repeatBehavior == .enabled, drawn: hasRoom ? nil : drawn))
    }
}

/// What is drawn of a plain button, or of one of an app's own style, where alone it is pressed: not
/// the room around its label, unless a `contentShape` says so, as with Apple's.
final class _FinchDrawnContent {
    var responders: [WeakBox<ViewResponder>] = []

    /// Whether a point of the hosting view is on it (nil if nothing of it has a shape).
    func contains(_ point: CGPoint) -> Bool? {
        var isKnown = false
        for responder in responders.compactMap(\.base) {
            var path = Path()
            // not the global space: that one is the window's, with its title bar
            responder.addContentPath(to: &path, kind: .interaction, in: .id(hostingViewCoordinateSpace), observer: nil)
            guard !path.isEmpty else { continue }
            if path.contains(point) { return true }
            isKnown = true
        }
        return isKnown ? false : nil
    }
}

/// Tracks the mouse over a button as AppKit's buttons do.
struct _FinchPressTracker: NSViewRepresentable {
    @Binding var isPressed: Bool
    var action: () -> Void
    var repeats = false
    var drawn: _FinchDrawnContent?

    final class TrackingView: NSView {
        var drawn: _FinchDrawnContent?
        var pressed: (Bool) -> Void = { _ in }
        var action: () -> Void = {}
        var repeats = false
        private var pointerInside = false
        private var repeatTimer: Timer?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard frame.contains(point) else { return nil }
            var host = superview
            while let view = host, !(view is any ViewRendererHost) { host = view.superview }
            guard let host, let superview, let drawn else { return self }
            // the responders are as they were when they were last asked for: before the first event,
            // that may have been in another layout
            _ = (host as? any ViewRendererHost)?.responderNode
            return drawn.contains(superview.convert(point, to: host)) == false ? nil : self
        }

        override func mouseDown(with event: NSEvent) {
            pointerInside = true
            pressed(true)
            guard repeats else { return }
            repeatTimer?.invalidate()
            let timer = Timer(fire: Date().addingTimeInterval(0.5), interval: 0.1, repeats: true) { [weak self] _ in
                guard let self, self.pointerInside, self.window != nil else { return }
                self.action()
            }
            repeatTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }

        override func mouseDragged(with event: NSEvent) {
            pointerInside = bounds.contains(convert(event.locationInWindow, from: nil))
            pressed(pointerInside)
        }

        override func mouseUp(with event: NSEvent) {
            repeatTimer?.invalidate()
            repeatTimer = nil
            pressed(false)
            let inside = bounds.contains(convert(event.locationInWindow, from: nil))
            if getenv("FINCH_TRACE_HIT") != nil { fputs("button \(inside ? "action" : "released outside")\n", stderr) }
            if inside {
                action()
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil {
                repeatTimer?.invalidate()
                repeatTimer = nil
                pointerInside = false
            }
        }
    }

    func makeNSView(context: Context) -> TrackingView { TrackingView() }

    func updateNSView(_ view: TrackingView, context: Context) {
        let binding = $isPressed
        view.pressed = { if binding.wrappedValue != $0 { binding.wrappedValue = $0 } }
        view.action = action
        view.repeats = repeats
        view.drawn = drawn
    }
}

/// A button's keyboard shortcut, as Apple's: it works anywhere in the button's window, with or
/// without modifiers (Calculator's digit keys have none), whatever the button's style.
struct _FinchShortcutResponder: NSViewRepresentable {
    var shortcut: KeyboardShortcut
    var action: () -> Void

    final class ResponderView: NSView {
        var shortcut: KeyboardShortcut?
        var isEnabled = true
        var action: () -> Void = {}

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard let shortcut, isEnabled, window != nil, !isHiddenOrHasHiddenAncestor,
                  _finchMatches(shortcut, event) else { return super.performKeyEquivalent(with: event) }
            action()
            return true
        }
    }

    func makeNSView(context: Context) -> ResponderView { ResponderView() }

    func updateNSView(_ view: ResponderView, context: Context) {
        view.shortcut = shortcut
        view.isEnabled = context.environment.isEnabled
        view.action = action
    }
}

/// Does a key-down event press this shortcut? Its character (as typed, or without modifiers)
/// and its modifiers; Shift is left out when it only makes the character (+, ?).
func _finchMatches(_ shortcut: KeyboardShortcut, _ event: NSEvent) -> Bool {
    let key = String(shortcut.key.character)
    let typed = event.characters ?? "", plain = event.charactersIgnoringModifiers ?? ""
    guard key == typed || key.lowercased() == plain.lowercased() else { return false }
    var wanted: NSEvent.ModifierFlags = []
    if shortcut.modifiers.contains(.command) { wanted.insert(.command) }
    if shortcut.modifiers.contains(.option) { wanted.insert(.option) }
    if shortcut.modifiers.contains(.control) { wanted.insert(.control) }
    if shortcut.modifiers.contains(.shift) { wanted.insert(.shift) }
    var have = event.modifierFlags.intersection([.command, .option, .control, .shift])
    if !wanted.contains(.shift) && key == typed && key != plain { have.remove(.shift) }
    return have == wanted
}

// MARK: - The bordered bezel

/// A push button's bezel, drawn by AppKit's button cell.
struct _FinchBezel: NSViewRepresentable {
    var isPressed: Bool
    var isProminent: Bool
    var isEnabled: Bool

    final class BezelView: NSView {
        let cell = NSButtonCell(textCell: "")
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            cell.drawBezel(withFrame: bounds, in: self)
        }
    }

    func makeNSView(context: Context) -> BezelView {
        let view = BezelView()
        view.cell.bezelStyle = .push
        view.cell.setButtonType(.momentaryPushIn)
        return view
    }

    func updateNSView(_ view: BezelView, context: Context) {
        view.cell.isHighlighted = isPressed
        view.cell.isEnabled = isEnabled
        // the default button's bezel is the prominent one
        view.cell.keyEquivalent = isProminent ? "\r" : ""
        view.needsDisplay = true
    }
}

/// A button's label as wide as the button's sizing says. Texts in a bezel are one line, cut short
/// if there is no room; those without one are as many lines as it takes.
struct _FinchButtonLabelSize: ViewModifier {
    var isBordered = false
    @Environment(\.buttonSizing) private var sizing

    func body(content: Content) -> some View {
        content.lineLimit(isBordered ? 1 : nil).frame(maxWidth: sizing.isFlexible ? .infinity : nil)
    }
}

/// A control of AppKit's as wide as it is by itself, or as there is room for if that is less, and
/// all of it if the sizing of buttons says so.
struct _FinchControlSize: ViewModifier {
    /// What it isn't narrower than (its own width if nil).
    var least: CGFloat? = 30
    @Environment(\.buttonSizing) private var sizing

    func body(content: Content) -> some View {
        Sized(least: least, isFlexible: sizing.isFlexible) { content }
    }

    private struct Sized: Layout {
        var least: CGFloat?
        var isFlexible: Bool

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let own = subviews.first?.sizeThatFits(.unspecified) ?? .zero
            guard let width = proposal.width else { return own }
            return CGSize(width: max(least ?? own.width, isFlexible ? width : min(width, own.width)), height: own.height)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }

        func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                               cache: inout ()) -> CGFloat? {
            subviews.first?.dimensions(in: ProposedViewSize(bounds.size))[explicit: guide]
        }
    }
}

/// The room around a bordered button's label, by its control size, as Apple's.
struct _FinchButtonPadding: ViewModifier {
    @Environment(\.controlSize) private var controlSize

    func body(content: Content) -> some View {
        let (across, along): (CGFloat, CGFloat) = switch controlSize {
        case .mini: (8, 1)
        case .small: (10, 3)
        case .large: (14, 6)
        case .extraLarge: (18, 10)
        default: (12, 4)
        }
        content.modifier(_FinchButtonLabelSize(isBordered: true)).padding(.horizontal, across).padding(.vertical, along)
    }
}

/// A capsule of glass behind the label: the accent's for a prominent button.
struct _FinchGlassButtonStyle: ButtonStyle {
    var glass: Glass
    var isProminent: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isProminent ? Color.white : Color.primary)
            .modifier(_FinchButtonPadding())
            .background { if isProminent { Capsule().fill(Color.accentColor) } }
            .glassEffect(isProminent ? glass.tint(.accentColor) : glass, in: Capsule())
            .opacity(configuration.isPressed ? 0.7 : isEnabled ? 1 : 0.5)
            .contentShape(Capsule())
    }
}

struct _FinchBorderedButtonStyle: ButtonStyle {
    var isProminent: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let prominence: Prominence = isProminent ? .increased : .standard
        let prominent = prominence == .increased
        configuration.label
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .modifier(_FinchButtonPadding())
            .background(_FinchBezel(isPressed: configuration.isPressed, isProminent: prominent, isEnabled: isEnabled))
            .contentShape(Rectangle())
    }
}

/// A button without a bezel: its label, dimmed while pressed.
struct _FinchUnborderedButtonStyle: ButtonStyle {
    var isLink = false
    /// Whether the button can be as wide as there is room for.
    var isSized = true

    func makeBody(configuration: Configuration) -> some View {
        Group {
            if isSized { configuration.label.modifier(_FinchButtonLabelSize()) } else { configuration.label }
        }
            .foregroundStyle(isLink ? Color.accentColor : Color.primary)
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

// MARK: - The system styles

private struct _FinchIsLinkKey: EnvironmentKey {
    static var defaultValue: Bool { false }
}

extension EnvironmentValues {
    /// For the button of a `Link`, which has no bezel by itself.
    var _finchIsLink: Bool {
        get { self[_FinchIsLinkKey.self] }
        set { self[_FinchIsLinkKey.self] = newValue }
    }
}

private struct _FinchDefaultButton: View {
    var configuration: PrimitiveButtonStyleConfiguration
    @Environment(\._finchIsLink) private var isLink

    var body: some View {
        if isLink {
            _FinchButtonStyleHost(style: _FinchUnborderedButtonStyle(isLink: true), configuration: configuration, hasRoom: true)
        } else {
            _FinchButtonStyleHost(style: _FinchBorderedButtonStyle(isProminent: false), configuration: configuration)
        }
    }
}

@available(OpenSwiftUI_v1_0, *)
public struct DefaultButtonStyle: PrimitiveButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        _FinchDefaultButton(configuration: configuration)
    }
}

@available(OpenSwiftUI_v1_0, *)
public struct BorderedButtonStyle: PrimitiveButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        _FinchButtonStyleHost(style: _FinchBorderedButtonStyle(isProminent: false), configuration: configuration)
    }
}

@available(OpenSwiftUI_v3_0, *)
public struct BorderedProminentButtonStyle: PrimitiveButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        _FinchButtonStyleHost(style: _FinchBorderedButtonStyle(isProminent: true), configuration: configuration)
    }
}

@available(OpenSwiftUI_v1_0, *)
public struct BorderlessButtonStyle: PrimitiveButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        _FinchButtonStyleHost(style: _FinchUnborderedButtonStyle(), configuration: configuration, hasRoom: true)
    }
}

@available(OpenSwiftUI_v1_0, *)
public struct PlainButtonStyle: PrimitiveButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        _FinchButtonStyleHost(style: _FinchUnborderedButtonStyle(isSized: false), configuration: configuration)
    }
}

@available(OpenSwiftUI_v1_0, *)
public struct LinkButtonStyle: PrimitiveButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        _FinchButtonStyleHost(style: _FinchUnborderedButtonStyle(isLink: true), configuration: configuration, hasRoom: true)
    }
}

/// A compact, bezel-free style for buttons in accessory bars.
@available(OpenSwiftUI_v4_0, *)
public struct AccessoryBarButtonStyle: PrimitiveButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        _FinchButtonStyleHost(style: _FinchUnborderedButtonStyle(), configuration: configuration, hasRoom: true)
    }
}

/// A bordered style for extra actions beside accessory toolbar controls.
@available(OpenSwiftUI_v4_0, *)
public struct AccessoryBarActionButtonStyle: PrimitiveButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        _FinchButtonStyleHost(style: _FinchBorderedButtonStyle(isProminent: false), configuration: configuration)
    }
}

@available(*, unavailable) extension DefaultButtonStyle: Sendable {}
@available(*, unavailable) extension BorderedButtonStyle: Sendable {}
@available(*, unavailable) extension BorderedProminentButtonStyle: Sendable {}
@available(*, unavailable) extension BorderlessButtonStyle: Sendable {}
@available(*, unavailable) extension PlainButtonStyle: Sendable {}
@available(*, unavailable) extension LinkButtonStyle: Sendable {}
@available(*, unavailable) extension AccessoryBarButtonStyle: Sendable {}
@available(*, unavailable) extension AccessoryBarActionButtonStyle: Sendable {}

extension PrimitiveButtonStyle where Self == DefaultButtonStyle {
    public static var automatic: DefaultButtonStyle { .init() }
}

extension PrimitiveButtonStyle where Self == BorderedButtonStyle {
    public static var bordered: BorderedButtonStyle { .init() }
}

extension PrimitiveButtonStyle where Self == BorderedProminentButtonStyle {
    public static var borderedProminent: BorderedProminentButtonStyle { .init() }
}

extension PrimitiveButtonStyle where Self == BorderlessButtonStyle {
    public static var borderless: BorderlessButtonStyle { .init() }
}

extension PrimitiveButtonStyle where Self == PlainButtonStyle {
    public static var plain: PlainButtonStyle { .init() }
}

extension PrimitiveButtonStyle where Self == LinkButtonStyle {
    public static var link: LinkButtonStyle { .init() }
}

extension PrimitiveButtonStyle where Self == AccessoryBarButtonStyle {
    public static var accessoryBar: AccessoryBarButtonStyle { .init() }
}

extension PrimitiveButtonStyle where Self == AccessoryBarActionButtonStyle {
    public static var accessoryBarAction: AccessoryBarActionButtonStyle { .init() }
}
