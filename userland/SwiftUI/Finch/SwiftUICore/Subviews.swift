// SPDX-License-Identifier: MIT OR Apache-2.0
//
// A view's subviews and sections as collections, for containers that arrange them themselves:
// Group(subviews:), Group(sections:), ForEach(subviews:) and ForEach(sections:), to Apple's
// interface, over the children a variadic view has.

import OpenAttributeGraphShims

@available(OpenSwiftUI_v6_0, *)
public struct Subview: View, Identifiable, PrimitiveView, UnaryView {
    /// A subview's identity among its siblings.
    public struct ID: Hashable {
        var base: AnyHashable
    }

    var element: _VariadicView.Children.Element

    public var id: ID { ID(base: element.id) }

    public var containerValues: ContainerValues { ContainerValues(base: element.traits) }

    nonisolated public static func _makeView(view: _GraphValue<Subview>, inputs: _ViewInputs) -> _ViewOutputs {
        _VariadicView.Children.Element._makeView(view: view[\.element], inputs: inputs)
    }

    /// The subview keeps its container values and other traits wherever it's put.
    nonisolated public static func _makeViewList(view: _GraphValue<Subview>, inputs: _ViewListInputs) -> _ViewListOutputs {
        var inputs = inputs
        inputs.traits = Attribute(SubviewTraits(subview: view.value, traits: OptionalAttribute(inputs.traits)))
        return .unaryViewList(view: view, inputs: inputs)
    }
}

@available(*, unavailable) extension Subview: Sendable {}
@available(*, unavailable) extension Subview.ID: Sendable {}

private struct SubviewTraits: Rule {
    @Attribute var subview: Subview
    @OptionalAttribute var traits: ViewTraitCollection?
    var keepsContainerValues = true

    var value: ViewTraitCollection {
        var own = subview.element.traits
        if !keepsContainerValues { own._finchRemoveContainerValues() }
        guard var result = traits else { return own }
        result.mergeValues(own)
        return result
    }
}

@available(OpenSwiftUI_v6_0, *)
public struct SubviewsCollection: RandomAccessCollection {
    enum Storage {
        case children(_VariadicView.Children)
        case range(_VariadicView.Children, Range<Int>)
    }

    var storage: Storage

    public subscript(index: Int) -> Subview {
        precondition(indices.contains(index), "Index out of range")
        switch storage {
        case let .children(children): return Subview(element: children[index])
        case let .range(children, range): return Subview(element: children[range.lowerBound + index])
        }
    }

    public subscript(bounds: Range<Int>) -> SubviewsCollectionSlice {
        SubviewsCollectionSlice(base: self, bounds: bounds)
    }

    public var startIndex: Int { 0 }

    public var endIndex: Int {
        switch storage {
        case let .children(children): children.endIndex
        case let .range(_, range): range.count
        }
    }

    public func index(before i: Int) -> Int { i - 1 }
    public func index(after i: Int) -> Int { i + 1 }

    public typealias Element = Subview
    public typealias Index = Int
    public typealias SubSequence = SubviewsCollectionSlice
}

@available(*, unavailable) extension SubviewsCollection: Sendable {}

@available(OpenSwiftUI_v6_0, *)
public struct SubviewsCollectionSlice: RandomAccessCollection {
    var base: SubviewsCollection
    var bounds: Range<Int>

    public subscript(index: Int) -> Subview { base[index] }
    public subscript(bounds: Range<Int>) -> SubviewsCollectionSlice { SubviewsCollectionSlice(base: base, bounds: bounds) }
    public var startIndex: Int { bounds.lowerBound }
    public var endIndex: Int { bounds.upperBound }

    public typealias Element = Subview
    public typealias Index = Int
    public typealias SubSequence = SubviewsCollectionSlice
}

@available(*, unavailable) extension SubviewsCollectionSlice: Sendable {}

