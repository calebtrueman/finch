// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Table, TableColumn and their row and column content, to Apple's interface, drawn as a macOS
// table: a header of the columns' titles (a sortable column's title sorts by it when clicked,
// again to reverse; the rows are the app's to sort, as with Apple's), then a row per value,
// each cell its column's content for the value, rows alternating in shade and the selected ones
// in the accent color. Columns take their widths (or share what's left), and the rows scroll
// under the header. The columns and rows are read from the content (tuples, conditions,
// ForEach-built rows), as menus are. The measures are those of Apple's tables.

public import Foundation
import AppKit
import OpenAttributeGraphShims
import UniformTypeIdentifiers
@_spi(ForOpenSwiftUIOnly)
import SwiftUICore

// MARK: - Content protocols

@available(OpenSwiftUI_v3_0, *)
public struct _TableColumnInputs {}

@available(OpenSwiftUI_v3_0, *)
public struct _TableColumnOutputs {}

@available(OpenSwiftUI_v3_0, *)
public struct _TableRowInputs {}

@available(OpenSwiftUI_v3_0, *)
public struct _TableRowOutputs {}

@available(*, unavailable) extension _TableColumnInputs: Sendable {}
@available(*, unavailable) extension _TableColumnOutputs: Sendable {}
@available(*, unavailable) extension _TableRowInputs: Sendable {}
@available(*, unavailable) extension _TableRowOutputs: Sendable {}

@available(OpenSwiftUI_v3_0, *)
@MainActor
@preconcurrency
public protocol TableColumnContent<TableRowValue, TableColumnSortComparator> {
    associatedtype TableRowValue: Identifiable = Self.TableColumnBody.TableRowValue
    associatedtype TableColumnSortComparator: SortComparator = Self.TableColumnBody.TableColumnSortComparator
    associatedtype TableColumnBody: TableColumnContent

    nonisolated var tableColumnBody: Self.TableColumnBody { get }

    nonisolated static func _makeContent(content: _GraphValue<Self>, inputs: _TableColumnInputs) -> _TableColumnOutputs

    nonisolated static func _tableColumnCount(inputs: _TableColumnInputs) -> Int?
}

@available(OpenSwiftUI_v3_0, *)
extension TableColumnContent where TableColumnSortComparator == TableColumnBody.TableColumnSortComparator,
    TableRowValue == TableColumnBody.TableRowValue {
    nonisolated public static func _makeContent(content: _GraphValue<Self>, inputs: _TableColumnInputs) -> _TableColumnOutputs {
        _TableColumnOutputs()
    }
}

@available(OpenSwiftUI_v3_0, *)
extension TableColumnContent {
    nonisolated public static func _tableColumnCount(inputs: _TableColumnInputs) -> Int? { nil }
}

extension TableColumnContent where TableColumnBody == Never {
    nonisolated public var tableColumnBody: Never { fatalError("\(Self.self) has no body") }
}

@available(OpenSwiftUI_v3_0, *)
@MainActor
@preconcurrency
public protocol TableRowContent<TableRowValue> {
    associatedtype TableRowValue: Identifiable = Self.TableRowBody.TableRowValue
    associatedtype TableRowBody: TableRowContent

    @MainActor
    @preconcurrency
    var tableRowBody: Self.TableRowBody { get }

    nonisolated static func _makeRows(content: _GraphValue<Self>, inputs: _TableRowInputs) -> _TableRowOutputs

    nonisolated static func _tableRowCount(inputs: _TableRowInputs) -> Int?

    nonisolated static func _containsOutlineSymbol(inputs: _TableRowInputs) -> Bool
}

@available(OpenSwiftUI_v3_0, *)
extension TableRowContent {
    nonisolated public static func _makeRows(content: _GraphValue<Self>, inputs: _TableRowInputs) -> _TableRowOutputs {
        _TableRowOutputs()
    }

    nonisolated public static func _tableRowCount(inputs: _TableRowInputs) -> Int? { nil }

    nonisolated public static func _containsOutlineSymbol(inputs: _TableRowInputs) -> Bool { false }
}

extension TableRowContent where TableRowBody == Never {
    public var tableRowBody: Never { fatalError("\(Self.self) has no body") }
}

@available(OpenSwiftUI_v3_0, *)
extension Never {
    public typealias TableRowValue = Never
}

@available(OpenSwiftUI_v3_0, *)
extension Never: TableColumnContent {
    public typealias TableColumnSortComparator = Never
    public typealias TableColumnBody = Never

    nonisolated public var tableColumnBody: Never { fatalError("Never has no columns") }
    nonisolated public static func _tableColumnCount(inputs: _TableColumnInputs) -> Int? { 0 }
}

@available(OpenSwiftUI_v3_0, *)
extension Never: TableRowContent {
    public typealias TableRowBody = Never

    @MainActor
    @preconcurrency
    public var tableRowBody: Never { fatalError("Never has no body") }

    nonisolated public static func _tableRowCount(inputs: _TableRowInputs) -> Int? { 0 }

    nonisolated public static func _containsOutlineSymbol(inputs: _TableRowInputs) -> Bool { false }
}

// MARK: - Columns

/// A column, read from the content: its title, its cell for a row's value, its width, and
/// how it sorts (if it does).
struct _FinchTableColumn<Value> {
    var title: Text
    var cell: (Value) -> AnyView
    var width: (min: CGFloat?, ideal: CGFloat?, max: CGFloat?)
    /// The column's comparator, type-erased (nil: the column doesn't sort).
    var comparator: Any?
    var alignment = TableColumnAlignment.automatic
    var customizationID: String?
    var defaultVisibility: Visibility = .automatic
    var disabledCustomizationBehavior: TableColumnCustomizationBehavior = []
}

@MainActor
protocol _FinchTableColumns {
    func _finchColumns<Value>(of _: Value.Type) -> [_FinchTableColumn<Value>]
}

@MainActor
func _finchTableColumnsOf<Value>(_ content: Any, _ value: Value.Type) -> [_FinchTableColumn<Value>] {
    (content as? _FinchTableColumns)?._finchColumns(of: value) ?? []
}

@available(OpenSwiftUI_v3_0, *)
@MainActor
@preconcurrency
public struct TableColumn<RowValue, Sort, Content, Label>: TableColumnContent
    where RowValue: Identifiable, Sort: SortComparator, Content: View, Label: View {
    public typealias TableRowValue = RowValue
    public typealias TableColumnSortComparator = Sort
    public typealias TableColumnBody = Never

    var label: Label
    var content: (RowValue) -> Content
    var comparator: Sort?
    var columnWidth: (min: CGFloat?, ideal: CGFloat?, max: CGFloat?) = (nil, nil, nil)

    nonisolated init(label: Label, comparator: Sort?, content: @escaping (RowValue) -> Content) {
        self.label = label
        self.comparator = comparator
        self.content = content
    }

    nonisolated public static func _makeContent(content: _GraphValue<TableColumn>, inputs: _TableColumnInputs) -> _TableColumnOutputs {
        _TableColumnOutputs()
    }

    nonisolated public static func _tableColumnCount(inputs: _TableColumnInputs) -> Int? { 1 }

    nonisolated public func width(_ width: CGFloat? = nil) -> TableColumn {
        var column = self
        column.columnWidth = (width, width, width)
        return column
    }

    nonisolated public func width(min: CGFloat? = nil, ideal: CGFloat? = nil, max: CGFloat? = nil) -> TableColumn {
        var column = self
        column.columnWidth = (min, ideal, max)
        return column
    }

    nonisolated public func width() -> TableColumn { self }
}

@available(*, unavailable) extension TableColumn: Sendable {}

extension TableColumn: _FinchTableColumns {
    func _finchColumns<Value>(of _: Value.Type) -> [_FinchTableColumn<Value>] {
        let content = content
        let title = _finchOptionTitles(label).first.flatMap { $0 } ?? Text(verbatim: "")
        return [_FinchTableColumn(title: title, cell: { value in
            (value as? RowValue).map { AnyView(content($0)) } ?? AnyView(EmptyView())
        }, width: columnWidth, comparator: comparator)]
    }
}

@available(OpenSwiftUI_v3_0, *)
extension TableColumn where Sort == Never, Label == Text {
    nonisolated public init(_ titleKey: LocalizedStringKey, @ViewBuilder content: @escaping (RowValue) -> Content) {
        self.init(label: Text(titleKey), comparator: nil, content: content)
    }

    @available(macOS 13.5, *)
    nonisolated public init(_ titleResource: LocalizedStringResource, @ViewBuilder content: @escaping (RowValue) -> Content) {
        self.init(label: Text(titleResource), comparator: nil, content: content)
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, @ViewBuilder content: @escaping (RowValue) -> Content) where S: StringProtocol {
        self.init(label: Text(title), comparator: nil, content: content)
    }

    nonisolated public init(_ text: Text, @ViewBuilder content: @escaping (RowValue) -> Content) {
        self.init(label: text, comparator: nil, content: content)
    }

    nonisolated public init(_ titleKey: LocalizedStringKey, value: KeyPath<RowValue, String>) where Content == Text {
        self.init(label: Text(titleKey), comparator: nil, content: { Text($0[keyPath: value]) })
    }

    @available(macOS 13.5, *)
    nonisolated public init(_ titleResource: LocalizedStringResource, value: KeyPath<RowValue, String>) where Content == Text {
        self.init(label: Text(titleResource), comparator: nil, content: { Text($0[keyPath: value]) })
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, value: KeyPath<RowValue, String>) where Content == Text, S: StringProtocol {
        self.init(label: Text(title), comparator: nil, content: { Text($0[keyPath: value]) })
    }

    nonisolated public init(_ text: Text, value: KeyPath<RowValue, String>) where Content == Text {
        self.init(label: text, comparator: nil, content: { Text($0[keyPath: value]) })
    }
}

@available(OpenSwiftUI_v3_0, *)
extension TableColumn where RowValue == Sort.Compared, Label == Text {
    nonisolated public init(_ titleKey: LocalizedStringKey, sortUsing comparator: Sort,
                            @ViewBuilder content: @escaping (RowValue) -> Content) {
        self.init(label: Text(titleKey), comparator: comparator, content: content)
    }

