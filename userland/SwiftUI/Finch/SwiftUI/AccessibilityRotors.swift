// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Rotors: lists of places in a view that an assistive app steps through. A rotor's entries
// are found when the app asks for the next one, from the content as it is then; an entry
// whose element isn't there is prepared (its view scrolled to, say) and looked for again.

public import Accessibility
import AppKit
public import Foundation
import OpenAttributeGraphShims
@_spi(ForOpenSwiftUIOnly) public import SwiftUICore

@available(macOS 12.0, *)
@MainActor
@preconcurrency
public protocol AccessibilityRotorContent {
    nonisolated static func _makeEntries(content: _GraphValue<Self>, inputs: _AccessibilityRotorEntryInputs) -> _AccessibilityRotorEntryOutputs
    nonisolated static func _entryCount(inputs: _AccessibilityRotorEntryInputs) -> Int?
    associatedtype Body: AccessibilityRotorContent
    @AccessibilityRotorContentBuilder @MainActor @preconcurrency var body: Body { get }
}

@available(macOS 12.0, *)
public struct _AccessibilityRotorEntryInputs {}

@available(*, unavailable)
extension _AccessibilityRotorEntryInputs: Sendable {}

@available(macOS 12.0, *)
public struct _AccessibilityRotorEntryOutputs {
    @OptionalAttribute var entries: _FinchRotorEntries?
}

@available(*, unavailable)
extension _AccessibilityRotorEntryOutputs: Sendable {}

/// The entries, each with its label for an environment.
struct _FinchRotorEntries {
    var entries: [(EnvironmentValues) -> AccessibilityListRotorEntry] = []
}

/// Content that is entries itself, rather than having a body of them.
@MainActor
private protocol _FinchRotorPrimitive {
    var finchEntries: _FinchRotorEntries { get }
}

@available(macOS 12.0, *)
@MainActor
private func rotorEntries(_ content: Any) -> _FinchRotorEntries {
    if let primitive = content as? any _FinchRotorPrimitive { return primitive.finchEntries }
    guard let content = content as? any AccessibilityRotorContent, !(content is Never) else { return .init() }
    return rotorEntries(content.body)
}

@available(macOS 12.0, *)
private struct RotorEntriesRule<Content: AccessibilityRotorContent>: Rule {
    @Attribute var content: Content
    var value: _FinchRotorEntries { MainActor.assumeIsolated { rotorEntries(content) } }
}

@available(macOS 12.0, *)
extension AccessibilityRotorContent {
    nonisolated public static func _makeEntries(content: _GraphValue<Self>, inputs: _AccessibilityRotorEntryInputs) -> _AccessibilityRotorEntryOutputs {
        .init(entries: OptionalAttribute(Attribute(RotorEntriesRule(content: content.value))))
    }

    nonisolated public static func _entryCount(inputs: _AccessibilityRotorEntryInputs) -> Int? { nil }
}

@available(macOS 12.0, *)
extension Never: AccessibilityRotorContent {}

@available(macOS 12.0, *)
@resultBuilder
public struct AccessibilityRotorContentBuilder {
    public static func buildExpression<Content>(_ content: Content) -> Content where Content: AccessibilityRotorContent {
        content
    }

    public static func buildBlock<Content>(_ content: Content) -> some AccessibilityRotorContent where Content: AccessibilityRotorContent {
        content
    }

    @_disfavoredOverload
    public static func buildBlock<each Content>(_ content: repeat each Content) -> some AccessibilityRotorContent where repeat each Content: AccessibilityRotorContent {
        MainActor.assumeIsolated { AccessibilityTupleRotorContent((repeat each content)) }
    }

    public static func buildIf<Content>(_ content: Content?) -> some AccessibilityRotorContent where Content: AccessibilityRotorContent {
        MainActor.assumeIsolated { AccessibilityOptionalRotorContent(content) }
    }
}

@available(*, unavailable)
extension AccessibilityRotorContentBuilder: Sendable {}

@available(macOS 12.0, *)
@usableFromInline
@frozen
@MainActor
@preconcurrency
struct AccessibilityTupleRotorContent<T>: AccessibilityRotorContent, _FinchRotorPrimitive {
    @usableFromInline var value: T

    @inlinable init(_ value: T) { self.value = value }

