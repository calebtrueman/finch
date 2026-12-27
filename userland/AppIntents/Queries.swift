// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Entity queries: the comparators a property query offers, the collections options come in,
// and the entities there is one of, that pass through, or that are an enum's cases.

public import CoreSpotlight
public import Foundation
import ObjectiveC

// MARK: - Comparators

public class EntityQueryComparator<Property, PropertyType, InputType, ComparatorMappingType>
where Property: EntityProperty<PropertyType>, PropertyType: _IntentValue, PropertyType: Sendable,
      InputType: _IntentValue {
    let mappingTransform: Any
    let resolvers: (() -> any ResolverSpecification)?

    init(mapping: Any, resolvers: (() -> any ResolverSpecification)? = nil) {
        mappingTransform = mapping
        self.resolvers = resolvers
    }
}

public final class EqualToComparator<Property, PropertyType, ComparatorMappingType>:
    EntityQueryComparator<Property, PropertyType, PropertyType, ComparatorMappingType>
where Property: EntityProperty<PropertyType>, PropertyType: _IntentValue, PropertyType: Sendable, PropertyType: Equatable {
    public init(mappingTransform: @escaping (PropertyType) -> ComparatorMappingType) {
        super.init(mapping: mappingTransform)
    }

    public init<Spec>(@ResolverSpecificationBuilder<PropertyType.UnwrappedType> withResolvers resolvers: @escaping () -> Spec,
                      mappingTransform: @escaping (PropertyType) -> ComparatorMappingType) where Spec: ResolverSpecification {
        super.init(mapping: mappingTransform, resolvers: { resolvers() })
    }
}

public final class NotEqualToComparator<Property, PropertyType, ComparatorMappingType>:
    EntityQueryComparator<Property, PropertyType, PropertyType, ComparatorMappingType>
where Property: EntityProperty<PropertyType>, PropertyType: _IntentValue, PropertyType: Sendable, PropertyType: Equatable {
    public init(mappingTransform: @escaping (PropertyType) -> ComparatorMappingType) {
        super.init(mapping: mappingTransform)
    }

    public init<Spec>(@ResolverSpecificationBuilder<PropertyType.UnwrappedType> withResolvers resolvers: @escaping () -> Spec,
                      mappingTransform: @escaping (PropertyType) -> ComparatorMappingType) where Spec: ResolverSpecification {
        super.init(mapping: mappingTransform, resolvers: { resolvers() })
    }
}

public final class GreaterThanComparator<Property, PropertyType, ComparatorMappingType>:
    EntityQueryComparator<Property, PropertyType, PropertyType.UnwrappedType, ComparatorMappingType>
where Property: EntityProperty<PropertyType>, PropertyType: _IntentValue, PropertyType: Sendable, PropertyType.UnwrappedType: Comparable {
    public init(mappingTransform: @escaping (PropertyType.UnwrappedType) -> ComparatorMappingType) {
        super.init(mapping: mappingTransform)
    }

    public init<Spec>(@ResolverSpecificationBuilder<PropertyType.UnwrappedType> withResolvers resolvers: @escaping () -> Spec,
                      mappingTransform: @escaping (PropertyType.UnwrappedType) -> ComparatorMappingType) where Spec: ResolverSpecification {
        super.init(mapping: mappingTransform, resolvers: { resolvers() })
    }
}

public final class LessThanComparator<Property, PropertyType, ComparatorMappingType>:
    EntityQueryComparator<Property, PropertyType, PropertyType.UnwrappedType, ComparatorMappingType>
where Property: EntityProperty<PropertyType>, PropertyType: _IntentValue, PropertyType: Sendable, PropertyType.UnwrappedType: Comparable {
    public init(mappingTransform: @escaping (PropertyType.UnwrappedType) -> ComparatorMappingType) {
        super.init(mapping: mappingTransform)
    }

    public init<Spec>(@ResolverSpecificationBuilder<PropertyType.UnwrappedType> withResolvers resolvers: @escaping () -> Spec,
                      mappingTransform: @escaping (PropertyType.UnwrappedType) -> ComparatorMappingType) where Spec: ResolverSpecification {
        super.init(mapping: mappingTransform, resolvers: { resolvers() })
    }
}

