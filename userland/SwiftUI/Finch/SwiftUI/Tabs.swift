// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Tabs as values (Tab, TabSection and what builds them), to Apple's interface. A tab comes to a
// view: its content, tagged with the tab's value, with the tab's label and options as traits
// that TabView (Containers.swift) reads.

import AppKit
public import CoreTransferable
public import Foundation
import OpenAttributeGraphShims
@_spi(ForOpenSwiftUIOnly)
public import SwiftUICore

// MARK: - What a tab view knows of a tab

struct _FinchTabOptions {
    var role: TabRole?
    var id: String?
    var isHidden = false
    var isDisabled = false
    var isPinned = false
    var defaultVisibility = Visibility.automatic
    /// What modifiers put around the tab's label: menus, popovers, drags, accessibility.
    var label: [(AnyView) -> AnyView] = []
    var actions: AnyView?
    /// The tab's own traits, which a view around it doesn't pass on.
    var item: AnyView?
    var badge: _FinchBadge?
    var tag: AnyHashable?
    /// The section a tab is in, the innermost one.
    var section: Section?

    struct Section {
        var token: AnyHashable
        var header: AnyView
        private var box: [_FinchTabOptions]
        var options: _FinchTabOptions {
            get { box[0] }
            set { box[0] = newValue }
        }

        init(token: AnyHashable, header: AnyView) {
            self.token = token
            self.header = header
            box = [_FinchTabOptions()]
        }
    }
}

extension _FinchTabOptions {
    init(of child: _VariadicView.Children.Element) {
        self = child[_FinchTabOptionsTraitKey.self]
        item = child[_FinchTabItemTraitKey.self] ?? item
        badge = child[_FinchBadgeTraitKey.self] ?? badge
    }
}

struct _FinchTabOptionsTraitKey: _ViewTraitKey {
    static var defaultValue: _FinchTabOptions { .init() }
}

/// A child's place, with an id no other has: views from different builders may have the same,
/// so each is that id's first, second...
struct _FinchDistinct: Identifiable {
    var index: Int
    var id: [AnyHashable]

    static func places(in children: _VariadicView.Children) -> [_FinchDistinct] {
        var seen: [AnyHashable: Int] = [:]
        return children.indices.map { index in
            let id = children[index].id, count = seen[id, default: 0]
            seen[id] = count + 1
            return _FinchDistinct(index: index, id: [id, count])
        }
    }
}

/// The tabs of a view, each with its options changed.
private struct _FinchTabOptionsRoot: _VariadicView_MultiViewRoot {
    var change: (inout _FinchTabOptions) -> Void

    func body(children: _VariadicView.Children) -> some View {
        ForEach(_FinchDistinct.places(in: children)) { place in
            let child = children[place.index]
            child._trait(_FinchTabOptionsTraitKey.self, changed(_FinchTabOptions(of: child)))
        }
    }

    private func changed(_ options: _FinchTabOptions) -> _FinchTabOptions {
        var options = options
        change(&options)
        return options
    }
}

// MARK: - Tab content

@available(macOS 15.0, *)
@MainActor
@preconcurrency
public protocol TabContent<TabValue> {
    associatedtype TabValue: Hashable where Self.TabValue == Self.Body.TabValue
    associatedtype _IdentifiedView: View = _TabContentBodyAdaptor<Self>
    @MainActor @preconcurrency var _identifiedView: Self._IdentifiedView { get }
    associatedtype Body: TabContent
    @TabContentBuilder<Self.TabValue> @MainActor @preconcurrency var body: Self.Body { get }
}

@available(macOS 15.0, *)
extension TabContent where Self._IdentifiedView == _TabContentBodyAdaptor<Self> {
    @MainActor
    @preconcurrency
    public var _identifiedView: _TabContentBodyAdaptor<Self> { _TabContentBodyAdaptor(content: self) }
}

@available(macOS 15.0, *)
public struct _TabContentBodyAdaptor<C>: View where C: TabContent {
    var content: C

    @MainActor
    @preconcurrency
    public var body: C.Body._IdentifiedView { content.body._identifiedView }
}

@available(*, unavailable) extension _TabContentBodyAdaptor: Sendable {}

/// Tab content with something about its tabs changed.
private struct _FinchModifiedTab<C: TabContent>: TabContent {
    var content: C
    var change: (inout _FinchTabOptions) -> Void

    typealias TabValue = C.TabValue

    var _identifiedView: some View {
        // a section's modifiers are about the section, and others' about each of the tabs
        let change = change, isSection = content is any _FinchTabSectioned
        return _VariadicView.Tree(_FinchTabOptionsRoot(change: { options in
            if isSection {
                if var section = options.section {
                    change(&section.options)
                    options.section = section
                }
            } else {
                change(&options)
            }
        })) { content._identifiedView }
    }

    var body: Self { return self }
}

/// Tab content whose badge or the like is a view modifier on its view.
private struct _FinchViewModifiedTab<C: TabContent, V: View>: TabContent {
    var content: C
    var modify: (C._IdentifiedView) -> V

    typealias TabValue = C.TabValue

    var _identifiedView: V { modify(content._identifiedView) }
    var body: Self { return self }
}

@available(macOS 15.0, *)
extension TabContent {
    nonisolated fileprivate func tabOptions(_ change: @escaping (inout _FinchTabOptions) -> Void) -> _FinchModifiedTab<Self> {
        MainActor.assumeIsolated { _FinchModifiedTab(content: self, change: change) }
    }

    nonisolated fileprivate func tabLabel<V: View>(_ change: @escaping @MainActor (AnyView) -> V) -> _FinchModifiedTab<Self> {
        tabOptions { options in options.label.append { label in MainActor.assumeIsolated { AnyView(change(label)) } } }
    }
}

// MARK: - The builder

@available(macOS 15.0, *)
@resultBuilder
public struct TabContentBuilder<TabValue> where TabValue: Hashable {
    public struct Content<C>: View where C: TabContent {
        var content: C

        @MainActor
        @preconcurrency
        public var body: some View { content._identifiedView }
    }

    @_alwaysEmitIntoClient
    public static func buildExpression(_ content: some TabContent<TabValue>) -> some TabContent<TabValue> { content }

    @_alwaysEmitIntoClient
    public static func buildBlock(_ content: some TabContent<TabValue>) -> some TabContent<TabValue> { content }

    @_alwaysEmitIntoClient
    public static func buildIf(_ content: (some TabContent<TabValue>)?) -> (some TabContent<TabValue>)? { content }

    @_alwaysEmitIntoClient
    public static func buildEither<T, F>(first: T) -> _ConditionalContent<T, F>
        where TabValue == T.TabValue, T: TabContent, F: TabContent, T.TabValue == F.TabValue {
        .init(storage: .trueContent(first))
    }

    @_alwaysEmitIntoClient
    public static func buildEither<T, F>(second: F) -> _ConditionalContent<T, F>
        where TabValue == T.TabValue, T: TabContent, F: TabContent, T.TabValue == F.TabValue {
        .init(storage: .falseContent(second))
    }

    @_alwaysEmitIntoClient
    public static func buildLimitedAvailability<T>(_ content: T) -> AnyTabContent<T.TabValue> where T: TabContent { AnyTabContent(content) }
}

@available(*, unavailable) extension TabContentBuilder: Sendable {}
@available(*, unavailable) extension TabContentBuilder.Content: Sendable {}

@available(macOS 15.0, *)
extension TabContentBuilder {
    @_alwaysEmitIntoClient
    public static func buildBlock<C0, C1>(_ c0: C0, _ c1: C1) -> some TabContent<TabValue>
        where TabValue == C0.TabValue, C0: TabContent, C1: TabContent, C0.TabValue == C1.TabValue {
        _TupleTabContent<TabValue, (C0._IdentifiedView, C1._IdentifiedView)>((c0._identifiedView, c1._identifiedView))
    }

    @_alwaysEmitIntoClient
    public static func buildBlock<C0, C1, C2>(_ c0: C0, _ c1: C1, _ c2: C2) -> some TabContent<TabValue>
        where TabValue == C0.TabValue, C0: TabContent, C1: TabContent, C2: TabContent, C0.TabValue == C1.TabValue, C1.TabValue == C2.TabValue {
        _TupleTabContent<TabValue, (C0._IdentifiedView, C1._IdentifiedView, C2._IdentifiedView)>((c0._identifiedView, c1._identifiedView, c2._identifiedView))
    }