    @available(macOS 13.5, *)
    nonisolated public init(_ titleResource: LocalizedStringResource, sortUsing comparator: Sort,
                            @ViewBuilder content: @escaping (RowValue) -> Content) {
        self.init(label: Text(titleResource), comparator: comparator, content: content)
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, sortUsing comparator: Sort, @ViewBuilder content: @escaping (RowValue) -> Content)
        where S: StringProtocol {
        self.init(label: Text(title), comparator: comparator, content: content)
    }

    nonisolated public init(_ text: Text, sortUsing comparator: Sort, @ViewBuilder content: @escaping (RowValue) -> Content) {
        self.init(label: text, comparator: comparator, content: content)
    }
}

@available(OpenSwiftUI_v3_0, *)
extension TableColumn where Sort == KeyPathComparator<RowValue>, Label == Text {
    public init<V>(_ titleKey: LocalizedStringKey, value: KeyPath<RowValue, V>, @ViewBuilder content: @escaping (RowValue) -> Content)
        where V: Comparable {
        self.init(label: Text(titleKey), comparator: KeyPathComparator(value), content: content)
    }

    @available(macOS 13.5, *)
    public init<V>(_ titleResource: LocalizedStringResource, value: KeyPath<RowValue, V>,
                   @ViewBuilder content: @escaping (RowValue) -> Content) where V: Comparable {
        self.init(label: Text(titleResource), comparator: KeyPathComparator(value), content: content)
    }

    @_disfavoredOverload
    public init<S, V>(_ title: S, value: KeyPath<RowValue, V>, @ViewBuilder content: @escaping (RowValue) -> Content)
        where S: StringProtocol, V: Comparable {
        self.init(label: Text(title), comparator: KeyPathComparator(value), content: content)
    }

    public init<V>(_ text: Text, value: KeyPath<RowValue, V>, @ViewBuilder content: @escaping (RowValue) -> Content)
        where V: Comparable {
        self.init(label: text, comparator: KeyPathComparator(value), content: content)
    }

    public init<V, C>(_ titleKey: LocalizedStringKey, value: KeyPath<RowValue, V>, comparator: C,
                      @ViewBuilder content: @escaping (RowValue) -> Content) where V == C.Compared, C: SortComparator {
        self.init(label: Text(titleKey), comparator: KeyPathComparator(value, comparator: comparator), content: content)
    }

    @available(macOS 13.5, *)
    public init<V, C>(_ titleResource: LocalizedStringResource, value: KeyPath<RowValue, V>, comparator: C,
                      @ViewBuilder content: @escaping (RowValue) -> Content) where V == C.Compared, C: SortComparator {
        self.init(label: Text(titleResource), comparator: KeyPathComparator(value, comparator: comparator), content: content)
    }

    @_disfavoredOverload
    public init<S, V, C>(_ title: S, value: KeyPath<RowValue, V>, comparator: C,
                         @ViewBuilder content: @escaping (RowValue) -> Content)
        where S: StringProtocol, V == C.Compared, C: SortComparator {
        self.init(label: Text(title), comparator: KeyPathComparator(value, comparator: comparator), content: content)
    }

    public init<V, C>(_ text: Text, value: KeyPath<RowValue, V>, comparator: C,
                      @ViewBuilder content: @escaping (RowValue) -> Content) where V == C.Compared, C: SortComparator {
        self.init(label: text, comparator: KeyPathComparator(value, comparator: comparator), content: content)
    }

    public init(_ titleKey: LocalizedStringKey, value: KeyPath<RowValue, String>,
                comparator: String.StandardComparator = .localizedStandard) where Content == Text {
        self.init(label: Text(titleKey), comparator: KeyPathComparator(value, comparator: comparator),
                  content: { Text($0[keyPath: value]) })
    }

    @available(macOS 13.5, *)
    public init(_ titleResource: LocalizedStringResource, value: KeyPath<RowValue, String>,
                comparator: String.StandardComparator = .localizedStandard) where Content == Text {
        self.init(label: Text(titleResource), comparator: KeyPathComparator(value, comparator: comparator),
                  content: { Text($0[keyPath: value]) })
    }

    @_disfavoredOverload
    public init<S>(_ title: S, value: KeyPath<RowValue, String>, comparator: String.StandardComparator = .localizedStandard)
        where Content == Text, S: StringProtocol {
        self.init(label: Text(title), comparator: KeyPathComparator(value, comparator: comparator),
                  content: { Text($0[keyPath: value]) })
    }

    public init(_ text: Text, value: KeyPath<RowValue, String>, comparator: String.StandardComparator = .localizedStandard)
        where Content == Text {
        self.init(label: text, comparator: KeyPathComparator(value, comparator: comparator), content: { Text($0[keyPath: value]) })
    }
}

@available(OpenSwiftUI_v3_0, *)
@frozen
public struct TupleTableColumnContent<RowValue, Sort, T>: TableColumnContent where RowValue: Identifiable, Sort: SortComparator {
    public typealias TableRowValue = RowValue
    public typealias TableColumnSortComparator = Sort
    public typealias TableColumnBody = Never

    public var value: T

    @inlinable
    init(_ value: T, valueType: RowValue.Type, sortType: Sort.Type) {
        self.value = value
    }

    nonisolated public static func _makeContent(content: _GraphValue<TupleTableColumnContent>, inputs: _TableColumnInputs)
        -> _TableColumnOutputs {
        _TableColumnOutputs()
    }

    nonisolated public static func _tableColumnCount(inputs: _TableColumnInputs) -> Int? { nil }
}

@available(*, unavailable) extension TupleTableColumnContent: Sendable {}

extension TupleTableColumnContent: _FinchTableColumns {
    func _finchColumns<Value>(of type: Value.Type) -> [_FinchTableColumn<Value>] {
        Mirror(reflecting: value).children.flatMap { _finchTableColumnsOf($0.value, type) }
    }
}

extension _ConditionalContent: _FinchTableColumns {
    func _finchColumns<Value>(of type: Value.Type) -> [_FinchTableColumn<Value>] {
        switch storage {
        case let .trueContent(content): _finchTableColumnsOf(content, type)
        case let .falseContent(content): _finchTableColumnsOf(content, type)
        }
    }
}

extension Optional: _FinchTableColumns {
    func _finchColumns<Value>(of type: Value.Type) -> [_FinchTableColumn<Value>] {
        map { _finchTableColumnsOf($0, type) } ?? []
    }
}

@available(OpenSwiftUI_v3_0, *)
extension _ConditionalContent: TableColumnContent
    where TrueContent: TableColumnContent, FalseContent: TableColumnContent {
    public typealias TableRowValue = TrueContent.TableRowValue
    public typealias TableColumnSortComparator = TrueContent.TableColumnSortComparator
    public typealias TableColumnBody = Never

    @usableFromInline
    init(storage: Storage) {
        self.init(__storage: storage)
    }

    nonisolated public static func _makeContent(content: _GraphValue<_ConditionalContent<TrueContent, FalseContent>>,
                                                inputs: _TableColumnInputs) -> _TableColumnOutputs {
        _TableColumnOutputs()
    }

    nonisolated public static func _tableColumnCount(inputs: _TableColumnInputs) -> Int? { nil }
}

@available(OpenSwiftUI_v3_0, *)
extension _ConditionalContent: TableRowContent
    where TrueContent: TableRowContent, FalseContent: TableRowContent {
    public typealias TableRowValue = TrueContent.TableRowValue
    public typealias TableRowBody = Never

    @usableFromInline
    init(storage: Storage) {
        self.init(__storage: storage)
    }

    nonisolated public static func _makeRows(content: _GraphValue<_ConditionalContent<TrueContent, FalseContent>>, inputs: _TableRowInputs) -> _TableRowOutputs {
        _TableRowOutputs()
    }

    nonisolated public static func _tableRowCount(inputs: _TableRowInputs) -> Int? { nil }

    nonisolated public static func _containsOutlineSymbol(inputs: _TableRowInputs) -> Bool {
        TrueContent._containsOutlineSymbol(inputs: inputs) || FalseContent._containsOutlineSymbol(inputs: inputs)
    }
}

@available(OpenSwiftUI_v3_0, *)
extension Optional: TableColumnContent where Wrapped: TableColumnContent {
    public typealias TableRowValue = Wrapped.TableRowValue
    public typealias TableColumnSortComparator = Wrapped.TableColumnSortComparator
    public typealias TableColumnBody = Never

    nonisolated public static func _makeContent(content: _GraphValue<Optional<Wrapped>>, inputs: _TableColumnInputs)
        -> _TableColumnOutputs {
        _TableColumnOutputs()
    }

    nonisolated public static func _tableColumnCount(inputs: _TableColumnInputs) -> Int? { nil }
}

@available(OpenSwiftUI_v3_0, *)
extension Optional: TableRowContent where Wrapped: TableRowContent {
    public typealias TableRowValue = Wrapped.TableRowValue
    public typealias TableRowBody = Never

    nonisolated public static func _makeRows(content: _GraphValue<Optional<Wrapped>>, inputs: _TableRowInputs) -> _TableRowOutputs {
        _TableRowOutputs()
    }

    nonisolated public static func _tableRowCount(inputs: _TableRowInputs) -> Int? { nil }

    nonisolated public static func _containsOutlineSymbol(inputs: _TableRowInputs) -> Bool {
        Wrapped._containsOutlineSymbol(inputs: inputs)
    }
}

// MARK: - Rows

@available(OpenSwiftUI_v3_0, *)
@MainActor
@preconcurrency
public struct TableRow<Value>: TableRowContent where Value: Identifiable {
    public typealias TableRowValue = Value
    public typealias TableRowBody = Never

    var value: Value

    public init(_ value: Value) {
        self.value = value
    }

    nonisolated public static func _tableRowCount(inputs: _TableRowInputs) -> Int? { 1 }

    nonisolated public static func _makeRows(content: _GraphValue<TableRow>, inputs: _TableRowInputs) -> _TableRowOutputs {
        _TableRowOutputs()
    }

