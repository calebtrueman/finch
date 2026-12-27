// SPDX-License-Identifier: MIT OR Apache-2.0
//
// A table's rows beyond the plain ones, to Apple's interface: rows from ForEach, groups and
// sections with header rows, outlines and disclosure rows, and the modifiers of rows. As the
// rest of the table, rows are read from the content: each becomes a `_FinchTableRow`, which
// says what the row shows, the rows it discloses, and what its modifiers added.

public import Foundation
import AppKit
public import CoreTransferable
import OpenAttributeGraphShims
public import UniformTypeIdentifiers
@_spi(ForOpenSwiftUIOnly)
public import SwiftUICore

// MARK: - The rows read

@MainActor
struct _FinchTableRow {
    /// The row's value, or nil for a section's header.
    var value: Any?
    var header: AnyView?
    /// The rows under it, when it can disclose any; without a binding the table remembers.
    var children: (() -> [_FinchTableRow])?
    var isExpanded: Binding<Bool>?
    /// Which element of the outermost ForEach the row comes from.
    var element = 0

    var isSelectionDisabled = false
    var contextMenu: AnyView?
    var onHover: [(Bool) -> Void] = []
    var itemProvider: (() -> NSItemProvider?)?
    var drop: (types: [UTType], action: ([NSItemProvider]) -> Void)?
    var insertion: (types: [UTType], action: (Int, [NSItemProvider]) -> Void)?
}

@MainActor
protocol _FinchTableRows {
    var _finchRows: [_FinchTableRow] { get }
}

@MainActor
func _finchTableRowsOf(_ content: Any) -> [_FinchTableRow] {
    if let rows = content as? _FinchTableRows { return rows._finchRows }
    func body<R: TableRowContent>(_ rows: R) -> [_FinchTableRow] {
        R.TableRowBody.self == Never.self ? [] : _finchTableRowsOf(rows.tableRowBody)
    }
    return (content as? any TableRowContent).map { body($0) } ?? []
}

/// Rows already read, as content.
struct _FinchReadRows<Value: Identifiable>: TableRowContent, _FinchTableRows {
    typealias TableRowValue = Value
    typealias TableRowBody = Never

    var _finchRows: [_FinchTableRow]
}

extension TableRow: _FinchTableRows {
    var _finchRows: [_FinchTableRow] { [_FinchTableRow(value: value)] }
}

extension TableForEachContent: _FinchTableRows {
    var _finchRows: [_FinchTableRow] { data.map { _FinchTableRow(value: $0) } }
}

extension TupleTableRowContent: _FinchTableRows {
    var _finchRows: [_FinchTableRow] {
        if let rows = value as? [Any] { return rows.flatMap(_finchTableRowsOf) }
        return Mirror(reflecting: value).children.flatMap { _finchTableRowsOf($0.value) }
    }
}

extension Optional: _FinchTableRows {
    var _finchRows: [_FinchTableRow] { map { _finchTableRowsOf($0) } ?? [] }
}

extension _ConditionalContent: _FinchTableRows {
    var _finchRows: [_FinchTableRow] {
        switch storage {
        case let .trueContent(content): _finchTableRowsOf(content)
        case let .falseContent(content): _finchTableRowsOf(content)
        }
    }
}

// MARK: - Groups and ForEach

@available(OpenSwiftUI_v3_0, *)
extension Group: TableColumnContent where Content: TableColumnContent {
    public typealias TableRowValue = Content.TableRowValue
    public typealias TableColumnSortComparator = Content.TableColumnSortComparator
    public typealias TableColumnBody = Never

    nonisolated public init<R, C>(@TableColumnBuilder<R, C> content: () -> Content)
        where R == Content.TableRowValue, C == Content.TableColumnSortComparator {
        self.init(_finchContent: content())
    }

    nonisolated public static func _makeContent(content: _GraphValue<Group<Content>>, inputs: _TableColumnInputs) -> _TableColumnOutputs {
        _TableColumnOutputs()
    }
}

extension Group: _FinchTableColumns where Content: TableColumnContent {
    func _finchColumns<Value>(of type: Value.Type) -> [_FinchTableColumn<Value>] { _finchTableColumnsOf(content, type) }
}

@available(OpenSwiftUI_v3_0, *)
extension Group: TableRowContent where Content: TableRowContent {
    public typealias TableRowValue = Content.TableRowValue
    public typealias TableRowBody = Never