    @_alwaysEmitIntoClient
    public static func buildBlock<C0, C1, C2, C3>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3) -> some TabContent<TabValue>
        where TabValue == C0.TabValue, C0: TabContent, C1: TabContent, C2: TabContent, C3: TabContent, C0.TabValue == C1.TabValue, C1.TabValue == C2.TabValue, C2.TabValue == C3.TabValue {
        _TupleTabContent<TabValue, (C0._IdentifiedView, C1._IdentifiedView, C2._IdentifiedView, C3._IdentifiedView)>((c0._identifiedView, c1._identifiedView, c2._identifiedView, c3._identifiedView))
    }

    @_alwaysEmitIntoClient
    public static func buildBlock<C0, C1, C2, C3, C4>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4) -> some TabContent<TabValue>
        where TabValue == C0.TabValue, C0: TabContent, C1: TabContent, C2: TabContent, C3: TabContent, C4: TabContent, C0.TabValue == C1.TabValue, C1.TabValue == C2.TabValue, C2.TabValue == C3.TabValue, C3.TabValue == C4.TabValue {
        _TupleTabContent<TabValue, (C0._IdentifiedView, C1._IdentifiedView, C2._IdentifiedView, C3._IdentifiedView, C4._IdentifiedView)>((c0._identifiedView, c1._identifiedView, c2._identifiedView, c3._identifiedView, c4._identifiedView))
    }

    @_alwaysEmitIntoClient
    public static func buildBlock<C0, C1, C2, C3, C4, C5>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5) -> some TabContent<TabValue>
        where TabValue == C0.TabValue, C0: TabContent, C1: TabContent, C2: TabContent, C3: TabContent, C4: TabContent, C5: TabContent, C0.TabValue == C1.TabValue, C1.TabValue == C2.TabValue, C2.TabValue == C3.TabValue, C3.TabValue == C4.TabValue, C4.TabValue == C5.TabValue {
        _TupleTabContent<TabValue, (C0._IdentifiedView, C1._IdentifiedView, C2._IdentifiedView, C3._IdentifiedView, C4._IdentifiedView, C5._IdentifiedView)>((c0._identifiedView, c1._identifiedView, c2._identifiedView, c3._identifiedView, c4._identifiedView, c5._identifiedView))
    }

    @_alwaysEmitIntoClient
    public static func buildBlock<C0, C1, C2, C3, C4, C5, C6>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5, _ c6: C6) -> some TabContent<TabValue>
        where TabValue == C0.TabValue, C0: TabContent, C1: TabContent, C2: TabContent, C3: TabContent, C4: TabContent, C5: TabContent, C6: TabContent, C0.TabValue == C1.TabValue, C1.TabValue == C2.TabValue, C2.TabValue == C3.TabValue, C3.TabValue == C4.TabValue, C4.TabValue == C5.TabValue, C5.TabValue == C6.TabValue {
        _TupleTabContent<TabValue, (C0._IdentifiedView, C1._IdentifiedView, C2._IdentifiedView, C3._IdentifiedView, C4._IdentifiedView, C5._IdentifiedView, C6._IdentifiedView)>((c0._identifiedView, c1._identifiedView, c2._identifiedView, c3._identifiedView, c4._identifiedView, c5._identifiedView, c6._identifiedView))
    }

    @_alwaysEmitIntoClient
    public static func buildBlock<C0, C1, C2, C3, C4, C5, C6, C7>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5, _ c6: C6, _ c7: C7) -> some TabContent<TabValue>
        where TabValue == C0.TabValue, C0: TabContent, C1: TabContent, C2: TabContent, C3: TabContent, C4: TabContent, C5: TabContent, C6: TabContent, C7: TabContent, C0.TabValue == C1.TabValue, C1.TabValue == C2.TabValue, C2.TabValue == C3.TabValue, C3.TabValue == C4.TabValue, C4.TabValue == C5.TabValue, C5.TabValue == C6.TabValue, C6.TabValue == C7.TabValue {
        _TupleTabContent<TabValue, (C0._IdentifiedView, C1._IdentifiedView, C2._IdentifiedView, C3._IdentifiedView, C4._IdentifiedView, C5._IdentifiedView, C6._IdentifiedView, C7._IdentifiedView)>((c0._identifiedView, c1._identifiedView, c2._identifiedView, c3._identifiedView, c4._identifiedView, c5._identifiedView, c6._identifiedView, c7._identifiedView))
    }

    @_alwaysEmitIntoClient
    public static func buildBlock<C0, C1, C2, C3, C4, C5, C6, C7, C8>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5, _ c6: C6, _ c7: C7, _ c8: C8) -> some TabContent<TabValue>
        where TabValue == C0.TabValue, C0: TabContent, C1: TabContent, C2: TabContent, C3: TabContent, C4: TabContent, C5: TabContent, C6: TabContent, C7: TabContent, C8: TabContent, C0.TabValue == C1.TabValue, C1.TabValue == C2.TabValue, C2.TabValue == C3.TabValue, C3.TabValue == C4.TabValue, C4.TabValue == C5.TabValue, C5.TabValue == C6.TabValue, C6.TabValue == C7.TabValue, C7.TabValue == C8.TabValue {
        _TupleTabContent<TabValue, (C0._IdentifiedView, C1._IdentifiedView, C2._IdentifiedView, C3._IdentifiedView, C4._IdentifiedView, C5._IdentifiedView, C6._IdentifiedView, C7._IdentifiedView, C8._IdentifiedView)>((c0._identifiedView, c1._identifiedView, c2._identifiedView, c3._identifiedView, c4._identifiedView, c5._identifiedView, c6._identifiedView, c7._identifiedView, c8._identifiedView))
    }

    @_alwaysEmitIntoClient
    public static func buildBlock<C0, C1, C2, C3, C4, C5, C6, C7, C8, C9>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5, _ c6: C6, _ c7: C7, _ c8: C8, _ c9: C9) -> some TabContent<TabValue>
        where TabValue == C0.TabValue, C0: TabContent, C1: TabContent, C2: TabContent, C3: TabContent, C4: TabContent, C5: TabContent, C6: TabContent, C7: TabContent, C8: TabContent, C9: TabContent, C0.TabValue == C1.TabValue, C1.TabValue == C2.TabValue, C2.TabValue == C3.TabValue, C3.TabValue == C4.TabValue, C4.TabValue == C5.TabValue, C5.TabValue == C6.TabValue, C6.TabValue == C7.TabValue, C7.TabValue == C8.TabValue, C8.TabValue == C9.TabValue {
        _TupleTabContent<TabValue, (C0._IdentifiedView, C1._IdentifiedView, C2._IdentifiedView, C3._IdentifiedView, C4._IdentifiedView, C5._IdentifiedView, C6._IdentifiedView, C7._IdentifiedView, C8._IdentifiedView, C9._IdentifiedView)>((c0._identifiedView, c1._identifiedView, c2._identifiedView, c3._identifiedView, c4._identifiedView, c5._identifiedView, c6._identifiedView, c7._identifiedView, c8._identifiedView, c9._identifiedView))
    }
}

@available(macOS 15.0, *)
@frozen
@usableFromInline
@MainActor
@preconcurrency
struct _TupleTabContent<T, U> where T: Hashable {
    @usableFromInline
    typealias TabValue = T
    @usableFromInline
    @MainActor
    @preconcurrency
    let _identifiedView: TupleView<U>

    @inlinable
    @MainActor
    @preconcurrency
    init(_ content: U) { _identifiedView = .init(content) }

    @usableFromInline
    @MainActor
    @preconcurrency
    var body: _TupleTabContent<T, U> { self }
    @usableFromInline
    typealias Body = _TupleTabContent<T, U>
    @usableFromInline
    typealias _IdentifiedView = TupleView<U>
}

@available(macOS 15.0, *)
extension _TupleTabContent: TabContent {}

@available(*, unavailable) extension _TupleTabContent: Sendable {}

@available(macOS 15.0, *)
extension _ConditionalContent: TabContent where TrueContent: TabContent, FalseContent: TabContent, TrueContent.TabValue == FalseContent.TabValue {
    public typealias TabValue = TrueContent.TabValue

    @usableFromInline
    init(storage: Storage) { self = _finchConditional(storage) }

    @MainActor
    @preconcurrency
    public var _identifiedView: _ConditionalContent<TrueContent._IdentifiedView, FalseContent._IdentifiedView> {
        switch storage {
        case let .trueContent(content): ViewBuilder.buildEither(first: content._identifiedView)
        case let .falseContent(content): ViewBuilder.buildEither(second: content._identifiedView)
        }
    }

    public typealias Body = _ConditionalContent<TrueContent, FalseContent>
    public typealias _IdentifiedView = _ConditionalContent<TrueContent._IdentifiedView, FalseContent._IdentifiedView>

