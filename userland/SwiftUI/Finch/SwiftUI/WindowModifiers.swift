// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Modifiers of a view about the window it is in: which of the window's buttons work, whether
// its title shows, what its toolbar and its content stand on, and dragging it by a view.

import AppKit
public import SwiftUICore

/// An AppKit view behind the view that applies something to its window, and applies it again
/// with every update. It takes no events.
struct _FinchWindowModifier: NSViewRepresentable {
    var apply: (NSWindow) -> Void

    final class WindowView: NSView {
        var apply: ((NSWindow) -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { apply?(window) }
        }
    }

    init(_ apply: @escaping (NSWindow) -> Void) { self.apply = apply }

    func makeNSView(context: Context) -> WindowView { WindowView() }

    func updateNSView(_ view: WindowView, context: Context) {
        view.apply = apply
        if let window = view.window { apply(window) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: WindowView, context: Context) -> CGSize? { .zero }
}

extension View {
    nonisolated func _finchWindow(_ apply: @escaping (NSWindow) -> Void) -> some View { background(_FinchWindowModifier(apply)) }
}

// MARK: - What the window's buttons do

@available(macOS 15.0, *)
extension WindowInteractionBehavior {
    func apply(_ mask: NSWindow.StyleMask, to window: NSWindow) {
        guard let isEnabled = enabled, window.styleMask.contains(mask) != isEnabled else { return }
        if isEnabled { window.styleMask.insert(mask) } else { window.styleMask.remove(mask) }
    }
}

@available(macOS 15.0, *)
extension View {
    nonisolated public func windowDismissBehavior(_ behavior: WindowInteractionBehavior) -> some View {
        _finchWindow { behavior.apply(.closable, to: $0) }
    }

    nonisolated public func windowMinimizeBehavior(_ behavior: WindowInteractionBehavior) -> some View {
        _finchWindow { behavior.apply(.miniaturizable, to: $0) }
    }

    nonisolated public func windowResizeBehavior(_ behavior: WindowInteractionBehavior) -> some View {
        _finchWindow { behavior.apply(.resizable, to: $0) }
    }

    nonisolated public func windowFullScreenBehavior(_ behavior: WindowInteractionBehavior) -> some View {
        _finchWindow { window in
            guard let isEnabled = behavior.enabled else { return }
            window.collectionBehavior.subtract([.fullScreenPrimary, .fullScreenNone])
            window.collectionBehavior.insert(isEnabled ? .fullScreenPrimary : .fullScreenNone)
        }
    }
}

// MARK: - The toolbar and the title

@available(macOS 14.0, *)
public struct ToolbarDefaultItemKind {
    enum Kind { case sidebarToggle, title, search }
    var kind: Kind

    public static let sidebarToggle = ToolbarDefaultItemKind(kind: .sidebarToggle)
    @available(macOS 15.0, *)
    public static let title = ToolbarDefaultItemKind(kind: .title)
    public static let search = ToolbarDefaultItemKind(kind: .search)
}

@available(*, unavailable) extension ToolbarDefaultItemKind: Sendable {}

@available(macOS 13.0, *)
public struct ToolbarRole: Sendable {
    enum Kind { case automatic, editor }
    var kind: Kind

    public static var automatic: ToolbarRole { .init(kind: .automatic) }
    public static var editor: ToolbarRole { .init(kind: .editor) }
}

@available(macOS 15.0, *)
public struct WindowToolbarFullScreenVisibility: Sendable {
    enum Kind { case automatic, visible, onHover }
    var kind: Kind

    public static let automatic = WindowToolbarFullScreenVisibility(kind: .automatic)
    public static let visible = WindowToolbarFullScreenVisibility(kind: .visible)
    public static let onHover = WindowToolbarFullScreenVisibility(kind: .onHover)
}

@available(macOS 13.0, *)
extension View {
    /// The window without one of the items its toolbar has by itself. Finch's toolbars have
    /// no sidebar button to remove, and `search` only says where the field goes.
    @available(macOS 14.0, *)
    nonisolated public func toolbar(removing defaultItemKind: ToolbarDefaultItemKind?) -> some View {
        _finchWindow { window in
            if defaultItemKind?.kind == .title { window.titleVisibility = .hidden }
        }
    }

    nonisolated public func toolbarBackground<S>(_ style: S, for bars: ToolbarPlacement...) -> some View where S: ShapeStyle {
        _finchWindow { window in
            guard bars.isEmpty || bars.contains(where: \.isWindowToolbar) else { return }
            // the title bar is drawn over the window's background: a colour there shows through
            if let color = style as? Color {
                window.titlebarAppearsTransparent = true
                window.backgroundColor = NSColor(color)
            }
        }
    }

    nonisolated public func toolbarBackground(_ visibility: Visibility, for bars: ToolbarPlacement...) -> some View {
        _finchToolbarBackground(visibility, bars)
    }