public final class GreaterThanOrEqualToComparator<Property, PropertyType, ComparatorMappingType>:
    EntityQueryComparator<Property, PropertyType, PropertyType.UnwrappedType, ComparatorMappingType>
where Property: EntityProperty<PropertyType>, PropertyType: _IntentValue, PropertyType: Sendable, PropertyType.UnwrappedType: Comparable {
    public init(mappingTransform: @escaping (PropertyType.UnwrappedType) -> ComparatorMappingType) {
        super.init(mapping: mappingTransform)
    }

    public init<Spec>(@ResolverSpecificationBuilder<PropertyType.UnwrappedType> withResolvers resolvers: @escaping () -> Spec,
                      mappingTransform: @escaping (PropertyType.UnwrappedType) -> ComparatorMappingType) where Spec: ResolverSpecification {
        super.init(mapping: mappingTransform, resolvers: { resolvers() })
    }
}

public final class LessThanOrEqualToComparator<Property, PropertyType, ComparatorMappingType>:
    EntityQueryComparator<Property, PropertyType, PropertyType.UnwrappedType, ComparatorMappingType>
where Property: EntityProperty<PropertyType>, PropertyType: _IntentValue, PropertyType: Sendable, PropertyType.UnwrappedType: Comparable {
    public init(mappingTransform: @escaping (PropertyType.UnwrappedType) -> ComparatorMappingType) {
        super.init(mapping: mappingTransform)
    }

    public init<Spec>(@ResolverSpecificationBuilder<PropertyType.UnwrappedType> withResolvers resolvers: @escaping () -> Spec,
                      mappingTransform: @escaping (PropertyType.UnwrappedType) -> ComparatorMappingType) where Spec: ResolverSpecification {
        super.init(mapping: mappingTransform, resolvers: { resolvers() })
    }
}

public final class IsBetweenComparator<Property, PropertyType, InputType, ComparatorMappingType>:
    EntityQueryComparator<Property, PropertyType, InputType, ComparatorMappingType>
where Property: EntityProperty<PropertyType>, PropertyType: _IntentValue, PropertyType: Sendable, InputType: Comparable, InputType == PropertyType.UnwrappedType {
    public init(mappingTransform: @escaping (InputType, InputType) -> ComparatorMappingType) {
        super.init(mapping: mappingTransform)
    }

    public init<Spec>(@ResolverSpecificationBuilder<InputType> withResolvers resolvers: @escaping () -> Spec,
                      mappingTransform: @escaping (InputType, InputType) -> ComparatorMappingType) where Spec: ResolverSpecification {
        super.init(mapping: mappingTransform, resolvers: { resolvers() })
    }
}

public final class ContainsComparator<Property, PropertyType, InputType, ComparatorMappingType>:
    EntityQueryComparator<Property, PropertyType, InputType, ComparatorMappingType>