    @usableFromInline var body: Never { return fatalError() }

    fileprivate var finchEntries: _FinchRotorEntries {
        let mirror = Mirror(reflecting: value)
        guard mirror.displayStyle == .tuple else { return rotorEntries(value) }
        return .init(entries: mirror.children.flatMap { rotorEntries($0.value).entries })
    }

    @usableFromInline
    nonisolated static func _makeEntries(content: _GraphValue<AccessibilityTupleRotorContent<T>>, inputs: _AccessibilityRotorEntryInputs) -> _AccessibilityRotorEntryOutputs {
        .init(entries: OptionalAttribute(Attribute(RotorEntriesRule(content: content.value))))
    }

    @usableFromInline
    nonisolated static func _entryCount(inputs: _AccessibilityRotorEntryInputs) -> Int? { nil }

    @usableFromInline typealias Body = Never
}

@available(*, unavailable)
extension AccessibilityTupleRotorContent: Sendable {}

@available(macOS 12.0, *)
@usableFromInline
@frozen
@MainActor
@preconcurrency
struct AccessibilityOptionalRotorContent<Content> where Content: AccessibilityRotorContent {
    @usableFromInline var content: Content?

    @inlinable init(_ content: Content?) { self.content = content }
}

@available(*, unavailable)
extension AccessibilityOptionalRotorContent: Sendable {}

@available(macOS 12.0, *)
extension AccessibilityOptionalRotorContent: AccessibilityRotorContent, _FinchRotorPrimitive {
    @usableFromInline var body: Never { return fatalError() }

    fileprivate var finchEntries: _FinchRotorEntries { content.map { rotorEntries($0) } ?? .init() }

    @usableFromInline
    nonisolated static func _makeEntries(content: _GraphValue<AccessibilityOptionalRotorContent<Content>>, inputs: _AccessibilityRotorEntryInputs) -> _AccessibilityRotorEntryOutputs {
        .init(entries: OptionalAttribute(Attribute(RotorEntriesRule(content: content.value))))
    }

    @usableFromInline
    nonisolated static func _entryCount(inputs: _AccessibilityRotorEntryInputs) -> Int? { nil }

    @usableFromInline typealias Body = Never
}

// MARK: - ForEach and Group

@available(macOS 12.0, *)
extension ForEach: AccessibilityRotorContent where Content: AccessibilityRotorContent {
    @MainActor @preconcurrency public var body: Never { return fatalError() }

    nonisolated public static func _entryCount(inputs: _AccessibilityRotorEntryInputs) -> Int? { nil }

    nonisolated public static func _makeEntries(content: _GraphValue<ForEach<Data, ID, Content>>, inputs: _AccessibilityRotorEntryInputs) -> _AccessibilityRotorEntryOutputs {
        .init(entries: OptionalAttribute(Attribute(RotorEntriesRule(content: content.value))))
    }

    public typealias Body = Never
}

@available(macOS 12.0, *)
extension ForEach: _FinchRotorPrimitive where Content: AccessibilityRotorContent {
    fileprivate var finchEntries: _FinchRotorEntries {
        .init(entries: data.flatMap { rotorEntries(content($0)).entries })
    }
}

@available(macOS 12.0, *)
extension ForEach where ID == Data.Element.ID, Content: AccessibilityRotorContent, Data.Element: Identifiable {
    public init(_ data: Data, @AccessibilityRotorContentBuilder content: @escaping (Data.Element) -> Content) {
        self.init(data, idGenerator: .keyPath(\.id), content: content)
    }
}

@available(macOS 12.0, *)
extension ForEach where Content: AccessibilityRotorContent {
    public init(_ data: Data, id: KeyPath<Data.Element, ID>, @AccessibilityRotorContentBuilder content: @escaping (Data.Element) -> Content) {
        self.init(data, idGenerator: .keyPath(id), content: content)
    }
}

@available(macOS 12.0, *)
extension Group: AccessibilityRotorContent where Content: AccessibilityRotorContent {
    @MainActor @preconcurrency public var body: Never { return fatalError() }

    public init(@AccessibilityRotorContentBuilder content: () -> Content) {
        self = Self(_finchContent: content())
    }

