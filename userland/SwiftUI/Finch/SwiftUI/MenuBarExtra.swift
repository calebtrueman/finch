// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Items at the end of the menu bar, and alerts of the app itself, as scenes, to Apple's
// interface: an AppKit status item that shows a menu or a window of the content, and an
// NSAlert run apart from any window.

import AppKit
public import DeveloperToolsSupport
public import Foundation
public import SwiftUICore

// MARK: - Styles

@available(macOS 13.0, *)
public struct _MenuBarExtraValue<Style> where Style: MenuBarExtraStyle {}

@available(macOS 13.0, *)
public protocol MenuBarExtraStyle {
    associatedtype _Body: View
    func _makeMenuBarExtra(_ value: _MenuBarExtraValue<Self>) -> _MenuBarExtraValue<Self>
}

@available(macOS 13.0, *)
public struct AutomaticMenuBarExtraStyle: MenuBarExtraStyle {
    public typealias _Body = Never
    public init() {}
    public func _makeMenuBarExtra(_ value: _MenuBarExtraValue<AutomaticMenuBarExtraStyle>) -> _MenuBarExtraValue<AutomaticMenuBarExtraStyle> { value }
}

@available(*, unavailable) extension AutomaticMenuBarExtraStyle: Sendable {}

@available(macOS 13.0, *)
public struct PullDownMenuBarExtraStyle: MenuBarExtraStyle {
    public typealias _Body = Never
    public init() {}
    public func _makeMenuBarExtra(_ value: _MenuBarExtraValue<PullDownMenuBarExtraStyle>) -> _MenuBarExtraValue<PullDownMenuBarExtraStyle> { value }
}

@available(*, unavailable) extension PullDownMenuBarExtraStyle: Sendable {}

@available(macOS 13.0, *)
public struct WindowMenuBarExtraStyle: MenuBarExtraStyle {
    public typealias _Body = Never
    public init() {}
    public func _makeMenuBarExtra(_ value: _MenuBarExtraValue<WindowMenuBarExtraStyle>) -> _MenuBarExtraValue<WindowMenuBarExtraStyle> { value }
}

@available(*, unavailable) extension WindowMenuBarExtraStyle: Sendable {}

@available(macOS 13.0, *)
extension MenuBarExtraStyle where Self == AutomaticMenuBarExtraStyle {
    public static var automatic: AutomaticMenuBarExtraStyle { .init() }
}

@available(macOS 13.0, *)
extension MenuBarExtraStyle where Self == PullDownMenuBarExtraStyle {
    public static var menu: PullDownMenuBarExtraStyle { .init() }
}

@available(macOS 13.0, *)
extension MenuBarExtraStyle where Self == WindowMenuBarExtraStyle {
    public static var window: WindowMenuBarExtraStyle { .init() }
}

private struct _FinchMenuBarExtraWindowKey: EnvironmentKey {
    static var defaultValue: Bool { false }
}

extension EnvironmentValues {
    fileprivate var _finchMenuBarExtraShowsWindow: Bool {
        get { self[_FinchMenuBarExtraWindowKey.self] }
        set { self[_FinchMenuBarExtraWindowKey.self] = newValue }
    }
}

@available(macOS 13.0, *)
extension Scene {
    nonisolated public func menuBarExtraStyle<S>(_ style: S) -> some Scene where S: MenuBarExtraStyle {
        transformEnvironment(\._finchMenuBarExtraShowsWindow) { $0 = style is WindowMenuBarExtraStyle }
    }
}

// MARK: - The item

/// The status item of a MenuBarExtra, and the window under it.
@MainActor
private final class _FinchStatusItem: NSObject, NSMenuDelegate, NSWindowDelegate {
    private var item: NSStatusItem?
    private var panel: NSPanel?
    private var label: AnyView = AnyView(EmptyView())
    private var content: Any = EmptyView()
    private var contentView = AnyView(EmptyView())
    private var environment = EnvironmentValues()
    private var isScheduled = false
    private var isInserted: Binding<Bool>?
    private var showsWindow = false