    nonisolated public init<R>(@TableRowBuilder<R> content: () -> Content) where R == Content.TableRowValue {
        self.init(_finchContent: content())
    }

    nonisolated public static func _makeRows(content: _GraphValue<Group<Content>>, inputs: _TableRowInputs) -> _TableRowOutputs {
        _TableRowOutputs()
    }

    nonisolated public static func _tableRowCount(inputs: _TableRowInputs) -> Int? { Content._tableRowCount(inputs: inputs) }

    nonisolated public static func _containsOutlineSymbol(inputs: _TableRowInputs) -> Bool {
        Content._containsOutlineSymbol(inputs: inputs)
    }
}

extension Group: _FinchTableRows where Content: TableRowContent {
    var _finchRows: [_FinchTableRow] { _finchTableRowsOf(content) }
}

/// Rows made from data, which rows can be dropped between.
@available(OpenSwiftUI_v3_0, *)
public protocol DynamicTableRowContent: TableRowContent {
    associatedtype Data: Collection

    var data: Self.Data { get }
}

@available(OpenSwiftUI_v3_0, *)
extension ForEach: TableRowContent where Content: TableRowContent {
    public typealias TableRowValue = Content.TableRowValue
    public typealias TableRowBody = Never

    nonisolated public static func _makeRows(content: _GraphValue<ForEach<Data, ID, Content>>, inputs: _TableRowInputs) -> _TableRowOutputs {
        _TableRowOutputs()
    }

    nonisolated public static func _containsOutlineSymbol(inputs: _TableRowInputs) -> Bool {
        Content._containsOutlineSymbol(inputs: inputs)
    }

    nonisolated public init<V>(_ data: Data, @TableRowBuilder<V> content: @escaping (Data.Element) -> Content)
        where ID == Data.Element.ID, V == Content.TableRowValue, Data.Element: Identifiable {
        self.init(data, idGenerator: .keyPath(\Data.Element.id), content: content)
    }

    nonisolated public init<V>(_ data: Data, id: KeyPath<Data.Element, ID>, @TableRowBuilder<V> content: @escaping (Data.Element) -> Content)
        where V == Content.TableRowValue {
        self.init(data, idGenerator: .keyPath(id), content: content)
    }

    nonisolated public init(_ data: Data)
        where ID == Data.Element.ID, Content == TableRow<Data.Element>, Data.Element: Identifiable {
        self.init(data, idGenerator: .keyPath(\Data.Element.id)) { value in MainActor.assumeIsolated { TableRow(value) } }
    }

    nonisolated public init<V>(_ data: Range<Int>, @TableRowBuilder<V> content: @escaping (Int) -> Content)
        where Data == Range<Int>, ID == Int, V == Content.TableRowValue {
        self.init(data, idGenerator: .keyPath(\.self), content: content)
    }
}

@available(OpenSwiftUI_v3_0, *)
extension ForEach: DynamicTableRowContent where Content: TableRowContent {}

@available(OpenSwiftUI_v3_0, *)
extension ForEach where Content: TableRowContent {
    @available(*, unavailable, message: "This symbol only exists for ABI compatibility and should never be used directly.")
    @usableFromInline
    init(_ data: Data, @TableRowBuilder<Data.Element> content: @escaping (Data.Element) -> Content)
        where ID == Data.Element.ID, Data.Element == Content.TableRowValue {
        self.init(data, idGenerator: .keyPath(\Data.Element.id), content: content)
    }
}

extension ForEach: _FinchTableRows where Content: TableRowContent {
    var _finchRows: [_FinchTableRow] {
        data.enumerated().flatMap { index, element in
            _finchTableRowsOf(content(element)).map {
                var row = $0
                row.element = index
                return row
            }
        }
    }
}

// MARK: - Sections

@available(OpenSwiftUI_v4_0, *)
public struct EmptyTableRowContent<Value> where Value: Identifiable {
    public typealias TableRowValue = Value
    public typealias TableRowBody = Never

    nonisolated init() {}
}

@available(OpenSwiftUI_v4_0, *)
extension EmptyTableRowContent: TableRowContent {
    nonisolated public static func _makeRows(content: _GraphValue<EmptyTableRowContent<Value>>, inputs: _TableRowInputs) -> _TableRowOutputs {
        _TableRowOutputs()
    }