    nonisolated public static func _containsOutlineSymbol(inputs: _TableRowInputs) -> Bool { false }
}

@available(*, unavailable) extension TableRow: Sendable {}

@available(OpenSwiftUI_v3_0, *)
@MainActor
@preconcurrency
public struct TableForEachContent<Data>: TableRowContent where Data: RandomAccessCollection, Data.Element: Identifiable {
    public typealias TableRowValue = Data.Element

    var data: Data

    @MainActor
    @preconcurrency
    public var tableRowBody: some TableRowContent {
        TupleTableRowContent<Data.Element, [TableRow<Data.Element>]>(data.map(TableRow.init), ofType: Data.Element.self)
    }
}

@available(*, unavailable) extension TableForEachContent: Sendable {}

@available(OpenSwiftUI_v3_0, *)
@frozen
public struct TupleTableRowContent<Value, T>: TableRowContent where Value: Identifiable {
    public typealias TableRowValue = Value
    public typealias TableRowBody = Never

    public var value: T

    @inlinable
    init(_ value: T, ofType: Value.Type) {
        self.value = value
    }

    nonisolated public static func _makeRows(content: _GraphValue<TupleTableRowContent>, inputs: _TableRowInputs) -> _TableRowOutputs {
        _TableRowOutputs()
    }

    nonisolated public static func _tableRowCount(inputs: _TableRowInputs) -> Int? { nil }

    nonisolated public static func _containsOutlineSymbol(inputs: _TableRowInputs) -> Bool { false }
}

@available(*, unavailable) extension TupleTableRowContent: Sendable {}

// MARK: - Builders

@available(OpenSwiftUI_v3_0, *)
@resultBuilder
public struct TableColumnBuilder<RowValue, Sort> where RowValue: Identifiable, Sort: SortComparator {
    public static func buildExpression<Content, Label>(_ column: TableColumn<RowValue, Sort, Content, Label>)
        -> TableColumn<RowValue, Sort, Content, Label> where Content: View, Label: View {
        column
    }

    @_disfavoredOverload
    public static func buildExpression<Content, Label>(_ column: TableColumn<RowValue, Never, Content, Label>)
        -> TableColumn<RowValue, Never, Content, Label> where Content: View, Label: View {
        column
    }

    public static func buildExpression<Column>(_ column: Column) -> Column
        where RowValue == Column.TableRowValue, Sort == Column.TableColumnSortComparator, Column: TableColumnContent {
        column
    }

    @_disfavoredOverload
    public static func buildExpression<Column>(_ column: Column) -> Column
        where RowValue == Column.TableRowValue, Column: TableColumnContent, Column.TableColumnSortComparator == Never {
        column
    }

    public static func buildBlock<Column>(_ column: Column) -> Column
        where RowValue == Column.TableRowValue, Sort == Column.TableColumnSortComparator, Column: TableColumnContent {
        column
    }

    @_disfavoredOverload
    public static func buildBlock<Column>(_ column: Column) -> Column
        where RowValue == Column.TableRowValue, Column: TableColumnContent, Column.TableColumnSortComparator == Never {
        column
    }

    public static func buildIf<C>(_ content: C?) -> C?
        where RowValue == C.TableRowValue, Sort == C.TableColumnSortComparator, C: TableColumnContent {
        content
    }

    @_disfavoredOverload
    public static func buildIf<C>(_ content: C?) -> C?
        where RowValue == C.TableRowValue, C: TableColumnContent, C.TableColumnSortComparator == Never {
        content
    }

    public static func buildEither<T, F>(first: T) -> _ConditionalContent<T, F>
        where RowValue == T.TableRowValue, Sort == T.TableColumnSortComparator, T: TableColumnContent, F: TableColumnContent,
        T.TableColumnSortComparator == F.TableColumnSortComparator, T.TableRowValue == F.TableRowValue {
        _ConditionalContent<T, F>(storage: .trueContent(first))
    }

    public static func buildEither<T, F>(second: F) -> _ConditionalContent<T, F>
        where RowValue == T.TableRowValue, Sort == T.TableColumnSortComparator, T: TableColumnContent, F: TableColumnContent,
        T.TableColumnSortComparator == F.TableColumnSortComparator, T.TableRowValue == F.TableRowValue {
        _ConditionalContent<T, F>(storage: .falseContent(second))
    }

    public static func buildBlock<C0, C1>(_ c0: C0, _ c1: C1) -> TupleTableColumnContent<RowValue, Sort, (C0, C1)>
        where RowValue == C0.TableRowValue, C0: TableColumnContent, C1: TableColumnContent, C0.TableRowValue == C1.TableRowValue {
        TupleTableColumnContent((c0, c1), valueType: RowValue.self, sortType: Sort.self)
    }

    @_disfavoredOverload
    public static func buildBlock<C0, C1>(_ c0: C0, _ c1: C1) -> TupleTableColumnContent<RowValue, Never, (C0, C1)>
        where RowValue == C0.TableRowValue, C0: TableColumnContent, C1: TableColumnContent, C0.TableColumnSortComparator == Never, C1.TableColumnSortComparator == Never, C0.TableRowValue == C1.TableRowValue {
        TupleTableColumnContent((c0, c1), valueType: RowValue.self, sortType: Never.self)
    }

    public static func buildBlock<C0, C1, C2>(_ c0: C0, _ c1: C1, _ c2: C2) -> TupleTableColumnContent<RowValue, Sort, (C0, C1, C2)>
        where RowValue == C0.TableRowValue, C0: TableColumnContent, C1: TableColumnContent, C2: TableColumnContent, C0.TableRowValue == C1.TableRowValue, C1.TableRowValue == C2.TableRowValue {
        TupleTableColumnContent((c0, c1, c2), valueType: RowValue.self, sortType: Sort.self)
    }

    @_disfavoredOverload
    public static func buildBlock<C0, C1, C2>(_ c0: C0, _ c1: C1, _ c2: C2) -> TupleTableColumnContent<RowValue, Never, (C0, C1, C2)>
        where RowValue == C0.TableRowValue, C0: TableColumnContent, C1: TableColumnContent, C2: TableColumnContent, C0.TableColumnSortComparator == Never, C1.TableColumnSortComparator == Never, C0.TableRowValue == C1.TableRowValue, C2.TableColumnSortComparator == Never, C1.TableRowValue == C2.TableRowValue {
        TupleTableColumnContent((c0, c1, c2), valueType: RowValue.self, sortType: Never.self)
    }