    nonisolated public static func _makeEntries(content: _GraphValue<Group<Content>>, inputs: _AccessibilityRotorEntryInputs) -> _AccessibilityRotorEntryOutputs {
        .init(entries: OptionalAttribute(Attribute(RotorEntriesRule(content: content.value))))
    }
}

@available(macOS 12.0, *)
extension Group: _FinchRotorPrimitive where Content: AccessibilityRotorContent {
    fileprivate var finchEntries: _FinchRotorEntries { rotorEntries(content) }
}

// MARK: - Entries

@available(macOS 12.0, *)
public struct AccessibilityRotorEntry<ID> where ID: Hashable {
    var label: Text?
    var specifier: AccessibilityRotorEntryElementSpecifier<AnyHashable>
    var textRange: Range<String.Index>?
    var prepare: () -> Void

    private init(label: Text?, specifier: AccessibilityRotorEntryElementSpecifier<AnyHashable>,
                 range: Range<String.Index>?, prepare: @escaping () -> Void) {
        self.label = label
        self.specifier = specifier
        textRange = range
        self.prepare = prepare
    }

    public init(_ label: Text, id: ID, textRange: Range<String.Index>? = nil, prepare: @escaping () -> Void = {}) {
        self.init(label: label, specifier: .implicit(AnyHashable(id)), range: textRange, prepare: prepare)
    }

    public init(_ label: Text, id: ID, in namespace: Namespace.ID, textRange: Range<String.Index>? = nil, prepare: @escaping () -> Void = {}) {
        self.init(label: label, specifier: .namespaced(AnyHashable(id), namespace), range: textRange, prepare: prepare)
    }

    public init(_ label: Text? = nil, textRange: Range<String.Index>, prepare: @escaping () -> Void = {}) where ID == Never {
        self.init(label: label, specifier: .rotorOwner, range: textRange, prepare: prepare)
    }

    public init(_ labelKey: LocalizedStringKey, id: ID, textRange: Range<String.Index>? = nil, prepare: @escaping () -> Void = {}) {
        self.init(Text(labelKey), id: id, textRange: textRange, prepare: prepare)
    }

    @available(macOS 13.0, *)
    @_disfavoredOverload
    public init(_ label: LocalizedStringResource, id: ID, textRange: Range<String.Index>? = nil, prepare: @escaping () -> Void = {}) {
        self.init(Text(label), id: id, textRange: textRange, prepare: prepare)
    }

    @_disfavoredOverload
    public init<L>(_ label: L, id: ID, textRange: Range<String.Index>? = nil, prepare: @escaping () -> Void = {}) where L: StringProtocol {
        self.init(Text(label), id: id, textRange: textRange, prepare: prepare)
    }

    public init(_ labelKey: LocalizedStringKey, id: ID, in namespace: Namespace.ID, textRange: Range<String.Index>? = nil, prepare: @escaping () -> Void = {}) {
        self.init(Text(labelKey), id: id, in: namespace, textRange: textRange, prepare: prepare)
    }

    @available(macOS 13.0, *)
    @_disfavoredOverload
    public init(_ label: LocalizedStringResource, id: ID, in namespace: Namespace.ID, textRange: Range<String.Index>? = nil, prepare: @escaping () -> Void = {}) {
        self.init(Text(label), id: id, in: namespace, textRange: textRange, prepare: prepare)
    }

    @_disfavoredOverload
    public init<L>(_ label: L, _ id: ID, in namespace: Namespace.ID, textRange: Range<String.Index>? = nil, prepare: @escaping () -> Void = {}) where L: StringProtocol {
        self.init(Text(label), id: id, in: namespace, textRange: textRange, prepare: prepare)
    }

    public init(_ labelKey: LocalizedStringKey, textRange: Range<String.Index>, prepare: @escaping () -> Void = {}) {
        self.init(label: Text(labelKey), specifier: .rotorOwner, range: textRange, prepare: prepare)
    }

    @available(macOS 13.0, *)
    @_disfavoredOverload
    public init(_ label: LocalizedStringResource, textRange: Range<String.Index>, prepare: @escaping () -> Void = {}) where ID == Never {
        self.init(Text(label), textRange: textRange, prepare: prepare)
    }

    @_disfavoredOverload
    public init<L>(_ label: L, textRange: Range<String.Index>, prepare: @escaping () -> Void = {}) where ID == Never, L: StringProtocol {
        self.init(Text(label), textRange: textRange, prepare: prepare)
    }
}

