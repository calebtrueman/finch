// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Window scenes, openWindow and dismissWindow, windowResizability and defaultSize, to
// Apple's interface. An app's windows are its scenes' windows: the first window scene's opens
// as the app launches; openWindow(id:) opens another for the scene with that id (a Window
// scene, which is one window, is brought to the front if it's open); dismissWindow closes them.
// A window has its content's size unless its scene says another, and shows what its scene has
// as the app's state changes.

import AppKit
import OpenAttributeGraphShims
@_spi(ForOpenSwiftUIOnly)
import SwiftUICore

// MARK: - Opening windows

@MainActor
enum _FinchWindows {
    /// The open windows' controllers, and the scene each shows.
    private static var open: [OpenWindow] = []
    /// Whether a window is one of the scenes'.
    static func isScene(_ window: NSWindow) -> Bool { open.contains { $0.controller.window === window } }

    private struct OpenWindow {
        var id: SceneID
        var controller: NSWindowController
        var value: _FinchWindowValueBox
        /// The scene as shown, and what shows it anew.
        var version: DisplayList.Version
        var update: (SceneList.Item) -> Void
    }
    /// The ids of Window scenes (each one window).
    static var singleWindowIDs: Set<String> = []
    /// Posted (object: the window) when a scene's window style is applied to its window.
    static let styleDidChangeNotification = Notification.Name("_FinchWindowStyleDidChange")

    private static var items: [SceneList.Item] { ([AppGraph.shared].compactMap { $0 } + added).flatMap { $0.rootSceneList?.items ?? [] } }
    /// The scenes an AppKit app added (NSHostingSceneRepresentation).
    private static var added: [AppGraph] = []

    static func add(_ graph: AppGraph) {
        if !added.contains(where: { $0 === graph }) { added.append(graph) }
    }

    static var supportsMultipleWindows: Bool {
        if !added.isEmpty { return true }
        return items.contains { item in
            guard case .windowGroup = item.value else { return false }
            if case let .string(name) = item.id { return !singleWindowIDs.contains(name) }
            return true
        }
    }

    /// Whether the app starts with a document's window: its first window scene is a document group.
    static var startsWithDocuments: Bool {
        items.first { if case .settings = $0.value { false } else { true } }.map(_FinchDocuments.isGroup) ?? false
    }

    /// Makes a window for a document of a group's scene, which AppKit shows.
    static func openDocument(id: String, undoManager: UndoManager?, content: @escaping () -> AnyView) -> NSWindowController? {
        items.first { $0.id == .string(id) }.map { open($0, undoManager: undoManager, content: content) }
    }