    @MainActor
    @preconcurrency
    public var body: _ConditionalContent<TrueContent, FalseContent> { return self }
}

/// The struct has the storage alone; its own initializers are for views.
private func _finchConditional<T, F>(_ storage: _ConditionalContent<T, F>.Storage) -> _ConditionalContent<T, F> {
    unsafeBitCast(storage, to: _ConditionalContent<T, F>.self)
}

@available(macOS 15.0, *)
extension Optional: TabContent where Wrapped: TabContent {
    public typealias TabValue = Wrapped.TabValue

    @inlinable
    @MainActor
    @preconcurrency
    public var _identifiedView: Wrapped._IdentifiedView? { self.map { $0._identifiedView } }

    public typealias Body = Wrapped?
    public typealias _IdentifiedView = Wrapped._IdentifiedView?

    @MainActor
    @preconcurrency
    public var body: Wrapped? { return self }
}

/// A group is its content alone; its own initializers are for views.
private func _finchGroup<Content>(_ content: Content) -> Group<Content> { unsafeBitCast(content, to: Group<Content>.self) }

@available(macOS 15.0, *)
extension Group: TabContent where Content: TabContent {
    public typealias TabValue = Content.TabValue

    public init<V>(@TabContentBuilder<V> content: () -> Content) where V == Content.TabValue { self = _finchGroup(content()) }
    public init<V>(@TabContentBuilder<V?> content: () -> Content) where V: Hashable, Content.TabValue == V? { self = _finchGroup(content()) }

    @MainActor
    @preconcurrency
    public var _identifiedView: Content._IdentifiedView { unsafeBitCast(self, to: Content.self)._identifiedView }

    public typealias Body = Group<Content>
    public typealias _IdentifiedView = Content._IdentifiedView

    @MainActor
    @preconcurrency
    public var body: Group<Content> { return self }
}

@available(macOS 15.0, *)
extension ForEach: TabContent where Content: TabContent {
    public typealias TabValue = Content.TabValue

    nonisolated public init<V>(_ data: Data, id: KeyPath<Data.Element, ID>, @TabContentBuilder<V> content: @escaping (Data.Element) -> Content)
        where V == Content.TabValue { self.init(data, idGenerator: .keyPath(id), content: content) }

    @_disfavoredOverload
    nonisolated public init<V>(_ data: Data, id: KeyPath<Data.Element, ID>, @TabContentBuilder<V?> content: @escaping (Data.Element) -> Content)
        where V: Hashable, Content.TabValue == V? { self.init(data, idGenerator: .keyPath(id), content: content) }

    @usableFromInline
    @_disfavoredOverload
    init<V>(_ data: Data, id: KeyPath<Data.Element, ID>, @TabContentBuilder<V?> liftedContent content: @escaping (Data.Element) -> Content)
        where V: Hashable, Content.TabValue == V? { self.init(data, idGenerator: .keyPath(id), content: content) }

    @MainActor
    @preconcurrency
    public var _identifiedView: ForEach<Data, ID, Content._IdentifiedView> {
        let content = content
        return .init(data, idGenerator: _finchIDs(idGenerator)) { element in MainActor.assumeIsolated { content(element)._identifiedView } }
    }

    public typealias Body = ForEach<Data, ID, Content>
    public typealias _IdentifiedView = ForEach<Data, ID, Content._IdentifiedView>

    @MainActor
    @preconcurrency
    public var body: ForEach<Data, ID, Content> { return self }
}

/// How another ForEach over the data finds the same ids.
private func _finchIDs<Data, ID, From, To>(_ generator: ForEach<Data, ID, From>.IDGenerator) -> ForEach<Data, ID, To>.IDGenerator {
    switch generator {
    case let .keyPath(path): .keyPath(path)
    case .offset: .offset
    }
}

@available(macOS 15.0, *)
extension ForEach where ID == Data.Element.ID, Content: TabContent, Data.Element: Identifiable {
    public init<V>(_ data: Data, @TabContentBuilder<V> content: @escaping (Data.Element) -> Content) where V == Content.TabValue {
        self.init(data, idGenerator: .keyPath(\.id), content: content)
    }

    @_disfavoredOverload
    public init<V>(_ data: Data, @TabContentBuilder<V?> content: @escaping (Data.Element) -> Content) where V: Hashable, Content.TabValue == V? {
        self.init(data, idGenerator: .keyPath(\.id), content: content)
    }

    @usableFromInline
    @_disfavoredOverload
    init<V>(_ data: Data, @TabContentBuilder<V?> liftedContent content: @escaping (Data.Element) -> Content) where V: Hashable, Content.TabValue == V? {
        self.init(data, idGenerator: .keyPath(\.id), content: content)
    }
}

@available(macOS 15.0, *)
extension ForEach where Data == Range<Int>, ID == Int, Content: TabContent {
    @_semantics("swiftui.requires_constant_range")
    public init<V>(_ data: Range<Int>, @TabContentBuilder<V> content: @escaping (Int) -> Content) where V == Content.TabValue {
        self.init(data, idGenerator: .keyPath(\.self), content: content)
    }

    @_disfavoredOverload
    @_semantics("swiftui.requires_constant_range")
    public init<V>(_ data: Range<Int>, @TabContentBuilder<V?> content: @escaping (Int) -> Content) where V: Hashable, Content.TabValue == V? {
        self.init(data, idGenerator: .keyPath(\.self), content: content)
    }

    @usableFromInline
    @_disfavoredOverload
    @_semantics("swiftui.requires_constant_range")
    init<V>(_ data: Range<Int>, @TabContentBuilder<V?> liftedContent content: @escaping (Int) -> Content) where V: Hashable, Content.TabValue == V? {
        self.init(data, idGenerator: .keyPath(\.self), content: content)
    }
}

@available(macOS 15.0, *)
public struct AnyTabContent<SelectionValue>: TabContent where SelectionValue: Hashable {
    public typealias TabValue = SelectionValue
    var view: AnyView

    public init<T>(_ tabContent: T) where SelectionValue == T.TabValue, T: TabContent {
        view = MainActor.assumeIsolated { AnyView(tabContent._identifiedView) }
    }

    @MainActor
    @preconcurrency
    public var _identifiedView: AnyView { view }

    public var body: AnyTabContent<SelectionValue> { return self }
}

@available(*, unavailable) extension AnyTabContent: Sendable {}

// MARK: - Tabs

@available(macOS 15.0, *)
public struct TabRole: Hashable, Sendable {
    /// The tab a search is in.
    public static var search: TabRole { TabRole() }
}

/// A tab's title and image; a search tab's own, without one.
@available(macOS 15.0, *)
public struct DefaultTabLabel: View {
    var title: Text
    var icon: Image

    @MainActor
    @preconcurrency
    public var body: some View {
        Label { title } icon: { icon }
    }
}

@available(*, unavailable) extension DefaultTabLabel: Sendable {}

@available(macOS 15.0, *)
public struct Tab<Value, Content, Label> {
    /// Its value; none for a tab of a view without a selection.
    var tag: Value?
    var role: TabRole?
    var content: Content
    var label: Label

    fileprivate nonisolated init(tag: Value?, role: TabRole?, content: Content, label: Label) {
        self.tag = tag
        self.role = role
        self.content = content
        self.label = label
    }
}

@available(*, unavailable) extension Tab: Sendable {}

private var searchLabel: DefaultTabLabel { DefaultTabLabel(title: Text("Search"), icon: Image(systemName: "magnifyingglass")) }

@available(macOS 15.0, *)
extension Tab: TabContent where Value: Hashable, Content: View, Label: View {
    public typealias TabValue = Value

    nonisolated public init(_ titleKey: LocalizedStringKey, image: String, value: Value,
                            @ViewBuilder content: () -> Content) where Label == DefaultTabLabel {
        self.init(tag: value, role: nil, content: content(), label: DefaultTabLabel(title: Text(titleKey), icon: Image(image)))
    }

    nonisolated public init(_ titleKey: LocalizedStringKey, image: String, value: Value, role: TabRole?,
                            @ViewBuilder content: () -> Content) where Label == DefaultTabLabel {
        self.init(tag: value, role: role, content: content(), label: DefaultTabLabel(title: Text(titleKey), icon: Image(image)))
    }

    nonisolated public init<T>(_ titleKey: LocalizedStringKey, image: String, value: T,
                            @ViewBuilder content: () -> Content) where Value == T?, Label == DefaultTabLabel, T: Hashable {
        self.init(tag: value, role: nil, content: content(), label: DefaultTabLabel(title: Text(titleKey), icon: Image(image)))
    }