    nonisolated public static func _tableRowCount(inputs: _TableRowInputs) -> Int? { 0 }

    nonisolated public static func _containsOutlineSymbol(inputs: _TableRowInputs) -> Bool { false }
}

@available(*, unavailable) extension EmptyTableRowContent: Sendable {}

@available(OpenSwiftUI_v4_0, *)
public struct TableHeaderRowContent<Value, Content>: TableRowContent where Value: Identifiable, Content: View {
    public typealias TableRowValue = Value

    var content: Content

    nonisolated init(content: Content) { self.content = content }

    @MainActor
    @preconcurrency
    public var tableRowBody: some TableRowContent {
        _FinchReadRows<Value>(_finchRows: [_FinchTableRow(header: AnyView(content))])
    }

    nonisolated public static func _containsOutlineSymbol(inputs: _TableRowInputs) -> Bool { false }
}

@available(*, unavailable) extension TableHeaderRowContent: Sendable {}

@available(OpenSwiftUI_v4_0, *)
extension Section: TableRowContent where Parent: TableRowContent, Content: TableRowContent, Footer: TableRowContent {
    public typealias TableRowValue = Content.TableRowValue
    public typealias TableRowBody = Never

    nonisolated public static func _makeRows(content: _GraphValue<Section<Parent, Content, Footer>>, inputs: _TableRowInputs) -> _TableRowOutputs {
        _TableRowOutputs()
    }

    nonisolated public static func _tableRowCount(inputs: _TableRowInputs) -> Int? { nil }

    nonisolated public static func _containsOutlineSymbol(inputs: _TableRowInputs) -> Bool {
        Content._containsOutlineSymbol(inputs: inputs)
    }

    nonisolated public init<V, H>(@TableRowBuilder<V> content: () -> Content, @ViewBuilder header: () -> H)
        where Parent == TableHeaderRowContent<V, H>, Footer == EmptyTableRowContent<V>, V == Content.TableRowValue, H: View {
        self.init(header: TableHeaderRowContent(content: header()), content: content(), footer: EmptyTableRowContent(), isExpanded: nil)
    }

    nonisolated public init<V>(_ titleKey: LocalizedStringKey, @TableRowBuilder<V> content: () -> Content)
        where Parent == TableHeaderRowContent<V, Text>, Footer == EmptyTableRowContent<V>, V == Content.TableRowValue {
        self.init(content: content, header: { Text(titleKey) })
    }

    @_disfavoredOverload
    nonisolated public init<V>(_ titleResource: LocalizedStringResource, @TableRowBuilder<V> content: () -> Content)
        where Parent == TableHeaderRowContent<V, Text>, Footer == EmptyTableRowContent<V>, V == Content.TableRowValue {
        self.init(content: content, header: { Text(titleResource) })
    }

    @_disfavoredOverload
    nonisolated public init<V, S>(_ title: S, @TableRowBuilder<V> content: () -> Content)
        where Parent == TableHeaderRowContent<V, Text>, Footer == EmptyTableRowContent<V>, V == Content.TableRowValue, S: StringProtocol {
        self.init(content: content, header: { Text(title) })
    }

    nonisolated public init<V>(@TableRowBuilder<V> content: () -> Content)
        where Parent == EmptyTableRowContent<V>, Footer == EmptyTableRowContent<V>, V == Content.TableRowValue {
        self.init(header: EmptyTableRowContent(), content: content(), footer: EmptyTableRowContent(), isExpanded: nil)
    }
}

@available(macOS 14.0, *)
extension Section where Parent: TableRowContent, Content: TableRowContent {
    nonisolated public init<V, H>(isExpanded: Binding<Bool>, @TableRowBuilder<V> content: () -> Content, @ViewBuilder header: () -> H)
        where Parent == TableHeaderRowContent<V, H>, Footer == EmptyTableRowContent<V>, V == Content.TableRowValue, H: View {
        self.init(header: TableHeaderRowContent(content: header()), content: content(), footer: EmptyTableRowContent(),
                  isExpanded: isExpanded)
    }