where Property: EntityProperty<PropertyType>, PropertyType: _IntentValue, PropertyType: Sendable, InputType: _IntentValue {
    public init(mappingTransform: @escaping (InputType) -> ComparatorMappingType) where PropertyType: _SequenceIntentValue, PropertyType: Sequence, InputType: Equatable, InputType == PropertyType.Element {
        super.init(mapping: mappingTransform)
    }

    public init<Spec>(@ResolverSpecificationBuilder<PropertyType.UnwrappedType> withResolvers resolvers: @escaping () -> Spec,
                      mappingTransform: @escaping (InputType) -> ComparatorMappingType) where PropertyType: _SequenceIntentValue, PropertyType: Sequence, InputType: Equatable, InputType == PropertyType.Element, Spec: ResolverSpecification {
        super.init(mapping: mappingTransform, resolvers: { resolvers() })
    }

    public init(mappingTransform: @escaping (InputType) -> ComparatorMappingType) where PropertyType: ExpressibleByNilLiteral, InputType: Equatable, InputType == PropertyType.UnwrappedType.Element, PropertyType.UnwrappedType: _SequenceIntentValue, PropertyType.UnwrappedType: Sequence {
        super.init(mapping: mappingTransform)
    }

    public init<Spec>(@ResolverSpecificationBuilder<PropertyType.UnwrappedType> withResolvers resolvers: @escaping () -> Spec,
                      mappingTransform: @escaping (InputType) -> ComparatorMappingType) where PropertyType: ExpressibleByNilLiteral, InputType: Equatable, InputType == PropertyType.UnwrappedType.Element, PropertyType.UnwrappedType: _SequenceIntentValue, PropertyType.UnwrappedType: Sequence, Spec: ResolverSpecification {
        super.init(mapping: mappingTransform, resolvers: { resolvers() })
    }

    public init(mappingTransform: @escaping (InputType) -> ComparatorMappingType) where Property: EntityProperty<String>, PropertyType == String, InputType == String {
        super.init(mapping: mappingTransform)
    }

    public init<Spec>(@ResolverSpecificationBuilder<String.UnwrappedType> withResolvers resolvers: @escaping () -> Spec,
                      mappingTransform: @escaping (InputType) -> ComparatorMappingType) where Property: EntityProperty<String>, PropertyType == String, InputType == String, Spec: ResolverSpecification {
        super.init(mapping: mappingTransform, resolvers: { resolvers() })
    }

    public init(mappingTransform: @escaping (InputType) -> ComparatorMappingType) where PropertyType: ExpressibleByNilLiteral, InputType == String, PropertyType.UnwrappedType == String {
        super.init(mapping: mappingTransform)
    }

    public init<Spec>(@ResolverSpecificationBuilder<String> withResolvers resolvers: @escaping () -> Spec,
                      mappingTransform: @escaping (InputType) -> ComparatorMappingType) where PropertyType: ExpressibleByNilLiteral, InputType == String, PropertyType.UnwrappedType == String, Spec: ResolverSpecification {
        super.init(mapping: mappingTransform, resolvers: { resolvers() })
    }

    public init(mappingTransform: @escaping (InputType) -> ComparatorMappingType) where Property: EntityProperty<AttributedString>, PropertyType == AttributedString, InputType == AttributedString {
        super.init(mapping: mappingTransform)
    }

    public init<Spec>(@ResolverSpecificationBuilder<AttributedString.UnwrappedType> withResolvers resolvers: @escaping () -> Spec,
                      mappingTransform: @escaping (InputType) -> ComparatorMappingType) where Property: EntityProperty<AttributedString>, PropertyType == AttributedString, InputType == AttributedString, Spec: ResolverSpecification {
        super.init(mapping: mappingTransform, resolvers: { resolvers() })
    }

    public init(mappingTransform: @escaping (InputType) -> ComparatorMappingType) where PropertyType: ExpressibleByNilLiteral, InputType == AttributedString, PropertyType.UnwrappedType == AttributedString {
        super.init(mapping: mappingTransform)
    }

    public init<Spec>(@ResolverSpecificationBuilder<AttributedString> withResolvers resolvers: @escaping () -> Spec,
                      mappingTransform: @escaping (InputType) -> ComparatorMappingType) where PropertyType: ExpressibleByNilLiteral, InputType == AttributedString, PropertyType.UnwrappedType == AttributedString, Spec: ResolverSpecification {
        super.init(mapping: mappingTransform, resolvers: { resolvers() })
    }
}

public final class HasPrefixComparator<Property, PropertyType, InputType, ComparatorMappingType>:
    EntityQueryComparator<Property, PropertyType, InputType, ComparatorMappingType>
