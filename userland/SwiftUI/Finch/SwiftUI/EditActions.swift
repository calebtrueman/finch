// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Lists and ForEach over a binding to a collection that the person can edit (EditActions), to
// Apple's interface: the rows' delete and move traits (ListEditing.swift) change the
// collection through the binding.

public import Foundation
public import SwiftUICore

@available(macOS 13.0, *)
public struct EditActions<Data>: OptionSet, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) { self.rawValue = rawValue }

    @available(*, unavailable, message: "Delete is available only for collections conforming to RangeReplaceableCollection.")
    public static var delete: EditActions<Data> { Self(rawValue: 1) }

    @available(*, unavailable, message: "Move is available only for collections conforming to MutableCollection.")
    public static var move: EditActions<Data> { Self(rawValue: 2) }

    public static var all: EditActions<Data> { [] }

    fileprivate var deletes: Bool { rawValue & 1 != 0 }
    fileprivate var moves: Bool { rawValue & 2 != 0 }
}

@available(macOS 13.0, *)
extension EditActions where Data: RangeReplaceableCollection {
    public static var delete: EditActions<Data> { Self(rawValue: 1) }
    public static var all: EditActions<Data> { Self(rawValue: 1) }
}

@available(macOS 13.0, *)
extension EditActions where Data: MutableCollection {
    public static var move: EditActions<Data> { Self(rawValue: 2) }
    public static var all: EditActions<Data> { Self(rawValue: 2) }
}

@available(macOS 13.0, *)
extension EditActions where Data: MutableCollection, Data: RangeReplaceableCollection {
    public static var all: EditActions<Data> { Self(rawValue: 3) }
}

// MARK: - Rows

/// A row of an editable collection, with what deletes and moves it.
@available(macOS 13.0, *)
public struct EditableCollectionContent<Content, Data> {
    var content: Content
    var delete: ((IndexSet) -> Void)?
    var move: ((IndexSet, Int) -> Void)?
}

@available(*, unavailable) extension EditableCollectionContent: Sendable {}

@available(macOS 13.0, *)
extension EditableCollectionContent: View where Content: View {
    @MainActor
    @preconcurrency
    public var body: some View {
        content
            ._trait(OnDeleteTraitKey.self, delete)
            ._trait(OnMoveTraitKey.self, move)
    }
}

/// The places in a collection, each with the id of what is there.
@available(macOS 13.0, *)
public struct IndexedIdentifierCollection<Base, ID>: Collection where Base: Collection, ID: Hashable {
    public struct Element {
        var index: Base.Index
        var id: ID
    }

    public typealias Index = Base.Index

    var base: Base
    var id: KeyPath<Base.Element, ID>

    public var startIndex: Index { base.startIndex }
    public var endIndex: Index { base.endIndex }
    public subscript(position: Index) -> Element { Element(index: position, id: base[position][keyPath: id]) }
    public func index(after i: Index) -> Index { base.index(after: i) }
}

@available(*, unavailable) extension IndexedIdentifierCollection: Sendable {}
@available(*, unavailable) extension IndexedIdentifierCollection.Element: Sendable {}

@available(macOS 13.0, *)
extension IndexedIdentifierCollection: BidirectionalCollection where Base: BidirectionalCollection {
    public func index(before i: Index) -> Index { base.index(before: i) }
}

@available(macOS 13.0, *)
extension IndexedIdentifierCollection: RandomAccessCollection where Base: RandomAccessCollection {
    public func index(_ i: Index, offsetBy distance: Int) -> Index { base.index(i, offsetBy: distance) }
    public func distance(from start: Index, to end: Index) -> Int { base.distance(from: start, to: end) }
}

private func removing<C: RangeReplaceableCollection>(_ offsets: IndexSet, from collection: C) -> Any {
    var collection = collection
    for offset in offsets.reversed() { collection.remove(at: collection.index(collection.startIndex, offsetBy: offset)) }
    return collection
}

// MARK: - ForEach

@available(macOS 13.0, *)
extension ForEach {
    public init<C, R>(_ data: Binding<C>, editActions: EditActions<C>, @ViewBuilder content: @escaping (Binding<C.Element>) -> R)
        where Data == IndexedIdentifierCollection<C, ID>, ID == C.Element.ID, Content == EditableCollectionContent<R, C>,
        C: MutableCollection, C: RandomAccessCollection, R: View, C.Element: Identifiable, C.Index: Hashable {
        self.init(data, id: \.id, editActions: editActions, content: content)
    }

    public init<C, R>(_ data: Binding<C>, id: KeyPath<C.Element, ID>, editActions: EditActions<C>,
                      @ViewBuilder content: @escaping (Binding<C.Element>) -> R)
        where Data == IndexedIdentifierCollection<C, ID>, Content == EditableCollectionContent<R, C>,
        C: MutableCollection, C: RandomAccessCollection, R: View, C.Index: Hashable {
        let delete: ((IndexSet) -> Void)? = !editActions.deletes ? nil : { offsets in
            guard let collection = data.wrappedValue as? any RangeReplaceableCollection,
                  let rest = removing(offsets, from: collection) as? C else { return }
            data.wrappedValue = rest
        }
        let move: ((IndexSet, Int) -> Void)? = !editActions.moves ? nil : { offsets, destination in
            data.wrappedValue.move(fromOffsets: offsets, toOffset: destination)
        }
        self.init(IndexedIdentifierCollection<C, ID>(base: data.wrappedValue, id: id), idGenerator: .keyPath(\.id)) { place in
            EditableCollectionContent<R, C>(content: content(data[place.index]), delete: delete, move: move)
        }
    }
}