    final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { close() }
    }

    /// After the update of the scene, which can't make views' graphs of its own.
    func update<Label: View, Content: View>(label: Label, content: Content, isInserted: Binding<Bool>?, environment: EnvironmentValues) {
        self.label = AnyView(label)
        self.content = content
        contentView = AnyView(content)
        self.isInserted = isInserted
        self.environment = environment
        showsWindow = environment._finchMenuBarExtraShowsWindow
        guard !isScheduled else { return }
        isScheduled = true
        DispatchQueue.main.async { [self] in
            isScheduled = false
            apply()
        }
    }

    private func apply() {
        guard isInserted?.wrappedValue ?? true else {
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            return
        }
        let item = item ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.item = item
        guard let button = item.button else { return }
        // a label's image without its title, as Apple's
        let title = _finchOptionTitles(label).first ?? nil
        let renderer = ImageRenderer(content: label.labelStyle(.iconOnly).font(.system(size: 13)).foregroundStyle(.black)
            ._finchInheriting(environment))
        renderer.scale = 2
        if let image = renderer.nsImage {
            image.isTemplate = true
            button.image = image
            button.title = ""
        }
        button.setAccessibilityLabel(title?._resolveText(in: environment))
        if showsWindow {
            item.menu = nil
            button.target = self
            button.action = #selector(toggleWindow(_:))
            (panel?.contentView as? NSHostingView<AnyView>)?.rootView = windowContent
        } else {
            let menu = NSMenu()
            menu.delegate = self
            item.menu = menu
        }
    }

    private var windowContent: AnyView { AnyView(contentView._finchInheriting(environment)) }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let made = _finchMenu(_finchMenuItemsOf(content), environment: environment), items = made.items
        made.removeAllItems()
        menu.removeAllItems()
        items.forEach(menu.addItem)
    }

    @objc private func toggleWindow(_ sender: Any?) {
        if let panel, panel.isVisible { return panel.close() }
        guard let button = item?.button, let anchor = button.window else { return }
        let hosting = NSHostingView(rootView: windowContent)
        let size = hosting.fittingSize
        let panel = Panel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.level = .popUpMenu
        panel.contentView = hosting
        panel.delegate = self
        let place = anchor.convertToScreen(button.convert(button.bounds, to: nil))
        var x = place.minX
        if let screen = anchor.screen { x = min(x, screen.visibleFrame.maxX - size.width) }
        panel.setFrameOrigin(NSPoint(x: x, y: place.minY - size.height))
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func windowDidResignKey(_ notification: Notification) { panel?.close() }
}

@available(macOS 13.0, *)
public struct MenuBarExtra<Label, Content>: Scene where Label: View, Content: View {
    var isInserted: Binding<Bool>?
    var content: Content
    var label: Label
    @State private var item = MainActor.assumeIsolated { _FinchStatusItem() }
    @Environment(\.self) private var environment

    public init(isInserted: Binding<Bool>, @ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) {
        self.isInserted = isInserted
        self.content = content()
        self.label = label()
    }

    public init(@ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) {
        self.content = content()
        self.label = label()
    }

    @MainActor
    @preconcurrency
    public var body: some Scene {
        item.update(label: label, content: content, isInserted: isInserted, environment: environment)
        return _FinchEmptyScene()
    }
}

@available(*, unavailable) extension MenuBarExtra: Sendable {}

@available(macOS 13.0, *)
extension MenuBarExtra where Label == Text {
    nonisolated public init(_ titleKey: LocalizedStringKey, isInserted: Binding<Bool>, @ViewBuilder content: () -> Content) {
        self.init(isInserted: isInserted, content: content) { Text(titleKey) }
    }

    @_disfavoredOverload
    nonisolated public init(_ titleResource: LocalizedStringResource, isInserted: Binding<Bool>, @ViewBuilder content: () -> Content) {
        self.init(isInserted: isInserted, content: content) { Text(titleResource) }
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, isInserted: Binding<Bool>, @ViewBuilder content: () -> Content) where S: StringProtocol {
        self.init(isInserted: isInserted, content: content) { Text(title) }
    }