where Property: EntityProperty<PropertyType>, PropertyType: _IntentValue, PropertyType: Sendable, InputType: _IntentValue {
    public init(mappingTransform: @escaping (InputType) -> ComparatorMappingType) where Property: EntityProperty<String>, PropertyType == String, InputType == String {
        super.init(mapping: mappingTransform)
    }

    public init<Spec>(@ResolverSpecificationBuilder<String.UnwrappedType> withResolvers resolvers: @escaping () -> Spec,
                      mappingTransform: @escaping (InputType) -> ComparatorMappingType) where Property: EntityProperty<String>, PropertyType == String, InputType == String, Spec: ResolverSpecification {
        super.init(mapping: mappingTransform, resolvers: { resolvers() })
    }

    public init(mappingTransform: @escaping (InputType) -> ComparatorMappingType) where PropertyType: ExpressibleByNilLiteral, InputType == String, PropertyType.UnwrappedType == String {
        super.init(mapping: mappingTransform)
    }

    public init<Spec>(@ResolverSpecificationBuilder<String> withResolvers resolvers: @escaping () -> Spec,
                      mappingTransform: @escaping (InputType) -> ComparatorMappingType) where PropertyType: ExpressibleByNilLiteral, InputType == String, PropertyType.UnwrappedType == String, Spec: ResolverSpecification {
        super.init(mapping: mappingTransform, resolvers: { resolvers() })
    }
}

public final class HasSuffixComparator<Property, PropertyType, InputType, ComparatorMappingType>:
    EntityQueryComparator<Property, PropertyType, InputType, ComparatorMappingType>
where Property: EntityProperty<PropertyType>, PropertyType: _IntentValue, PropertyType: Sendable, InputType: _IntentValue {
    public init(mappingTransform: @escaping (InputType) -> ComparatorMappingType) where Property: EntityProperty<String>, PropertyType == String, InputType == String {
        super.init(mapping: mappingTransform)
    }

    public init<Spec>(@ResolverSpecificationBuilder<String.UnwrappedType> withResolvers resolvers: @escaping () -> Spec,
                      mappingTransform: @escaping (InputType) -> ComparatorMappingType) where Property: EntityProperty<String>, PropertyType == String, InputType == String, Spec: ResolverSpecification {
        super.init(mapping: mappingTransform, resolvers: { resolvers() })
    }

    public init(mappingTransform: @escaping (InputType) -> ComparatorMappingType) where PropertyType: ExpressibleByNilLiteral, InputType == String, PropertyType.UnwrappedType == String {
        super.init(mapping: mappingTransform)
    }

    public init<Spec>(@ResolverSpecificationBuilder<String> withResolvers resolvers: @escaping () -> Spec,
                      mappingTransform: @escaping (InputType) -> ComparatorMappingType) where PropertyType: ExpressibleByNilLiteral, InputType == String, PropertyType.UnwrappedType == String, Spec: ResolverSpecification {
        super.init(mapping: mappingTransform, resolvers: { resolvers() })
    }
}

// MARK: - Collections of options

public struct IntentItem<Value> where Value: _IntentValue {
    public var value: Value
    public var description: DisplayRepresentation

    public init(_ value: Value, title: LocalizedStringResource, subtitle: LocalizedStringResource? = nil,
                image: DisplayRepresentation.Image? = nil) {
        self.value = value
        description = DisplayRepresentation(title: title, subtitle: subtitle, image: image)
    }

    public init(_ value: Value) {
        self.value = value
        description = (value as? any InstanceDisplayRepresentable)?.displayRepresentation
            ?? DisplayRepresentation(title: "\(String(describing: value))")
    }
}

extension IntentItem: Sendable where Value: Sendable {}