    /// Opens a window for a scene, with the scene's content or a document's.
    @discardableResult
    static func open(_ item: SceneList.Item, value: AnyHashable? = nil, undoManager documentUndoManager: UndoManager? = nil,
                     content documentContent: (() -> AnyView)? = nil) -> NSWindowController {
        Update.begin()
        defer { Update.end() }
        // made before the window, as the content reads it first
        let undoManager = documentUndoManager ?? UndoManager()
        let value = _FinchWindowValueBox(value)
        // The scene stores app values, including environment objects, separately from its view.
        func content(_ item: SceneList.Item) -> some View {
            (documentContent?() ?? item.value.view)
                ._finchContainer(.window)
                .environment(\._finchUndoManager, undoManager)
                .environment(\._finchWindowValue, _FinchWindowValue(value))
                ._finchInheriting(item.environment, colorScheme: false)
                .rootEnvironment()
        }
        let rootView = content(item)
        let hostingVC = NSHostingController(rootView: rootView)
        let options = item.environment._finchWindowOptions
        let initialSize = initialContentSize(for: hostingVC, options: options)
        hostingVC.preferredContentSize = initialSize
        hostingVC.view.setFrameSize(initialSize)
        dumpViewSize("initial preferred", initialSize)
        let windowVC = WindowController(hostingVC)
        let title: String
        if case let .windowGroup(configuration) = item.value, let text = configuration.title {
            title = text._resolveText(in: EnvironmentValues())
        } else {
            title = currentAppName()
        }
        windowVC.window?.title = title
        if let window = windowVC.window {
            // (Finch's AppKit) a document's windows have the document's by themselves
            if documentUndoManager == nil { window.perform(NSSelectorFromString("_finchSetUndoManager:"), with: undoManager) }
            options.apply(to: window)
            // the style can run the content under the title bar: its safe area changed
            hostingVC.view.willChangeValue(forKey: "safeAreaInsets")
            hostingVC.view.didChangeValue(forKey: "safeAreaInsets")
            NotificationCenter.default.post(name: styleDidChangeNotification, object: window)
        }
        if shouldDumpViewSizing {
            dumpWindowSizing("pre-show", hostingVC: hostingVC, window: windowVC.window, preferred: initialSize,
                             fitting: hostingVC.view.fittingSize)
        }
        // the window at its content's size and in its place before it is shown, or it would be
        // seen to jump there
        var restored = false
        if let window = windowVC.window {
            // measured again now that it's in the window: with content under the title bar,
            // the measure includes the title bar's height, which the first layout tells it
            hostingVC.view.layoutSubtreeIfNeeded()
            let size = initialContentSize(for: hostingVC, options: options)
            if size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
               window.contentRect(forFrameRect: window.frame).size != size {
                window.setContentSize(size)
            }
            place(window, options, hostingVC)
            // a Window scene's frame is kept under its id, as Apple's ("NSWindow Frame main")
            if case let .string(name) = item.id, singleWindowIDs.contains(name) {
                restored = window.setFrameUsingName(name)
                window.setFrameAutosaveName(name)
            }
            window.layoutIfNeeded()
        }
        let focusedByContent = windowVC.window.map { $0.firstResponder != nil && $0.firstResponder !== $0 } ?? false
        windowVC.showWindow(nil)
        if let window = windowVC.window {
            let focusedAsShown = focusedByContent ? nil : window.firstResponder
            dumpWindowSizing("post-show", hostingVC: hostingVC, window: window, preferred: initialSize, fitting: window.frame.size)
            DispatchQueue.main.async { window._finchFocusDefault(insteadOf: focusedAsShown) }
            // what the first renders tell the content (the title bar's height, read from the
            // window) can change its size: measured again over the next two turns
            dumpViewSize("restored a saved frame: \(restored)", window.frame.size)
            if !restored {
                func settle(_ turns: Int) {
                    DispatchQueue.main.async {
                        dumpViewSize("settling", window.frame.size)
                        let settled = initialContentSize(for: hostingVC, options: options)
                        if window.contentRect(forFrameRect: window.frame).size != settled {
                            window.setContentSize(settled)
                            place(window, options, hostingVC)
                        }
                        limit(window, options, hostingVC)
                        if turns > 1 { settle(turns - 1) }
                    }
                }
                settle(2)
            }
            if shouldDumpViewSizing {
                let measured = hostingVC.host.sizeThatFits(_ProposedSize(width: window.contentView?.bounds.width, height: nil))
                dumpViewSize("post-show measured at window width", measured)
                if let bounds = window.contentView?.bounds.size {
                    dumpViewSize("post-show measured at window size",
                                 hostingVC.host.sizeThatFits(_ProposedSize(width: bounds.width, height: bounds.height)))
                }
                DispatchQueue.main.async {
                    let measured = hostingVC.host.sizeThatFits(_ProposedSize(width: window.contentView?.bounds.width, height: nil))
                    dumpViewSize("next-turn measured at window width", measured)
                }
            }
        }
        // and again: showing the window titles it after its controller
        windowVC.window?.title = title
        open.removeAll { $0.controller.window?.isVisible != true }
        open.append(OpenWindow(id: item.id, controller: windowVC, value: value, version: item.version) { hostingVC.rootView = content($0) })
        value.didChange = { [weak hostingVC] in
            // (after the update or action that changed it)
            DispatchQueue.main.async { if let hostingVC { hostingVC.rootView = content(items.first { $0.id == item.id } ?? item) } }
        }
        return windowVC
    }