    nonisolated public init<T>(_ titleKey: LocalizedStringKey, image: String, value: T, role: TabRole?,
                            @ViewBuilder content: () -> Content) where Value == T?, Label == DefaultTabLabel, T: Hashable {
        self.init(tag: value, role: role, content: content(), label: DefaultTabLabel(title: Text(titleKey), icon: Image(image)))
    }

    @_disfavoredOverload
    nonisolated public init(_ titleResource: LocalizedStringResource, image: String, value: Value,
                            @ViewBuilder content: () -> Content) where Label == DefaultTabLabel {
        self.init(tag: value, role: nil, content: content(), label: DefaultTabLabel(title: Text(titleResource), icon: Image(image)))
    }

    @_disfavoredOverload
    nonisolated public init(_ titleResource: LocalizedStringResource, image: String, value: Value, role: TabRole?,
                            @ViewBuilder content: () -> Content) where Label == DefaultTabLabel {
        self.init(tag: value, role: role, content: content(), label: DefaultTabLabel(title: Text(titleResource), icon: Image(image)))
    }

    @_disfavoredOverload
    nonisolated public init<T>(_ titleResource: LocalizedStringResource, image: String, value: T,
                            @ViewBuilder content: () -> Content) where Value == T?, Label == DefaultTabLabel, T: Hashable {
        self.init(tag: value, role: nil, content: content(), label: DefaultTabLabel(title: Text(titleResource), icon: Image(image)))
    }

    @_disfavoredOverload
    nonisolated public init<T>(_ titleResource: LocalizedStringResource, image: String, value: T, role: TabRole?,
                            @ViewBuilder content: () -> Content) where Value == T?, Label == DefaultTabLabel, T: Hashable {
        self.init(tag: value, role: role, content: content(), label: DefaultTabLabel(title: Text(titleResource), icon: Image(image)))
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, image: String, value: Value,
                            @ViewBuilder content: () -> Content) where Label == DefaultTabLabel, S: StringProtocol {
        self.init(tag: value, role: nil, content: content(), label: DefaultTabLabel(title: Text(title), icon: Image(image)))
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, image: String, value: Value, role: TabRole?,
                            @ViewBuilder content: () -> Content) where Label == DefaultTabLabel, S: StringProtocol {
        self.init(tag: value, role: role, content: content(), label: DefaultTabLabel(title: Text(title), icon: Image(image)))
    }

    @_disfavoredOverload
    nonisolated public init<S, T>(_ title: S, image: String, value: T,
                            @ViewBuilder content: () -> Content) where Value == T?, Label == DefaultTabLabel, S: StringProtocol, T: Hashable {
        self.init(tag: value, role: nil, content: content(), label: DefaultTabLabel(title: Text(title), icon: Image(image)))
    }

    @_disfavoredOverload
    nonisolated public init<S, T>(_ title: S, image: String, value: T, role: TabRole?,
                            @ViewBuilder content: () -> Content) where Value == T?, Label == DefaultTabLabel, S: StringProtocol, T: Hashable {
        self.init(tag: value, role: role, content: content(), label: DefaultTabLabel(title: Text(title), icon: Image(image)))
    }

    nonisolated public init(_ titleKey: LocalizedStringKey, systemImage: String, value: Value,
                            @ViewBuilder content: () -> Content) where Label == DefaultTabLabel {
        self.init(tag: value, role: nil, content: content(), label: DefaultTabLabel(title: Text(titleKey), icon: Image(systemName: systemImage)))
    }

    nonisolated public init(_ titleKey: LocalizedStringKey, systemImage: String, value: Value, role: TabRole?,
                            @ViewBuilder content: () -> Content) where Label == DefaultTabLabel {
        self.init(tag: value, role: role, content: content(), label: DefaultTabLabel(title: Text(titleKey), icon: Image(systemName: systemImage)))
    }

    nonisolated public init<T>(_ titleKey: LocalizedStringKey, systemImage: String, value: T,
                            @ViewBuilder content: () -> Content) where Value == T?, Label == DefaultTabLabel, T: Hashable {
        self.init(tag: value, role: nil, content: content(), label: DefaultTabLabel(title: Text(titleKey), icon: Image(systemName: systemImage)))
    }

    nonisolated public init<T>(_ titleKey: LocalizedStringKey, systemImage: String, value: T, role: TabRole?,
                            @ViewBuilder content: () -> Content) where Value == T?, Label == DefaultTabLabel, T: Hashable {
        self.init(tag: value, role: role, content: content(), label: DefaultTabLabel(title: Text(titleKey), icon: Image(systemName: systemImage)))
    }

    @_disfavoredOverload
    nonisolated public init(_ titleResource: LocalizedStringResource, systemImage: String, value: Value,
                            @ViewBuilder content: () -> Content) where Label == DefaultTabLabel {
        self.init(tag: value, role: nil, content: content(), label: DefaultTabLabel(title: Text(titleResource), icon: Image(systemName: systemImage)))
    }

    @_disfavoredOverload
    nonisolated public init(_ titleResource: LocalizedStringResource, systemImage: String, value: Value, role: TabRole?,
                            @ViewBuilder content: () -> Content) where Label == DefaultTabLabel {
        self.init(tag: value, role: role, content: content(), label: DefaultTabLabel(title: Text(titleResource), icon: Image(systemName: systemImage)))
    }

    @_disfavoredOverload
    nonisolated public init<T>(_ titleResource: LocalizedStringResource, systemImage: String, value: T,
                            @ViewBuilder content: () -> Content) where Value == T?, Label == DefaultTabLabel, T: Hashable {
        self.init(tag: value, role: nil, content: content(), label: DefaultTabLabel(title: Text(titleResource), icon: Image(systemName: systemImage)))
    }

    @_disfavoredOverload
    nonisolated public init<T>(_ titleResource: LocalizedStringResource, systemImage: String, value: T, role: TabRole?,
                            @ViewBuilder content: () -> Content) where Value == T?, Label == DefaultTabLabel, T: Hashable {
        self.init(tag: value, role: role, content: content(), label: DefaultTabLabel(title: Text(titleResource), icon: Image(systemName: systemImage)))
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, systemImage: String, value: Value,
                            @ViewBuilder content: () -> Content) where Label == DefaultTabLabel, S: StringProtocol {
        self.init(tag: value, role: nil, content: content(), label: DefaultTabLabel(title: Text(title), icon: Image(systemName: systemImage)))
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, systemImage: String, value: Value, role: TabRole?,
                            @ViewBuilder content: () -> Content) where Label == DefaultTabLabel, S: StringProtocol {
        self.init(tag: value, role: role, content: content(), label: DefaultTabLabel(title: Text(title), icon: Image(systemName: systemImage)))
    }

    @_disfavoredOverload
    nonisolated public init<S, T>(_ title: S, systemImage: String, value: T,
                            @ViewBuilder content: () -> Content) where Value == T?, Label == DefaultTabLabel, S: StringProtocol, T: Hashable {
        self.init(tag: value, role: nil, content: content(), label: DefaultTabLabel(title: Text(title), icon: Image(systemName: systemImage)))
    }

    @_disfavoredOverload
    nonisolated public init<S, T>(_ title: S, systemImage: String, value: T, role: TabRole?,
                            @ViewBuilder content: () -> Content) where Value == T?, Label == DefaultTabLabel, S: StringProtocol, T: Hashable {
        self.init(tag: value, role: role, content: content(), label: DefaultTabLabel(title: Text(title), icon: Image(systemName: systemImage)))
    }

    nonisolated public init(value: Value, @ViewBuilder content: () -> Content) where Label == EmptyView {
        self.init(tag: value, role: nil, content: content(), label: EmptyView())
    }

    nonisolated public init<V>(value: V, @ViewBuilder content: () -> Content) where Value == V?, Label == EmptyView, V: Hashable {
        self.init(tag: .some(value), role: nil, content: content(), label: EmptyView())
    }

    nonisolated public init(value: Value, role: TabRole?, @ViewBuilder content: () -> Content) where Label == DefaultTabLabel {
        self.init(tag: value, role: role, content: content(), label: searchLabel)
    }

    nonisolated public init<V>(value: V, role: TabRole?, @ViewBuilder content: () -> Content) where Value == V?, Label == DefaultTabLabel, V: Hashable {
        self.init(tag: .some(value), role: role, content: content(), label: searchLabel)
    }

    nonisolated public init(value: Value, @ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) {
        self.init(tag: value, role: nil, content: content(), label: label())
    }