@available(*, unavailable)
extension AccessibilityRotorEntry: Sendable {}

@available(macOS 12.0, *)
extension AccessibilityRotorEntry: AccessibilityRotorContent, _FinchRotorPrimitive {
    @MainActor @preconcurrency public var body: Never { return fatalError() }

    nonisolated public static func _makeEntries(content: _GraphValue<AccessibilityRotorEntry<ID>>, inputs: _AccessibilityRotorEntryInputs) -> _AccessibilityRotorEntryOutputs {
        .init(entries: OptionalAttribute(Attribute(RotorEntriesRule(content: content.value))))
    }

    nonisolated public static func _entryCount(inputs: _AccessibilityRotorEntryInputs) -> Int? { 1 }

    public typealias Body = Never

    fileprivate var finchEntries: _FinchRotorEntries {
        .init(entries: [{ environment in
            AccessibilityListRotorEntry(
                elementSpecifier: specifier,
                label: label.map { NSAttributedString(string: $0._resolveText(in: environment)) },
                range: textRange.map { .stringRange($0) },
                prepare: prepare,
                index: nil)
        }])
    }
}

// MARK: - Modifiers

@available(macOS 12.0, *)
extension View {
    nonisolated private func rotor(_ designation: AccessibilityRotorInfo.Designation,
                                   _ entries: @escaping @MainActor () -> _FinchRotorEntries) -> some View {
        let info = AccessibilityRotorInfo(designation: designation, entries: nil, id: nil) { environment in
            MainActor.assumeIsolated {
                let list = entries().entries
                return list.indices.map { var entry = list[$0](environment); entry.index = $0; return entry }
            }
        }
        return accessibility(AccessibilityProperties.RotorInfoKey.self, [info])
    }

    nonisolated private func rotor<Model>(_ designation: AccessibilityRotorInfo.Designation, _ models: [Model],
                                          id: @escaping (Model) -> AnyHashable, label: KeyPath<Model, String>) -> some View {
        rotor(designation) {
            .init(entries: models.map { model in { _ in
                AccessibilityListRotorEntry(elementSpecifier: .implicit(id(model)),
                                            label: NSAttributedString(string: model[keyPath: label]), range: nil, prepare: {}, index: nil)
            } })
        }
    }

    nonisolated private func rotor(_ designation: AccessibilityRotorInfo.Designation, ranges: [Range<String.Index>]) -> some View {
        rotor(designation) {
            .init(entries: ranges.map { range in { _ in
                AccessibilityListRotorEntry(elementSpecifier: .rotorOwner, label: nil, range: .stringRange(range), prepare: {}, index: nil)
            } })
        }
    }

    /// The view as the element that rotor entries with this id go to.
    nonisolated public func accessibilityRotorEntry<ID>(id: ID, in namespace: Namespace.ID) -> some View where ID: Hashable {
        accessibility(AccessibilityProperties._FinchRelationsKey.self,
                      [.init(kind: .rotorEntry, id: AnyHashable(id), namespace: namespace)])
    }

    nonisolated public func accessibilityRotor<Content>(_ label: Text, @AccessibilityRotorContentBuilder entries: @escaping () -> Content) -> some View where Content: AccessibilityRotorContent {
        rotor(.user(label)) { rotorEntries(entries()) }
    }

    nonisolated public func accessibilityRotor<Content>(_ systemRotor: AccessibilitySystemRotor, @AccessibilityRotorContentBuilder entries: @escaping () -> Content) -> some View where Content: AccessibilityRotorContent {
        rotor(.system(systemRotor)) { rotorEntries(entries()) }
    }

    nonisolated public func accessibilityRotor<EntryModel>(_ rotorLabel: Text, entries: [EntryModel], entryLabel: KeyPath<EntryModel, String>) -> some View where EntryModel: Identifiable {
        rotor(.user(rotorLabel), entries, id: { AnyHashable($0.id) }, label: entryLabel)
    }

    nonisolated public func accessibilityRotor<EntryModel, ID>(_ rotorLabel: Text, entries: [EntryModel], entryID: KeyPath<EntryModel, ID>, entryLabel: KeyPath<EntryModel, String>) -> some View where ID: Hashable {
        rotor(.user(rotorLabel), entries, id: { AnyHashable($0[keyPath: entryID]) }, label: entryLabel)
    }