    public static func buildBlock<C0, C1, C2, C3>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3) -> TupleTableColumnContent<RowValue, Sort, (C0, C1, C2, C3)>
        where RowValue == C0.TableRowValue, C0: TableColumnContent, C1: TableColumnContent, C2: TableColumnContent, C3: TableColumnContent, C0.TableRowValue == C1.TableRowValue, C1.TableRowValue == C2.TableRowValue, C2.TableRowValue == C3.TableRowValue {
        TupleTableColumnContent((c0, c1, c2, c3), valueType: RowValue.self, sortType: Sort.self)
    }

    @_disfavoredOverload
    public static func buildBlock<C0, C1, C2, C3>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3) -> TupleTableColumnContent<RowValue, Never, (C0, C1, C2, C3)>
        where RowValue == C0.TableRowValue, C0: TableColumnContent, C1: TableColumnContent, C2: TableColumnContent, C3: TableColumnContent, C0.TableColumnSortComparator == Never, C1.TableColumnSortComparator == Never, C0.TableRowValue == C1.TableRowValue, C2.TableColumnSortComparator == Never, C1.TableRowValue == C2.TableRowValue, C3.TableColumnSortComparator == Never, C2.TableRowValue == C3.TableRowValue {
        TupleTableColumnContent((c0, c1, c2, c3), valueType: RowValue.self, sortType: Never.self)
    }

    public static func buildBlock<C0, C1, C2, C3, C4>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4) -> TupleTableColumnContent<RowValue, Sort, (C0, C1, C2, C3, C4)>
        where RowValue == C0.TableRowValue, C0: TableColumnContent, C1: TableColumnContent, C2: TableColumnContent, C3: TableColumnContent, C4: TableColumnContent, C0.TableRowValue == C1.TableRowValue, C1.TableRowValue == C2.TableRowValue, C2.TableRowValue == C3.TableRowValue, C3.TableRowValue == C4.TableRowValue {
        TupleTableColumnContent((c0, c1, c2, c3, c4), valueType: RowValue.self, sortType: Sort.self)
    }

    @_disfavoredOverload
    public static func buildBlock<C0, C1, C2, C3, C4>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4) -> TupleTableColumnContent<RowValue, Never, (C0, C1, C2, C3, C4)>
        where RowValue == C0.TableRowValue, C0: TableColumnContent, C1: TableColumnContent, C2: TableColumnContent, C3: TableColumnContent, C4: TableColumnContent, C0.TableColumnSortComparator == Never, C1.TableColumnSortComparator == Never, C0.TableRowValue == C1.TableRowValue, C2.TableColumnSortComparator == Never, C1.TableRowValue == C2.TableRowValue, C3.TableColumnSortComparator == Never, C2.TableRowValue == C3.TableRowValue, C4.TableColumnSortComparator == Never, C3.TableRowValue == C4.TableRowValue {
        TupleTableColumnContent((c0, c1, c2, c3, c4), valueType: RowValue.self, sortType: Never.self)
    }

    public static func buildBlock<C0, C1, C2, C3, C4, C5>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5) -> TupleTableColumnContent<RowValue, Sort, (C0, C1, C2, C3, C4, C5)>
        where RowValue == C0.TableRowValue, C0: TableColumnContent, C1: TableColumnContent, C2: TableColumnContent, C3: TableColumnContent, C4: TableColumnContent, C5: TableColumnContent, C0.TableRowValue == C1.TableRowValue, C1.TableRowValue == C2.TableRowValue, C2.TableRowValue == C3.TableRowValue, C3.TableRowValue == C4.TableRowValue, C4.TableRowValue == C5.TableRowValue {
        TupleTableColumnContent((c0, c1, c2, c3, c4, c5), valueType: RowValue.self, sortType: Sort.self)
    }

    @_disfavoredOverload
    public static func buildBlock<C0, C1, C2, C3, C4, C5>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5) -> TupleTableColumnContent<RowValue, Never, (C0, C1, C2, C3, C4, C5)>
        where RowValue == C0.TableRowValue, C0: TableColumnContent, C1: TableColumnContent, C2: TableColumnContent, C3: TableColumnContent, C4: TableColumnContent, C5: TableColumnContent, C0.TableColumnSortComparator == Never, C1.TableColumnSortComparator == Never, C0.TableRowValue == C1.TableRowValue, C2.TableColumnSortComparator == Never, C1.TableRowValue == C2.TableRowValue, C3.TableColumnSortComparator == Never, C2.TableRowValue == C3.TableRowValue, C4.TableColumnSortComparator == Never, C3.TableRowValue == C4.TableRowValue, C5.TableColumnSortComparator == Never, C4.TableRowValue == C5.TableRowValue {
        TupleTableColumnContent((c0, c1, c2, c3, c4, c5), valueType: RowValue.self, sortType: Never.self)
    }

    public static func buildBlock<C0, C1, C2, C3, C4, C5, C6>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5, _ c6: C6) -> TupleTableColumnContent<RowValue, Sort, (C0, C1, C2, C3, C4, C5, C6)>
        where RowValue == C0.TableRowValue, C0: TableColumnContent, C1: TableColumnContent, C2: TableColumnContent, C3: TableColumnContent, C4: TableColumnContent, C5: TableColumnContent, C6: TableColumnContent, C0.TableRowValue == C1.TableRowValue, C1.TableRowValue == C2.TableRowValue, C2.TableRowValue == C3.TableRowValue, C3.TableRowValue == C4.TableRowValue, C4.TableRowValue == C5.TableRowValue, C5.TableRowValue == C6.TableRowValue {
        TupleTableColumnContent((c0, c1, c2, c3, c4, c5, c6), valueType: RowValue.self, sortType: Sort.self)
    }

    @_disfavoredOverload
    public static func buildBlock<C0, C1, C2, C3, C4, C5, C6>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5, _ c6: C6) -> TupleTableColumnContent<RowValue, Never, (C0, C1, C2, C3, C4, C5, C6)>
        where RowValue == C0.TableRowValue, C0: TableColumnContent, C1: TableColumnContent, C2: TableColumnContent, C3: TableColumnContent, C4: TableColumnContent, C5: TableColumnContent, C6: TableColumnContent, C0.TableColumnSortComparator == Never, C1.TableColumnSortComparator == Never, C0.TableRowValue == C1.TableRowValue, C2.TableColumnSortComparator == Never, C1.TableRowValue == C2.TableRowValue, C3.TableColumnSortComparator == Never, C2.TableRowValue == C3.TableRowValue, C4.TableColumnSortComparator == Never, C3.TableRowValue == C4.TableRowValue, C5.TableColumnSortComparator == Never, C4.TableRowValue == C5.TableRowValue, C6.TableColumnSortComparator == Never, C5.TableRowValue == C6.TableRowValue {
        TupleTableColumnContent((c0, c1, c2, c3, c4, c5, c6), valueType: RowValue.self, sortType: Never.self)
    }

    public static func buildBlock<C0, C1, C2, C3, C4, C5, C6, C7>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5, _ c6: C6, _ c7: C7) -> TupleTableColumnContent<RowValue, Sort, (C0, C1, C2, C3, C4, C5, C6, C7)>
        where RowValue == C0.TableRowValue, C0: TableColumnContent, C1: TableColumnContent, C2: TableColumnContent, C3: TableColumnContent, C4: TableColumnContent, C5: TableColumnContent, C6: TableColumnContent, C7: TableColumnContent, C0.TableRowValue == C1.TableRowValue, C1.TableRowValue == C2.TableRowValue, C2.TableRowValue == C3.TableRowValue, C3.TableRowValue == C4.TableRowValue, C4.TableRowValue == C5.TableRowValue, C5.TableRowValue == C6.TableRowValue, C6.TableRowValue == C7.TableRowValue {
        TupleTableColumnContent((c0, c1, c2, c3, c4, c5, c6, c7), valueType: RowValue.self, sortType: Sort.self)
    }

    @_disfavoredOverload
    public static func buildBlock<C0, C1, C2, C3, C4, C5, C6, C7>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5, _ c6: C6, _ c7: C7) -> TupleTableColumnContent<RowValue, Never, (C0, C1, C2, C3, C4, C5, C6, C7)>
        where RowValue == C0.TableRowValue, C0: TableColumnContent, C1: TableColumnContent, C2: TableColumnContent, C3: TableColumnContent, C4: TableColumnContent, C5: TableColumnContent, C6: TableColumnContent, C7: TableColumnContent, C0.TableColumnSortComparator == Never, C1.TableColumnSortComparator == Never, C0.TableRowValue == C1.TableRowValue, C2.TableColumnSortComparator == Never, C1.TableRowValue == C2.TableRowValue, C3.TableColumnSortComparator == Never, C2.TableRowValue == C3.TableRowValue, C4.TableColumnSortComparator == Never, C3.TableRowValue == C4.TableRowValue, C5.TableColumnSortComparator == Never, C4.TableRowValue == C5.TableRowValue, C6.TableColumnSortComparator == Never, C5.TableRowValue == C6.TableRowValue, C7.TableColumnSortComparator == Never, C6.TableRowValue == C7.TableRowValue {
        TupleTableColumnContent((c0, c1, c2, c3, c4, c5, c6, c7), valueType: RowValue.self, sortType: Never.self)
    }

    public static func buildBlock<C0, C1, C2, C3, C4, C5, C6, C7, C8>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5, _ c6: C6, _ c7: C7, _ c8: C8) -> TupleTableColumnContent<RowValue, Sort, (C0, C1, C2, C3, C4, C5, C6, C7, C8)>
        where RowValue == C0.TableRowValue, C0: TableColumnContent, C1: TableColumnContent, C2: TableColumnContent, C3: TableColumnContent, C4: TableColumnContent, C5: TableColumnContent, C6: TableColumnContent, C7: TableColumnContent, C8: TableColumnContent, C0.TableRowValue == C1.TableRowValue, C1.TableRowValue == C2.TableRowValue, C2.TableRowValue == C3.TableRowValue, C3.TableRowValue == C4.TableRowValue, C4.TableRowValue == C5.TableRowValue, C5.TableRowValue == C6.TableRowValue, C6.TableRowValue == C7.TableRowValue, C7.TableRowValue == C8.TableRowValue {
        TupleTableColumnContent((c0, c1, c2, c3, c4, c5, c6, c7, c8), valueType: RowValue.self, sortType: Sort.self)
    }

    @_disfavoredOverload
    public static func buildBlock<C0, C1, C2, C3, C4, C5, C6, C7, C8>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5, _ c6: C6, _ c7: C7, _ c8: C8) -> TupleTableColumnContent<RowValue, Never, (C0, C1, C2, C3, C4, C5, C6, C7, C8)>
        where RowValue == C0.TableRowValue, C0: TableColumnContent, C1: TableColumnContent, C2: TableColumnContent, C3: TableColumnContent, C4: TableColumnContent, C5: TableColumnContent, C6: TableColumnContent, C7: TableColumnContent, C8: TableColumnContent, C0.TableColumnSortComparator == Never, C1.TableColumnSortComparator == Never, C0.TableRowValue == C1.TableRowValue, C2.TableColumnSortComparator == Never, C1.TableRowValue == C2.TableRowValue, C3.TableColumnSortComparator == Never, C2.TableRowValue == C3.TableRowValue, C4.TableColumnSortComparator == Never, C3.TableRowValue == C4.TableRowValue, C5.TableColumnSortComparator == Never, C4.TableRowValue == C5.TableRowValue, C6.TableColumnSortComparator == Never, C5.TableRowValue == C6.TableRowValue, C7.TableColumnSortComparator == Never, C6.TableRowValue == C7.TableRowValue, C8.TableColumnSortComparator == Never, C7.TableRowValue == C8.TableRowValue {
        TupleTableColumnContent((c0, c1, c2, c3, c4, c5, c6, c7, c8), valueType: RowValue.self, sortType: Never.self)
    }

    public static func buildBlock<C0, C1, C2, C3, C4, C5, C6, C7, C8, C9>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5, _ c6: C6, _ c7: C7, _ c8: C8, _ c9: C9) -> TupleTableColumnContent<RowValue, Sort, (C0, C1, C2, C3, C4, C5, C6, C7, C8, C9)>
        where RowValue == C0.TableRowValue, C0: TableColumnContent, C1: TableColumnContent, C2: TableColumnContent, C3: TableColumnContent, C4: TableColumnContent, C5: TableColumnContent, C6: TableColumnContent, C7: TableColumnContent, C8: TableColumnContent, C9: TableColumnContent, C0.TableRowValue == C1.TableRowValue, C1.TableRowValue == C2.TableRowValue, C2.TableRowValue == C3.TableRowValue, C3.TableRowValue == C4.TableRowValue, C4.TableRowValue == C5.TableRowValue, C5.TableRowValue == C6.TableRowValue, C6.TableRowValue == C7.TableRowValue, C7.TableRowValue == C8.TableRowValue, C8.TableRowValue == C9.TableRowValue {
        TupleTableColumnContent((c0, c1, c2, c3, c4, c5, c6, c7, c8, c9), valueType: RowValue.self, sortType: Sort.self)
    }

    @_disfavoredOverload
    public static func buildBlock<C0, C1, C2, C3, C4, C5, C6, C7, C8, C9>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5, _ c6: C6, _ c7: C7, _ c8: C8, _ c9: C9) -> TupleTableColumnContent<RowValue, Never, (C0, C1, C2, C3, C4, C5, C6, C7, C8, C9)>
        where RowValue == C0.TableRowValue, C0: TableColumnContent, C1: TableColumnContent, C2: TableColumnContent, C3: TableColumnContent, C4: TableColumnContent, C5: TableColumnContent, C6: TableColumnContent, C7: TableColumnContent, C8: TableColumnContent, C9: TableColumnContent, C0.TableColumnSortComparator == Never, C1.TableColumnSortComparator == Never, C0.TableRowValue == C1.TableRowValue, C2.TableColumnSortComparator == Never, C1.TableRowValue == C2.TableRowValue, C3.TableColumnSortComparator == Never, C2.TableRowValue == C3.TableRowValue, C4.TableColumnSortComparator == Never, C3.TableRowValue == C4.TableRowValue, C5.TableColumnSortComparator == Never, C4.TableRowValue == C5.TableRowValue, C6.TableColumnSortComparator == Never, C5.TableRowValue == C6.TableRowValue, C7.TableColumnSortComparator == Never, C6.TableRowValue == C7.TableRowValue, C8.TableColumnSortComparator == Never, C7.TableRowValue == C8.TableRowValue, C9.TableColumnSortComparator == Never, C8.TableRowValue == C9.TableRowValue {
        TupleTableColumnContent((c0, c1, c2, c3, c4, c5, c6, c7, c8, c9), valueType: RowValue.self, sortType: Never.self)
    }
}