    /// The size a window opens at, as Apple's: the content's ideal size, a dimension without
    /// one 900 wide or 450 tall, kept within the content's least and greatest sizes (and the
    /// screen). The title bar's safe area, when the content runs under it, comes on top.
    private static func initialContentSize<Content: View>(for hostingVC: NSHostingController<Content>,
                                                          options: _FinchWindowOptions) -> NSSize {
        let visibleFrame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        let host = hostingVC.host
        let least = host.sizeThatFits(_ProposedSize(width: 0, height: 0))
        let most = host.sizeThatFits(_ProposedSize(width: .infinity, height: .infinity))
        func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat, _ screen: CGFloat) -> CGFloat {
            var v = value
            if high.isFinite { v = min(v, high) }
            if low.isFinite { v = max(v, low) }
            if screen.isFinite, screen > 0 { v = min(v, screen) }
            return max(v, 1)
        }
        var ideal = host.sizeThatFits(_ProposedSize(width: nil, height: nil))
        if let placement = placement(options, hostingVC) {
            ideal = CGSize(width: placement.width ?? options.defaultSize?.width ?? ideal.width,
                           height: placement.height ?? options.defaultSize?.height ?? ideal.height)
            return NSSize(width: clamp(ideal.width, least.width, most.width, visibleFrame.width),
                          height: clamp(ideal.height, least.height, most.height, visibleFrame.height))
        }
        if let size = options.defaultSize {
            return NSSize(width: clamp(size.width, least.width, most.width, visibleFrame.width),
                          height: clamp(size.height, least.height, most.height, visibleFrame.height))
        }
        let width = clamp(ideal.width.isFinite && ideal.width > 0 ? ideal.width : 900, least.width, most.width, visibleFrame.width)
        let fitted = host.sizeThatFits(_ProposedSize(width: width, height: nil))
        let height = clamp(fitted.height.isFinite && fitted.height > 0 ? fitted.height : 450, least.height, most.height, visibleFrame.height)
        if shouldDumpViewSizing {
            dumpViewSize("ideal", ideal)
            dumpViewSize("least", least)
            dumpViewSize("most", most)
            dumpViewSize("opening", NSSize(width: width, height: height))
        }
        return NSSize(width: width, height: height)
    }

    /// The size and place the scene's placement closure gives, if it has one.
    private static func placement<Content: View>(_ options: _FinchWindowOptions, _ hostingVC: NSHostingController<Content>) -> WindowPlacement? {
        guard let makePlacement = options.placement else { return nil }
        let host = hostingVC.host
        let root = WindowLayoutRoot { host.sizeThatFits(_ProposedSize($0)) }
        return makePlacement(root, WindowPlacementContext(defaultDisplay: DisplayProxy(NSScreen.main ?? NSScreen.screens.first)))
    }

    /// Puts a new window where its scene asks, or in the middle.
    private static func place<Content: View>(_ window: NSWindow, _ options: _FinchWindowOptions, _ hostingVC: NSHostingController<Content>) {
        guard let screen = window.screen ?? NSScreen.main else { return window.center() }
        let placement = placement(options, hostingVC), size = window.frame.size, visible = screen.visibleFrame
        if let point = placement?.point {
            // from the display's top left corner
            return window.setFrameTopLeftPoint(NSPoint(x: screen.frame.minX + point.x, y: screen.frame.maxY - point.y))
        }
        guard let anchor = placement?.anchor ?? options.defaultPosition else { return window.center() }
        window.setFrameOrigin(NSPoint(x: visible.minX + (visible.width - size.width) * anchor.x,
                                      y: visible.minY + (visible.height - size.height) * (1 - anchor.y)))
    }

    /// Keeps the window within the sizes of its content, as the scene's resizability says.
    private static func limit<Content: View>(_ window: NSWindow, _ options: _FinchWindowOptions, _ hostingVC: NSHostingController<Content>) {
        let host = hostingVC.host
        let least = host.sizeThatFits(_ProposedSize(width: 0, height: 0))
        if least.width.isFinite, least.height.isFinite { window.contentMinSize = least }
        guard options.resizability.kind == .contentSize else { return }
        let most = host.sizeThatFits(_ProposedSize(width: .infinity, height: .infinity))
        window.contentMaxSize = NSSize(width: most.width.isFinite ? max(most.width, least.width) : .greatestFiniteMagnitude,
                                       height: most.height.isFinite ? max(most.height, least.height) : .greatestFiniteMagnitude)
        if window.contentMaxSize == window.contentMinSize { window.styleMask.remove(.resizable) }
    }

    private static var shouldDumpViewSizing: Bool {
        ProcessInfo.processInfo.environment["FINCH_DUMP_VIEWS"] == "1"
    }

    private static func dumpViewSize(_ label: String, _ size: NSSize) {
        guard shouldDumpViewSizing else { return }
        writeSizeTrace("FINCH_DUMP_VIEWS \(label): \(String(describing: size))")
    }

    private static func writeSizeTrace(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    private static func dumpWindowSizing<Content: View>(
        _ label: String,
        hostingVC: NSHostingController<Content>,
        window: NSWindow?,
        preferred: NSSize,
        fitting: NSSize
    ) {
        guard shouldDumpViewSizing else { return }
        let frameSize = window.map { String(describing: $0.frame.size) } ?? "nil"
        let contentSize = window.map { String(describing: $0.contentRect(forFrameRect: $0.frame).size) } ?? "nil"
        writeSizeTrace("FINCH_DUMP_VIEWS \(label): preferred=\(String(describing: preferred)) " +
              "frame=\(frameSize) content=\(contentSize) " +
              "view=\(String(describing: hostingVC.view.frame.size)) " +
              "fitting=\(String(describing: fitting))")
    }

    /// The window the app opens as it launches: its first window scene's.
    static func openFirst() -> NSWindowController? {
        let windows = items.filter { if case .settings = $0.value { false } else { true } }
        // those a scene asks for, and otherwise the first
        let presented = windows.filter { $0.environment._finchWindowOptions.launch.kind == .presented && !_FinchDocuments.isGroup($0) }
        guard presented.isEmpty else { return presented.map { open($0) }.first }
        guard let item = windows.first, !_FinchDocuments.isGroup(item), item.environment._finchWindowOptions.launch.kind != .suppressed else { return nil }
        return open(item)
    }

    /// Opens a window for the scene with an id, or for the first group that shows values of the
    /// value's type; or brings the window there is to the front, a Window scene's or one that shows
    /// that value. After the update the request came in (an action), as a new window's graph can't be
    /// made in it.
    static func open(id: String?, value: AnyHashable? = nil) {
        DispatchQueue.main.async { openNow(id: id, value: value) }
    }

    private static func openNow(id: String?, value: AnyHashable?) {
        guard let item = items.first(where: { shows($0, id: id, value: value) }) else {
            let what = [id.map { "with the id \"\($0)\"" }, value.map { "for values of the type \(type(of: $0.base))" }].compactMap { $0 }
            return NSLog("%@", "SwiftUI: there is no scene \(what.joined(separator: " ")) to open a window of")
        }
        let isSingle = if case let .string(name) = item.id { singleWindowIDs.contains(name) } else { false }
        if isSingle || value != nil, let existing = open.first(where: {
            $0.id == item.id && (isSingle || $0.value.value == value) && $0.controller.window?.isVisible == true
        }) {
            existing.controller.window?.makeKeyAndOrderFront(nil)
            return
        }
        open(item, value: value)
    }

    private static func shows(_ item: SceneList.Item, id: String?, value: AnyHashable?) -> Bool {
        guard !_FinchDocuments.isGroup(item), id == nil || item.id == .string(id!) else { return false }
        guard let value else { return true }
        guard case let .windowGroup(configuration) = item.value, let type = configuration.presentationDataType else { return false }
        return type == Swift.type(of: value.base)
    }

    /// Shows the scenes as they are now in the windows open, after the app's state changed.
    static func scenesDidChange() {
        let items = items
        for index in open.indices {
            guard let item = items.first(where: { $0.id == open[index].id }), item.version != open[index].version else { continue }
            open[index].version = item.version
            open[index].update(item)
        }
    }

    static func isOpen(id: String) -> Bool {
        open.contains { $0.id == .string(id) && $0.controller.window?.isVisible == true }
    }

    static func close(id: String?, value: AnyHashable? = nil) {
        guard id != nil || value != nil else { return NSApp.keyWindow?.performClose(nil) ?? () }
        for entry in open where (id == nil || entry.id == .string(id!)) && (value == nil || entry.value.value == value) {
            entry.controller.window?.performClose(nil)
        }
    }
}