extension IntentItem {
    @resultBuilder
    public enum Builder {
        public static func buildExpression(_ expression: Value) -> IntentItem<Value> { IntentItem(expression) }
        public static func buildExpression<ExpressionValue>(_ expression: IntentItem<ExpressionValue>) -> IntentItem<ExpressionValue>
        where ExpressionValue: _IntentValue { expression }
        public static func buildBlock(_ items: IntentItem<Value>...) -> [IntentItem<Value>] { items }
        public static func buildBlock(_ items: [IntentItem<Value>]) -> [IntentItem<Value>] { items }
        public static func buildArray(_ components: [[IntentItem<Value>]]) -> [IntentItem<Value>] { components.flatMap { $0 } }
        public static func buildBlock() -> [Value] { [] }
    }
}

public struct IntentItemSection<Result> where Result: _IntentValue {
    public var description: DisplayRepresentation?
    public var items: [IntentItem<Result>]

    public init(items: [IntentItem<Result>]) {
        self.items = items
    }

    public init(title: LocalizedStringResource, items: [IntentItem<Result>]) {
        self.init(title, items: items)
    }

    public init(_ title: LocalizedStringResource, items: [IntentItem<Result>]) {
        description = DisplayRepresentation(title: title)
        self.items = items
    }

    public init(_ title: LocalizedStringResource, items: [Result]) {
        self.init(title, items: items.map { IntentItem($0) })
    }

    public init(_ title: LocalizedStringResource? = nil, @IntentItem<Result>.Builder itemsBuilder: () -> [IntentItem<Result>]) {
        description = title.map { DisplayRepresentation(title: $0) }
        items = itemsBuilder()
    }

    public init(_ title: LocalizedStringResource, subtitle: LocalizedStringResource? = nil, image: DisplayRepresentation.Image? = nil,
                @IntentItem<Result>.Builder itemsBuilder: () -> [IntentItem<Result>]) {
        description = DisplayRepresentation(title: title, subtitle: subtitle, image: image)
        items = itemsBuilder()
    }
}

extension IntentItemSection: Sendable where Result: Sendable {}

extension IntentItemSection {
    @resultBuilder
    public enum Builder {
        public static func buildBlock() -> [IntentItemSection<Result>] { [] }
        public static func buildBlock(_ sections: IntentItemSection<Result>...) -> [IntentItemSection<Result>] { sections }
        public static func buildBlock(_ items: IntentItem<Result>...) -> [IntentItemSection<Result>] { [IntentItemSection(items: items)] }
    }
}

public struct IntentItemCollection<Result>: ResultsCollection where Result: _IntentValue {
    public var sections: [IntentItemSection<Result>]
    public var promptLabel: LocalizedStringResource?
    public var usesIndexedCollation: Bool

    public init(promptLabel: LocalizedStringResource? = nil, usesIndexedCollation: Bool = false,
                @IntentItemSection<Result>.Builder sectionsBuilder: () -> [IntentItemSection<Result>]) {
        self.init(promptLabel: promptLabel, usesIndexedCollation: usesIndexedCollation, sections: sectionsBuilder())
    }

    public init(promptLabel: LocalizedStringResource? = nil, usesIndexedCollation: Bool = false, items: [Result])
    where Result: DisplayRepresentable {
        self.init(promptLabel: promptLabel, usesIndexedCollation: usesIndexedCollation,
                  sections: [IntentItemSection(items: items.map { IntentItem($0) })])
    }

    public init(promptLabel: LocalizedStringResource? = nil, usesIndexedCollation: Bool = false, sections: [IntentItemSection<Result>]) {
        self.promptLabel = promptLabel
        self.usesIndexedCollation = usesIndexedCollation
        self.sections = sections
    }

    public var items: [Result.ValueType] {
        sections.flatMap(\.items).compactMap { $0.value as? Result.ValueType }
    }

    public static var empty: IntentItemCollection<Result> { IntentItemCollection(sections: []) }
}

extension IntentItemCollection: Sendable where Result: Sendable {}