/// The collections as views are their subviews, one after another.
/// They keep their other traits but not, as Apple's, their container values.
private struct SubviewsForEach<Base>: Rule where Base: RandomAccessCollection, Base.Element == Subview {
    @Attribute var base: Base

    var value: ForEach<Base, Subview.ID, CollectedSubview> { ForEach(base) { CollectedSubview(subview: $0) } }
}

private struct CollectedSubview: View, PrimitiveView, UnaryView {
    var subview: Subview

    nonisolated static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        Subview._makeView(view: view[\.subview], inputs: inputs)
    }

    nonisolated static func _makeViewList(view: _GraphValue<Self>, inputs: _ViewListInputs) -> _ViewListOutputs {
        var inputs = inputs
        inputs.traits = Attribute(SubviewTraits(subview: view.value[keyPath: \.subview], traits: OptionalAttribute(inputs.traits),
                                                keepsContainerValues: false))
        return .unaryViewList(view: view, inputs: inputs)
    }
}

@available(OpenSwiftUI_v6_0, *)
extension SubviewsCollection: View, MultiView, PrimitiveView {
    nonisolated public static func _makeViewList(view: _GraphValue<Self>, inputs: _ViewListInputs) -> _ViewListOutputs {
        ForEach._makeViewList(view: _GraphValue(SubviewsForEach(base: view.value)), inputs: inputs)
    }

    nonisolated public static func _viewListCount(inputs: _ViewListCountInputs) -> Int? { nil }

    public typealias Body = Never
}

@available(OpenSwiftUI_v6_0, *)
extension SubviewsCollectionSlice: View, MultiView, PrimitiveView {
    nonisolated public static func _makeViewList(view: _GraphValue<Self>, inputs: _ViewListInputs) -> _ViewListOutputs {
        ForEach._makeViewList(view: _GraphValue(SubviewsForEach(base: view.value)), inputs: inputs)
    }

    nonisolated public static func _viewListCount(inputs: _ViewListCountInputs) -> Int? { nil }

    public typealias Body = Never
}

// MARK: - Sections

/// A section: its header, content and footer.
@available(OpenSwiftUI_v6_0, *)
public struct SectionConfiguration: Identifiable {
    public struct ID: Hashable {
        /// A section's own number, or the place of the first of the views outside any.
        enum Value: Hashable { case section(UInt32), loose(AnyHashable) }
        var value: Value
    }

    public let id: ID
    public let containerValues: ContainerValues
    public let header: SubviewsCollection
    public let footer: SubviewsCollection
    public let content: SubviewsCollection
}

@available(*, unavailable) extension SectionConfiguration: Sendable {}
@available(*, unavailable) extension SectionConfiguration.ID: Sendable {}

@available(OpenSwiftUI_v6_0, *)
public struct SectionCollection: RandomAccessCollection {
    var sections: [SectionConfiguration]

    /// The sections among a view's children. Views outside any section make one of their own,
    /// without header or footer, wherever they are.
    init(_ children: _VariadicView.Children) {
        var sections: [SectionConfiguration] = []
        var next = 0
        var loose: Range<Int>?
        func views(_ range: Range<Int>) -> SubviewsCollection { SubviewsCollection(storage: .range(children, range)) }
        func finishLoose() {
            guard let range = loose, !range.isEmpty else { return }
            loose = nil
            sections.append(SectionConfiguration(
                id: .init(value: .loose(children[range.lowerBound].id)), containerValues: ContainerValues(base: .init()),
                header: views(0 ..< 0), footer: views(0 ..< 0), content: views(range)))
        }
        func visit(_ list: any ViewList) {
            var start = 0
            var transform = ViewList.SublistTransform()
            list.applyNodes(from: &start, style: .init(), list: nil, transform: &transform) { start, style, node, transform in
                switch node {
                case let .section(section):
                    finishLoose()
                    let counts = [section.header, section.content, section.footer].map { $0.list.count(style: .init()) }
                    let header = next ..< next + counts[0]
                    let content = header.upperBound ..< header.upperBound + counts[1]
                    let footer = content.upperBound ..< content.upperBound + counts[2]
                    next = footer.upperBound
                    // an empty section isn't one
                    guard counts != [0, 0, 0] else { break }
                    sections.append(SectionConfiguration(
                        id: .init(value: .section(section.id)), containerValues: ContainerValues(base: section.traits),
                        header: views(header), footer: views(footer), content: views(content)))
                case let .list(list, _):
                    visit(list)
                case let .group(group):
                    group.lists.forEach { visit($0.list) }
                case let .sublist(sublist):
                    let first = loose?.lowerBound ?? next
                    next += sublist.count
                    loose = first ..< next
                }
                start = 0
                return true
            }
        }
        Update.ensure { visit(children.list) }
        finishLoose()
        self.sections = sections
    }