    nonisolated public init<V>(_ titleKey: LocalizedStringKey, isExpanded: Binding<Bool>, @TableRowBuilder<V> content: () -> Content)
        where Parent == TableHeaderRowContent<V, Text>, Footer == EmptyTableRowContent<V>, V == Content.TableRowValue {
        self.init(isExpanded: isExpanded, content: content) { Text(titleKey) }
    }

    @_disfavoredOverload
    nonisolated public init<V>(_ titleResource: LocalizedStringResource, isExpanded: Binding<Bool>,
                               @TableRowBuilder<V> content: () -> Content)
        where Parent == TableHeaderRowContent<V, Text>, Footer == EmptyTableRowContent<V>, V == Content.TableRowValue {
        self.init(isExpanded: isExpanded, content: content) { Text(titleResource) }
    }

    @_disfavoredOverload
    nonisolated public init<V, S>(_ title: S, isExpanded: Binding<Bool>, @TableRowBuilder<V> content: () -> Content)
        where Parent == TableHeaderRowContent<V, Text>, Footer == EmptyTableRowContent<V>, V == Content.TableRowValue, S: StringProtocol {
        self.init(isExpanded: isExpanded, content: content) { Text(title) }
    }
}

extension Section: _FinchTableRows where Parent: TableRowContent, Content: TableRowContent, Footer: TableRowContent {
    var _finchRows: [_FinchTableRow] {
        var header = _finchTableRowsOf(header)
        if let isExpanded, !header.isEmpty {
            // the header discloses the section
            header[0].isExpanded = isExpanded
            header[0].children = { _finchTableRowsOf(content) }
            return header + _finchTableRowsOf(footer)
        }
        return header + _finchTableRowsOf(content) + _finchTableRowsOf(footer)
    }
}

// MARK: - Outlines

/// Each element's rows, the first disclosing the element's children's.
@MainActor
private func outlineRows<Elements: Sequence, Children: RandomAccessCollection>(
    _ data: Elements, children: KeyPath<Elements.Element, Children?>, content: @escaping (Elements.Element) -> [_FinchTableRow]
) -> [_FinchTableRow] where Children.Element == Elements.Element {
    data.enumerated().flatMap { index, element in
        var rows = content(element)
        for i in rows.indices { rows[i].element = index }
        if let kids = element[keyPath: children], !rows.isEmpty {
            rows[0].children = { outlineRows(kids, children: children, content: content) }
        }
        return rows
    }
}

@available(OpenSwiftUI_v5_0, *)
public struct TableOutlineGroupContent<Data>: TableRowContent where Data: RandomAccessCollection, Data.Element: Identifiable {
    public typealias TableRowValue = Data.Element

    var data: Data
    var children: KeyPath<Data.Element, Data?>

    nonisolated init(data: Data, children: KeyPath<Data.Element, Data?>) {
        self.data = data
        self.children = children
    }

    @MainActor
    @preconcurrency
    public var tableRowBody: some TableRowContent {
        _FinchReadRows<Data.Element>(_finchRows: outlineRows(data, children: children) { [_FinchTableRow(value: $0)] })
    }
}

@available(*, unavailable) extension TableOutlineGroupContent: Sendable {}

