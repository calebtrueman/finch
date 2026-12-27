// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Window styles and options, to Apple's interface: a hidden title bar (the content runs under
// the title bar, the window buttons over it), the toolbar styles, the window level (floating
// above other apps' windows) and dragging a window by its background. A scene's options are
// in its environment, and apply to the windows it opens.
//
// withCurrentWindow (an environment action) gives its closure the window the view is in.

public import AppKit
import OpenAttributeGraphShims
@_spi(ForOpenSwiftUIOnly)
import SwiftUICore

/// What a scene's modifiers ask of the windows it opens, in the scene's environment.
struct _FinchWindowOptions {
    var hiddenTitleBar = false
    var isPlain = false
    var unifiedToolbar: Bool?
    var toolbarShowsTitle = true
    var toolbarLabelStyle: ToolbarLabelStyle?
    var level: NSWindow.Level?
    var movableByBackground: Bool?
    var isUtility = false
    var resizability = WindowResizability.automatic
    var defaultSize: CGSize?
    var defaultPosition: UnitPoint?
    var placement: ((WindowLayoutRoot, WindowPlacementContext) -> WindowPlacement)?
    var idealPlacement: ((WindowLayoutRoot, WindowPlacementContext) -> WindowPlacement)?
    var idealSize = WindowIdealSize.automatic
    var launch = SceneLaunchBehavior.automatic
    var restoration = SceneRestorationBehavior.automatic
    var role = WindowManagerRole.automatic
    var identifier: String?

    @MainActor private static var ofWindows = NSMapTable<NSWindow, Box>.weakToStrongObjects()

    private final class Box {
        let options: _FinchWindowOptions
        init(_ options: _FinchWindowOptions) { self.options = options }
    }

    /// The options of the scene that opened the window.
    @MainActor static func of(_ window: NSWindow?) -> _FinchWindowOptions {
        window.flatMap { ofWindows.object(forKey: $0)?.options } ?? _FinchWindowOptions()
    }

    @MainActor func apply(to window: NSWindow) {
        Self.ofWindows.setObject(Box(self), forKey: window)
        if hiddenTitleBar {
            window.styleMask.insert(.fullSizeContentView)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
        }
        if isPlain {
            window.styleMask = [.borderless, .closable, .miniaturizable]
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
        }
        if let unifiedToolbar {
            window.toolbarStyle = unifiedToolbar ? .unified : .expanded
            if !toolbarShowsTitle { window.titleVisibility = .hidden }
        }
        if let toolbarLabelStyle { window.toolbar?.displayMode = toolbarLabelStyle._finchDisplayMode }
        if isUtility { window.level = .floating }
        if let level { window.level = level }
        if let movableByBackground { window.isMovableByWindowBackground = movableByBackground }
        if restoration.isDisabled { window.isRestorable = false }
        switch role.kind {
        case .automatic: break
        case .principal: window.collectionBehavior.insert(.fullScreenPrimary)
        case .associated: window.collectionBehavior.insert(.fullScreenAuxiliary)
        }
        if let identifier { window.setAccessibilityIdentifier(identifier) }
    }
}

private struct _FinchWindowOptionsKey: EnvironmentKey {
    static var defaultValue: _FinchWindowOptions { .init() }
}

extension EnvironmentValues {
    var _finchWindowOptions: _FinchWindowOptions {
        get { self[_FinchWindowOptionsKey.self] }
        set { self[_FinchWindowOptionsKey.self] = newValue }
    }
}

extension Scene {
    nonisolated func _finchWindowOptions(_ change: @escaping (inout _FinchWindowOptions) -> Void) -> some Scene {
        transformEnvironment(\._finchWindowOptions, transform: change)
    }
}

// MARK: - Window styles

@available(OpenSwiftUI_v2_0, *)
public protocol WindowStyle {
    associatedtype _Body: View
}

@available(OpenSwiftUI_v2_0, *)
public struct DefaultWindowStyle: WindowStyle {
    public typealias _Body = Never
    public init() {}
}

@available(OpenSwiftUI_v2_0, *)
public struct HiddenTitleBarWindowStyle: WindowStyle {
    public typealias _Body = Never
    public init() {}
}

@available(OpenSwiftUI_v2_0, *)
public struct TitleBarWindowStyle: WindowStyle {
    public typealias _Body = Never
    public init() {}
}

@available(OpenSwiftUI_v2_0, *)
extension WindowStyle where Self == DefaultWindowStyle {
    public static var automatic: DefaultWindowStyle { DefaultWindowStyle() }
}

@available(OpenSwiftUI_v2_0, *)
extension WindowStyle where Self == HiddenTitleBarWindowStyle {
    public static var hiddenTitleBar: HiddenTitleBarWindowStyle { HiddenTitleBarWindowStyle() }
}