@available(*, unavailable) extension TableColumnBuilder: Sendable {}

@available(OpenSwiftUI_v3_0, *)
@resultBuilder
public struct TableRowBuilder<Value> where Value: Identifiable {
    public static func buildExpression<Content>(_ content: Content) -> Content
        where Value == Content.TableRowValue, Content: TableRowContent {
        content
    }

    public static func buildBlock<C>(_ content: C) -> C where Value == C.TableRowValue, C: TableRowContent {
        content
    }

    public static func buildIf<C>(_ content: C?) -> C? where Value == C.TableRowValue, C: TableRowContent {
        content
    }

    public static func buildEither<T, F>(first: T) -> _ConditionalContent<T, F>
        where Value == T.TableRowValue, T: TableRowContent, F: TableRowContent, T.TableRowValue == F.TableRowValue {
        _ConditionalContent<T, F>(storage: .trueContent(first))
    }

    public static func buildEither<T, F>(second: F) -> _ConditionalContent<T, F>
        where Value == T.TableRowValue, T: TableRowContent, F: TableRowContent, T.TableRowValue == F.TableRowValue {
        _ConditionalContent<T, F>(storage: .falseContent(second))
    }

    public static func buildBlock<C0, C1>(_ c0: C0, _ c1: C1) -> TupleTableRowContent<Value, (C0, C1)>
        where Value == C0.TableRowValue, C0: TableRowContent, C1: TableRowContent, C0.TableRowValue == C1.TableRowValue {
        TupleTableRowContent((c0, c1), ofType: Value.self)
    }

    public static func buildBlock<C0, C1, C2>(_ c0: C0, _ c1: C1, _ c2: C2) -> TupleTableRowContent<Value, (C0, C1, C2)>
        where Value == C0.TableRowValue, C0: TableRowContent, C1: TableRowContent, C2: TableRowContent, C0.TableRowValue == C1.TableRowValue, C1.TableRowValue == C2.TableRowValue {
        TupleTableRowContent((c0, c1, c2), ofType: Value.self)
    }

    public static func buildBlock<C0, C1, C2, C3>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3) -> TupleTableRowContent<Value, (C0, C1, C2, C3)>
        where Value == C0.TableRowValue, C0: TableRowContent, C1: TableRowContent, C2: TableRowContent, C3: TableRowContent, C0.TableRowValue == C1.TableRowValue, C1.TableRowValue == C2.TableRowValue, C2.TableRowValue == C3.TableRowValue {
        TupleTableRowContent((c0, c1, c2, c3), ofType: Value.self)
    }

    public static func buildBlock<C0, C1, C2, C3, C4>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4) -> TupleTableRowContent<Value, (C0, C1, C2, C3, C4)>
        where Value == C0.TableRowValue, C0: TableRowContent, C1: TableRowContent, C2: TableRowContent, C3: TableRowContent, C4: TableRowContent, C0.TableRowValue == C1.TableRowValue, C1.TableRowValue == C2.TableRowValue, C2.TableRowValue == C3.TableRowValue, C3.TableRowValue == C4.TableRowValue {
        TupleTableRowContent((c0, c1, c2, c3, c4), ofType: Value.self)
    }

    public static func buildBlock<C0, C1, C2, C3, C4, C5>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5) -> TupleTableRowContent<Value, (C0, C1, C2, C3, C4, C5)>
        where Value == C0.TableRowValue, C0: TableRowContent, C1: TableRowContent, C2: TableRowContent, C3: TableRowContent, C4: TableRowContent, C5: TableRowContent, C0.TableRowValue == C1.TableRowValue, C1.TableRowValue == C2.TableRowValue, C2.TableRowValue == C3.TableRowValue, C3.TableRowValue == C4.TableRowValue, C4.TableRowValue == C5.TableRowValue {
        TupleTableRowContent((c0, c1, c2, c3, c4, c5), ofType: Value.self)
    }

    public static func buildBlock<C0, C1, C2, C3, C4, C5, C6>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5, _ c6: C6) -> TupleTableRowContent<Value, (C0, C1, C2, C3, C4, C5, C6)>
        where Value == C0.TableRowValue, C0: TableRowContent, C1: TableRowContent, C2: TableRowContent, C3: TableRowContent, C4: TableRowContent, C5: TableRowContent, C6: TableRowContent, C0.TableRowValue == C1.TableRowValue, C1.TableRowValue == C2.TableRowValue, C2.TableRowValue == C3.TableRowValue, C3.TableRowValue == C4.TableRowValue, C4.TableRowValue == C5.TableRowValue, C5.TableRowValue == C6.TableRowValue {
        TupleTableRowContent((c0, c1, c2, c3, c4, c5, c6), ofType: Value.self)
    }

    public static func buildBlock<C0, C1, C2, C3, C4, C5, C6, C7>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5, _ c6: C6, _ c7: C7) -> TupleTableRowContent<Value, (C0, C1, C2, C3, C4, C5, C6, C7)>
        where Value == C0.TableRowValue, C0: TableRowContent, C1: TableRowContent, C2: TableRowContent, C3: TableRowContent, C4: TableRowContent, C5: TableRowContent, C6: TableRowContent, C7: TableRowContent, C0.TableRowValue == C1.TableRowValue, C1.TableRowValue == C2.TableRowValue, C2.TableRowValue == C3.TableRowValue, C3.TableRowValue == C4.TableRowValue, C4.TableRowValue == C5.TableRowValue, C5.TableRowValue == C6.TableRowValue, C6.TableRowValue == C7.TableRowValue {
        TupleTableRowContent((c0, c1, c2, c3, c4, c5, c6, c7), ofType: Value.self)
    }

    public static func buildBlock<C0, C1, C2, C3, C4, C5, C6, C7, C8>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5, _ c6: C6, _ c7: C7, _ c8: C8) -> TupleTableRowContent<Value, (C0, C1, C2, C3, C4, C5, C6, C7, C8)>
        where Value == C0.TableRowValue, C0: TableRowContent, C1: TableRowContent, C2: TableRowContent, C3: TableRowContent, C4: TableRowContent, C5: TableRowContent, C6: TableRowContent, C7: TableRowContent, C8: TableRowContent, C0.TableRowValue == C1.TableRowValue, C1.TableRowValue == C2.TableRowValue, C2.TableRowValue == C3.TableRowValue, C3.TableRowValue == C4.TableRowValue, C4.TableRowValue == C5.TableRowValue, C5.TableRowValue == C6.TableRowValue, C6.TableRowValue == C7.TableRowValue, C7.TableRowValue == C8.TableRowValue {
        TupleTableRowContent((c0, c1, c2, c3, c4, c5, c6, c7, c8), ofType: Value.self)
    }

    public static func buildBlock<C0, C1, C2, C3, C4, C5, C6, C7, C8, C9>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5, _ c6: C6, _ c7: C7, _ c8: C8, _ c9: C9) -> TupleTableRowContent<Value, (C0, C1, C2, C3, C4, C5, C6, C7, C8, C9)>
        where Value == C0.TableRowValue, C0: TableRowContent, C1: TableRowContent, C2: TableRowContent, C3: TableRowContent, C4: TableRowContent, C5: TableRowContent, C6: TableRowContent, C7: TableRowContent, C8: TableRowContent, C9: TableRowContent, C0.TableRowValue == C1.TableRowValue, C1.TableRowValue == C2.TableRowValue, C2.TableRowValue == C3.TableRowValue, C3.TableRowValue == C4.TableRowValue, C4.TableRowValue == C5.TableRowValue, C5.TableRowValue == C6.TableRowValue, C6.TableRowValue == C7.TableRowValue, C7.TableRowValue == C8.TableRowValue, C8.TableRowValue == C9.TableRowValue {
        TupleTableRowContent((c0, c1, c2, c3, c4, c5, c6, c7, c8, c9), ofType: Value.self)
    }
}

@available(*, unavailable) extension TableRowBuilder: Sendable {}

// MARK: - Table

/// What a table selects: nothing, one row, or a set of rows.
enum _FinchTableSelection {
    case none
    case single(get: () -> AnyHashable?, set: (AnyHashable?) -> Void)
    case multiple(get: () -> Set<AnyHashable>, set: (Set<AnyHashable>) -> Void)

    func contains(_ id: AnyHashable) -> Bool {
        switch self {
        case .none: false
        case let .single(get, _): get() == id
        case let .multiple(get, _): get().contains(id)
        }
    }

    func select(_ id: AnyHashable) {
        switch self {
        case .none: break
        case let .single(_, set): set(id)
        case let .multiple(get, set):
            // command adds to the selection, or takes from it
            if NSApplication.shared.currentEvent?.modifierFlags.contains(.command) == true {
                set(get().symmetricDifference([id]))
            } else {
                set([id])
            }
        }
    }
}

/// The sort order binding, type-erased: the comparators and how to set them.
struct _FinchTableSortOrder {
    var get: () -> [Any]
    var set: ([Any]) -> Void
}