    nonisolated public init(_ titleKey: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.init(content: content) { Text(titleKey) }
    }

    @_disfavoredOverload
    nonisolated public init(_ titleResource: LocalizedStringResource, @ViewBuilder content: () -> Content) {
        self.init(content: content) { Text(titleResource) }
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, @ViewBuilder content: () -> Content) where S: StringProtocol {
        self.init(content: content) { Text(title) }
    }
}

@available(macOS 13.0, *)
extension MenuBarExtra where Label == SwiftUI.Label<Text, Image> {
    nonisolated public init(_ titleKey: LocalizedStringKey, image: String, isInserted: Binding<Bool>, @ViewBuilder content: () -> Content) {
        self.init(isInserted: isInserted, content: content) { SwiftUI.Label(titleKey, image: image) }
    }

    @_disfavoredOverload
    nonisolated public init(_ titleResource: LocalizedStringResource, image: String, isInserted: Binding<Bool>, @ViewBuilder content: () -> Content) {
        self.init(isInserted: isInserted, content: content) { SwiftUI.Label { Text(titleResource) } icon: { Image(image) } }
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, image: String, isInserted: Binding<Bool>, @ViewBuilder content: () -> Content) where S: StringProtocol {
        self.init(isInserted: isInserted, content: content) { SwiftUI.Label(title, image: image) }
    }

    nonisolated public init(_ titleKey: LocalizedStringKey, image: String, @ViewBuilder content: () -> Content) {
        self.init(content: content) { SwiftUI.Label(titleKey, image: image) }
    }

    @_disfavoredOverload
    nonisolated public init(_ titleResource: LocalizedStringResource, image: String, @ViewBuilder content: () -> Content) {
        self.init(content: content) { SwiftUI.Label { Text(titleResource) } icon: { Image(image) } }
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, image: String, @ViewBuilder content: () -> Content) where S: StringProtocol {
        self.init(content: content) { SwiftUI.Label(title, image: image) }
    }

    nonisolated public init(_ titleKey: LocalizedStringKey, systemImage: String, isInserted: Binding<Bool>, @ViewBuilder content: () -> Content) {
        self.init(isInserted: isInserted, content: content) { SwiftUI.Label(titleKey, systemImage: systemImage) }
    }

    @_disfavoredOverload
    nonisolated public init(_ titleResource: LocalizedStringResource, systemImage: String, isInserted: Binding<Bool>, @ViewBuilder content: () -> Content) {
        self.init(isInserted: isInserted, content: content) { SwiftUI.Label { Text(titleResource) } icon: { Image(systemName: systemImage) } }
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, systemImage: String, isInserted: Binding<Bool>, @ViewBuilder content: () -> Content) where S: StringProtocol {
        self.init(isInserted: isInserted, content: content) { SwiftUI.Label(title, systemImage: systemImage) }
    }

    nonisolated public init(_ titleKey: LocalizedStringKey, systemImage: String, @ViewBuilder content: () -> Content) {
        self.init(content: content) { SwiftUI.Label(titleKey, systemImage: systemImage) }
    }

    @_disfavoredOverload
    nonisolated public init(_ titleResource: LocalizedStringResource, systemImage: String, @ViewBuilder content: () -> Content) {
        self.init(content: content) { SwiftUI.Label { Text(titleResource) } icon: { Image(systemName: systemImage) } }
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, systemImage: String, @ViewBuilder content: () -> Content) where S: StringProtocol {
        self.init(content: content) { SwiftUI.Label(title, systemImage: systemImage) }
    }

    nonisolated public init(_ titleKey: LocalizedStringKey, image: ImageResource, isInserted: Binding<Bool>, @ViewBuilder content: () -> Content) {
        self.init(isInserted: isInserted, content: content) { SwiftUI.Label(titleKey, image: image) }
    }

    @_disfavoredOverload
    nonisolated public init(_ titleResource: LocalizedStringResource, image: ImageResource, isInserted: Binding<Bool>, @ViewBuilder content: () -> Content) {
        self.init(isInserted: isInserted, content: content) { SwiftUI.Label { Text(titleResource) } icon: { Image(image) } }
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, image: ImageResource, isInserted: Binding<Bool>, @ViewBuilder content: () -> Content) where S: StringProtocol {
        self.init(isInserted: isInserted, content: content) { SwiftUI.Label(title, image: image) }
    }