extension DynamicOptionsProvider {
    public typealias ItemCollection = IntentItemCollection
    public typealias ItemSection<R> = IntentItemSection<R> where R == Result.Result
    public typealias Item<R> = IntentItem<R> where R == Result.Result
}

/// Values for what was found by other means than an entity's identifier (what a picture shows).
public protocol IntentValueQuery: PersistentlyIdentifiable, _SupportsAppDependencies, Sendable {
    associatedtype Input: _IntentValue
    associatedtype ResultValue = Result.Result.ValueType where ResultValue == Result.Result
    associatedtype Result: ResultsCollection = [ResultValue]
    init()
    func values(for input: Input) async throws -> Result
}

// MARK: - Entities without a store

extension AppEntity {
    public typealias Property = EntityProperty
}

extension AppEntity where Self: AppEnum {
    public static var defaultResolverSpecification: some ResolverSpecification { ResolverList<Self>([]) }
}

/// An enum that is an entity: each case is found by its raw value.
@available(macOS 13.0, iOS 16.0, watchOS 9.0, tvOS 16.0, *)
extension AppEntity where Self: RawRepresentable, ID == RawValue {
    public static var defaultQuery: _RawRepresentableStringQuery<Self> { _RawRepresentableStringQuery() }
    public var id: ID { rawValue }
}

public struct _RawRepresentableStringQuery<Entity>: EntityStringQuery
where Entity: AppEntity, Entity: RawRepresentable, Entity.ID == Entity.RawValue {
    public init() {}

    public func entities(for identifiers: [Entity.ID]) async throws -> [Entity] {
        identifiers.compactMap { Entity(rawValue: $0) }
    }

    public func entities(matching string: String) async throws -> [Entity] {
        Entity.ID.entityIdentifier(for: string).flatMap { Entity(rawValue: $0) }.map { [$0] } ?? []
    }
}

extension _RawRepresentableStringQuery where Entity: CaseIterable {
    public func suggestedEntities() async throws -> [Entity] { Array(Entity.allCases) }

    public func entities(matching string: String) async throws -> [Entity] {
        guard !string.isEmpty else { return [] }
        if let exact = Entity.ID.entityIdentifier(for: string).flatMap({ Entity(rawValue: $0) }) { return [exact] }
        return Entity.allCases.filter {
            String(localized: $0.displayRepresentation.title).localizedCaseInsensitiveContains(string)
        }
    }
}

/// An entity that passes from one action to the next and isn't kept: there is no finding it.
@available(macOS 13.0, iOS 16.0, watchOS 9.0, tvOS 16.0, *)
public protocol TransientAppEntity: AppEntity {
    init()
}

extension TransientAppEntity {
    public var id: UUID { UUID() }
    public static var defaultQuery: _TransientAppEntityQuery<Self> { _TransientAppEntityQuery() }
}

public struct _TransientAppEntityQuery<Entity>: EntityQuery where Entity: TransientAppEntity {
    public init() {}
    public func entities(for identifiers: [Entity.ID]) async throws -> [Entity] { [] }
}

/// An entity there is one of, such as an app's settings.
@available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
public protocol UniqueAppEntity: AppEntity where DefaultQuery: UniqueAppEntityQuery {}

extension UniqueAppEntity {
    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: Self.typeDisplayRepresentation.name)
    }
}

extension UniqueAppEntity where ID == String {
    public var id: String { "\(Self.persistentIdentifier):unique" }
}

@available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
public protocol UniqueAppEntityQuery: EnumerableEntityQuery where Entity: UniqueAppEntity {
    associatedtype Unique where Entity == Unique
    func uniqueEntity() async throws -> Unique
}

extension UniqueAppEntityQuery {
    /// Whatever it was identified by, there is only this one.
    public func entities(for identifiers: [Unique.ID]) async throws -> [Unique] { [try await uniqueEntity()] }
    public func suggestedEntities() async throws -> [Unique] { [try await uniqueEntity()] }
    public func allEntities() async throws -> [Unique] { [try await uniqueEntity()] }
}