// MARK: - Window

@available(OpenSwiftUI_v4_0, *)
@MainActor
@preconcurrency
public struct Window<Content>: Scene where Content: View {
    var title: Text
    var id: String
    var content: Content

    public init(_ title: Text, id: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.id = id
        self.content = content()
    }

    public init(_ titleKey: LocalizedStringKey, id: String, @ViewBuilder content: () -> Content) {
        self.init(Text(titleKey), id: id, content: content)
    }

    @_disfavoredOverload
    public init<S>(_ title: S, id: String, @ViewBuilder content: () -> Content) where S: StringProtocol {
        self.init(Text(title), id: id, content: content)
    }

    @MainActor
    @preconcurrency
    public var body: some Scene {
        _FinchWindows.singleWindowIDs.insert(id)
        return WindowSceneList(
            configuration: WindowSceneConfiguration(
                attributes: WindowGroupConfigurationAttributes(),
                mainContent: AnyView(content),
                title: title,
                presentationDataType: nil,
                decoder: nil),
            id: id,
            contentType: Content.self)
    }
}

@available(*, unavailable) extension Window: Sendable {}

// MARK: - openWindow and dismissWindow

@available(OpenSwiftUI_v4_0, *)
@MainActor
@preconcurrency
public struct OpenWindowAction {
    @available(OpenSwiftUI_v6_0, *)
    public struct SharingBehavior: Sendable {
        public static let requested = SharingBehavior()
        public static let required = SharingBehavior()
    }

