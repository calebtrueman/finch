// SPDX-License-Identifier: MIT OR Apache-2.0
//
// What a toolbar's content can be besides items: hidden content, a title's menu, the items every
// window has, and content behind a version check. A person can't customize Finch's toolbars yet,
// so what an app says of that is kept with the content and changes nothing.

import AppKit
public import Foundation
public import SwiftUICore

/// Toolbar content with its items changed.
private struct ChangedToolbarContent<Base: ToolbarContent>: ToolbarContent, _FinchToolbarItems {
    typealias Body = Never
    var base: Base
    var change: ([_FinchToolbarItem]) -> [_FinchToolbarItem]

    var _finchToolbarItems: [_FinchToolbarItem] { change(_finchToolbarItemsOf(base)) }
}

extension ChangedToolbarContent: CustomizableToolbarContent where Base: CustomizableToolbarContent {}

@available(macOS 15.0, *)
extension ToolbarContent {
    nonisolated public func hidden(_ hidden: Bool = true) -> some ToolbarContent {
        ChangedToolbarContent(base: self) { hidden ? [] : $0 }
    }
}

@available(macOS 15.0, *)
extension CustomizableToolbarContent {
    nonisolated public func hidden(_ hidden: Bool = true) -> some CustomizableToolbarContent {
        ChangedToolbarContent(base: self) { hidden ? [] : $0 }
    }
}

@available(macOS 26.0, *)
extension ToolbarContent {
    nonisolated public func sharedBackgroundVisibility(_ visibility: Visibility) -> some ToolbarContent {
        ChangedToolbarContent(base: self) { $0 }
    }
}

@available(macOS 26.0, *)
extension CustomizableToolbarContent {
    nonisolated public func sharedBackgroundVisibility(_ visibility: Visibility) -> some CustomizableToolbarContent {
        ChangedToolbarContent(base: self) { $0 }
    }
}

@available(macOS 13.0, *)
public struct ToolbarCustomizationBehavior: Sendable {
    enum Kind { case `default`, reorderable, disabled }
    var kind: Kind

    public static var `default`: ToolbarCustomizationBehavior { .init(kind: .default) }
    public static var reorderable: ToolbarCustomizationBehavior { .init(kind: .reorderable) }
    public static var disabled: ToolbarCustomizationBehavior { .init(kind: .disabled) }
}

@available(macOS 13.0, *)
public struct ToolbarCustomizationOptions: OptionSet, Sendable {
    public var rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static var alwaysAvailable: ToolbarCustomizationOptions { .init(rawValue: 1) }
}

extension CustomizableToolbarContent {
    @available(macOS 13.0, *)
    nonisolated public func customizationBehavior(_ behavior: ToolbarCustomizationBehavior) -> some CustomizableToolbarContent {
        ChangedToolbarContent(base: self) { $0 }
    }

    /// Content not there until a person adds it, which hidden content is.
    @available(macOS 13.0, *)
    @MainActor
    @preconcurrency
    public func defaultCustomization(_ defaultVisibility: Visibility = .automatic,
                                     options: ToolbarCustomizationOptions = []) -> some CustomizableToolbarContent {
        ChangedToolbarContent(base: self) { defaultVisibility == .hidden ? [] : $0 }
    }

    @available(macOS 13.0, *)
    @MainActor
    @preconcurrency
    public func defaultCustomization() -> some CustomizableToolbarContent {
        ChangedToolbarContent(base: self) { $0 }
    }
}

extension View {
    /// An item that takes no room while hidden.
    @available(macOS 15.0, *)
    nonisolated public func toolbarItemHidden(_ hidden: Bool = true) -> some View {
        Group(_finchContent: hidden ? nil : self)
    }

    @available(macOS 13.0, *)
    nonisolated public func toolbarTitleMenu<C>(@ViewBuilder content: () -> C) -> some View where C: View {
        let menu = ToolbarTitleMenu(content: content)
        return toolbar { menu }
    }
}

/// A menu of the window's title, beside it.
@available(macOS 13.0, *)
public struct ToolbarTitleMenu<Content>: ToolbarContent, CustomizableToolbarContent, _FinchToolbarItems where Content: View {
    var content: Content

    public init() where Content == EmptyView { content = EmptyView() }

    public init(@ViewBuilder content: () -> Content) { self.content = content() }

    public typealias Body = Never

    nonisolated public static func _makeToolbar(content: _GraphValue<ToolbarTitleMenu<Content>>, inputs: _ToolbarInputs) -> _ToolbarOutputs {
        _ToolbarOutputs()
    }

    var _finchToolbarItems: [_FinchToolbarItem] {
        // (without content it is the app's commands for the title, and Finch has none)
        if Content.self == EmptyView.self { return [] }
        return [_FinchToolbarItem(placement: .navigation, content: AnyView(
            Menu { content } label: { Image(systemName: "chevron.down") }))]
    }
}

@available(*, unavailable) extension ToolbarTitleMenu: Sendable {}

/// An item windows have by themselves, put where the app wants it. The title and the search
/// field stay in their places.
@available(macOS 26.0, *)
public struct DefaultToolbarItem: ToolbarContent {
    var kind: ToolbarDefaultItemKind
    var placement: ToolbarItemPlacement

    public init(kind: ToolbarDefaultItemKind, placement: ToolbarItemPlacement = .automatic) {
        self.kind = kind
        self.placement = placement
    }