@available(OpenSwiftUI_v5_0, *)
extension OutlineGroup where ID == Data.Element.ID, Parent: TableRowContent, Parent == Leaf, Leaf == Subgroup,
    Data.Element == Parent.TableRowValue {
    private init<E: Sequence>(_ elements: E, _ children: KeyPath<Data.Element, Data?>, content: @escaping (Data.Element) -> Leaf)
        where E.Element == Data.Element {
        rows = { AnyView(EmptyView()) }
        tableRows = { MainActor.assumeIsolated { outlineRows(elements, children: children) { _finchTableRowsOf(content($0)) } } }
    }

    public init<DataElement>(_ root: DataElement, children: KeyPath<DataElement, Data?>)
        where ID == DataElement.ID, Parent == TableRow<DataElement>, Leaf == TableRow<DataElement>, Subgroup == TableRow<DataElement>,
        DataElement: Identifiable, DataElement == Data.Element {
        self.init([root], children) { value in MainActor.assumeIsolated { TableRow(value) } }
    }

    public init<DataElement>(_ data: Data, children: KeyPath<DataElement, Data?>)
        where ID == DataElement.ID, Parent == TableRow<DataElement>, Leaf == TableRow<DataElement>, Subgroup == TableRow<DataElement>,
        DataElement: Identifiable, DataElement == Data.Element {
        self.init(data, children) { value in MainActor.assumeIsolated { TableRow(value) } }
    }

    public init<DataElement>(_ root: DataElement, children: KeyPath<DataElement, Data?>,
                             @TableRowBuilder<DataElement> content: @escaping (DataElement) -> Leaf)
        where ID == DataElement.ID, DataElement == Data.Element {
        self.init([root], children, content: content)
    }

    public init<DataElement>(_ root: DataElement, id: KeyPath<DataElement, ID>, children: KeyPath<DataElement, Data?>,
                             @TableRowBuilder<DataElement> content: @escaping (DataElement) -> Leaf)
        where ID == DataElement.ID, DataElement == Data.Element {
        self.init([root], children, content: content)
    }

    public init<DataElement>(_ data: Data, children: KeyPath<DataElement, Data?>,
                             @TableRowBuilder<DataElement> content: @escaping (DataElement) -> Leaf)
        where ID == DataElement.ID, DataElement == Data.Element {
        self.init(data, children, content: content)
    }

    public init<DataElement>(_ data: Data, id: KeyPath<DataElement, ID>, children: KeyPath<DataElement, Data?>,
                             @TableRowBuilder<DataElement> content: @escaping (DataElement) -> Leaf)
        where ID == DataElement.ID, DataElement == Data.Element {
        self.init(data, children, content: content)
    }
}

@available(OpenSwiftUI_v5_0, *)
extension OutlineGroup: TableRowContent where ID == Data.Element.ID, Parent: TableRowContent, Parent == Leaf, Leaf == Subgroup,
    Data.Element == Parent.TableRowValue {
    public typealias TableRowValue = Leaf.TableRowValue

    @MainActor
    @preconcurrency
    public var tableRowBody: some TableRowContent {
        _FinchReadRows<Leaf.TableRowValue>(_finchRows: tableRows?() ?? [])
    }

    nonisolated public static func _containsOutlineSymbol(inputs: _TableRowInputs) -> Bool { true }
}

@available(OpenSwiftUI_v5_0, *)
public struct DisclosureTableRow<Label, Content>: TableRowContent
    where Label: TableRowContent, Content: TableRowContent, Label.TableRowValue == Content.TableRowValue {
    public typealias TableRowValue = Label.TableRowValue

    var label: Label
    var isExpanded: Binding<Bool>?
    var content: () -> Content

    public init<Value>(_ value: Value, isExpanded: Binding<Bool>? = nil, @TableRowBuilder<Value> content: @escaping () -> Content)
        where Label == TableRow<Value>, Value == Content.TableRowValue {
        label = MainActor.assumeIsolated { TableRow(value) }
        self.isExpanded = isExpanded
        self.content = content
    }

    @MainActor
    @preconcurrency
    public var tableRowBody: some TableRowContent {
        var rows = _finchTableRowsOf(label)
        rows[0].isExpanded = isExpanded
        rows[0].children = { _finchTableRowsOf(content()) }
        return _FinchReadRows<Label.TableRowValue>(_finchRows: rows)
    }

    nonisolated public static func _containsOutlineSymbol(inputs: _TableRowInputs) -> Bool { true }
}

@available(*, unavailable) extension DisclosureTableRow: Sendable {}

@available(OpenSwiftUI_v5_0, *)
extension Table {
    nonisolated public init<Data>(_ data: Data, children: KeyPath<Value, Data?>,
                                  columnCustomization: Binding<TableColumnCustomization<Value>>? = nil,
                                  @TableColumnBuilder<Value, Never> columns: () -> Columns)
        where Rows == TableOutlineGroupContent<Data>, Data: RandomAccessCollection, Columns.TableRowValue == Data.Element {
        self.init(rows: TableOutlineGroupContent(data: data, children: children), columns: columns(), selection: .none,
                  sortOrder: nil, columnCustomization: columnCustomization)
    }

    nonisolated public init<Data>(_ data: Data, children: KeyPath<Data.Element, Data?>, selection: Binding<Value.ID?>,
                                  columnCustomization: Binding<TableColumnCustomization<Value>>? = nil,
                                  @TableColumnBuilder<Value, Never> columns: () -> Columns)
        where Rows == TableOutlineGroupContent<Data>, Data: RandomAccessCollection, Columns.TableRowValue == Data.Element {
        self.init(rows: TableOutlineGroupContent(data: data, children: children), columns: columns(),
                  selection: _finchSelection(selection), sortOrder: nil, columnCustomization: columnCustomization)
    }