    nonisolated public init(value: Value, role: TabRole?, @ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) {
        self.init(tag: value, role: role, content: content(), label: label())
    }

    nonisolated public init<V>(value: V, @ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) where Value == V?, V: Hashable {
        self.init(tag: .some(value), role: nil, content: content(), label: label())
    }

    nonisolated public init<V>(value: V, role: TabRole?, @ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) where Value == V?, V: Hashable {
        self.init(tag: .some(value), role: role, content: content(), label: label())
    }

    @MainActor
    @preconcurrency
    public var _identifiedView: some View {
        VStack { content }
            ._trait(_FinchTabOptionsTraitKey.self, _FinchTabOptions(role: role, item: AnyView(label), tag: tag.map { AnyHashable($0) }))
    }

    @MainActor
    @preconcurrency
    public var body: Tab<Value, Content, Label> { return self }
}

@available(macOS 15.0, *)
extension Tab where Value == Never, Content: View, Label: View {
    public init(_ titleKey: LocalizedStringKey, image: String,
                @ViewBuilder content: () -> Content) where Label == DefaultTabLabel {
        self.init(tag: nil, role: nil, content: content(), label: DefaultTabLabel(title: Text(titleKey), icon: Image(image)))
    }

    public init(_ titleKey: LocalizedStringKey, image: String, role: TabRole?,
                @ViewBuilder content: () -> Content) where Label == DefaultTabLabel {
        self.init(tag: nil, role: role, content: content(), label: DefaultTabLabel(title: Text(titleKey), icon: Image(image)))
    }

    @_disfavoredOverload
    public init(_ titleResource: LocalizedStringResource, image: String,
                @ViewBuilder content: () -> Content) where Label == DefaultTabLabel {
        self.init(tag: nil, role: nil, content: content(), label: DefaultTabLabel(title: Text(titleResource), icon: Image(image)))
    }

    @_disfavoredOverload
    public init(_ titleResource: LocalizedStringResource, image: String, role: TabRole?,
                @ViewBuilder content: () -> Content) where Label == DefaultTabLabel {
        self.init(tag: nil, role: role, content: content(), label: DefaultTabLabel(title: Text(titleResource), icon: Image(image)))
    }

    @_disfavoredOverload
    public init<S>(_ title: S, image: String,
                @ViewBuilder content: () -> Content) where Label == DefaultTabLabel, S: StringProtocol {
        self.init(tag: nil, role: nil, content: content(), label: DefaultTabLabel(title: Text(title), icon: Image(image)))
    }

    @_disfavoredOverload
    public init<S>(_ title: S, image: String, role: TabRole?,
                @ViewBuilder content: () -> Content) where Label == DefaultTabLabel, S: StringProtocol {
        self.init(tag: nil, role: role, content: content(), label: DefaultTabLabel(title: Text(title), icon: Image(image)))
    }

    public init(_ titleKey: LocalizedStringKey, systemImage: String,
                @ViewBuilder content: () -> Content) where Label == DefaultTabLabel {
        self.init(tag: nil, role: nil, content: content(), label: DefaultTabLabel(title: Text(titleKey), icon: Image(systemName: systemImage)))
    }

    public init(_ titleKey: LocalizedStringKey, systemImage: String, role: TabRole?,
                @ViewBuilder content: () -> Content) where Label == DefaultTabLabel {
        self.init(tag: nil, role: role, content: content(), label: DefaultTabLabel(title: Text(titleKey), icon: Image(systemName: systemImage)))
    }

    @_disfavoredOverload
    public init(_ titleResource: LocalizedStringResource, systemImage: String,
                @ViewBuilder content: () -> Content) where Label == DefaultTabLabel {
        self.init(tag: nil, role: nil, content: content(), label: DefaultTabLabel(title: Text(titleResource), icon: Image(systemName: systemImage)))
    }

    @_disfavoredOverload
    public init(_ titleResource: LocalizedStringResource, systemImage: String, role: TabRole?,
                @ViewBuilder content: () -> Content) where Label == DefaultTabLabel {
        self.init(tag: nil, role: role, content: content(), label: DefaultTabLabel(title: Text(titleResource), icon: Image(systemName: systemImage)))
    }

    @_disfavoredOverload
    public init<S>(_ title: S, systemImage: String,
                @ViewBuilder content: () -> Content) where Label == DefaultTabLabel, S: StringProtocol {
        self.init(tag: nil, role: nil, content: content(), label: DefaultTabLabel(title: Text(title), icon: Image(systemName: systemImage)))
    }

    @_disfavoredOverload
    public init<S>(_ title: S, systemImage: String, role: TabRole?,
                @ViewBuilder content: () -> Content) where Label == DefaultTabLabel, S: StringProtocol {
        self.init(tag: nil, role: role, content: content(), label: DefaultTabLabel(title: Text(title), icon: Image(systemName: systemImage)))
    }

    public init(@ViewBuilder content: () -> Content) where Label == EmptyView { self.init(tag: nil, role: nil, content: content(), label: EmptyView()) }

    public init(role: TabRole?, @ViewBuilder content: () -> Content) where Label == DefaultTabLabel {
        self.init(tag: nil, role: role, content: content(), label: searchLabel)
    }

    public init(@ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) { self.init(tag: nil, role: nil, content: content(), label: label()) }

    public init(role: TabRole?, @ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) {
        self.init(tag: nil, role: role, content: content(), label: label())
    }
}

// MARK: - Sections

private protocol _FinchTabSectioned {}

@available(macOS 15.0, *)
public struct TabSection<Header, Content, Footer, SelectionValue> {
    var header: Header
    var content: Content
    @Namespace private var namespace

    fileprivate init(header: Header, content: Content) {
        self.header = header
        self.content = content
    }
}

@available(*, unavailable) extension TabSection: Sendable {}

extension TabSection: _FinchTabSectioned {}

/// Marks the tabs of a section; the view has the section's identity.
private struct _FinchTabSectionView<Header: View, Content: View>: View {
    var header: Header
    var content: Content
    @Namespace private var namespace

    var body: some View {
        _VariadicView.Tree(_FinchTabOptionsRoot(change: { options in
            if options.section == nil { options.section = .init(token: AnyHashable(namespace), header: AnyView(header)) }
        })) { content }
    }
}

@available(macOS 15.0, *)
extension TabSection: TabContent where Header: View, Content: TabContent, Footer: View, SelectionValue == Content.TabValue {
    public typealias TabValue = Content.TabValue

    @MainActor
    @preconcurrency
    public var _identifiedView: some View { _FinchTabSectionView(header: header, content: content._identifiedView) }

    public var body: TabSection<Header, Content, Footer, SelectionValue> { return self }
}

@available(macOS 15.0, *)
extension TabSection where Content: TabContent, SelectionValue: Hashable {
    public init(@TabContentBuilder<SelectionValue> content: () -> Content, @ViewBuilder header: () -> Header) where Header: View, Footer == EmptyView {
        self.init(header: header(), content: content())
    }

    public init(@TabContentBuilder<SelectionValue> content: () -> Content) where Header == EmptyView, Footer == EmptyView {
        self.init(header: EmptyView(), content: content())
    }

    @_disfavoredOverload
    public init<S>(_ title: S, @TabContentBuilder<SelectionValue> content: () -> Content) where Header == Text, Footer == EmptyView, S: StringProtocol {
        self.init(header: Text(title), content: content())
    }

    public init(_ titleKey: LocalizedStringKey, @TabContentBuilder<SelectionValue> content: () -> Content) where Header == Text, Footer == EmptyView {
        self.init(header: Text(titleKey), content: content())
    }

    @_disfavoredOverload
    public init(_ titleResource: LocalizedStringResource, @TabContentBuilder<SelectionValue> content: () -> Content)
        where Header == Text, Footer == EmptyView { self.init(header: Text(titleResource), content: content()) }

    @_disfavoredOverload
    public init<V>(@TabContentBuilder<V?> content: () -> Content, @ViewBuilder header: () -> Header)
        where Header: View, Footer == EmptyView, SelectionValue == V?, V: Hashable { self.init(header: header(), content: content()) }

    @_disfavoredOverload
    public init<V>(@TabContentBuilder<V?> content: () -> Content)
        where Header == EmptyView, Footer == EmptyView, SelectionValue == V?, V: Hashable { self.init(header: EmptyView(), content: content()) }

    @_disfavoredOverload
    public init<V, S>(_ title: S, @TabContentBuilder<V?> content: () -> Content)
        where Header == Text, Footer == EmptyView, SelectionValue == V?, V: Hashable, S: StringProtocol { self.init(header: Text(title), content: content()) }