    @MainActor
    @preconcurrency
    public var body: some ToolbarContent {
        if kind.kind == .sidebarToggle {
            ToolbarItem(placement: placement) {
                Button {
                    NSApp.sendAction(#selector(NSSplitViewController.toggleSidebar(_:)), to: nil, from: nil)
                } label: {
                    Image(systemName: "sidebar.left")
                }
            }
        }
    }
}

@available(*, unavailable) extension DefaultToolbarItem: Sendable {}

@available(macOS 13.0, *)
extension ToolbarItemPlacement {
    @available(macOS, introduced: 13.0, deprecated: 14.0, renamed: "accessoryBar")
    public init<ID>(id: ID) where ID: Hashable { self.init(kind: .accessory(AnyHashable(id))) }

    /// A bar under the toolbar. Finch puts its items at the toolbar's trailing end.
    @available(macOS 14.0, *)
    public static func accessoryBar<ID>(id: ID) -> ToolbarItemPlacement where ID: Hashable {
        .init(kind: .accessory(AnyHashable(id)))
    }
}

// MARK: - Content behind a version check

@available(macOS 14.5, *)
@usableFromInline
@frozen
struct LimitedAvailabilityToolbarContent: ToolbarContent, CustomizableToolbarContent, _FinchToolbarItems {
    public typealias Body = Never
    let storage: LimitedAvailabilityToolbarContentStorageBase

    @usableFromInline
    init(erasing content: some ToolbarContent) { storage = LimitedAvailabilityToolbarContentStorage(content) }

    nonisolated public static func _makeToolbar(content: _GraphValue<LimitedAvailabilityToolbarContent>, inputs: _ToolbarInputs) -> _ToolbarOutputs {
        _ToolbarOutputs()
    }

    var _finchToolbarItems: [_FinchToolbarItem] { storage.items }
}

@available(*, unavailable) extension LimitedAvailabilityToolbarContent: Sendable {}

@available(macOS 14.5, *)
@usableFromInline
class LimitedAvailabilityToolbarContentStorageBase {
    @MainActor var items: [_FinchToolbarItem] { [] }
    init() {}
    @usableFromInline deinit {}
}

@available(*, unavailable) extension LimitedAvailabilityToolbarContentStorageBase: Sendable {}

@available(macOS 14.5, *)
private final class LimitedAvailabilityToolbarContentStorage<Content: ToolbarContent>: LimitedAvailabilityToolbarContentStorageBase {
    let content: Content
    init(_ content: Content) { self.content = content }
    override var items: [_FinchToolbarItem] { _finchToolbarItemsOf(content) }
}

@available(macOS 14.5, *)
extension ToolbarContentBuilder {
    public static func buildLimitedAvailability(_ content: any ToolbarContent) -> some ToolbarContent {
        LimitedAvailabilityToolbarContent(erasing: content)
    }

    public static func buildLimitedAvailability(_ content: any CustomizableToolbarContent) -> some CustomizableToolbarContent {
        LimitedAvailabilityToolbarContent(erasing: content)
    }
}

@available(macOS 14.5, *)
@usableFromInline
@frozen
struct LimitedAvailabilityTableColumnContent<TableRowValue, TableColumnSortComparator>: TableColumnContent, _FinchTableColumns
    where TableRowValue: Identifiable, TableColumnSortComparator: SortComparator {
    public typealias TableRowValue = TableRowValue
    public typealias TableColumnSortComparator = TableColumnSortComparator
    public typealias TableColumnBody = Never
    let storage: LimitedAvailabilityTableColumnContentStorageBase<TableRowValue, TableColumnSortComparator>

    @usableFromInline
    init(erasing content: some TableColumnContent<TableRowValue, TableColumnSortComparator>) {
        storage = LimitedAvailabilityTableColumnContentStorage(content)
    }

    nonisolated public static func _makeContent(content: _GraphValue<LimitedAvailabilityTableColumnContent>,
                                                inputs: _TableColumnInputs) -> _TableColumnOutputs { _TableColumnOutputs() }

    nonisolated public var tableColumnBody: Never { fatalError() }

    func _finchColumns<Value>(of type: Value.Type) -> [_FinchTableColumn<Value>] { _finchTableColumnsOf(storage.content, type) }
}

@available(*, unavailable) extension LimitedAvailabilityTableColumnContent: Sendable {}

@available(macOS 14.5, *)
@usableFromInline
class LimitedAvailabilityTableColumnContentStorageBase<TableRowValue, TableColumnSortComparator>
    where TableRowValue: Identifiable, TableColumnSortComparator: SortComparator {
    var content: Any { () }
    init() {}
    @usableFromInline deinit {}
}

@available(*, unavailable) extension LimitedAvailabilityTableColumnContentStorageBase: Sendable {}

@available(macOS 14.5, *)
private final class LimitedAvailabilityTableColumnContentStorage<Content: TableColumnContent>:
    LimitedAvailabilityTableColumnContentStorageBase<Content.TableRowValue, Content.TableColumnSortComparator> {
    let columns: Content
    init(_ columns: Content) { self.columns = columns }
    override var content: Any { columns }
}

@available(macOS 14.5, *)
extension TableColumnBuilder {
    public static func buildLimitedAvailability(_ content: any TableColumnContent<RowValue, Sort>) -> some TableColumnContent<RowValue, Sort> {
        LimitedAvailabilityTableColumnContent<_, _>(erasing: content)
    }

    @_disfavoredOverload
    public static func buildLimitedAvailability(_ content: any TableColumnContent<RowValue, Never>) -> some TableColumnContent<RowValue, Never> {
        LimitedAvailabilityTableColumnContent<_, _>(erasing: content)
    }
}