    nonisolated public init<Data>(_ data: Data, children: KeyPath<Data.Element, Data?>, selection: Binding<Set<Value.ID>>,
                                  columnCustomization: Binding<TableColumnCustomization<Value>>? = nil,
                                  @TableColumnBuilder<Value, Never> columns: () -> Columns)
        where Rows == TableOutlineGroupContent<Data>, Data: RandomAccessCollection, Columns.TableRowValue == Data.Element {
        self.init(rows: TableOutlineGroupContent(data: data, children: children), columns: columns(),
                  selection: _finchSelection(selection), sortOrder: nil, columnCustomization: columnCustomization)
    }

    nonisolated public init<Data, Sort>(_ data: Data, children: KeyPath<Data.Element, Data?>, sortOrder: Binding<[Sort]>,
                                        columnCustomization: Binding<TableColumnCustomization<Value>>? = nil,
                                        @TableColumnBuilder<Value, Sort> columns: () -> Columns)
        where Rows == TableOutlineGroupContent<Data>, Data: RandomAccessCollection, Sort: SortComparator,
        Columns.TableRowValue == Data.Element, Data.Element == Sort.Compared {
        self.init(rows: TableOutlineGroupContent(data: data, children: children), columns: columns(), selection: .none,
                  sortOrder: _finchSortOrder(sortOrder), columnCustomization: columnCustomization)
    }

    nonisolated public init<Data, Sort>(_ data: Data, children: KeyPath<Data.Element, Data?>, selection: Binding<Value.ID?>,
                                        sortOrder: Binding<[Sort]>,
                                        columnCustomization: Binding<TableColumnCustomization<Value>>? = nil,
                                        @TableColumnBuilder<Value, Sort> columns: () -> Columns)
        where Rows == TableOutlineGroupContent<Data>, Data: RandomAccessCollection, Sort: SortComparator,
        Columns.TableRowValue == Data.Element, Data.Element == Sort.Compared {
        self.init(rows: TableOutlineGroupContent(data: data, children: children), columns: columns(),
                  selection: _finchSelection(selection), sortOrder: _finchSortOrder(sortOrder),
                  columnCustomization: columnCustomization)
    }

    nonisolated public init<Data, Sort>(_ data: Data, children: KeyPath<Data.Element, Data?>, selection: Binding<Set<Value.ID>>,
                                        sortOrder: Binding<[Sort]>,
                                        columnCustomization: Binding<TableColumnCustomization<Value>>? = nil,
                                        @TableColumnBuilder<Value, Sort> columns: () -> Columns)
        where Rows == TableOutlineGroupContent<Data>, Data: RandomAccessCollection, Sort: SortComparator,
        Columns.TableRowValue == Data.Element, Data.Element == Sort.Compared {
        self.init(rows: TableOutlineGroupContent(data: data, children: children), columns: columns(),
                  selection: _finchSelection(selection), sortOrder: _finchSortOrder(sortOrder),
                  columnCustomization: columnCustomization)
    }
}

// MARK: - Modifiers

@available(OpenSwiftUI_v3_0, *)
@MainActor
@preconcurrency
public protocol _TableRowContentModifier {
    associatedtype Body: _TableRowContentModifier

    @MainActor
    @preconcurrency
    var body: Self.Body { get }

    nonisolated static func _makeRows(modifier: _GraphValue<Self>, inputs: _TableRowInputs,
                                      body: @escaping (_Graph, _TableRowInputs) -> _TableRowOutputs) -> _TableRowOutputs

    nonisolated static func _tableRowCount(inputs: _TableRowInputs, body: @escaping (_TableRowInputs) -> Int?) -> Int?
}

@available(OpenSwiftUI_v3_0, *)
extension _TableRowContentModifier {
    nonisolated public static func _makeRows(modifier: _GraphValue<Self>, inputs: _TableRowInputs,
                                             body: @escaping (_Graph, _TableRowInputs) -> _TableRowOutputs) -> _TableRowOutputs {
        body(_Graph(), inputs)
    }