// MARK: - Lists

@available(macOS 13.0, *)
extension List {
    nonisolated public init<Data, RowContent>(_ data: Binding<Data>, editActions: EditActions<Data>,
                                              selection: Binding<Set<SelectionValue>>?, @ViewBuilder rowContent: @escaping (Binding<Data.Element>) -> RowContent)
        where Content == ForEach<IndexedIdentifierCollection<Data, Data.Element.ID>, Data.Element.ID, EditableCollectionContent<RowContent, Data>>,
        Data: MutableCollection, Data: RandomAccessCollection, RowContent: View, Data.Element: Identifiable, Data.Index: Hashable {
        self.init(selection: _FinchListSelection(selection), content: ForEach(data, editActions: editActions, content: rowContent))
    }

    nonisolated public init<Data, RowContent>(_ data: Binding<Data>, editActions: EditActions<Data>,
                                              selection: Binding<SelectionValue?>?, @ViewBuilder rowContent: @escaping (Binding<Data.Element>) -> RowContent)
        where Content == ForEach<IndexedIdentifierCollection<Data, Data.Element.ID>, Data.Element.ID, EditableCollectionContent<RowContent, Data>>,
        Data: MutableCollection, Data: RandomAccessCollection, RowContent: View, Data.Element: Identifiable, Data.Index: Hashable {
        self.init(selection: _FinchListSelection(selection), content: ForEach(data, editActions: editActions, content: rowContent))
    }

    @_disfavoredOverload
    nonisolated public init<Data, RowContent>(_ data: Binding<Data>, editActions: EditActions<Data>,
                                              selection: Binding<SelectionValue>, @ViewBuilder rowContent: @escaping (Binding<Data.Element>) -> RowContent)
        where Content == ForEach<IndexedIdentifierCollection<Data, Data.Element.ID>, Data.Element.ID, EditableCollectionContent<RowContent, Data>>,
        Data: MutableCollection, Data: RandomAccessCollection, RowContent: View, Data.Element: Identifiable, Data.Index: Hashable {
        self.init(selection: _FinchListSelection(selection), content: ForEach(data, editActions: editActions, content: rowContent))
    }

    nonisolated public init<Data, ID, RowContent>(_ data: Binding<Data>, id: KeyPath<Data.Element, ID>, editActions: EditActions<Data>,
                                              selection: Binding<Set<SelectionValue>>?, @ViewBuilder rowContent: @escaping (Binding<Data.Element>) -> RowContent)
        where Content == ForEach<IndexedIdentifierCollection<Data, ID>, ID, EditableCollectionContent<RowContent, Data>>,
        Data: MutableCollection, Data: RandomAccessCollection, ID: Hashable, RowContent: View, Data.Index: Hashable {
        self.init(selection: _FinchListSelection(selection), content: ForEach(data, id: id, editActions: editActions, content: rowContent))
    }

    nonisolated public init<Data, ID, RowContent>(_ data: Binding<Data>, id: KeyPath<Data.Element, ID>, editActions: EditActions<Data>,
                                              selection: Binding<SelectionValue?>?, @ViewBuilder rowContent: @escaping (Binding<Data.Element>) -> RowContent)
        where Content == ForEach<IndexedIdentifierCollection<Data, ID>, ID, EditableCollectionContent<RowContent, Data>>,
        Data: MutableCollection, Data: RandomAccessCollection, ID: Hashable, RowContent: View, Data.Index: Hashable {
        self.init(selection: _FinchListSelection(selection), content: ForEach(data, id: id, editActions: editActions, content: rowContent))
    }

    @_disfavoredOverload
    nonisolated public init<Data, ID, RowContent>(_ data: Binding<Data>, id: KeyPath<Data.Element, ID>, editActions: EditActions<Data>,
                                              selection: Binding<SelectionValue>, @ViewBuilder rowContent: @escaping (Binding<Data.Element>) -> RowContent)
        where Content == ForEach<IndexedIdentifierCollection<Data, ID>, ID, EditableCollectionContent<RowContent, Data>>,
        Data: MutableCollection, Data: RandomAccessCollection, ID: Hashable, RowContent: View, Data.Index: Hashable {
        self.init(selection: _FinchListSelection(selection), content: ForEach(data, id: id, editActions: editActions, content: rowContent))
    }
}

@available(macOS 13.0, *)
extension List where SelectionValue == Never {
    nonisolated public init<Data, RowContent>(_ data: Binding<Data>, editActions: EditActions<Data>,
                                              @ViewBuilder rowContent: @escaping (Binding<Data.Element>) -> RowContent)
        where Content == ForEach<IndexedIdentifierCollection<Data, Data.Element.ID>, Data.Element.ID, EditableCollectionContent<RowContent, Data>>,
        Data: MutableCollection, Data: RandomAccessCollection, RowContent: View, Data.Element: Identifiable, Data.Index: Hashable {
        self.init(selection: .none, content: ForEach(data, editActions: editActions, content: rowContent))
    }

    nonisolated public init<Data, ID, RowContent>(_ data: Binding<Data>, id: KeyPath<Data.Element, ID>, editActions: EditActions<Data>,
                                              @ViewBuilder rowContent: @escaping (Binding<Data.Element>) -> RowContent)
        where Content == ForEach<IndexedIdentifierCollection<Data, ID>, ID, EditableCollectionContent<RowContent, Data>>,
        Data: MutableCollection, Data: RandomAccessCollection, ID: Hashable, RowContent: View, Data.Index: Hashable {
        self.init(selection: .none, content: ForEach(data, id: id, editActions: editActions, content: rowContent))
    }
}