@available(OpenSwiftUI_v3_0, *)
@MainActor
@preconcurrency
public struct Table<Value, Rows, Columns>: View
    where Value == Rows.TableRowValue, Rows: TableRowContent, Columns: TableColumnContent,
    Rows.TableRowValue == Columns.TableRowValue {
    var rows: Rows
    var columns: Columns
    var selection: _FinchTableSelection = .none
    var sortOrder: _FinchTableSortOrder?
    var columnCustomization: Binding<TableColumnCustomization<Value>>?
    @Environment(\._finchTableStyles) private var styles

    nonisolated init(rows: Rows, columns: Columns, selection: _FinchTableSelection, sortOrder: _FinchTableSortOrder?,
                     columnCustomization: Binding<TableColumnCustomization<Value>>? = nil) {
        self.rows = rows
        self.columns = columns
        self.selection = selection
        self.sortOrder = sortOrder
        self.columnCustomization = columnCustomization
    }

    @MainActor
    @preconcurrency
    public var body: some View {
        let content = _FinchTableView(columns: _finchTableColumnsOf(columns, Value.self),
                                       rows: _finchTableRowsOf(rows),
                                       selection: selection, sortOrder: sortOrder,
                                       columnCustomization: columnCustomization)
        let style = styles.last ?? _FinchAnyTableStyle(AutomaticTableStyle())
        return style.body(TableStyleConfiguration())
            .environment(\._finchTableStyles, Array(styles.dropLast()))
            .viewAlias(TableStyleConfiguration.Content.self) { content }
    }
}

@available(*, unavailable) extension Table: Sendable {}

func _finchSelection<ID: Hashable>(_ binding: Binding<ID?>) -> _FinchTableSelection {
    .single(get: { binding.wrappedValue.map(AnyHashable.init) }, set: { binding.wrappedValue = $0?.base as? ID })
}

func _finchSelection<ID: Hashable>(_ binding: Binding<Set<ID>>) -> _FinchTableSelection {
    .multiple(get: { Set(binding.wrappedValue.map(AnyHashable.init)) },
              set: { binding.wrappedValue = Set($0.compactMap { $0.base as? ID }) })
}

func _finchSortOrder<Sort>(_ binding: Binding<[Sort]>) -> _FinchTableSortOrder {
    _FinchTableSortOrder(get: { binding.wrappedValue }, set: { binding.wrappedValue = $0.compactMap { $0 as? Sort } })
}

@available(OpenSwiftUI_v3_0, *)
extension Table {
    nonisolated public init(of valueType: Value.Type,
                            @TableColumnBuilder<Value, Never> columns: () -> Columns,
                            @TableRowBuilder<Value> rows: () -> Rows) {
        self.init(rows: rows(), columns: columns(), selection: .none, sortOrder: nil)
    }

    nonisolated public init(of valueType: Value.Type, selection: Binding<Value.ID?>,
                            @TableColumnBuilder<Value, Never> columns: () -> Columns,
                            @TableRowBuilder<Value> rows: () -> Rows) {
        self.init(rows: rows(), columns: columns(), selection: _finchSelection(selection), sortOrder: nil)
    }

    nonisolated public init(of valueType: Value.Type, selection: Binding<Set<Value.ID>>,
                            @TableColumnBuilder<Value, Never> columns: () -> Columns,
                            @TableRowBuilder<Value> rows: () -> Rows) {
        self.init(rows: rows(), columns: columns(), selection: _finchSelection(selection), sortOrder: nil)
    }

    nonisolated public init<Sort>(of valueType: Value.Type = Value.self, sortOrder: Binding<[Sort]>,
                                  @TableColumnBuilder<Value, Sort> columns: () -> Columns,
                                  @TableRowBuilder<Value> rows: () -> Rows)
        where Sort: SortComparator, Columns.TableRowValue == Sort.Compared {
        self.init(rows: rows(), columns: columns(), selection: .none, sortOrder: _finchSortOrder(sortOrder))
    }

    nonisolated public init<Sort>(of valueType: Value.Type = Value.self, selection: Binding<Value.ID?>,
                                  sortOrder: Binding<[Sort]>,
                                  @TableColumnBuilder<Value, Sort> columns: () -> Columns,
                                  @TableRowBuilder<Value> rows: () -> Rows)
        where Sort: SortComparator, Columns.TableRowValue == Sort.Compared {
        self.init(rows: rows(), columns: columns(), selection: _finchSelection(selection),
                  sortOrder: _finchSortOrder(sortOrder))
    }

    nonisolated public init<Sort>(of valueType: Value.Type = Value.self, selection: Binding<Set<Value.ID>>,
                                  sortOrder: Binding<[Sort]>,
                                  @TableColumnBuilder<Value, Sort> columns: () -> Columns,
                                  @TableRowBuilder<Value> rows: () -> Rows)
        where Sort: SortComparator, Columns.TableRowValue == Sort.Compared {
        self.init(rows: rows(), columns: columns(), selection: _finchSelection(selection),
                  sortOrder: _finchSortOrder(sortOrder))
    }

    @usableFromInline
    nonisolated init(@TableColumnBuilder<Value, Never> columns: () -> Columns, @TableRowBuilder<Value> rows: () -> Rows) {
        self.init(rows: rows(), columns: columns(), selection: .none, sortOrder: nil)
    }

    @usableFromInline
    nonisolated init(selection: Binding<Value.ID?>, @TableColumnBuilder<Value, Never> columns: () -> Columns,
                     @TableRowBuilder<Value> rows: () -> Rows) {
        self.init(rows: rows(), columns: columns(), selection: _finchSelection(selection), sortOrder: nil)
    }

    @usableFromInline
    nonisolated init(selection: Binding<Set<Value.ID>>, @TableColumnBuilder<Value, Never> columns: () -> Columns,
                     @TableRowBuilder<Value> rows: () -> Rows) {
        self.init(rows: rows(), columns: columns(), selection: _finchSelection(selection), sortOrder: nil)
    }

    nonisolated public init<Sort>(sortOrder: Binding<[Sort]>, @TableColumnBuilder<Value, Sort> columns: () -> Columns,
                                  @TableRowBuilder<Value> rows: () -> Rows)
        where Sort: SortComparator, Columns.TableRowValue == Sort.Compared {
        self.init(rows: rows(), columns: columns(), selection: .none, sortOrder: _finchSortOrder(sortOrder))
    }

    nonisolated public init<Sort>(selection: Binding<Value.ID?>, sortOrder: Binding<[Sort]>,
                                  @TableColumnBuilder<Value, Sort> columns: () -> Columns, @TableRowBuilder<Value> rows: () -> Rows)
        where Sort: SortComparator, Columns.TableRowValue == Sort.Compared {
        self.init(rows: rows(), columns: columns(), selection: _finchSelection(selection), sortOrder: _finchSortOrder(sortOrder))
    }

    nonisolated public init<Sort>(selection: Binding<Set<Value.ID>>, sortOrder: Binding<[Sort]>,
                                  @TableColumnBuilder<Value, Sort> columns: () -> Columns, @TableRowBuilder<Value> rows: () -> Rows)
        where Sort: SortComparator, Columns.TableRowValue == Sort.Compared {
        self.init(rows: rows(), columns: columns(), selection: _finchSelection(selection), sortOrder: _finchSortOrder(sortOrder))
    }

    nonisolated public init(of valueType: Value.Type, columnCustomization: Binding<TableColumnCustomization<Value>>,
                            @TableColumnBuilder<Value, Never> columns: () -> Columns,
                            @TableRowBuilder<Value> rows: () -> Rows) {
        self.init(rows: rows(), columns: columns(), selection: .none, sortOrder: nil,
                  columnCustomization: columnCustomization)
    }

    nonisolated public init(of valueType: Value.Type, selection: Binding<Value.ID?>,
                            columnCustomization: Binding<TableColumnCustomization<Value>>,
                            @TableColumnBuilder<Value, Never> columns: () -> Columns,
                            @TableRowBuilder<Value> rows: () -> Rows) {
        self.init(rows: rows(), columns: columns(), selection: _finchSelection(selection), sortOrder: nil,
                  columnCustomization: columnCustomization)
    }

    nonisolated public init(of valueType: Value.Type, selection: Binding<Set<Value.ID>>,
                            columnCustomization: Binding<TableColumnCustomization<Value>>,
                            @TableColumnBuilder<Value, Never> columns: () -> Columns,
                            @TableRowBuilder<Value> rows: () -> Rows) {
        self.init(rows: rows(), columns: columns(), selection: _finchSelection(selection), sortOrder: nil,
                  columnCustomization: columnCustomization)
    }

    nonisolated public init<Sort>(of valueType: Value.Type = Value.self, sortOrder: Binding<[Sort]>,
                                  columnCustomization: Binding<TableColumnCustomization<Value>>,
                                  @TableColumnBuilder<Value, Sort> columns: () -> Columns,
                                  @TableRowBuilder<Value> rows: () -> Rows)
        where Sort: SortComparator, Columns.TableRowValue == Sort.Compared {
        self.init(rows: rows(), columns: columns(), selection: .none,
                  sortOrder: _finchSortOrder(sortOrder), columnCustomization: columnCustomization)
    }

    nonisolated public init<Sort>(of valueType: Value.Type = Value.self, selection: Binding<Value.ID?>,
                                  sortOrder: Binding<[Sort]>, columnCustomization: Binding<TableColumnCustomization<Value>>,
                                  @TableColumnBuilder<Value, Sort> columns: () -> Columns,
                                  @TableRowBuilder<Value> rows: () -> Rows)
        where Sort: SortComparator, Columns.TableRowValue == Sort.Compared {
        self.init(rows: rows(), columns: columns(), selection: _finchSelection(selection),
                  sortOrder: _finchSortOrder(sortOrder), columnCustomization: columnCustomization)
    }

    nonisolated public init<Sort>(of valueType: Value.Type = Value.self, selection: Binding<Set<Value.ID>>,
                                  sortOrder: Binding<[Sort]>, columnCustomization: Binding<TableColumnCustomization<Value>>,
                                  @TableColumnBuilder<Value, Sort> columns: () -> Columns,
                                  @TableRowBuilder<Value> rows: () -> Rows)
        where Sort: SortComparator, Columns.TableRowValue == Sort.Compared {
        self.init(rows: rows(), columns: columns(), selection: _finchSelection(selection),
                  sortOrder: _finchSortOrder(sortOrder), columnCustomization: columnCustomization)
    }
}

