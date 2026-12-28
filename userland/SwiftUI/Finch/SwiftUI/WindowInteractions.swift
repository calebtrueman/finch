// SPDX-License-Identifier: MIT OR Apache-2.0
//
// What a view asks of the window it is in from macOS 15 on: its document, live resizing, clicks
// that would only activate it; and what Finch has nothing to do with yet, named here.

public import AppKit
public import CoreTransferable
public import SwiftUICore

extension View {
    /// The window's document: its icon by the title, and the title when there is no other.
    @available(macOS 13.0, *)
    nonisolated public func navigationDocument(_ url: URL) -> some View {
        _finchWindow { window in if window.representedURL != url { window.representedURL = url } }
    }

    // Only a file has an icon in a title bar: another document is one where it is a URL.
    @available(macOS 13.0, *)
    nonisolated public func navigationDocument<D>(_ document: D) -> some View where D: Transferable { _finchDocument(document) }

    @available(macOS 13.0, *)
    nonisolated public func navigationDocument<D>(_ document: D, preview: SharePreview<Never, Never>) -> some View where D: Transferable {
        _finchDocument(document)
    }

    @available(macOS 13.0, *)
    nonisolated public func navigationDocument<D, I>(_ document: D, preview: SharePreview<I, Never>) -> some View
        where D: Transferable, I: Transferable { _finchDocument(document) }

    @available(macOS 13.0, *)
    nonisolated public func navigationDocument<D, I>(_ document: D, preview: SharePreview<Never, I>) -> some View
        where D: Transferable, I: Transferable { _finchDocument(document) }

    @available(macOS 13.0, *)
    nonisolated public func navigationDocument<D, I1, I2>(_ document: D, preview: SharePreview<I1, I2>) -> some View
        where D: Transferable, I1: Transferable, I2: Transferable { _finchDocument(document) }

    nonisolated private func _finchDocument(_ document: Any) -> some View {
        _finchWindow { window in
            if let url = document as? URL, window.representedURL != url { window.representedURL = url }
        }
    }

    /// Told as a person begins and ends dragging the window's edge.
    @available(macOS 26.0, *)
    nonisolated public func onInteractiveResizeChange(_ action: @escaping (_ isResizing: Bool) -> Void) -> some View {
        background(LiveResizeObserver(action: action))
    }

    /// The point of the window that stays where it is as the content changes the window's size; its
    /// top leading corner otherwise. (Only in the windows of scenes: in an app's own window with a
    /// hosting view it's always the corner, as with Apple's.)
    @available(macOS 26.0, *)
    nonisolated public func windowResizeAnchor(_ anchor: UnitPoint?) -> some View {
        _finchWindow { $0._finchResizeAnchor = anchor }
    }

    // Windows opened from a view get their scene's style.
    @available(macOS 11.0, *)
    nonisolated public func presentedWindowStyle<S>(_ style: S) -> some View where S: WindowStyle { self }

    @available(macOS 11.0, *)
    nonisolated public func presentedWindowToolbarStyle<S>(_ style: S) -> some View where S: WindowToolbarStyle { self }

    /// (No view of Finch's stands under a sidebar or a toolbar, where the extension would show.)
    @available(macOS 26.0, *)
    @MainActor
    @preconcurrency
    public func backgroundExtensionEffect() -> some View { self }

    @available(macOS 26.0, *)
    @MainActor
    @preconcurrency
    public func backgroundExtensionEffect(isEnabled: Bool) -> some View { self }
}

@MainActor private var _finchResizeAnchors = NSMapTable<NSWindow, NSValue>.weakToStrongObjects()

extension NSWindow {
    var _finchResizeAnchor: UnitPoint? {
        get { _finchResizeAnchors.object(forKey: self).map { UnitPoint(x: $0.pointValue.x, y: $0.pointValue.y) } }
        set { _finchResizeAnchors.setObject(newValue.map { NSValue(point: NSPoint(x: $0.x, y: $0.y)) }, forKey: self) }
    }