    public func callAsFunction(id: String) {
        _FinchWindows.open(id: id)
    }

    public func callAsFunction<D>(value: D) where D: Decodable, D: Encodable, D: Hashable {
        _FinchWindows.open(id: nil, value: value)
    }

    public func callAsFunction<D>(id: String, value: D) where D: Decodable, D: Encodable, D: Hashable {
        _FinchWindows.open(id: id, value: value)
    }

    @available(OpenSwiftUI_v6_0, *)
    public func callAsFunction(id: String, sharingBehavior: SharingBehavior) async throws {
        _FinchWindows.open(id: id)
    }

    @available(OpenSwiftUI_v6_0, *)
    public func callAsFunction<D>(value: D, sharingBehavior: SharingBehavior) async throws
        where D: Decodable, D: Encodable, D: Hashable {
        _FinchWindows.open(id: nil, value: value)
    }

    @available(OpenSwiftUI_v6_0, *)
    public func callAsFunction<D>(id: String, value: D, sharingBehavior: SharingBehavior) async throws
        where D: Decodable, D: Encodable, D: Hashable {
        _FinchWindows.open(id: id, value: value)
    }
}

@available(OpenSwiftUI_v4_0, *)
@MainActor
@preconcurrency
public struct DismissWindowAction {
    public func callAsFunction() {
        _FinchWindows.close(id: nil)
    }

    public func callAsFunction(id: String) {
        _FinchWindows.close(id: id)
    }

    public func callAsFunction<D>(value: D) where D: Decodable, D: Encodable, D: Hashable {
        _FinchWindows.close(id: nil, value: value)
    }

    public func callAsFunction<D>(id: String, value: D) where D: Decodable, D: Encodable, D: Hashable {
        _FinchWindows.close(id: id, value: value)
    }
}

@available(OpenSwiftUI_v4_0, *)
extension EnvironmentValues {
    public var openWindow: OpenWindowAction { OpenWindowAction() }

    public var dismissWindow: DismissWindowAction { DismissWindowAction() }
}

// MARK: - Window sizes

@available(OpenSwiftUI_v4_0, *)
public struct WindowResizability: Sendable {
    enum Kind { case automatic, contentSize, contentMinSize }
    var kind: Kind

    public static var automatic: WindowResizability {
        get { .init(kind: .automatic) }
        set {}
    }

    public static var contentSize: WindowResizability {
        get { .init(kind: .contentSize) }
        set {}
    }

    public static var contentMinSize: WindowResizability {
        get { .init(kind: .contentMinSize) }
        set {}
    }
}

@available(OpenSwiftUI_v4_0, *)
extension Scene {
    nonisolated public func windowResizability(_ resizability: WindowResizability) -> some Scene {
        _finchWindowOptions { $0.resizability = resizability }
    }

    nonisolated public func defaultSize(_ size: CGSize) -> some Scene { _finchWindowOptions { $0.defaultSize = size } }

    nonisolated public func defaultSize(width: CGFloat, height: CGFloat) -> some Scene { defaultSize(CGSize(width: width, height: height)) }

    /// Where a scene's windows first appear, in the screen's space for them.
    nonisolated public func defaultPosition(_ position: UnitPoint) -> some Scene { _finchWindowOptions { $0.defaultPosition = position } }
}