@available(OpenSwiftUI_v3_0, *)
extension Table {
    nonisolated public init<Data>(_ data: Data, @TableColumnBuilder<Value, Never> columns: () -> Columns)
        where Rows == TableForEachContent<Data>, Data: RandomAccessCollection, Columns.TableRowValue == Data.Element {
        self.init(rows: TableForEachContent(data: data), columns: columns(), selection: .none, sortOrder: nil)
    }

    nonisolated public init<Data>(_ data: Data, selection: Binding<Value.ID?>, @TableColumnBuilder<Value, Never> columns: () -> Columns)
        where Rows == TableForEachContent<Data>, Data: RandomAccessCollection, Columns.TableRowValue == Data.Element {
        self.init(rows: TableForEachContent(data: data), columns: columns(), selection: _finchSelection(selection), sortOrder: nil)
    }

    nonisolated public init<Data>(_ data: Data, selection: Binding<Set<Value.ID>>,
                                  @TableColumnBuilder<Value, Never> columns: () -> Columns)
        where Rows == TableForEachContent<Data>, Data: RandomAccessCollection, Columns.TableRowValue == Data.Element {
        self.init(rows: TableForEachContent(data: data), columns: columns(), selection: _finchSelection(selection), sortOrder: nil)
    }

    nonisolated public init<Data, Sort>(_ data: Data, sortOrder: Binding<[Sort]>, @TableColumnBuilder<Value, Sort> columns: () -> Columns)
        where Rows == TableForEachContent<Data>, Data: RandomAccessCollection, Sort: SortComparator,
        Columns.TableRowValue == Data.Element, Data.Element == Sort.Compared {
        self.init(rows: TableForEachContent(data: data), columns: columns(), selection: .none, sortOrder: _finchSortOrder(sortOrder))
    }

    nonisolated public init<Data, Sort>(_ data: Data, selection: Binding<Value.ID?>, sortOrder: Binding<[Sort]>,
                                        @TableColumnBuilder<Value, Sort> columns: () -> Columns)
        where Rows == TableForEachContent<Data>, Data: RandomAccessCollection, Sort: SortComparator,
        Columns.TableRowValue == Data.Element, Data.Element == Sort.Compared {
        self.init(rows: TableForEachContent(data: data), columns: columns(), selection: _finchSelection(selection),
                  sortOrder: _finchSortOrder(sortOrder))
    }

    nonisolated public init<Data, Sort>(_ data: Data, selection: Binding<Set<Value.ID>>, sortOrder: Binding<[Sort]>,
                                        @TableColumnBuilder<Value, Sort> columns: () -> Columns)
        where Rows == TableForEachContent<Data>, Data: RandomAccessCollection, Sort: SortComparator,
        Columns.TableRowValue == Data.Element, Data.Element == Sort.Compared {
        self.init(rows: TableForEachContent(data: data), columns: columns(), selection: _finchSelection(selection),
                  sortOrder: _finchSortOrder(sortOrder))
    }

    nonisolated public init<Data>(_ data: Data, columnCustomization: Binding<TableColumnCustomization<Value>>,
                                  @TableColumnBuilder<Value, Never> columns: () -> Columns)
        where Rows == TableForEachContent<Data>, Data: RandomAccessCollection, Columns.TableRowValue == Data.Element {
        self.init(rows: TableForEachContent(data: data), columns: columns(), selection: .none, sortOrder: nil,
                  columnCustomization: columnCustomization)
    }

    nonisolated public init<Data>(_ data: Data, selection: Binding<Value.ID?>,
                                  columnCustomization: Binding<TableColumnCustomization<Value>>,
                                  @TableColumnBuilder<Value, Never> columns: () -> Columns)
        where Rows == TableForEachContent<Data>, Data: RandomAccessCollection, Columns.TableRowValue == Data.Element {
        self.init(rows: TableForEachContent(data: data), columns: columns(), selection: _finchSelection(selection),
                  sortOrder: nil, columnCustomization: columnCustomization)
    }

    nonisolated public init<Data>(_ data: Data, selection: Binding<Set<Value.ID>>,
                                  columnCustomization: Binding<TableColumnCustomization<Value>>,
                                  @TableColumnBuilder<Value, Never> columns: () -> Columns)
        where Rows == TableForEachContent<Data>, Data: RandomAccessCollection, Columns.TableRowValue == Data.Element {
        self.init(rows: TableForEachContent(data: data), columns: columns(), selection: _finchSelection(selection),
                  sortOrder: nil, columnCustomization: columnCustomization)
    }

    nonisolated public init<Data, Sort>(_ data: Data, sortOrder: Binding<[Sort]>,
                                        columnCustomization: Binding<TableColumnCustomization<Value>>,
                                        @TableColumnBuilder<Value, Sort> columns: () -> Columns)
        where Rows == TableForEachContent<Data>, Data: RandomAccessCollection, Sort: SortComparator,
        Columns.TableRowValue == Data.Element, Data.Element == Sort.Compared {
        self.init(rows: TableForEachContent(data: data), columns: columns(), selection: .none,
                  sortOrder: _finchSortOrder(sortOrder), columnCustomization: columnCustomization)
    }

    nonisolated public init<Data, Sort>(_ data: Data, selection: Binding<Value.ID?>, sortOrder: Binding<[Sort]>,
                                        columnCustomization: Binding<TableColumnCustomization<Value>>,
                                        @TableColumnBuilder<Value, Sort> columns: () -> Columns)
        where Rows == TableForEachContent<Data>, Data: RandomAccessCollection, Sort: SortComparator,
        Columns.TableRowValue == Data.Element, Data.Element == Sort.Compared {
        self.init(rows: TableForEachContent(data: data), columns: columns(), selection: _finchSelection(selection),
                  sortOrder: _finchSortOrder(sortOrder), columnCustomization: columnCustomization)
    }

    nonisolated public init<Data, Sort>(_ data: Data, selection: Binding<Set<Value.ID>>, sortOrder: Binding<[Sort]>,
                                        columnCustomization: Binding<TableColumnCustomization<Value>>,
                                        @TableColumnBuilder<Value, Sort> columns: () -> Columns)
        where Rows == TableForEachContent<Data>, Data: RandomAccessCollection, Sort: SortComparator,
        Columns.TableRowValue == Data.Element, Data.Element == Sort.Compared {
        self.init(rows: TableForEachContent(data: data), columns: columns(), selection: _finchSelection(selection),
                  sortOrder: _finchSortOrder(sortOrder), columnCustomization: columnCustomization)
    }
}

// MARK: - Drawing

/// The table: a header of titles over scrolling rows of cells.
struct _FinchTableView<Value: Identifiable>: View {
    var columns: [_FinchTableColumn<Value>]
    var rows: [_FinchTableRow]
    var selection: _FinchTableSelection
    var sortOrder: _FinchTableSortOrder?
    var columnCustomization: Binding<TableColumnCustomization<Value>>?
    @Environment(\._finchTableAppearance) private var appearance
    @Environment(\._finchTableHeaders) private var headers
    /// The rows disclosed by the table itself, by their ids and those above them.
    @State private var expanded: Set<[AnyHashable]> = []

    private var visibleColumns: [_FinchTableColumn<Value>] {
        let visible = columns.filter { column in
            guard let id = column.customizationID, let columnCustomization else { return true }
            let visibility = columnCustomization.wrappedValue[visibility: id]
            if visibility == .automatic { return column.defaultVisibility != .hidden }
            return visibility == .visible
        }
        guard let order = columnCustomization?.wrappedValue.columnOrder else { return visible }
        let orderIndex = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        return visible.sorted { lhs, rhs in
            let left = lhs.customizationID.flatMap { orderIndex[$0] } ?? Int.max
            let right = rhs.customizationID.flatMap { orderIndex[$0] } ?? Int.max
            return left < right
        }
    }

    private var defaultColumnOrder: [String] { columns.compactMap(\.customizationID) }

    // MARK: Measures

    private var isBordered: Bool { appearance.kind == .bordered }
    /// Before the first column and after the last.
    private var margin: CGFloat { isBordered ? 6 : 16 }
    /// Above the first row.
    private var topInset: CGFloat { isBordered ? 0 : visibleColumns.count == 1 ? 10 : 5 }
    private static var spacing: CGFloat { 17 }
    private static var rowHeight: CGFloat { 24 }
    private static var headerHeight: CGFloat { 28 }
    private static var indentation: CGFloat { 13 }
    private static var chevronWidth: CGFloat { 9 }

    /// The columns' widths: the ideal ones, sharing equally what's left up to their maximums.
    private func widths(in width: CGFloat) -> [CGFloat] {
        let columns = visibleColumns
        let limits = columns.map { $0.width.max ?? .infinity }
        var widths = columns.map { min(max($0.width.ideal ?? 100, $0.width.min ?? 10), $0.width.max ?? .infinity) }
        var left = width - 2 * margin - Self.spacing * CGFloat(max(columns.count - 1, 0)) - widths.reduce(0, +)
        var growing = widths.indices.filter { widths[$0] < limits[$0] }
        while left > 0.01, !growing.isEmpty {
            let share = left / CGFloat(growing.count)
            for i in growing {
                let grown = min(widths[i] + share, limits[i])
                left -= grown - widths[i]
                widths[i] = grown
            }
            growing.removeAll { widths[$0] >= limits[$0] }
        }
        return widths
    }

    // MARK: Rows

    /// A row shown.
    private struct Shown: Identifiable {
        var id: AnyHashable
        var row: _FinchTableRow
        var path: [AnyHashable]
        var depth: Int
        /// Its number among the rows, for their shades and the gap above a header.
        var index: Int
    }

    private func isExpanded(_ row: _FinchTableRow, _ path: [AnyHashable]) -> Bool {
        row.isExpanded?.wrappedValue ?? expanded.contains(path)
    }