    /// Gives the window the size its content needs now, around its anchor.
    func _finchResize(toContent size: CGSize) {
        let anchor = (_FinchWindows.isScene(self) ? _finchResizeAnchor : nil) ?? .topLeading, old = frame
        var new = frameRect(forContentRect: CGRect(origin: .zero, size: size))
        new.origin = CGPoint(x: old.minX + (old.width - new.width) * anchor.x, y: old.minY + (old.height - new.height) * (1 - anchor.y))
        setFrame(new, display: true)
    }
}

/// An unseen AppKit view that is told of its window's live resizing.
private struct LiveResizeObserver: NSViewRepresentable {
    var action: (Bool) -> Void

    final class ObserverView: NSView {
        var action: (Bool) -> Void = { _ in }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillStartLiveResize() {
            super.viewWillStartLiveResize()
            action(true)
        }

        override func viewDidEndLiveResize() {
            super.viewDidEndLiveResize()
            action(false)
        }
    }

    func makeNSView(context: Context) -> ObserverView { ObserverView() }
    func updateNSView(_ view: ObserverView, context: Context) { view.action = action }
}

// MARK: - Clicks that activate a window

/// Marks where a click in a window that isn't the key one does what it says as well.
private struct ActivationRegion: NSViewRepresentable {
    var isEnabled: Bool?

    func makeNSView(context: Context) -> _FinchActivationView { _FinchActivationView() }
    func updateNSView(_ view: _FinchActivationView, context: Context) { view.isEnabled = isEnabled }
}

final class _FinchActivationView: NSView {
    var isEnabled: Bool?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// What the innermost region under a click says, if there is one.
    static func answer(in view: NSView, at point: NSPoint) -> Bool? {
        for child in view.subviews.reversed() {
            if let answer = answer(in: child, at: point) { return answer }
            if let region = child as? _FinchActivationView, let isEnabled = region.isEnabled,
               region.bounds.contains(region.convert(point, from: nil)) { return isEnabled }
        }
        return nil
    }
}

@available(macOS 15.0, *)
extension View {
    nonisolated public func allowsWindowActivationEvents(_ value: Bool?) -> some View { background(ActivationRegion(isEnabled: value)) }

    nonisolated public func allowsWindowActivationEvents() -> some View { allowsWindowActivationEvents(true) }
}

@available(macOS 26.0, *)
extension View {
    @usableFromInline
    nonisolated func staticAllowsWindowActivationEvents() -> some View { allowsWindowActivationEvents(true) }
}

// MARK: - Text content types, authentication, surroundings

private struct TextContentTypeKey: EnvironmentKey {
    static var defaultValue: String? { nil }
}

extension EnvironmentValues {
    /// What a field's text is, for a system that fills it in. (Finch doesn't.)
    @usableFromInline
    var textContentType: String? {
        get { self[TextContentTypeKey.self] }
        set { self[TextContentTypeKey.self] = newValue }
    }
}

extension View {
    @available(macOS 11.0, *)
    @inlinable
    nonisolated public func textContentType(_ textContentType: NSTextContentType?) -> some View {
        environment(\.textContentType, textContentType?.rawValue)
    }
}

/// The effect on what is around a window, which only a headset shows.
@available(macOS 26.0, *)
public struct SurroundingsEffect: Equatable {
    enum Kind: Equatable { case systemDark, semiDark, dark, ultraDark, colorMultiply(Color), dim(Double) }
    var kind: Kind

    public static var systemDark: SurroundingsEffect { .init(kind: .systemDark) }
    public static var semiDark: SurroundingsEffect { .init(kind: .semiDark) }
    public static var dark: SurroundingsEffect { .init(kind: .dark) }
    public static var ultraDark: SurroundingsEffect { .init(kind: .ultraDark) }
    public static func colorMultiply(_ color: Color) -> SurroundingsEffect { .init(kind: .colorMultiply(color)) }
    public static func dim(intensity: Double) -> SurroundingsEffect { .init(kind: .dim(intensity)) }
}

@available(*, unavailable) extension SurroundingsEffect: Sendable {}