    nonisolated public init(_ titleKey: LocalizedStringKey, image: ImageResource, @ViewBuilder content: () -> Content) {
        self.init(content: content) { SwiftUI.Label(titleKey, image: image) }
    }

    @_disfavoredOverload
    nonisolated public init(_ titleResource: LocalizedStringResource, image: ImageResource, @ViewBuilder content: () -> Content) {
        self.init(content: content) { SwiftUI.Label { Text(titleResource) } icon: { Image(image) } }
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, image: ImageResource, @ViewBuilder content: () -> Content) where S: StringProtocol {
        self.init(content: content) { SwiftUI.Label(title, image: image) }
    }
}

// MARK: - Alerts of the app

/// Runs the alerts of AlertScenes, once each time one is presented.
@MainActor
private final class _FinchSceneAlert {
    private var isShowing = false

    func update(isPresented: Binding<Bool>, title: Text, message: Text?, buttons: @escaping () -> [_FinchAlertButton], environment: EnvironmentValues) {
        guard isPresented.wrappedValue, !isShowing else { return }
        isShowing = true
        DispatchQueue.main.async { [self] in
            let alert = NSAlert(), options = environment._finchDialogOptions, buttons = buttons()
            alert.messageText = title._resolveText(in: environment)
            alert.informativeText = message?._resolveText(in: environment) ?? ""
            for button in buttons {
                let title = button.title?._resolveText(in: environment) ?? button.fallback
                let added = alert.addButton(withTitle: title.isEmpty && button.isCancel ? "Cancel" : title)
                added.hasDestructiveAction = button.isDestructive
                if button.isCancel { added.keyEquivalent = "\u{1b}" }
            }
            options.apply(to: alert, environment: environment)
            let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            options.finish(alert)
            isPresented.wrappedValue = false
            isShowing = false
            if buttons.indices.contains(index) { buttons[index].action() }
        }
    }
}

@available(macOS 15.0, *)
public struct AlertScene<Actions, Message>: Scene where Actions: View, Message: View {
    var title: Text
    var isPresented: Binding<Bool>
    var actions: Actions?
    var message: Message?
    @State private var alert = MainActor.assumeIsolated { _FinchSceneAlert() }
    @Environment(\.self) private var environment

    init(title: Text, isPresented: Binding<Bool>, actions: Actions?, message: Message?) {
        self.title = title
        self.isPresented = isPresented
        self.actions = actions
        self.message = message
    }

    @MainActor
    @preconcurrency
    public var body: some Scene {
        if let actions {
            alert.update(isPresented: isPresented, title: title, message: message.flatMap { _finchMessageText($0) },
                         buttons: { _FinchAlertButton.of(actions) }, environment: environment)
        }
        return _FinchEmptyScene()
    }
}

@available(*, unavailable) extension AlertScene: Sendable {}

@available(macOS 15.0, *)
extension AlertScene {
    public init(_ titleKey: LocalizedStringKey, isPresented: Binding<Bool>,
                @ViewBuilder actions: () -> Actions) where Message == EmptyView {
        self.init(title: Text(titleKey), isPresented: isPresented, actions: actions(), message: nil)
    }

    @_disfavoredOverload
    public init(_ titleResource: LocalizedStringResource, isPresented: Binding<Bool>,
                @ViewBuilder actions: () -> Actions) where Message == EmptyView {
        self.init(title: Text(titleResource), isPresented: isPresented, actions: actions(), message: nil)
    }

    @_disfavoredOverload
    public init<S>(_ title: S, isPresented: Binding<Bool>,
                @ViewBuilder actions: () -> Actions) where Message == EmptyView, S: StringProtocol {
        self.init(title: Text(title), isPresented: isPresented, actions: actions(), message: nil)
    }