    @available(macOS 15.0, *)
    nonisolated public func toolbarBackgroundVisibility(_ visibility: Visibility, for bars: ToolbarPlacement...) -> some View {
        _finchToolbarBackground(visibility, bars)
    }

    nonisolated private func _finchToolbarBackground(_ visibility: Visibility, _ bars: [ToolbarPlacement]) -> some View {
        _finchWindow { window in
            guard visibility != .automatic, bars.isEmpty || bars.contains(where: \.isWindowToolbar) else { return }
            window.titlebarAppearsTransparent = visibility == .hidden
        }
    }

    /// The bars' own colour scheme. A window's bars and content have one appearance in Finch,
    /// so this changes nothing yet.
    nonisolated public func toolbarColorScheme(_ colorScheme: ColorScheme?, for bars: ToolbarPlacement...) -> some View { self }

    /// How a bar lays its items out where there is a navigation bar; macOS has none.
    nonisolated public func toolbarRole(_ role: ToolbarRole) -> some View { self }

    /// Finch's full-screen windows always show their toolbar.
    @available(macOS 15.0, *)
    nonisolated public func windowToolbarFullScreenVisibility(_ visibility: WindowToolbarFullScreenVisibility) -> some View { self }

    /// The status bar and the like, which macOS doesn't have.
    nonisolated public func persistentSystemOverlays(_ visibility: Visibility) -> some View { self }
}

// MARK: - The window's background

@available(macOS 14.0, *)
public struct ContainerBackgroundPlacement: Sendable, Hashable {
    enum Kind: Hashable { case tabView, navigation, navigationSplitView, window, other(String) }
    var kind: Kind

    public static let tabView = ContainerBackgroundPlacement(kind: .tabView)
    public static let navigation = ContainerBackgroundPlacement(kind: .navigation)
    public static let navigationSplitView = ContainerBackgroundPlacement(kind: .navigationSplitView)
    @available(macOS 15.0, *)
    public static let window = ContainerBackgroundPlacement(kind: .window)
}
@available(macOS 14.0, *)
extension ContainerBackgroundPlacement {
    /// For the frameworks that add containers of their own (_StoreKit_SwiftUI).
    public init(_finchContainer name: String) { self.init(kind: .other(name)) }
}

/// The backgrounds of the containers around a view, by container.
struct _FinchContainerBackgroundKey: PreferenceKey {
    static var defaultValue: [ContainerBackgroundPlacement: AnyView] { [:] }

    static func reduce(value: inout [ContainerBackgroundPlacement: AnyView], nextValue: () -> [ContainerBackgroundPlacement: AnyView]) {
        value.merge(nextValue()) { $1 }
    }
}

@available(macOS 14.0, *)
extension View {
    nonisolated public func containerBackground<S>(_ style: S, for container: ContainerBackgroundPlacement) -> some View where S: ShapeStyle {
        containerBackground(for: container) { Rectangle().fill(style) }
    }

    nonisolated public func containerBackground<V>(for container: ContainerBackgroundPlacement, alignment: Alignment = .center,
                                                   @ViewBuilder content: () -> V) -> some View where V: View {
        let background = AnyView(content().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment))
        return transformPreference(_FinchContainerBackgroundKey.self) { $0[container] = background }
    }

    /// The view filling its container, on the background asked for it.
    nonisolated func _finchContainer(_ container: ContainerBackgroundPlacement) -> some View {
        backgroundPreferenceValue(_FinchContainerBackgroundKey.self) { backgrounds in
            if let background = backgrounds[container] { background.ignoresSafeArea() }
        }
        .transformPreference(_FinchContainerBackgroundKey.self) { $0[container] = nil }
    }
}

// MARK: - Dragging the window

/// A gesture that moves the window the view is in.
@available(macOS 15.0, *)
public struct WindowDragGesture: Gesture {
    public struct Value: Equatable {
        var translation: CGSize
    }

    @MainActor
    private final class Drag {
        var window: NSWindow?
        var origin = CGPoint.zero, start = CGPoint.zero
    }

    @State private var drag = Drag()

    public init() {}

    @MainActor
    @preconcurrency
    public var body: some Gesture<WindowDragGesture.Value> {
        DragGesture(minimumDistance: 1).onChanged { _ in
            // from the pointer's place on the screen: the view's own space moves with the window
            let pointer = NSEvent.mouseLocation
            if drag.window == nil {
                drag.window = NSApp.currentEvent?.window
                drag.origin = drag.window?.frame.origin ?? .zero
                drag.start = pointer
            }
            drag.window?.setFrameOrigin(CGPoint(x: drag.origin.x + pointer.x - drag.start.x, y: drag.origin.y + pointer.y - drag.start.y))
        }
        .onEnded { _ in drag.window = nil }
        .map { Value(translation: $0.translation) }
    }
}

@available(*, unavailable) extension WindowDragGesture: Sendable {}
@available(*, unavailable) extension WindowDragGesture.Value: Sendable {}