    nonisolated public static func _tableRowCount(inputs: _TableRowInputs, body: @escaping (_TableRowInputs) -> Int?) -> Int? {
        body(inputs)
    }
}

@available(OpenSwiftUI_v3_0, *)
extension Never: _TableRowContentModifier {}

/// The modifier the others are made of: it changes the rows as read.
struct _FinchTableRowModifier: _TableRowContentModifier {
    var change: (inout _FinchTableRow) -> Void

    var body: Never { fatalError("\(Self.self) has no body") }
}

@MainActor
private func change<M: _TableRowContentModifier>(of modifier: M) -> ((inout _FinchTableRow) -> Void)? {
    if let modifier = modifier as? _FinchTableRowModifier { return modifier.change }
    return M.Body.self == Never.self ? nil : change(of: modifier.body)
}

@available(OpenSwiftUI_v3_0, *)
extension ModifiedContent: TableRowContent where Content: TableRowContent, Modifier: _TableRowContentModifier {
    public typealias TableRowValue = Content.TableRowValue
    public typealias TableRowBody = Never

    nonisolated public static func _makeRows(content: _GraphValue<ModifiedContent<Content, Modifier>>, inputs: _TableRowInputs) -> _TableRowOutputs {
        _TableRowOutputs()
    }

    nonisolated public static func _tableRowCount(inputs: _TableRowInputs) -> Int? { Content._tableRowCount(inputs: inputs) }

    nonisolated public static func _containsOutlineSymbol(inputs: _TableRowInputs) -> Bool {
        Content._containsOutlineSymbol(inputs: inputs)
    }

    @MainActor
    @preconcurrency
    public var tableRowBody: Never { fatalError("\(Self.self) has no body") }
}

@available(OpenSwiftUI_v3_0, *)
extension ModifiedContent: DynamicTableRowContent where Content: DynamicTableRowContent, Modifier: _TableRowContentModifier {
    public typealias Data = Content.Data

    public var data: Content.Data { content.data }
}

extension ModifiedContent: _FinchTableRows where Content: TableRowContent, Modifier: _TableRowContentModifier {
    var _finchRows: [_FinchTableRow] {
        let rows = _finchTableRowsOf(content)
        guard let change = change(of: modifier) else { return rows }
        func apply(_ rows: [_FinchTableRow]) -> [_FinchTableRow] {
            rows.map {
                var row = $0
                change(&row)
                // rows disclosed are the content's as well
                if let children = row.children { row.children = { apply(children()) } }
                return row
            }
        }
        return apply(rows)
    }
}

@available(OpenSwiftUI_v3_0, *)
@MainActor
@preconcurrency
public struct ItemProviderTableRowModifier: _TableRowContentModifier {
    var action: (() -> NSItemProvider?)?

    @MainActor
    @preconcurrency
    public var body: some _TableRowContentModifier {
        let action = action
        return _FinchTableRowModifier { $0.itemProvider = action }
    }
}

@available(OpenSwiftUI_v3_0, *)
@MainActor
@preconcurrency
public struct OnInsertTableRowModifier: _TableRowContentModifier {
    var types: [UTType]
    var action: (Int, [NSItemProvider]) -> Void

    nonisolated init(types: [UTType], action: @escaping (Int, [NSItemProvider]) -> Void) {
        self.types = types
        self.action = action
    }

    @MainActor
    @preconcurrency
    public var body: some _TableRowContentModifier {
        let insertion = (types, action)
        return _FinchTableRowModifier { $0.insertion = insertion }
    }
}

@available(macOS 13.0, *)
@MainActor
@preconcurrency
public struct _HoverTableRowModifier: _TableRowContentModifier {
    var action: (Bool) -> Void

    @MainActor
    @preconcurrency
    public var body: some _TableRowContentModifier {
        let action = action
        return _FinchTableRowModifier { $0.onHover.append(action) }
    }
}

@available(OpenSwiftUI_v3_0, *)
@MainActor
@preconcurrency
public struct _ContextMenuTableRowModifier<MenuItems>: _TableRowContentModifier where MenuItems: View {
    var menuItems: MenuItems

    @MainActor
    @preconcurrency
    public var body: some _TableRowContentModifier {
        let menu = AnyView(menuItems)
        // an inner menu wins
        return _FinchTableRowModifier { $0.contextMenu = $0.contextMenu ?? menu }
    }
}