    nonisolated public func accessibilityRotor<EntryModel>(_ systemRotor: AccessibilitySystemRotor, entries: [EntryModel], entryLabel: KeyPath<EntryModel, String>) -> some View where EntryModel: Identifiable {
        rotor(.system(systemRotor), entries, id: { AnyHashable($0.id) }, label: entryLabel)
    }

    nonisolated public func accessibilityRotor<EntryModel, ID>(_ systemRotor: AccessibilitySystemRotor, entries: [EntryModel], entryID: KeyPath<EntryModel, ID>, entryLabel: KeyPath<EntryModel, String>) -> some View where ID: Hashable {
        rotor(.system(systemRotor), entries, id: { AnyHashable($0[keyPath: entryID]) }, label: entryLabel)
    }

    nonisolated public func accessibilityRotor(_ label: Text, textRanges: [Range<String.Index>]) -> some View {
        rotor(.user(label), ranges: textRanges)
    }

    nonisolated public func accessibilityRotor(_ systemRotor: AccessibilitySystemRotor, textRanges: [Range<String.Index>]) -> some View {
        rotor(.system(systemRotor), ranges: textRanges)
    }

    nonisolated public func accessibilityRotor<Content>(_ labelKey: LocalizedStringKey, @AccessibilityRotorContentBuilder entries: @escaping () -> Content) -> some View where Content: AccessibilityRotorContent {
        accessibilityRotor(Text(labelKey), entries: entries)
    }

    @available(macOS 13.0, *)
    @_disfavoredOverload
    nonisolated public func accessibilityRotor<Content>(_ label: LocalizedStringResource, @AccessibilityRotorContentBuilder entries: @escaping () -> Content) -> some View where Content: AccessibilityRotorContent {
        accessibilityRotor(Text(label), entries: entries)
    }

    @_disfavoredOverload
    nonisolated public func accessibilityRotor<L, Content>(_ label: L, @AccessibilityRotorContentBuilder entries: @escaping () -> Content) -> some View where L: StringProtocol, Content: AccessibilityRotorContent {
        accessibilityRotor(Text(label), entries: entries)
    }

    nonisolated public func accessibilityRotor<EntryModel>(_ rotorLabelKey: LocalizedStringKey, entries: [EntryModel], entryLabel: KeyPath<EntryModel, String>) -> some View where EntryModel: Identifiable {
        accessibilityRotor(Text(rotorLabelKey), entries: entries, entryLabel: entryLabel)
    }

    @available(macOS 13.0, *)
    @_disfavoredOverload
    nonisolated public func accessibilityRotor<EntryModel>(_ rotorLabelResource: LocalizedStringResource, entries: [EntryModel], entryLabel: KeyPath<EntryModel, String>) -> some View where EntryModel: Identifiable {
        accessibilityRotor(Text(rotorLabelResource), entries: entries, entryLabel: entryLabel)
    }

    @_disfavoredOverload
    nonisolated public func accessibilityRotor<L, EntryModel>(_ rotorLabel: L, entries: [EntryModel], entryLabel: KeyPath<EntryModel, String>) -> some View where L: StringProtocol, EntryModel: Identifiable {
        accessibilityRotor(Text(rotorLabel), entries: entries, entryLabel: entryLabel)
    }

    nonisolated public func accessibilityRotor<EntryModel, ID>(_ rotorLabelKey: LocalizedStringKey, entries: [EntryModel], entryID: KeyPath<EntryModel, ID>, entryLabel: KeyPath<EntryModel, String>) -> some View where ID: Hashable {
        accessibilityRotor(Text(rotorLabelKey), entries: entries, entryID: entryID, entryLabel: entryLabel)
    }

    @available(macOS 13.0, *)
    @_disfavoredOverload
    nonisolated public func accessibilityRotor<EntryModel, ID>(_ rotorLabelResource: LocalizedStringResource, entries: [EntryModel], entryID: KeyPath<EntryModel, ID>, entryLabel: KeyPath<EntryModel, String>) -> some View where ID: Hashable {
        accessibilityRotor(Text(rotorLabelResource), entries: entries, entryID: entryID, entryLabel: entryLabel)
    }