@available(OpenSwiftUI_v2_0, *)
extension WindowStyle where Self == TitleBarWindowStyle {
    public static var titleBar: TitleBarWindowStyle { TitleBarWindowStyle() }
}

/// A window without a title bar or background.
@available(macOS 15.0, *)
public struct PlainWindowStyle: WindowStyle {
    public typealias _Body = Never
    public init() {}
}

@available(*, unavailable) extension PlainWindowStyle: Sendable {}

@available(macOS 15.0, *)
extension WindowStyle where Self == PlainWindowStyle {
    public static var plain: PlainWindowStyle { PlainWindowStyle() }
}

@available(OpenSwiftUI_v2_0, *)
public protocol WindowToolbarStyle {
    associatedtype _Body: View
}

@available(OpenSwiftUI_v2_0, *)
public struct DefaultWindowToolbarStyle: WindowToolbarStyle {
    public typealias _Body = Never
    public init() {}
}

@available(OpenSwiftUI_v2_0, *)
public struct UnifiedWindowToolbarStyle: WindowToolbarStyle {
    public typealias _Body = Never
    var showsTitle = true
    public init() {}
    public init(showsTitle: Bool) { self.showsTitle = showsTitle }
}

@available(OpenSwiftUI_v2_0, *)
public struct UnifiedCompactWindowToolbarStyle: WindowToolbarStyle {
    public typealias _Body = Never
    var showsTitle = true
    public init() {}
    public init(showsTitle: Bool) { self.showsTitle = showsTitle }
}

@available(OpenSwiftUI_v2_0, *)
public struct ExpandedWindowToolbarStyle: WindowToolbarStyle {
    public typealias _Body = Never
    public init() {}
}

@available(OpenSwiftUI_v2_0, *)
extension Scene {
    nonisolated public func windowStyle<S>(_ style: S) -> some Scene where S: WindowStyle {
        _finchWindowOptions {
            $0.hiddenTitleBar = style is HiddenTitleBarWindowStyle
            $0.isPlain = style is PlainWindowStyle
        }
    }

    nonisolated public func windowToolbarStyle<S>(_ style: S) -> some Scene where S: WindowToolbarStyle {
        let unified: Bool?
        var showsTitle = true
        switch style {
        case let s as UnifiedWindowToolbarStyle:
            unified = true
            showsTitle = s.showsTitle
        case let s as UnifiedCompactWindowToolbarStyle:
            unified = true
            showsTitle = s.showsTitle
        case is ExpandedWindowToolbarStyle:
            unified = false
        default:
            unified = nil
        }
        return _finchWindowOptions { [showsTitle] in
            $0.unifiedToolbar = unified
            $0.toolbarShowsTitle = showsTitle
        }
    }
}

// MARK: - Window level and dragging

@available(OpenSwiftUI_v6_0, *)
public struct WindowLevel: Sendable, Hashable {
    enum Kind: Hashable { case automatic, desktop, floating, normal }
    var kind: Kind

    public static var automatic: WindowLevel { WindowLevel(kind: .automatic) }
    public static var desktop: WindowLevel { WindowLevel(kind: .desktop) }
    public static var floating: WindowLevel { WindowLevel(kind: .floating) }
    public static var normal: WindowLevel { WindowLevel(kind: .normal) }

    var nsLevel: NSWindow.Level? {
        switch kind {
        case .automatic: nil
        case .desktop: NSWindow.Level(Int(CGWindowLevelForKey(.desktopWindow)))
        case .floating: .floating
        case .normal: .normal
        }
    }
}

@available(OpenSwiftUI_v6_0, *)
public struct WindowInteractionBehavior: Sendable {
    var enabled: Bool?

    public static let automatic = WindowInteractionBehavior(enabled: nil)
    public static let enabled = WindowInteractionBehavior(enabled: true)
    public static let disabled = WindowInteractionBehavior(enabled: false)
}

@available(OpenSwiftUI_v6_0, *)
extension Scene {
    nonisolated public func windowLevel(_ level: WindowLevel) -> some Scene {
        _finchWindowOptions { $0.level = level.nsLevel }
    }

    nonisolated public func windowBackgroundDragBehavior(_ behavior: WindowInteractionBehavior) -> some Scene {
        _finchWindowOptions { $0.movableByBackground = behavior.enabled }
    }
}

// MARK: - The current window

/// Calls its closure with the window the view is in (the key window, failing that the main).
@available(OpenSwiftUI_v6_0, *)
public struct WithCurrentWindowAction {
    public func callAsFunction(_ body: (NSWindow?) -> Void) {
        MainActor.assumeIsolated {
            body(NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible })
        }
    }
}

@available(OpenSwiftUI_v6_0, *)
extension EnvironmentValues {
    public var withCurrentWindow: WithCurrentWindowAction { WithCurrentWindowAction() }
}