    @_disfavoredOverload
    public init<V>(_ titleKey: LocalizedStringKey, @TabContentBuilder<V?> content: () -> Content)
        where Header == Text, Footer == EmptyView, SelectionValue == V?, V: Hashable { self.init(header: Text(titleKey), content: content()) }

    @_disfavoredOverload
    public init<V>(_ titleResource: LocalizedStringResource, @TabContentBuilder<V?> content: () -> Content)
        where Header == Text, Footer == EmptyView, SelectionValue == V?, V: Hashable { self.init(header: Text(titleResource), content: content()) }

    @usableFromInline
    @_disfavoredOverload
    init<V>(@TabContentBuilder<V?> liftedContent content: () -> Content, @ViewBuilder header: () -> Header)
        where Header: View, Footer == EmptyView, SelectionValue == V?, V: Hashable { self.init(header: header(), content: content()) }

    @usableFromInline
    @_disfavoredOverload
    init<V>(@TabContentBuilder<V?> liftedContent content: () -> Content)
        where Header == EmptyView, Footer == EmptyView, SelectionValue == V?, V: Hashable { self.init(header: EmptyView(), content: content()) }

    @usableFromInline
    @_disfavoredOverload
    init<V, S>(_ title: S, @TabContentBuilder<V?> liftedContent content: () -> Content)
        where Header == Text, Footer == EmptyView, SelectionValue == V?, V: Hashable, S: StringProtocol { self.init(header: Text(title), content: content()) }

    @usableFromInline
    @_disfavoredOverload
    init<V>(_ titleKey: LocalizedStringKey, @TabContentBuilder<V?> liftedContent content: () -> Content)
        where Header == Text, Footer == EmptyView, SelectionValue == V?, V: Hashable { self.init(header: Text(titleKey), content: content()) }
}

// MARK: - Modifiers

@available(macOS 15.0, *)
public struct TabCustomizationBehavior: Equatable {
    public static var automatic: TabCustomizationBehavior { TabCustomizationBehavior() }
}

@available(*, unavailable) extension TabCustomizationBehavior: Sendable {}

@available(macOS 15.0, *)
public struct AdaptableTabBarPlacement: Hashable {
    var isBar: Bool

    public static let automatic = AdaptableTabBarPlacement(isBar: false)
    public static let tabBar = AdaptableTabBarPlacement(isBar: true)
}

@available(*, unavailable) extension AdaptableTabBarPlacement: Sendable {}

@available(macOS 15.0, *)
public struct TabPlacement: Hashable {
    enum Kind { case automatic, pinned, sidebarOnly }
    var kind: Kind

    public static let automatic = TabPlacement(kind: .automatic)
    public static let pinned = TabPlacement(kind: .pinned)
    public static let sidebarOnly = TabPlacement(kind: .sidebarOnly)
}

@available(*, unavailable) extension TabPlacement: Sendable {}

@available(macOS 15.0, *)
extension TabContent {
    /// Whether the person may move or hide a tab, which is for a sidebar on a touch screen.
    nonisolated public func customizationBehavior(_ behavior: TabCustomizationBehavior, for placements: AdaptableTabBarPlacement...) -> some TabContent<Self.TabValue> {
        tabOptions { _ in }
    }

    nonisolated public func customizationID(_ id: String) -> some TabContent<Self.TabValue> { tabOptions { $0.id = id } }

    nonisolated public func sectionActions<Content>(@ViewBuilder content: () -> Content) -> some TabContent<Self.TabValue> where Content: View {
        let actions = content()
        return tabOptions { $0.actions = AnyView(actions) }
    }

    nonisolated public func defaultVisibility(_ visibility: Visibility, for placements: AdaptableTabBarPlacement...) -> some TabContent<Self.TabValue> {
        tabOptions { $0.defaultVisibility = visibility }
    }

    nonisolated public func hidden(_ hidden: Bool = true) -> some TabContent<Self.TabValue> { tabOptions { $0.isHidden = $0.isHidden || hidden } }
    nonisolated public func disabled(_ disabled: Bool) -> some TabContent<Self.TabValue> { tabOptions { $0.isDisabled = $0.isDisabled || disabled } }
    nonisolated public func tabPlacement(_ placement: TabPlacement) -> some TabContent<Self.TabValue> { tabOptions { $0.isPinned = placement == .pinned } }

    nonisolated public func badge(_ count: Int) -> some TabContent<Self.TabValue> { viewModified { $0.badge(count) } }
    nonisolated public func badge(_ label: Text?) -> some TabContent<Self.TabValue> { viewModified { $0.badge(label) } }
    nonisolated public func badge(_ key: LocalizedStringKey) -> some TabContent<Self.TabValue> { viewModified { $0.badge(key) } }

    @_disfavoredOverload
    nonisolated public func badge(_ resource: LocalizedStringResource) -> some TabContent<Self.TabValue> { badge(Text(resource)) }

    @_disfavoredOverload
    nonisolated public func badge<S>(_ label: S) -> some TabContent<Self.TabValue> where S: StringProtocol { badge(Text(label)) }

    nonisolated private func viewModified<V: View>(_ modify: @escaping (Self._IdentifiedView) -> V) -> _FinchViewModifiedTab<Self, V> {
        MainActor.assumeIsolated { _FinchViewModifiedTab(content: self, modify: modify) }
    }

    @MainActor
    @preconcurrency
    public func dropDestination<T>(for payloadType: T.Type = T.self, action: @escaping ([T]) -> Void) -> some TabContent<Self.TabValue> where T: Transferable {
        tabLabel { $0.dropDestination(for: payloadType) { items, _ in
            action(items)
            return true
        } }
    }

    nonisolated public func springLoadingBehavior(_ behavior: SpringLoadingBehavior) -> some TabContent<Self.TabValue> {
        tabLabel { $0.springLoadingBehavior(behavior) }
    }

    @MainActor
    @preconcurrency
    public func draggable<T>(_ payload: @autoclosure @escaping () -> T) -> some TabContent<Self.TabValue> where T: Transferable {
        tabLabel { $0.draggable(payload()) }
    }

    nonisolated public func popover<Content>(isPresented: Binding<Bool>, attachmentAnchor: PopoverAttachmentAnchor = .rect(.bounds),
                                             arrowEdge: Edge? = nil, @ViewBuilder content: @escaping () -> Content) -> some TabContent<Self.TabValue> where Content: View {
        tabLabel { $0.popover(isPresented: isPresented, attachmentAnchor: attachmentAnchor, arrowEdge: arrowEdge, content: content) }
    }

    nonisolated public func popover<Item, Content>(item: Binding<Item?>, attachmentAnchor: PopoverAttachmentAnchor = .rect(.bounds),
                                                   arrowEdge: Edge? = nil, @ViewBuilder content: @escaping (Item) -> Content) -> some TabContent<Self.TabValue>
        where Item: Identifiable, Content: View {
        tabLabel { $0.popover(item: item, attachmentAnchor: attachmentAnchor, arrowEdge: arrowEdge, content: content) }
    }

    nonisolated public func swipeActions<T>(edge: HorizontalEdge = .trailing, allowsFullSwipe: Bool = true,
                                            @ViewBuilder content: () -> T) -> some TabContent<Self.TabValue> where T: View {
        let actions = content()
        return tabLabel { $0.swipeActions(edge: edge, allowsFullSwipe: allowsFullSwipe) { actions } }
    }

    nonisolated public func contextMenu<M>(@ViewBuilder menuItems: () -> M) -> some TabContent<Self.TabValue> where M: View {
        let items = menuItems()
        return tabLabel { $0.contextMenu { items } }
    }

    nonisolated public func accessibilityIdentifier(_ identifier: String, isEnabled: Bool = true) -> some TabContent<Self.TabValue> {
        tabLabel { $0.accessibilityIdentifier(identifier, isEnabled: isEnabled) }
    }

    nonisolated public func accessibilityValue(_ valueDescription: Text, isEnabled: Bool = true) -> some TabContent<Self.TabValue> {
        tabLabel { $0.accessibilityValue(valueDescription, isEnabled: isEnabled) }
    }

    nonisolated public func accessibilityValue(_ valueKey: LocalizedStringKey, isEnabled: Bool = true) -> some TabContent<Self.TabValue> {
        tabLabel { $0.accessibilityValue(Text(valueKey), isEnabled: isEnabled) }
    }

    @_disfavoredOverload
    nonisolated public func accessibilityValue(_ valueResource: LocalizedStringResource, isEnabled: Bool = true) -> some TabContent<Self.TabValue> {
        tabLabel { $0.accessibilityValue(Text(valueResource), isEnabled: isEnabled) }
    }