    private var shownRows: [Shown] {
        var shown: [Shown] = []
        var seen: [AnyHashable: Int] = [:]
        func add(_ rows: [_FinchTableRow], above: [AnyHashable], depth: Int) {
            for (position, row) in rows.enumerated() {
                let id = (row.value as? Value).map { AnyHashable($0.id) } ?? AnyHashable([-1, position])
                let path = above + [id]
                // values can repeat: later ones are told apart by their number
                let count = seen[path, default: 0]
                seen[path] = count + 1
                shown.append(Shown(id: AnyHashable(path + (count == 0 ? [] : [AnyHashable(count)])), row: row, path: path,
                                   depth: depth, index: shown.count))
                if let children = row.children, isExpanded(row, path) {
                    // a section's rows aren't indented
                    add(children(), above: path, depth: row.header == nil ? depth + 1 : depth)
                }
            }
        }
        add(rows, above: [], depth: 0)
        return shown
    }

    private func toggle(_ shown: Shown) {
        if let isExpanded = shown.row.isExpanded {
            isExpanded.wrappedValue.toggle()
        } else {
            expanded.formSymmetricDifference([shown.path])
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let widths = widths(in: proxy.size.width)
            let total = widths.reduce(0, +) + Self.spacing * CGFloat(max(widths.count - 1, 0)) + 2 * margin
            if total > proxy.size.width + 0.01 {
                ScrollView(.horizontal) { table(widths).frame(width: total, height: proxy.size.height) }
            } else {
                table(widths)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func table(_ widths: [CGFloat]) -> some View {
        let shown = shownRows
        let isOutline = shown.contains { $0.row.header == nil && $0.row.children != nil }
        return VStack(spacing: 0) {
            if headers != .hidden {
                header(widths)
                Divider().frame(height: 1)
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(shown) { shown in
                        if shown.row.header != nil {
                            sectionHeader(shown)
                        } else {
                            row(shown, widths, isOutline: isOutline)
                        }
                    }
                }
                .padding(.top, topInset)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func header(_ widths: [CGFloat]) -> some View {
        HStack(spacing: Self.spacing) {
            ForEach(visibleColumns.indices, id: \._finchPlace) { index in
                let column = visibleColumns[index]
                cell(index, widths) {
                    HStack(spacing: 4) {
                        column.title.font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        if let mark = sortMark(index) {
                            Text(verbatim: mark).font(.system(size: 9)).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .overlay(alignment: .trailing) {
                    if index < visibleColumns.count - 1 {
                        Color(nsColor: .separatorColor).frame(width: 1, height: 16).offset(x: Self.spacing / 2)
                    }
                }
                .onTapGesture { sort(by: index) }
                .onDrag {
                    guard let id = column.customizationID,
                          !column.disabledCustomizationBehavior.contains(.reorder) else { return NSItemProvider() }
                    return NSItemProvider(object: id as NSString)
                }
                .onDrop(of: [.plainText], isTargeted: nil) { providers in
                    guard let destinationID = column.customizationID,
                          !column.disabledCustomizationBehavior.contains(.reorder),
                          let provider = providers.first else { return false }
                    provider.loadObject(ofClass: NSString.self) { item, _ in
                        guard let sourceID = item as? String else { return }
                        DispatchQueue.main.async {
                            columnCustomization?.wrappedValue.moveColumn(sourceID, before: destinationID,
                                                                         defaultOrder: defaultColumnOrder)
                        }
                    }
                    return true
                }
                .contextMenu {
                    ForEach(visibleColumns.indices, id: \._finchPlace) { columnIndex in
                        let item = visibleColumns[columnIndex]
                        if let id = item.customizationID, let columnCustomization {
                            Toggle(isOn: Binding(get: {
                                let visibility = columnCustomization.wrappedValue[visibility: id]
                                return visibility == .visible || (visibility == .automatic && item.defaultVisibility != .hidden)
                            }, set: { isVisible in
                                columnCustomization.wrappedValue[visibility: id] = isVisible ? .visible : .hidden
                            })) {
                                item.title
                            }
                            .disabled(item.disabledCustomizationBehavior.contains(.visibility))
                        }
                    }
                }
            }
        }
        .padding(.horizontal, margin)
        .frame(height: Self.headerHeight - 1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func chevron(_ shown: Shown) -> some View {
        Text(verbatim: isExpanded(shown.row, shown.path) ? "\u{25BE}" : "\u{25B8}")
            .font(.system(size: 15))
            .foregroundStyle(.secondary)
            .fixedSize()
            .frame(width: Self.chevronWidth, height: 16)
            .contentShape(Rectangle())
            .onTapGesture { toggle(shown) }
            .accessibilityHidden(true)
    }

    /// A section's header, over all the columns.
    private func sectionHeader(_ shown: Shown) -> some View {
        HStack(spacing: 0) {
            shown.row.header
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if shown.row.children != nil { chevron(shown) }
        }
        .padding(.horizontal, margin)
        .frame(height: Self.headerHeight)
        .padding(.top, shown.index == 0 ? 0 : 20)
        .accessibilityAddTraits(.isHeader)
    }

    private func row(_ shown: Shown, _ widths: [CGFloat], isOutline: Bool) -> some View {
        let value = shown.row.value as? Value
        let id = value.map { AnyHashable($0.id) } ?? shown.id
        let selected = selection.contains(id)
        let shade = selected ? Color.accentColor :
            appearance.alternatesRowBackgrounds && shown.index % 2 == 1 ? Color.primary.opacity(0.04) : Color.clear
        let content = HStack(spacing: Self.spacing) {
            ForEach(visibleColumns.indices, id: \._finchPlace) { column in
                cell(column, widths) {
                    if column == 0, isOutline {
                        HStack(spacing: 0) {
                            ZStack(alignment: .trailing) {
                                Color.clear
                                if shown.row.children != nil { chevron(shown) }
                            }
                            .frame(width: Self.chevronWidth + Self.indentation * CGFloat(shown.depth), height: 16)
                            if let value { visibleColumns[column].cell(value) }
                        }
                    } else if let value {
                        visibleColumns[column].cell(value)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, margin)
        .frame(minHeight: Self.rowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(selected ? Color.white : Color.primary)
        .background {
            RoundedRectangle(cornerRadius: isBordered ? 0 : 5).fill(shade).padding(.horizontal, isBordered ? 0 : 10)
        }
        .contentShape(Rectangle())
        .onTapGesture { if !shown.row.isSelectionDisabled { selection.select(id) } }
        return content.modifier(_FinchTableRowBehavior(row: shown.row))
    }

    /// A column's cell, at its width.
    private func cell<C: View>(_ index: Int, _ widths: [CGFloat], @ViewBuilder _ content: () -> C) -> some View {
        content()
            .lineLimit(1)
            .frame(width: widths[index], alignment: visibleColumns[index].alignment._finchHorizontalAlignment)
    }

    /// The column's sort mark, if it's the sort order's first.
    private func sortMark(_ index: Int) -> String? {
        guard let comparator = visibleColumns[index].comparator, let first = sortOrder?.get().first else { return nil }
        guard _finchSameComparator(first, comparator) else { return nil }
        return _finchOrder(of: first) == .forward ? "\u{25B2}" : "\u{25BC}"
    }

    /// Clicking a sortable column's title: sorts by it, or reverses it if it's sorting already.
    private func sort(by index: Int) {
        guard let sortOrder, let comparator = visibleColumns[index].comparator else { return }
        var order = sortOrder.get()
        if let first = order.first, _finchSameComparator(first, comparator) {
            order[0] = _finchReversed(first)
        } else {
            order.removeAll { _finchSameComparator($0, comparator) }
            order.insert(comparator, at: 0)
        }
        sortOrder.set(order)
    }
}

/// Whether two comparators sort by the same thing (ignoring their order).
private func _finchSameComparator(_ a: Any, _ b: Any) -> Bool {
    func reset(_ c: Any) -> AnyHashable? {
        guard var comparator = c as? any SortComparator else { return nil }
        comparator.order = .forward
        return (comparator as? AnyHashable) ?? AnyHashable(String(reflecting: comparator))
    }
    return reset(a) == reset(b)
}

private func _finchOrder(of comparator: Any) -> SortOrder {
    (comparator as? any SortComparator)?.order ?? .forward
}

private func _finchReversed(_ comparator: Any) -> Any {
    guard var c = comparator as? any SortComparator else { return comparator }
    c.order = c.order == .forward ? .reverse : .forward
    return c
}

/// What a row's modifiers added: a menu, hovering, dragging and drops.
private struct _FinchTableRowBehavior: ViewModifier {
    var row: _FinchTableRow
    @State private var height: CGFloat = 0

    private var dropTypes: [UTType] { (row.insertion?.types ?? []) + (row.drop?.types ?? []) }

    private func perform(_ providers: [NSItemProvider], at location: CGPoint) -> Bool {
        // the middle of a row is the row, its edges are between rows
        let edge = row.drop == nil ? height / 2 : height / 4
        if let insertion = row.insertion, location.y < edge || location.y > height - edge || row.drop == nil {
            insertion.action(row.element + (location.y > height / 2 ? 1 : 0), providers)
        } else if let drop = row.drop {
            drop.action(providers)
        } else {
            return false
        }
        return true
    }

    @ViewBuilder
    private func hovering(_ content: Content) -> some View {
        if row.onHover.isEmpty { content } else { content.onHover { inside in row.onHover.forEach { $0(inside) } } }
    }

    @ViewBuilder
    private func dragging(_ content: some View) -> some View {
        if let provider = row.itemProvider { content.onDrag { provider() ?? NSItemProvider() } } else { content }
    }

    @ViewBuilder
    private func dropping(_ content: some View) -> some View {
        if dropTypes.isEmpty {
            content
        } else {
            content
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { height = $0 })
                .onDrop(of: dropTypes, isTargeted: nil) { perform($0, at: $1) }
        }
    }

    @ViewBuilder
    private func menu(_ content: some View) -> some View {
        if let menu = row.contextMenu { content.contextMenu { menu } } else { content }
    }

    func body(content: Content) -> some View { menu(dropping(dragging(hovering(content)))) }
}