    @_disfavoredOverload
    nonisolated public func accessibilityRotor<L, EntryModel, ID>(_ rotorLabel: L, entries: [EntryModel], entryID: KeyPath<EntryModel, ID>, entryLabel: KeyPath<EntryModel, String>) -> some View where L: StringProtocol, ID: Hashable {
        accessibilityRotor(Text(rotorLabel), entries: entries, entryID: entryID, entryLabel: entryLabel)
    }

    nonisolated public func accessibilityRotor(_ labelKey: LocalizedStringKey, textRanges: [Range<String.Index>]) -> some View {
        accessibilityRotor(Text(labelKey), textRanges: textRanges)
    }

    @available(macOS 13.0, *)
    @_disfavoredOverload
    nonisolated public func accessibilityRotor(_ label: LocalizedStringResource, textRanges: [Range<String.Index>]) -> some View {
        accessibilityRotor(Text(label), textRanges: textRanges)
    }

    @_disfavoredOverload
    nonisolated public func accessibilityRotor<L>(_ label: L, textRanges: [Range<String.Index>]) -> some View where L: StringProtocol {
        accessibilityRotor(Text(label), textRanges: textRanges)
    }
}

// MARK: - Stepping through

extension AccessibilityNode {
    /// The element an entry goes to: the one with its id, or the rotor's own.
    private func element(for entry: AccessibilityListRotorEntry) -> AccessibilityNode? {
        switch entry.elementSpecifier {
        case .rotorOwner:
            return self
        case let .namespaced(id, namespace):
            let wanted = _FinchAccessibilityRelation(kind: .rotorEntry, id: id, namespace: namespace)
            return _finchAllElements.first { $0.properties._finchRelations.contains(wanted) }
        case let .implicit(id):
            // Nodes don't know the ids of the views they come from (a ForEach's, id(_:)'s):
            // without an entry view of that id, the one element with the entry's label.
            let elements = _finchAllElements
            if let named = elements.first(where: { $0.properties._finchRelations.contains { $0.kind == .rotorEntry && $0.id == id } }) {
                return named
            }
            guard let label = entry.label?.string else { return nil }
            let labelled = elements.filter { $0.resolvedPlainTextLabel == label }
            return labelled.count == 1 ? labelled[0] : nil
        }
    }

    private func item(for entry: AccessibilityListRotorEntry, at index: Int) -> _FinchRotorItem? {
        entry.prepare()
        viewRendererHost?.render(targetTimestamp: nil)
        guard let target = element(for: entry) else { return nil }
        let item = _FinchRotorItem(targetElement: target)
        item.index = index
        item.customLabel = entry.label?.string
        if case let .stringRange(range) = entry.range, let text = target.resolvedPlainTextLabel, range.upperBound <= text.endIndex {
            item.targetRange = NSRange(range, in: text)
            if item.customLabel == nil { item.customLabel = String(text[range]) }
        }
        return item
    }

    func _finchRotorResult(for info: AccessibilityRotorInfo, going direction: NSAccessibilityCustomRotor.SearchDirection,
                           from current: NSAccessibilityCustomRotor.ItemResult?, filter: String = "") -> NSAccessibilityCustomRotor.ItemResult? {
        // the rotor AppKit holds may be older than the view's entries
        let id = info.designation.uniqueID(in: environment)
        let info = properties.rotorInfo.first { $0.designation.uniqueID(in: environment) == id } ?? info
        let entries = (info._finchEntries?(environment) ?? []).filter {
            filter.isEmpty || $0.label?.string.localizedCaseInsensitiveContains(filter) == true
        }
        let step = direction == .next ? 1 : -1
        // without a place to go from, either way begins at the first entry, as Apple's does
        var index = 0
        if let current {
            guard let at = (current as? _FinchRotorItem)?.index ?? entries.firstIndex(where: { element(for: $0) === current.targetElement })
            else { return nil }
            index = at + step
        }
        while entries.indices.contains(index) {
            if let item = item(for: entries[index], at: index) { return item }
            index += step
        }
        return nil
    }
}

/// An item that knows which of the rotor's entries it is.
private final class _FinchRotorItem: NSAccessibilityCustomRotor.ItemResult {
    var index = 0
}

/// Nodes answer AppKit's accessibility messages; this says so.
extension AccessibilityNode: NSAccessibilityElementProtocol {}