    @_disfavoredOverload
    nonisolated public func accessibilityValue<S>(_ value: S, isEnabled: Bool = true) -> some TabContent<Self.TabValue> where S: StringProtocol {
        tabLabel { $0.accessibilityValue(Text(value), isEnabled: isEnabled) }
    }

    nonisolated public func accessibilityLabel(_ label: Text, isEnabled: Bool = true) -> some TabContent<Self.TabValue> {
        tabLabel { $0.accessibilityLabel(label, isEnabled: isEnabled) }
    }

    nonisolated public func accessibilityLabel(_ labelKey: LocalizedStringKey, isEnabled: Bool = true) -> some TabContent<Self.TabValue> {
        tabLabel { $0.accessibilityLabel(Text(labelKey), isEnabled: isEnabled) }
    }

    @_disfavoredOverload
    nonisolated public func accessibilityLabel(_ label: LocalizedStringResource, isEnabled: Bool = true) -> some TabContent<Self.TabValue> {
        tabLabel { $0.accessibilityLabel(Text(label), isEnabled: isEnabled) }
    }

    @_disfavoredOverload
    nonisolated public func accessibilityLabel<S>(_ label: S, isEnabled: Bool = true) -> some TabContent<Self.TabValue> where S: StringProtocol {
        tabLabel { $0.accessibilityLabel(Text(label), isEnabled: isEnabled) }
    }

    nonisolated public func accessibilityHint(_ hint: Text, isEnabled: Bool = true) -> some TabContent<Self.TabValue> {
        tabLabel { $0.accessibilityHint(hint, isEnabled: isEnabled) }
    }

    nonisolated public func accessibilityHint(_ hintKey: LocalizedStringKey, isEnabled: Bool = true) -> some TabContent<Self.TabValue> {
        tabLabel { $0.accessibilityHint(Text(hintKey), isEnabled: isEnabled) }
    }

    @_disfavoredOverload
    nonisolated public func accessibilityHint(_ hint: LocalizedStringResource, isEnabled: Bool = true) -> some TabContent<Self.TabValue> {
        tabLabel { $0.accessibilityHint(Text(hint), isEnabled: isEnabled) }
    }

    @_disfavoredOverload
    nonisolated public func accessibilityHint<S>(_ hint: S, isEnabled: Bool = true) -> some TabContent<Self.TabValue> where S: StringProtocol {
        tabLabel { $0.accessibilityHint(Text(hint), isEnabled: isEnabled) }
    }

    nonisolated public func accessibilityInputLabels(_ inputLabels: [Text], isEnabled: Bool = true) -> some TabContent<Self.TabValue> {
        tabLabel { $0.accessibilityInputLabels(inputLabels, isEnabled: isEnabled) }
    }

    nonisolated public func accessibilityInputLabels(_ inputLabelKeys: [LocalizedStringKey], isEnabled: Bool = true) -> some TabContent<Self.TabValue> {
        tabLabel { $0.accessibilityInputLabels(inputLabelKeys, isEnabled: isEnabled) }
    }

    @_disfavoredOverload
    nonisolated public func accessibilityInputLabels<S>(_ inputLabels: [S], isEnabled: Bool = true) -> some TabContent<Self.TabValue> where S: StringProtocol {
        tabLabel { $0.accessibilityInputLabels(inputLabels, isEnabled: isEnabled) }
    }
}

// MARK: - Styles

/// What a tab view of a style draws; Finch's TabView reads the style from the environment.
@available(macOS 15.0, *)
public struct _TabViewValue<Style, SelectionValue> where Style: TabViewStyle, SelectionValue: Hashable {}

@available(*, unavailable) extension _TabViewValue: Sendable {}

@available(macOS 11.0, *)
@MainActor
@preconcurrency
public protocol TabViewStyle {
    nonisolated static func _makeView<SelectionValue>(value: _GraphValue<_TabViewValue<Self, SelectionValue>>, inputs: _ViewInputs) -> _ViewOutputs where SelectionValue: Hashable
    nonisolated static func _makeViewList<SelectionValue>(value: _GraphValue<_TabViewValue<Self, SelectionValue>>, inputs: _ViewListInputs) -> _ViewListOutputs where SelectionValue: Hashable
}

@available(macOS 11.0, *)
public struct DefaultTabViewStyle: TabViewStyle {
    public init() {}

    nonisolated public static func _makeView<SelectionValue>(value: _GraphValue<_TabViewValue<DefaultTabViewStyle, SelectionValue>>, inputs: _ViewInputs) -> _ViewOutputs where SelectionValue: Hashable { _ViewOutputs() }
    nonisolated public static func _makeViewList<SelectionValue>(value: _GraphValue<_TabViewValue<DefaultTabViewStyle, SelectionValue>>, inputs: _ViewListInputs) -> _ViewListOutputs where SelectionValue: Hashable {
        EmptyView._makeViewList(view: _GraphValue(Attribute(value: EmptyView())), inputs: inputs)
    }
}

@available(*, unavailable) extension DefaultTabViewStyle: Sendable {}

@available(macOS 11.0, *)
extension TabViewStyle where Self == DefaultTabViewStyle {
    @_alwaysEmitIntoClient
    @MainActor
    @preconcurrency
    public static var automatic: DefaultTabViewStyle { .init() }
}

@available(macOS 15.0, *)
public struct TabBarOnlyTabViewStyle: TabViewStyle {
    public init() {}

    nonisolated public static func _makeView<SelectionValue>(value: _GraphValue<_TabViewValue<TabBarOnlyTabViewStyle, SelectionValue>>, inputs: _ViewInputs) -> _ViewOutputs where SelectionValue: Hashable { _ViewOutputs() }
    nonisolated public static func _makeViewList<SelectionValue>(value: _GraphValue<_TabViewValue<TabBarOnlyTabViewStyle, SelectionValue>>, inputs: _ViewListInputs) -> _ViewListOutputs where SelectionValue: Hashable {
        EmptyView._makeViewList(view: _GraphValue(Attribute(value: EmptyView())), inputs: inputs)
    }
}

@available(*, unavailable) extension TabBarOnlyTabViewStyle: Sendable {}

@available(macOS 15.0, *)
extension TabViewStyle where Self == TabBarOnlyTabViewStyle {
    @_alwaysEmitIntoClient
    @MainActor
    @preconcurrency
    public static var tabBarOnly: TabBarOnlyTabViewStyle { .init() }
}

@available(macOS 15.0, *)
public struct GroupedTabViewStyle: TabViewStyle {
    public init() {}

    nonisolated public static func _makeView<SelectionValue>(value: _GraphValue<_TabViewValue<GroupedTabViewStyle, SelectionValue>>, inputs: _ViewInputs) -> _ViewOutputs where SelectionValue: Hashable { _ViewOutputs() }
    nonisolated public static func _makeViewList<SelectionValue>(value: _GraphValue<_TabViewValue<GroupedTabViewStyle, SelectionValue>>, inputs: _ViewListInputs) -> _ViewListOutputs where SelectionValue: Hashable {
        EmptyView._makeViewList(view: _GraphValue(Attribute(value: EmptyView())), inputs: inputs)
    }
}

@available(*, unavailable) extension GroupedTabViewStyle: Sendable {}

@available(macOS 15.0, *)
extension TabViewStyle where Self == GroupedTabViewStyle {
    @_alwaysEmitIntoClient
    @MainActor
    @preconcurrency
    public static var grouped: GroupedTabViewStyle { .init() }
}

@available(macOS 15.0, *)
public struct SidebarAdaptableTabViewStyle: TabViewStyle {
    public init() {}

    nonisolated public static func _makeView<SelectionValue>(value: _GraphValue<_TabViewValue<SidebarAdaptableTabViewStyle, SelectionValue>>, inputs: _ViewInputs) -> _ViewOutputs where SelectionValue: Hashable { _ViewOutputs() }
    nonisolated public static func _makeViewList<SelectionValue>(value: _GraphValue<_TabViewValue<SidebarAdaptableTabViewStyle, SelectionValue>>, inputs: _ViewListInputs) -> _ViewListOutputs where SelectionValue: Hashable {
        EmptyView._makeViewList(view: _GraphValue(Attribute(value: EmptyView())), inputs: inputs)
    }
}

@available(*, unavailable) extension SidebarAdaptableTabViewStyle: Sendable {}

@available(macOS 15.0, *)
extension TabViewStyle where Self == SidebarAdaptableTabViewStyle {
    @_alwaysEmitIntoClient
    @MainActor
    @preconcurrency
    public static var sidebarAdaptable: SidebarAdaptableTabViewStyle { .init() }
}