/// The preview is what other platforms show beside the menu; a Mac's menu has none.
@available(macOS 13.0, *)
@MainActor
@preconcurrency
public struct _ContextMenuPreviewTableRowModifier<MenuItems, Preview>: _TableRowContentModifier where MenuItems: View, Preview: View {
    var menuItems: MenuItems
    var preview: Preview

    @MainActor
    @preconcurrency
    public var body: some _TableRowContentModifier { _ContextMenuTableRowModifier(menuItems: menuItems) }
}

@available(*, unavailable) extension ItemProviderTableRowModifier: Sendable {}
@available(*, unavailable) extension OnInsertTableRowModifier: Sendable {}
@available(*, unavailable) extension _HoverTableRowModifier: Sendable {}
@available(*, unavailable) extension _ContextMenuTableRowModifier: Sendable {}
@available(*, unavailable) extension _ContextMenuPreviewTableRowModifier: Sendable {}

@available(OpenSwiftUI_v3_0, *)
extension TableRowContent {
    @MainActor
    @preconcurrency
    public func itemProvider(_ action: (() -> NSItemProvider?)?) -> ModifiedContent<Self, ItemProviderTableRowModifier> {
        ModifiedContent(content: self, modifier: ItemProviderTableRowModifier(action: action))
    }

    @MainActor
    @preconcurrency
    public func contextMenu<M>(@ViewBuilder menuItems: () -> M) -> ModifiedContent<Self, _ContextMenuTableRowModifier<M>> where M: View {
        ModifiedContent(content: self, modifier: _ContextMenuTableRowModifier(menuItems: menuItems()))
    }

    @available(macOS 13.0, *)
    @MainActor
    @preconcurrency
    public func contextMenu<M, P>(@ViewBuilder menuItems: () -> M, @ViewBuilder preview: () -> P)
        -> ModifiedContent<Self, _ContextMenuPreviewTableRowModifier<M, P>> where M: View, P: View {
        ModifiedContent(content: self, modifier: _ContextMenuPreviewTableRowModifier(menuItems: menuItems(), preview: preview()))
    }
}

@available(macOS 14.0, *)
extension TableRowContent {
    @MainActor
    @preconcurrency
    public func selectionDisabled(_ isDisabled: Bool = true) -> some TableRowContent<Self.TableRowValue> {
        ModifiedContent(content: self, modifier: _FinchTableRowModifier { if isDisabled { $0.isSelectionDisabled = true } })
    }

    @MainActor
    @preconcurrency
    public func onHover(perform action: @escaping (Bool) -> Void) -> some TableRowContent<Self.TableRowValue> {
        ModifiedContent(content: self, modifier: _HoverTableRowModifier(action: action))
    }
}

@available(macOS 13.0, *)
extension TableRowContent {
    @MainActor
    @preconcurrency
    public func draggable<T>(_ payload: @autoclosure @escaping () -> T) -> some TableRowContent<Self.TableRowValue> where T: Transferable {
        itemProvider { _finchProvider(payload()) }
    }

    @MainActor
    @preconcurrency
    public func dropDestination<T>(for payloadType: T.Type = T.self, action: @escaping (_ items: [T]) -> Void)
        -> some TableRowContent<Self.TableRowValue> where T: Transferable {
        ModifiedContent(content: self, modifier: _FinchTableRowModifier {
            $0.drop = (_finchImportedTypes(T.self), { _finchLoad(T.self, from: $0, then: action) })
        })
    }
}

@available(OpenSwiftUI_v3_0, *)
extension DynamicTableRowContent {
    public func onInsert(of supportedContentTypes: [UTType], perform action: @escaping (Int, [NSItemProvider]) -> Void)
        -> ModifiedContent<Self, OnInsertTableRowModifier> {
        ModifiedContent(content: self, modifier: OnInsertTableRowModifier(types: supportedContentTypes, action: action))
    }
}

@available(macOS 13.0, *)
extension DynamicTableRowContent {
    public func dropDestination<T>(for payloadType: T.Type = T.self, action: @escaping (Int, [T]) -> Void)
        -> ModifiedContent<Self, OnInsertTableRowModifier> where T: Transferable {
        onInsert(of: _finchImportedTypes(T.self)) { index, providers in
            _finchLoad(T.self, from: providers) { action(index, $0) }
        }
    }
}