@available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
public struct UniqueAppEntityProvider<Entity>: UniqueAppEntityQuery where Entity: UniqueAppEntity {
    public typealias Unique = Entity
    private let provider: (@Sendable () async throws -> Entity)?

    public init() { provider = nil }
    public init(_ provider: @escaping @Sendable () async throws -> Entity) { self.provider = provider }

    public func uniqueEntity() async throws -> Entity {
        guard let provider else { throw AppIntentError.Unrecoverable.entityNotFound }
        return try await provider()
    }
}

// MARK: - Entities and what shows them

public protocol AppEntityAnnotatable {
    var appEntityIdentifier: EntityIdentifier? { get set }
}

private nonisolated(unsafe) var entityKey: UInt8 = 0

/// An entity a searchable item or activity stands for.
private final class AssociatedEntity {
    let identifier: EntityIdentifier
    let priority: Int
    init(_ identifier: EntityIdentifier, priority: Int = 0) {
        self.identifier = identifier
        self.priority = priority
    }
}

private func associate(_ entity: AssociatedEntity?, with object: AnyObject) {
    objc_setAssociatedObject(object, &entityKey, entity, .OBJC_ASSOCIATION_RETAIN)
}

extension NSUserActivity: AppEntityAnnotatable {
    public var appEntityIdentifier: EntityIdentifier? {
        get { (objc_getAssociatedObject(self, &entityKey) as? AssociatedEntity)?.identifier }
        set { associate(newValue.map { AssociatedEntity($0) }, with: self) }
    }
}

extension NSUserActivity {
    /// The configuration of the widget that opened the app; nil for any other activity.
    public func widgetConfigurationIntent<Intent>(of intentType: Intent.Type = Intent.self) -> Intent?
    where Intent: WidgetConfigurationIntent { nil }
}

extension CSSearchableItem {
    public convenience init(appEntity: some IndexedEntity) { self.init(appEntity: appEntity, priority: 0) }

    public convenience init<Entity>(appEntity: Entity, priority: Int) where Entity: IndexedEntity {
        self.init(uniqueIdentifier: Self.identifier(of: Entity.self, appEntity.id),
                  domainIdentifier: Entity.persistentIdentifier, attributeSet: appEntity.attributeSet)
        associateAppEntity(appEntity, priority: priority)
    }

    public func associateAppEntity(_ appEntity: some IndexedEntity, priority: Int = 0) {
        associate(AssociatedEntity(EntityIdentifier(for: appEntity), priority: priority), with: self)
    }

    fileprivate static func identifier<Entity: AppEntity>(of type: Entity.Type, _ id: Entity.ID) -> String {
        "\(type.persistentIdentifier)/\(id.entityIdentifierString)"
    }
}

extension CSSearchableItemAttributeSet {
    public func associateAppEntity<Entity>(_ appEntity: Entity, priority: Int = 0) where Entity: IndexedEntity {
        associate(AssociatedEntity(EntityIdentifier(for: appEntity), priority: priority), with: self)
    }
}

extension CSSearchableIndex {
    /// Indexes the entities that don't hide, each under its type and identifier.
    public func indexAppEntities(_ appEntities: [some IndexedEntity], priority: Int = 0) async throws {
        try await indexSearchableItems(appEntities.filter { !$0.hideInSpotlight }.map { CSSearchableItem(appEntity: $0, priority: priority) })
    }

    public func deleteAppEntities<Entity>(identifiedBy identifiers: [Entity.ID], ofType type: Entity.Type) async throws
    where Entity: IndexedEntity {
        try await deleteSearchableItems(withIdentifiers: identifiers.map { CSSearchableItem.identifier(of: type, $0) })
    }

    public func deleteAppEntities<Entity>(ofType entityType: Entity.Type) async throws where Entity: IndexedEntity {
        try await deleteSearchableItems(withDomainIdentifiers: [entityType.persistentIdentifier])
    }
}