enum _FinchTabViewLook { case bar, grouped, sidebar }

private struct _FinchTabViewLookKey: EnvironmentKey {
    static var defaultValue: _FinchTabViewLook { .bar }
}

struct _FinchTabViewParts {
    var header: AnyView?
    var footer: AnyView?
    var bottomBar: AnyView?
    var customization: Binding<TabViewCustomization>?
    /// What puts items in the window's toolbar while the sidebar is there.
    var toolbar: AnyView?
}

private struct _FinchTabViewPartsKey: EnvironmentKey {
    static var defaultValue: _FinchTabViewParts { .init() }
}

extension EnvironmentValues {
    var _finchTabViewLook: _FinchTabViewLook {
        get { self[_FinchTabViewLookKey.self] }
        set { self[_FinchTabViewLookKey.self] = newValue }
    }

    var _finchTabViewParts: _FinchTabViewParts {
        get { self[_FinchTabViewPartsKey.self] }
        set { self[_FinchTabViewPartsKey.self] = newValue }
    }
}

@available(macOS 26.0, *)
public struct TabBarMinimizeBehavior: Hashable, Sendable {
    enum Kind { case automatic, never }
    var kind: Kind
    public static let automatic = TabBarMinimizeBehavior(kind: .automatic)
}

@available(macOS 26.0, *)
public struct TabSearchActivation: Hashable, Sendable {
    var selects: Bool
    public static var automatic: TabSearchActivation { TabSearchActivation(selects: false) }
    public static var searchTabSelection: TabSearchActivation { TabSearchActivation(selects: true) }
}

@available(macOS 11.0, *)
extension View {
    nonisolated public func tabViewStyle<S>(_ style: S) -> some View where S: TabViewStyle {
        environment(\._finchTabViewLook, style is SidebarAdaptableTabViewStyle ? .sidebar : style is GroupedTabViewStyle ? .grouped : .bar)
    }

    @available(macOS 15.0, *)
    nonisolated public func tabViewSidebarHeader<Content>(@ViewBuilder content: () -> Content) -> some View where Content: View {
        let view = content()
        return transformEnvironment(\._finchTabViewParts) { $0.header = AnyView(view) }
    }

    @available(macOS 15.0, *)
    nonisolated public func tabViewSidebarFooter<Content>(@ViewBuilder content: () -> Content) -> some View where Content: View {
        let view = content()
        return transformEnvironment(\._finchTabViewParts) { $0.footer = AnyView(view) }
    }

    @available(macOS 15.0, *)
    nonisolated public func tabViewSidebarBottomBar<Content>(@ViewBuilder content: () -> Content) -> some View where Content: View {
        let view = content()
        return transformEnvironment(\._finchTabViewParts) { $0.bottomBar = AnyView(view) }
    }

    /// Items for the toolbar of the window whose tab view has a sidebar.
    @available(macOS 26.0, *)
    nonisolated public func contentToolbar<Content>(for placement: ContentToolbarPlacement, @ViewBuilder content: () -> Content) -> some View
        where Content: View {
        _finchSidebarToolbar(EmptyView().frame(width: 0, height: 0).toolbar(content: content))
    }

    @available(macOS 26.0, *)
    nonisolated public func contentToolbar<Content>(for placement: ContentToolbarPlacement, @ToolbarContentBuilder content: () -> Content)
        -> some View where Content: ToolbarContent {
        _finchSidebarToolbar(EmptyView().frame(width: 0, height: 0).toolbar(content: content))
    }

    nonisolated private func _finchSidebarToolbar(_ toolbar: some View) -> some View {
        transformEnvironment(\._finchTabViewParts) { parts in
            let others = parts.toolbar
            parts.toolbar = AnyView(ZStack { others; toolbar })
        }
    }

    @available(macOS 15.0, *)
    nonisolated public func tabViewCustomization(_ customization: Binding<TabViewCustomization>?) -> some View {
        transformEnvironment(\._finchTabViewParts) { $0.customization = customization }
    }

    /// A Mac's tabs stay where they are as the content scrolls.
    @available(macOS 26.0, *)
    nonisolated public func tabBarMinimizeBehavior(_ behavior: TabBarMinimizeBehavior) -> some View { self }

    /// A Mac's search field is in the toolbar, and needs no tab to be shown.
    @available(macOS 26.0, *)
    nonisolated public func tabViewSearchActivation(_ activation: TabSearchActivation) -> some View { self }
}

/// The part of the content a toolbar's items are for.
@available(macOS 26.0, *)
public struct ContentToolbarPlacement: Hashable, Sendable {
    private enum Part { case tabViewSidebar }
    private var part: Part

    public static let tabViewSidebar = ContentToolbarPlacement(part: .tabViewSidebar)
}

// MARK: - Customizations

/// Which tabs the person has hidden or shown, and the order of sections', kept by their ids.
@available(macOS 15.0, *)
public struct TabViewCustomization: Equatable, Sendable, Codable {
    struct ID: Hashable, Codable, Sendable {
        enum Base: Hashable, Codable, Sendable { case explicit(String) }
        var base: Base
        init(_ id: String) { base = .explicit(id) }
    }

    /// Visibility's coding, as Apple's keeps it.
    enum Shown: Codable, Equatable, Sendable {
        case automatic, visible, hidden

        init(_ visibility: Visibility) {
            self = switch visibility {
            case .automatic: .automatic
            case .visible: .visible
            case .hidden: .hidden
            }
        }

        var visibility: Visibility {
            switch self {
            case .automatic: .automatic
            case .visible: .visible
            case .hidden: .hidden
            }
        }
    }

    struct TabState: Codable, Equatable, Sendable {
        var tabBarVisibility = Shown.automatic
        var visibility = Shown.automatic
    }

    struct SectionState: Codable, Equatable, Sendable { var childrenIDs: [ID] = [] }

    var identifier = UUID()
    var perTabState: [ID: TabState] = [:]
    var perSectionState: [ID: SectionState] = [:]

    public init() {}

    public subscript(tab id: String) -> TabViewCustomization.TabCustomization {
        get { TabCustomization(sidebarVisibility: perTabState[ID(id)]?.visibility.visibility ?? .automatic) }
        set { perTabState[ID(id), default: TabState()].visibility = Shown(newValue.sidebarVisibility) }
    }

    public subscript(section id: String) -> TabViewCustomization.SectionCustomization {
        get {
            let ids = perSectionState[ID(id)]?.childrenIDs
            return SectionCustomization(ids: ids?.isEmpty == false ? ids : nil)
        }
        set { perSectionState[ID(id)] = SectionState(childrenIDs: newValue.ids ?? []) }
    }

    public mutating func resetVisibility() { perTabState = [:] }
    public mutating func resetSectionOrder() { perSectionState = [:] }

    public subscript(sectionID id: String) -> [String]? { self[section: id].tabOrder }

    public subscript(sidebarVisibility id: String) -> Visibility {
        get { self[tab: id].sidebarVisibility }
        set { self[tab: id].sidebarVisibility = newValue }
    }

    public mutating func resetSectionOrder(for sectionID: String) { self[section: sectionID].resetTabOrder() }
}

@available(macOS 15.0, *)
extension TabViewCustomization {
    public struct TabCustomization {
        var _sidebarVisibility: Visibility
        public var sidebarVisibility: Visibility {
            get { _sidebarVisibility }
            set { _sidebarVisibility = newValue }
        }

        init(sidebarVisibility: Visibility) { _sidebarVisibility = sidebarVisibility }
    }

    public struct SectionCustomization {
        var ids: [ID]?

        public var tabOrder: [String]? {
            ids?.map { id in
                switch id.base {
                case let .explicit(name): name
                }
            }
        }

        public mutating func resetTabOrder() { ids = nil }
    }
}

@available(*, unavailable) extension TabViewCustomization.TabCustomization: Sendable {}
@available(*, unavailable) extension TabViewCustomization.SectionCustomization: Sendable {}

// MARK: - Tab views of tabs

@available(macOS 15.0, *)
extension TabView {
    public init<C>(selection: Binding<SelectionValue>, @TabContentBuilder<SelectionValue> content: () -> C)
        where Content == TabContentBuilder<SelectionValue>.Content<C>, C: TabContent {
        self.selection = selection
        self.content = .init(content: content())
    }

    public init<C>(@TabContentBuilder<Never> content: () -> C)
        where SelectionValue == Never, Content == TabContentBuilder<Never>.Content<C>, C: TabContent {
        selection = nil
        self.content = .init(content: content())
    }
}