    public init(_ title: Text, isPresented: Binding<Bool>,
                @ViewBuilder actions: () -> Actions) where Message == EmptyView {
        self.init(title: title, isPresented: isPresented, actions: actions(), message: nil)
    }

    public init(_ titleKey: LocalizedStringKey, isPresented: Binding<Bool>,
                @ViewBuilder actions: () -> Actions, @ViewBuilder message: () -> Message) {
        self.init(title: Text(titleKey), isPresented: isPresented, actions: actions(), message: message())
    }

    @_disfavoredOverload
    public init(_ titleResource: LocalizedStringResource, isPresented: Binding<Bool>,
                @ViewBuilder actions: () -> Actions, @ViewBuilder message: () -> Message) {
        self.init(title: Text(titleResource), isPresented: isPresented, actions: actions(), message: message())
    }

    @_disfavoredOverload
    public init<S>(_ title: S, isPresented: Binding<Bool>,
                @ViewBuilder actions: () -> Actions, @ViewBuilder message: () -> Message) where S: StringProtocol {
        self.init(title: Text(title), isPresented: isPresented, actions: actions(), message: message())
    }

    public init(_ title: Text, isPresented: Binding<Bool>,
                @ViewBuilder actions: () -> Actions, @ViewBuilder message: () -> Message) {
        self.init(title: title, isPresented: isPresented, actions: actions(), message: message())
    }

    public init<T>(_ titleKey: LocalizedStringKey, isPresented: Binding<Bool>, presenting data: T?,
                @ViewBuilder actions: (T) -> Actions) where Message == EmptyView {
        self.init(title: Text(titleKey), isPresented: isPresented, actions: data.map { actions($0) }, message: nil)
    }

    @_disfavoredOverload
    public init<T>(_ titleResource: LocalizedStringResource, isPresented: Binding<Bool>, presenting data: T?,
                @ViewBuilder actions: (T) -> Actions) where Message == EmptyView {
        self.init(title: Text(titleResource), isPresented: isPresented, actions: data.map { actions($0) }, message: nil)
    }

    @_disfavoredOverload
    public init<S, T>(_ title: S, isPresented: Binding<Bool>, presenting data: T?,
                @ViewBuilder actions: (T) -> Actions) where Message == EmptyView, S: StringProtocol {
        self.init(title: Text(title), isPresented: isPresented, actions: data.map { actions($0) }, message: nil)
    }

    public init<T>(_ title: Text, isPresented: Binding<Bool>, presenting data: T?,
                @ViewBuilder actions: (T) -> Actions) where Message == EmptyView {
        self.init(title: title, isPresented: isPresented, actions: data.map { actions($0) }, message: nil)
    }

    public init<T>(_ titleKey: LocalizedStringKey, isPresented: Binding<Bool>, presenting data: T?,
                @ViewBuilder actions: (T) -> Actions, @ViewBuilder message: (T) -> Message) {
        self.init(title: Text(titleKey), isPresented: isPresented, actions: data.map { actions($0) }, message: data.map { message($0) })
    }

    @_disfavoredOverload
    public init<T>(_ titleResource: LocalizedStringResource, isPresented: Binding<Bool>, presenting data: T?,
                @ViewBuilder actions: (T) -> Actions, @ViewBuilder message: (T) -> Message) {
        self.init(title: Text(titleResource), isPresented: isPresented, actions: data.map { actions($0) }, message: data.map { message($0) })
    }

    @_disfavoredOverload
    public init<S, T>(_ title: S, isPresented: Binding<Bool>, presenting data: T?,
                @ViewBuilder actions: (T) -> Actions, @ViewBuilder message: (T) -> Message) where S: StringProtocol {
        self.init(title: Text(title), isPresented: isPresented, actions: data.map { actions($0) }, message: data.map { message($0) })
    }

    public init<T>(_ title: Text, isPresented: Binding<Bool>, presenting data: T?,
                @ViewBuilder actions: (T) -> Actions, @ViewBuilder message: (T) -> Message) {
        self.init(title: title, isPresented: isPresented, actions: data.map { actions($0) }, message: data.map { message($0) })
    }
}
