// SPDX-License-Identifier: MIT OR Apache-2.0
//
// The first context menu interface, a menu as a value; and a menu of views for AppKit.

public import AppKit
public import SwiftUICore

@available(macOS, introduced: 10.15, deprecated: 100000.0, message: "Use `contextMenu(menuItems:)` instead.")
public struct ContextMenu<MenuItems> where MenuItems: View {
    var menuItems: MenuItems

    public init(@ViewBuilder menuItems: () -> MenuItems) { self.menuItems = menuItems() }
}

@available(*, unavailable) extension ContextMenu: Sendable {}

extension View {
    @available(macOS, introduced: 10.15, deprecated: 100000.0, message: "Use `contextMenu(menuItems:)` instead.")
    nonisolated public func contextMenu<MenuItems>(_ contextMenu: ContextMenu<MenuItems>?) -> some View where MenuItems: View {
        overlay(contextMenu.map { menu in _FinchContextMenuRegion(items: { _ in _finchMenuItemsOf(menu.menuItems) }) })
    }
}

/// The items of a view that has a body. Its state is the initial one, as there is no graph to
/// keep it; a view with an environment object, which can't be found here, has none.
@MainActor
private func menuContent<V: View>(_ view: V) -> Any {
    guard V.Body.self != Never.self, !(view is any _FinchMenuItems), !(view is any _FinchViewSequence), !(view is any _FinchModifiedView),
          !Mirror(reflecting: view).children.contains(where: { String(describing: type(of: $0.value)).hasPrefix("EnvironmentObject<") })
    else { return view }
    return menuContent(view.body)
}

/// An AppKit menu of a view's items. They are made as the menu is about to open, or asked for,
/// after the view has changed.
@available(macOS 14.4, *)
public class NSHostingMenu<Content>: NSMenu where Content: View {
    public init(rootView: Content) {
        self.rootView = rootView
        super.init(title: "")
        rebuild()
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public var rootView: Content {
        didSet { rebuild() }
    }

    private func rebuild() {
        removeAllItems()
        let menu = MainActor.assumeIsolated { _finchMenu(_finchMenuItemsOf(menuContent(rootView)), environment: EnvironmentValues()) }
        for item in menu.items {
            menu.removeItem(item)
            if item.keyEquivalent.isEmpty { item.keyEquivalentModifierMask = [] }
            addItem(item)
        }
    }

    /// The items as the state they show is now.
    public override func update() {
        MainActor.assumeIsolated { rebuild() }
        super.update()
    }
}

@available(*, unavailable) extension NSHostingMenu: @unchecked Sendable {}