    public subscript(index: Int) -> SectionConfiguration { sections[index] }
    public var startIndex: Int { 0 }
    public var endIndex: Int { sections.count }

    public typealias Element = SectionConfiguration
    public typealias Index = Int
    public typealias SubSequence = Slice<SectionCollection>
}

@available(*, unavailable) extension SectionCollection: Sendable {}

// MARK: - Group

private struct SubviewsRoot<Result: View>: _VariadicView_MultiViewRoot {
    var transform: (SubviewsCollection) -> Result
    func body(children: _VariadicView.Children) -> some View { transform(SubviewsCollection(storage: .children(children))) }
}

private struct SectionsRoot<Result: View>: _VariadicView_MultiViewRoot {
    var transform: (SectionCollection) -> Result
    static var _viewListOptions: Int { Int(_ViewListInputs.Options.requiresSections.rawValue) }
    func body(children: _VariadicView.Children) -> some View { transform(SectionCollection(children)) }
}

@available(OpenSwiftUI_v6_0, *)
public struct GroupElementsOfContent<Subviews, Content>: View where Subviews: View, Content: View {
    var subviews: Subviews
    var transform: (SubviewsCollection) -> Content

    public var body: some View {
        _VariadicView.Tree(SubviewsRoot(transform: transform)) { subviews }
    }
}

@available(OpenSwiftUI_v6_0, *)
public struct GroupSectionsOfContent<Sections, Content>: View where Sections: View, Content: View {
    var sections: Sections
    var transform: (SectionCollection) -> Content

    public var body: some View {
        _VariadicView.Tree(SectionsRoot(transform: transform)) { sections }
    }
}

@available(*, unavailable) extension GroupElementsOfContent: Sendable {}
@available(*, unavailable) extension GroupSectionsOfContent: Sendable {}

@available(OpenSwiftUI_v6_0, *)
extension Group {
    public init<Base, Result>(subviews view: Base, @ViewBuilder transform: @escaping (SubviewsCollection) -> Result)
        where Content == GroupElementsOfContent<Base, Result>, Base: View, Result: View {
        self = Group._make(content: GroupElementsOfContent(subviews: view, transform: transform))
    }

    public init<Base, Result>(sections view: Base, @ViewBuilder transform: @escaping (SectionCollection) -> Result)
        where Content == GroupSectionsOfContent<Base, Result>, Base: View, Result: View {
        self = Group._make(content: GroupSectionsOfContent(sections: view, transform: transform))
    }
}

// MARK: - ForEach

/// The view whose subviews a ForEach goes over. It isn't resolved until the ForEach is in a view
/// tree, where `_makeViewList` finds this data and makes a group of its subviews.
@available(OpenSwiftUI_v6_0, *)
public struct ForEachSubviewCollection<Content>: RandomAccessCollection where Content: View {
    var view: AnyView
    var content: (Subview) -> Content

    public var startIndex: Int { 0 }
    public var endIndex: Int { 0 }
    public subscript(index: Int) -> Subview { preconditionFailure("ForEach(subviews:) has no data outside a view") }

    public typealias Element = Subview
    public typealias Index = Int
    public typealias SubSequence = Slice<ForEachSubviewCollection<Content>>
}

@available(OpenSwiftUI_v6_0, *)
public struct ForEachSectionCollection<Content>: RandomAccessCollection where Content: View {
    var view: AnyView
    var content: (SectionConfiguration) -> Content

    public var startIndex: Int { 0 }
    public var endIndex: Int { 0 }
    public subscript(index: Int) -> SectionConfiguration { preconditionFailure("ForEach(sections:) has no data outside a view") }

    public typealias Element = SectionConfiguration
    public typealias Index = Int
    public typealias SubSequence = Slice<ForEachSectionCollection<Content>>
}

@available(*, unavailable) extension ForEachSubviewCollection: Sendable {}
@available(*, unavailable) extension ForEachSectionCollection: Sendable {}

/// Data of a ForEach that makes its own views.
protocol _FinchForEachViews {
    associatedtype Views: View
    var finchViews: Views { get }
}

extension _FinchForEachViews {
    static func finchViewList<Data, ID, Content>(_ forEach: Attribute<ForEach<Data, ID, Content>>, data: KeyPath<ForEach<Data, ID, Content>, Data>,
                                                 inputs: _ViewListInputs) -> _ViewListOutputs {
        Views._makeViewList(view: _GraphValue(ForEachViews<Self, Data, ID, Content>(forEach: forEach, data: data)), inputs: inputs)
    }
}

private struct ForEachViews<Source: _FinchForEachViews, Data, ID, Content>: Rule
    where Data: RandomAccessCollection, ID: Hashable {
    @Attribute var forEach: ForEach<Data, ID, Content>
    var data: KeyPath<ForEach<Data, ID, Content>, Data>

    var value: Source.Views { (forEach[keyPath: data] as! Source).finchViews }
}

extension ForEachSubviewCollection: _FinchForEachViews {
    var finchViews: some View {
        let content = content
        return Group(subviews: view) { subviews in ForEach(subviews) { content($0) } }
    }
}

extension ForEachSectionCollection: _FinchForEachViews {
    var finchViews: some View {
        let content = content
        return Group(sections: view) { sections in ForEach(sections) { content($0) } }
    }
}

@available(OpenSwiftUI_v6_0, *)
extension ForEach {
    public init<V>(subviews view: V, @ViewBuilder content: @escaping (Subview) -> Content)
        where Data == ForEachSubviewCollection<Content>, ID == Subview.ID, Content: View, V: View {
        self.init(ForEachSubviewCollection(view: AnyView(view), content: content), content: content)
    }

    public init<V>(sections view: V, @ViewBuilder content: @escaping (SectionConfiguration) -> Content)
        where Data == ForEachSectionCollection<Content>, ID == SectionConfiguration.ID, Content: View, V: View {
        self.init(ForEachSectionCollection(view: AnyView(view), content: content), content: content)
    }
}

// What other frameworks make a ForEach with when its content isn't a view (Swift Charts' marks).

@available(OpenSwiftUI_v7_0, *)
extension ForEach where ID == Data.Element.ID, Data.Element: Identifiable {
    @usableFromInline
    static func create(_ data: Data, content: @escaping (Data.Element) -> Content) -> ForEach<Data, ID, Content> {
        ForEach(data, idGenerator: .keyPath(\Data.Element.id), content: content)
    }
}

@available(OpenSwiftUI_v7_0, *)
extension ForEach {
    @usableFromInline
    static func create(_ data: Data, id: KeyPath<Data.Element, ID>, content: @escaping (Data.Element) -> Content) -> ForEach<Data, ID, Content> {
        ForEach(data, idGenerator: .keyPath(id), content: content)
    }
}

@available(OpenSwiftUI_v7_0, *)
extension ForEach where Data == Range<Int>, ID == Int {
    @usableFromInline
    static func create(_ data: Range<Int>, content: @escaping (Int) -> Content) -> ForEach<Data, ID, Content> {
        ForEach(data, idGenerator: .offset, content: content)
    }
}
