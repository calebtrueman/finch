// SPDX-License-Identifier: MIT OR Apache-2.0
//
// SwiftData's schema: the entities of the models' types with their attributes and relationships,
// as the @Model macro describes them. A property's type says how it is kept: numbers, strings,
// dates and such as they are; arrays and sets of those through a transformer; structures and enums
// that are Codable as composites, with an attribute for each of their stored properties or cases;
// and anything else that is Codable as JSON.

import CoreData
import Foundation

public protocol SchemaProperty: Decodable, Encodable, Hashable {
    var name: String { get set }
    var originalName: String { get set }
    var valueType: any Any.Type { get set }
    var isAttribute: Bool { get }
    var isRelationship: Bool { get }
    var isTransient: Bool { get }
    var isOptional: Bool { get }
    var isUnique: Bool { get }
}

extension SchemaProperty {
    public var isAttribute: Bool { false }
    public var isRelationship: Bool { false }
    public var isTransient: Bool { false }
    public var isOptional: Bool { valueType is any _OptionalValue.Type }
}

// MARK: - Types

protocol _OptionalValue {
    static var wrapped: any Any.Type { get }
    static var none: Self { get }
}

extension Optional: _OptionalValue {
    static var wrapped: any Any.Type { Wrapped.self }
}

protocol _ListValue {
    static var element: any Any.Type { get }
}

extension Array: _ListValue { static var element: any Any.Type { Element.self } }
extension Set: _ListValue { static var element: any Any.Type { Element.self } }

func _unwrapped(_ type: any Any.Type) -> any Any.Type {
    (type as? any _OptionalValue.Type)?.wrapped ?? type
}

/// The type of the related model, if a property of the type is a relationship.
func _relatedModel(_ type: any Any.Type) -> (model: any PersistentModel.Type, isMany: Bool)? {
    let type = _unwrapped(type)
    if let model = type as? any PersistentModel.Type { return (model, false) }
    if let list = type as? any _ListValue.Type, let model = list.element as? any PersistentModel.Type { return (model, true) }
    return nil
}

/// The type of attribute that keeps values of a type as they are.
func _attributeType(_ type: any Any.Type) -> NSAttributeType? {
    switch _unwrapped(type) {
    case is Int8.Type, is UInt8.Type, is Int16.Type, is UInt16.Type: .integer16AttributeType
    case is Int32.Type, is UInt32.Type: .integer32AttributeType
    case is Int.Type, is Int64.Type, is UInt.Type, is UInt64.Type: .integer64AttributeType
    case is Bool.Type: .booleanAttributeType
    case is Double.Type: .doubleAttributeType
    case is Float.Type: .floatAttributeType
    case is Decimal.Type: .decimalAttributeType
    case is String.Type: .stringAttributeType
    case is Date.Type: .dateAttributeType
    case is Data.Type: .binaryDataAttributeType
    case is UUID.Type: .UUIDAttributeType
    case is URL.Type: .URIAttributeType
    default: nil
    }
}

private let secureTransformer = NSValueTransformerName.secureUnarchiveFromDataTransformerName.rawValue

/// A structure's stored properties, or an enum's cases with the types of their values, from what the
/// compiler says of the type.
private func fields(of type: any Any.Type) -> [(name: String, type: (any Any.Type)?)]? {
    let metadata = unsafeBitCast(type, to: UnsafeRawPointer.self)
    guard [0x200, 0x201].contains(metadata.load(as: UInt.self)) else { return nil }
    // (the pointer is signed; the address is its lower bits)
    guard let descriptor = UnsafeRawPointer(bitPattern: metadata.load(fromByteOffset: 8, as: UInt.self) & 0x7FFF_FFFF_FFFF) else { return nil }
    func target(_ place: UnsafeRawPointer) -> UnsafeRawPointer? {
        let offset = place.load(as: Int32.self)
        return offset == 0 ? nil : place + Int(offset)
    }
    guard let fields = target(descriptor + 16) else { return nil }
    let size = Int(fields.load(fromByteOffset: 10, as: UInt16.self)), count = Int(fields.load(fromByteOffset: 12, as: UInt32.self))
    return (0..<count).compactMap { index in
        let record = fields + 16 + index * size
        guard let name = target(record + 8) else { return nil }
        var type: (any Any.Type)?
        if let mangled = target(record + 4)?.assumingMemoryBound(to: UInt8.self) {
            var length = 0
            while mangled[length] != 0 { // a reference in the name is a byte and a number of four or eight more
                length += (1...0x17).contains(mangled[length]) ? 5 : (0x18...0x1F).contains(mangled[length]) ? 9 : 1
            }
            type = _getTypeByMangledNameInContext(mangled, UInt(length), genericContext: descriptor, genericArguments: metadata + 16)
        }
        return (String(cString: name.assumingMemoryBound(to: CChar.self)), type)
    }
}

private typealias AnyType = any Any.Type

/// The types of a tuple's elements with their labels.
private func elements(of type: any Any.Type) -> [(name: String, type: any Any.Type)]? {
    let metadata = unsafeBitCast(type, to: UnsafeRawPointer.self)
    guard metadata.load(as: UInt.self) == 0x301 else { return nil }
    let labels = metadata.load(fromByteOffset: 16, as: UnsafePointer<CChar>?.self).map { String(cString: $0).split(separator: " ", omittingEmptySubsequences: false) } ?? []
    return (0..<metadata.load(fromByteOffset: 8, as: Int.self)).map { index in
        (index < labels.count && !labels[index].isEmpty ? String(labels[index]) : "_\(index)", metadata.load(fromByteOffset: 24 + index * 16, as: AnyType.self))
    }
}

private func rawType<T: RawRepresentable>(_ type: T.Type) -> any Any.Type { T.RawValue.self }

extension Schema.Attribute {
    /// The attribute for a property of a type.
    static func make(name: String, type: any Any.Type, defaultValue: Any? = nil, like described: Schema.Attribute? = nil) -> Schema.Attribute {
        var options = described?.options ?? []
        let original = described?.originalName ?? "", modifier = described?.hashModifier
        func plain() -> Schema.Attribute {
            Schema.Attribute(name: name, originalName: original, options: options, valueType: type, defaultValue: defaultValue, hashModifier: modifier)
        }
        if _attributeType(type) != nil || options.contains(where: \._isTransformable) { return plain() }
        let base = _unwrapped(type)
        if let list = base as? any _ListValue.Type {
            if _attributeType(list.element) != nil, !(list.element is any _OptionalValue.Type) { options.append(.transformable(by: secureTransformer)) }
            return plain()
        }
        guard base is any Codable.Type, let parts = parts(of: base, name: name), !parts.isEmpty else { return plain() }
        let composite = Schema.CompositeAttribute(name: name, originalName: original, options: options, valueType: type, defaultValue: defaultValue, hashModifier: modifier)
        composite.properties = parts
        return composite
    }

    private static func parts(of type: any Any.Type, name: String) -> [Schema.Attribute]? {
        if let raw = type as? any RawRepresentable.Type {
            let part = make(name: name, type: rawType(raw))
            part.isOptional = true // (it may be none of the type's values)
            return [part]
        }
        // (a dictionary, or a type whose insides aren't its own to tell, is kept whole)
        guard !String(reflecting: type).hasPrefix("Swift."), let fields = fields(of: type) else { return nil }
        guard _isEnum(type) else {
            return fields.allSatisfy { $0.type is any Codable.Type } ? fields.map { make(name: $0.name, type: $0.type!) } : nil
        }
        // (a value has one of them only)
        func optional(_ part: Schema.Attribute) -> Schema.Attribute { part.isOptional = true; return part }
        return fields.map { each in
            guard let payload = each.type else { return optional(Schema.Attribute(name: each.name, valueType: String.self)) }
            let composite = Schema.CompositeAttribute(name: each.name, valueType: payload)
            composite.properties = (elements(of: payload)?.map { make(name: $0.name, type: $0.type) } ?? [make(name: "_0", type: payload)]).map(optional)
            return optional(composite)
        }
    }

    /// Whether values are kept as JSON.
    var isJSON: Bool { !(self is Schema.CompositeAttribute) && !isTransformable && _attributeType(valueType) == nil }
}

// MARK: - The schema

public final class Schema: Codable, Hashable {
    public static let schemaEncodingVersion = Version(1, 0, 0)

    public let encodingVersion: Version
    public let version: Version
    public let entities: [Entity]
    public let entitiesByName: [String: Entity]

    /// The models' types by their entities' names, where the schema was made from them.
    let types: [String: any PersistentModel.Type]

    private static func index(_ entities: [Entity]) -> ([Entity], [String: Entity]) {
        (entities.sorted { $0.name < $1.name }, Dictionary(entities.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a }))
    }

    public init() { (version, encodingVersion, types, entities, entitiesByName) = (Version(1, 0, 0), Schema.schemaEncodingVersion, [:], [], [:]) }

    public init(_ entities: Entity..., version: Version = Version(1, 0, 0)) {
        (self.version, encodingVersion, types) = (version, Schema.schemaEncodingVersion, [:])
        (self.entities, entitiesByName) = Self.index(entities)
    }

    public convenience init(_ types: any PersistentModel.Type..., version: Version = Version(1, 0, 0)) {
        self.init(types, version: version)
    }

    public init(_ types: [any PersistentModel.Type], version: Version = Version(1, 0, 0)) {
        let found = _ModelTypes.entities(for: types)
        (self.version, encodingVersion, self.types) = (version, Schema.schemaEncodingVersion, found.types)
        (entities, entitiesByName) = Self.index(found.entities)
    }

    func type(named name: String) -> (any PersistentModel.Type)? { types[name] ?? _ModelTypes.type(named: name) }

    public convenience init(versionedSchema: any VersionedSchema.Type) {
        self.init(versionedSchema.models, version: versionedSchema.versionIdentifier)
    }

    private enum CodingKeys: CodingKey { case encodingVersion, entities, version }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Version.self, forKey: .version)
        encodingVersion = try container.decode(Version.self, forKey: .encodingVersion)
        types = [:]
        (entities, entitiesByName) = Self.index(try container.decode([Entity].self, forKey: .entities))
        _ModelTypes.link(entities)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(encodingVersion, forKey: .encodingVersion)
        try container.encode(entities, forKey: .entities)
        try container.encode(version, forKey: .version)
    }

    public static func == (lhs: Schema, rhs: Schema) -> Bool { lhs.version == rhs.version && lhs.entities == rhs.entities }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(version)
        hasher.combine(entities)
    }

    public func save(to toURL: URL) throws { try JSONEncoder().encode(self).write(to: toURL) }

    public static func load(from fromURL: URL) throws -> Schema { try JSONDecoder().decode(Schema.self, from: Data(contentsOf: fromURL)) }

    public func entity<T>(for type: T.Type) -> Entity? where T: PersistentModel { entitiesByName[Schema.entityName(for: type)] }

    public static func entityName<T>(for type: T.Type) -> String where T: PersistentModel { _entityName(type) }

    public struct Version: Codable, Comparable, CustomStringConvertible, Hashable, Sendable {
        public let major: Int
        public let minor: Int
        public let patch: Int

        public init(_ major: Int, _ minor: Int, _ patch: Int) { (self.major, self.minor, self.patch) = (major, minor, patch) }

        @inlinable public static func == (lhs: Version, rhs: Version) -> Bool { !(lhs < rhs) && !(lhs > rhs) }
        public static func < (lhs: Version, rhs: Version) -> Bool { (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch) }
        public var description: String { "\(major).\(minor).\(patch)" }
    }

    /// A model's property as the @Model macro describes it.
    public struct PropertyMetadata {
        let name: String
        let keypath: AnyKeyPath
        let defaultValue: Any?
        let metadata: (any SchemaProperty)?

        public init(name: String, keypath: AnyKeyPath, defaultValue: Any? = nil, metadata: (any SchemaProperty)? = nil) {
            (self.name, self.keypath, self.defaultValue, self.metadata) = (name, keypath, defaultValue, metadata)
        }
    }
}

extension Schema: CustomDebugStringConvertible {
    public var debugDescription: String {
        """
        Schema
        version: \(version)
        schemaEncodingVersion: \(Schema.schemaEncodingVersion)
        encodingVersion: \(encodingVersion)
        entities:
        \(entities.map { " " + $0.debugDescription }.joined(separator: "\n"))
        """
    }
}

extension Schema: @unchecked Sendable {}

func _entityName(_ type: any PersistentModel.Type) -> String {
    let name = String(describing: type)
    return name.lastIndex(of: ".").map { String(name[name.index(after: $0)...]) } ?? name
}

/// A lock around what is shared by contexts of several threads.
final class _Guarded<Value>: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func callAsFunction<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }
}

/// The models' types, by the names of their entities, and their properties' names by key path.
enum _ModelTypes {
    private static let types = _Guarded([String: any PersistentModel.Type]())
    private static let names = _Guarded([AnyKeyPath: String]())
    private static let known = _Guarded([ObjectIdentifier: [Schema.PropertyMetadata]]())

    static func type(named name: String) -> (any PersistentModel.Type)? { types { $0[name] } }

    static func superclass(of type: any PersistentModel.Type) -> (any PersistentModel.Type)? {
        (type as? AnyClass).flatMap(class_getSuperclass) as? any PersistentModel.Type
    }

    /// The properties of a type itself, without its superclass's.
    static func properties(of type: any PersistentModel.Type) -> [Schema.PropertyMetadata] {
        if let found = known({ $0[ObjectIdentifier(type)] }) { return found }
        let properties = type.schemaMetadata.filter { !($0.name.isEmpty) }
        known { $0[ObjectIdentifier(type)] = properties }
        names { names in for property in properties { names[property.keypath] = property.name } }
        types { $0[_entityName(type)] = $0[_entityName(type)] ?? type }
        return properties
    }

    /// The name of the property at a key path of a model's type.
    static func name(of path: AnyKeyPath, in type: any PersistentModel.Type) -> String? {
        if let name = names({ $0[path] }) { return name }
        var each: (any PersistentModel.Type)? = type
        while let type = each {
            _ = properties(of: type)
            each = superclass(of: type)
        }
        if let name = names({ $0[path] }) { return name }
        // a property of a superclass that is asked for of the class: its path says its name
        guard let text = "\(path)".split(separator: ".", maxSplits: 1).last.map(String.init) else { return nil }
        guard _TypeSchema.of(type).names.contains(text) else { return nil }
        names { $0[path] = text }
        return text
    }

    /// The key path of a property of a type or its superclasses.
    static func path(of name: String, in type: any PersistentModel.Type) -> AnyKeyPath? { properties(of: type).first { $0.name == name }?.keypath }

    /// The entities of types, and of the types their relationships lead to and that they inherit from.
    static func entities(for types: [any PersistentModel.Type]) -> (entities: [Schema.Entity], types: [String: any PersistentModel.Type]) {
        var entities: [String: Schema.Entity] = [:], order: [any PersistentModel.Type] = []
        func visit(_ type: any PersistentModel.Type) {
            let name = _entityName(type)
            guard entities[name] == nil else { return }
            self.types { $0[name] = type }
            let entity = Schema.Entity(name)
            entities[name] = entity
            order.append(type)
            if let parent = superclass(of: type) {
                visit(parent)
                entity.superentityName = _entityName(parent)
            }
            for property in properties(of: type) { if let related = _relatedModel(Swift.type(of: property.keypath).valueType) { visit(related.model) } }
        }
        types.forEach(visit)
        for type in order {
            let entity = entities[_entityName(type)]!
            for property in properties(of: type) { entity.add(property) }
        }
        // what a class inherits is among its entity's properties too, after its own
        for entity in entities.values {
            var parent = entity.superentityName.flatMap { entities[$0] }
            parent?.subentities.insert(entity)
            while let each = parent {
                for property in each.ownProperties { entity.inherit(property) }
                parent = each.superentityName.flatMap { entities[$0] }
            }
            entity.superentityLink = { [weak parent = entity.superentityName.flatMap { entities[$0] }] in parent }
        }
        for entity in entities.values {
            for relationship in entity.relationships { relationship.findInverse(from: entity, in: entities) }
        }
        return (Array(entities.values), Dictionary(uniqueKeysWithValues: order.map { (_entityName($0), $0) }))
    }

    /// Joins entities that were decoded to their superentities, and tells their relationships' types.
    static func link(_ entities: [Schema.Entity]) {
        let byName = Dictionary(entities.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        for entity in entities {
            for sub in entity.subentities {
                byName[sub.name]?.superentityName = entity.name
                byName[sub.name]?.superentityLink = { [weak entity] in entity }
            }
        }
    }
}

// MARK: - Entities

extension Schema {
    public final class Entity: Codable, Hashable, CustomDebugStringConvertible, @unchecked Sendable {
        public var name: String
        public var subentities: Set<Entity> = []
        public var superentityName: String?
        public var attributes: Set<Attribute> = []
        public var relationships: Set<Relationship> = []
        public var attributesByName: [String: Attribute] = [:]
        public var relationshipsByName: [String: Relationship] = [:]
        public var storedPropertiesByName: [String: any SchemaProperty] = [:]
        public var inheritedPropertiesByName: [String: any SchemaProperty] = [:]
        public var uniquenessConstraints: [[String]] = []
        public var indices: [[String]] = []

        /// The names of the entity's own and inherited properties, in the order they are declared.
        private var ownNames: [String] = []
        private var inheritedNames: [String] = []
        var superentityLink: () -> Entity? = { nil }

        public var superentity: Entity? {
            get { superentityLink() }
            set {
                superentityName = newValue?.name
                superentityLink = { [weak newValue] in newValue }
            }
        }

        public var storedProperties: [any SchemaProperty] {
            get { (ownNames + inheritedNames).compactMap { storedPropertiesByName[$0] } }
            set {
                (ownNames, attributes, relationships) = ([], [], [])
                (attributesByName, relationshipsByName, storedPropertiesByName) = ([:], [:], [:])
                for property in newValue where !inheritedNames.contains(property.name) { store(property) }
                for property in newValue where inheritedNames.contains(property.name) { keep(property) }
            }
        }

        public var inheritedProperties: [any SchemaProperty] {
            get { inheritedNames.compactMap { inheritedPropertiesByName[$0] } }
            set {
                (inheritedNames, inheritedPropertiesByName) = ([], [:])
                for property in newValue { inherit(property) }
            }
        }

        public var properties: [any SchemaProperty] { storedProperties }
        var ownProperties: [any SchemaProperty] { ownNames.compactMap { storedPropertiesByName[$0] } }

        public init(_ name: String) { self.name = name }

        public init(_ name: String, subentities: Entity..., properties: any SchemaProperty...) {
            self.name = name
            self.subentities = Set(subentities)
            for entity in subentities {
                entity.superentityName = name
                entity.superentityLink = { [weak self] in self }
            }
            for property in properties { store(property) }
        }

        public init(_ name: String, properties: any SchemaProperty...) {
            self.name = name
            for property in properties { store(property) }
        }

        private func store(_ property: any SchemaProperty, isInherited: Bool = false) {
            guard storedPropertiesByName[property.name] == nil else { return }
            storedPropertiesByName[property.name] = property
            if isInherited {
                inheritedNames.append(property.name)
                inheritedPropertiesByName[property.name] = property
            } else {
                ownNames.append(property.name)
            }
            keep(property)
            if property.isUnique { uniquenessConstraints.append([property.name]) }
        }

        private func keep(_ property: any SchemaProperty) {
            storedPropertiesByName[property.name] = property
            if let attribute = property as? Attribute {
                attributes.insert(attribute)
                attributesByName[property.name] = attribute
            } else if let relationship = property as? Relationship {
                relationships.insert(relationship)
                relationshipsByName[property.name] = relationship
            }
        }

        func inherit(_ property: any SchemaProperty) { store(property, isInherited: true) }

        /// Adds a property the macro describes; an index or a constraint is told by its own metadata.
        func add(_ property: PropertyMetadata) {
            if let named = property.metadata as? any _NamedPaths {
                if named.isConstraint { uniquenessConstraints += named.names } else { indices += named.names }
                return
            }
            let type = Swift.type(of: property.keypath).valueType
            if let related = _relatedModel(type) {
                let described = property.metadata as? Relationship
                let relationship = Relationship(deleteRule: described?.deleteRule ?? .nullify, minimumModelCount: described?.minimumModelCount,
                                                maximumModelCount: described?.maximumModelCount, originalName: described?.originalName,
                                                inverse: described?.inverseKeyPath, hashModifier: described?.hashModifier)
                relationship.options = described?.options ?? []
                relationship.name = property.name
                if described == nil { relationship.originalName = property.name }
                relationship.valueType = type
                relationship.keypath = property.keypath
                relationship.destination = _entityName(related.model)
                if related.isMany, relationship.isUnique {
                    fatalError("A toMany Relationship ([PersistentModel]) cannot be marked Unique - \(property.name)")
                }
                store(relationship)
            } else {
                store(Attribute.make(name: property.name, type: type, defaultValue: property.defaultValue, like: property.metadata as? Attribute))
            }
        }

        private enum CodingKeys: CodingKey { case attributes, name, relationships, storedAttributes, storedRelationships, subentities, superentityName }

        /// An attribute as it is, or with its parts.
        private struct AnyAttribute: Codable {
            var attribute: Attribute
            private enum CodingKeys: CodingKey { case properties }
            init(_ attribute: Attribute) { self.attribute = attribute }
            init(from decoder: any Decoder) throws {
                let isComposite = try decoder.container(keyedBy: CodingKeys.self).contains(.properties)
                attribute = isComposite ? try CompositeAttribute(from: decoder) : try Attribute(from: decoder)
            }
            func encode(to encoder: any Encoder) throws { try attribute.encode(to: encoder) }
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            superentityName = try container.decodeIfPresent(String.self, forKey: .superentityName)
            subentities = Set(try container.decode([Entity].self, forKey: .subentities))
            for each in try container.decode([AnyAttribute].self, forKey: .storedAttributes) { store(each.attribute) }
            for each in try container.decode([Relationship].self, forKey: .storedRelationships) { store(each) }
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            let attributes = storedProperties.compactMap { $0 as? Attribute }.map(AnyAttribute.init), relationships = storedProperties.compactMap { $0 as? Relationship }
            try container.encode(attributes, forKey: .attributes)
            try container.encode(name, forKey: .name)
            try container.encode(relationships, forKey: .relationships)
            try container.encode(attributes, forKey: .storedAttributes)
            try container.encode(relationships, forKey: .storedRelationships)
            try container.encode(subentities.sorted { $0.name < $1.name }, forKey: .subentities)
            try container.encodeIfPresent(superentityName, forKey: .superentityName)
        }

        public static func == (lhs: Entity, rhs: Entity) -> Bool {
            lhs === rhs || lhs.name == rhs.name && lhs.attributes == rhs.attributes && lhs.relationships == rhs.relationships && lhs.subentities == rhs.subentities
        }

        // (only the name: what else an entity has is added after it is in a set)
        public func hash(into hasher: inout Hasher) { hasher.combine(name) }

        public var debugDescription: String {
            var lines = ["Entity - name: \(name)", "  superentity: \(superentityName ?? "")", "  subentities:"]
            lines += subentities.sorted { $0.name < $1.name }.map { "    " + $0.debugDescription }
            lines.append("  storedProperties:")
            lines += storedProperties.map { "    " + _described($0) }
            lines.append("  inheritedProperties:")
            lines += inheritedProperties.map { "    " + _described($0) }
            lines.append("  uniquenessConstraints:")
            lines += uniquenessConstraints.map { "    \($0)" }
            lines.append("  indices:")
            lines += indices.map { "    \($0)" }
            return lines.joined(separator: "\n")
        }
    }
}

func _described(_ value: Any) -> String { (value as? any CustomDebugStringConvertible)?.debugDescription ?? "\(value)" }

/// A type as its mangled name, and back.
struct _TypeName {
    static func encode(_ type: any Any.Type) -> String { _mangledTypeName(type) ?? "" }
    static func decode(_ name: String) -> any Any.Type { _typeByName(name) ?? Any.self }
}

// MARK: - Attributes

extension Schema {
    public class Attribute: SchemaProperty, CustomDebugStringConvertible, @unchecked Sendable {
        public var name: String
        public var originalName: String
        public var options: [Option]
        public var valueType: any Any.Type
        public var defaultValue: Any?
        public var isOptional: Bool
        public var hashModifier: String?

        public struct Option: Codable, Hashable, CustomDebugStringConvertible, Sendable {
            var _allowsCloudEncryption = false
            var _isTransformable = false
            var _isUnique = false
            var _spotlight = false
            var _storeExternally = false
            var _tombstone = false
            var _tranformableName: String?
            var _ephemeral = false

            private enum CodingKeys: CodingKey {
                case _allowsCloudEncryption, _isTransformable, _isUnique, _spotlight, _storeExternally, _tombstone, _tranformableName
            }

            init(_ change: (inout Option) -> Void) { change(&self) }

            public init(from decoder: any Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                _allowsCloudEncryption = try container.decode(Bool.self, forKey: ._allowsCloudEncryption)
                _isTransformable = try container.decode(Bool.self, forKey: ._isTransformable)
                _isUnique = try container.decode(Bool.self, forKey: ._isUnique)
                _spotlight = try container.decode(Bool.self, forKey: ._spotlight)
                _storeExternally = try container.decode(Bool.self, forKey: ._storeExternally)
                _tombstone = try container.decode(Bool.self, forKey: ._tombstone)
                _tranformableName = try container.decode(String?.self, forKey: ._tranformableName)
                // (nothing says so in what is encoded, but nothing else is left)
                _ephemeral = !(_allowsCloudEncryption || _isTransformable || _isUnique || _spotlight || _storeExternally || _tombstone)
            }

            public func encode(to encoder: any Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(_allowsCloudEncryption, forKey: ._allowsCloudEncryption)
                try container.encode(_isTransformable, forKey: ._isTransformable)
                try container.encode(_isUnique, forKey: ._isUnique)
                try container.encode(_spotlight, forKey: ._spotlight)
                try container.encode(_storeExternally, forKey: ._storeExternally)
                try container.encode(_tombstone, forKey: ._tombstone)
                try container.encode(_tranformableName, forKey: ._tranformableName)
            }

            public static var unique: Option { Option { $0._isUnique = true } }
            public static func transformable(by transformerType: ValueTransformer.Type) -> Option { transformable(by: NSStringFromClass(transformerType)) }
            public static func transformable(by transformerName: String) -> Option {
                Option { ($0._isTransformable, $0._tranformableName) = (true, transformerName) }
            }
            public static var externalStorage: Option { Option { $0._storeExternally = true } }
            public static var allowsCloudEncryption: Option { Option { $0._allowsCloudEncryption = true } }
            public static var preserveValueOnDeletion: Option { Option { $0._tombstone = true } }
            public static var ephemeral: Option { Option { $0._ephemeral = true } }
            public static var spotlight: Option { Option { $0._spotlight = true } }

            public var debugDescription: String {
                if _isUnique { return "unique" }
                if _isTransformable { return "transformable with \(String(describing: _tranformableName))" }
                if _storeExternally { return "externalStorage" }
                if _allowsCloudEncryption { return "allowsCloudEncryption" }
                if _tombstone { return "preserveValueOnDeletion" }
                return _spotlight ? "spotlight" : "ephemeral"
            }
        }

        public init(_ options: Option..., originalName: String? = nil, hashModifier: String? = nil) {
            (name, self.originalName, self.options, valueType) = ("", originalName ?? "", options, Any.self)
            (isOptional, self.hashModifier) = (false, hashModifier)
        }

        public init(name: String, originalName: String? = nil, options: [Option] = [], valueType: any Any.Type, defaultValue: Any? = nil, hashModifier: String? = nil) {
            (self.name, self.originalName, self.options, self.valueType) = (name, originalName ?? "", options, valueType)
            (self.defaultValue, self.hashModifier) = (defaultValue, hashModifier)
            isOptional = valueType is any _OptionalValue.Type
        }

        fileprivate enum CodingKeys: CodingKey { case hashModifier, isOptional, name, options, originalName, properties, valueTypeName }

        public required init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            originalName = try container.decode(String.self, forKey: .originalName)
            options = try container.decode([Option].self, forKey: .options)
            valueType = _TypeName.decode(try container.decode(String.self, forKey: .valueTypeName))
            isOptional = try container.decode(Bool.self, forKey: .isOptional)
            hashModifier = try container.decodeIfPresent(String.self, forKey: .hashModifier)
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            if !(self is CompositeAttribute) { try container.encode(hashModifier, forKey: .hashModifier) }
            try container.encode(isOptional, forKey: .isOptional)
            try container.encode(name, forKey: .name)
            try container.encode(options, forKey: .options)
            try container.encode(originalName, forKey: .originalName)
            try container.encode(_TypeName.encode(valueType), forKey: .valueTypeName)
        }

        public static func == (lhs: Attribute, rhs: Attribute) -> Bool {
            guard lhs !== rhs else { return true }
            return lhs.name == rhs.name && lhs.originalName == rhs.originalName && lhs.options == rhs.options && lhs.valueType == rhs.valueType
                && lhs.isOptional == rhs.isOptional && lhs.hashModifier == rhs.hashModifier
                && (lhs as? CompositeAttribute)?.properties == (rhs as? CompositeAttribute)?.properties
        }

        public func hash(into hasher: inout Hasher) {
            hasher.combine(name)
            hasher.combine(options)
        }

        public var isAttribute: Bool { true }
        public var isRelationship: Bool { false }
        public var isTransient: Bool { false }
        var isEphemeral: Bool { options.contains { $0._ephemeral } }
        public var isUnique: Bool { options.contains { $0._isUnique } }
        public var isTransformable: Bool { options.contains { $0._isTransformable } }

        public var debugDescription: String {
            "Attribute - name: \(name), options: \(options), valueType: \(valueType), defaultValue: \(defaultValue.map { "\($0)" } ?? "nil"), hashModifier: \(String(describing: hashModifier))"
        }
    }

    public final class CompositeAttribute: Attribute, @unchecked Sendable {
        public var properties: [Attribute] = []

        public override init(name: String, originalName: String? = nil, options: [Option] = [], valueType: any Any.Type, defaultValue: Any? = nil, hashModifier: String? = nil) {
            super.init(name: name, originalName: originalName, options: options, valueType: valueType, defaultValue: defaultValue, hashModifier: hashModifier)
        }

        public required init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            var list = try container.nestedUnkeyedContainer(forKey: .properties)
            while !list.isAtEnd {
                let nested = try list.superDecoder()
                let isComposite = try nested.container(keyedBy: CodingKeys.self).contains(.properties)
                properties.append(isComposite ? try CompositeAttribute(from: nested) : try Attribute(from: nested))
            }
            try super.init(from: decoder)
        }

        public override func encode(to encoder: any Encoder) throws {
            try super.encode(to: encoder)
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(properties, forKey: .properties)
        }

        public static func == (lhs: CompositeAttribute, rhs: CompositeAttribute) -> Bool { lhs as Attribute == rhs as Attribute }

        public override var debugDescription: String {
            (["CompositeAttribute - name: \(name), options: \(options), valueType: \(valueType), defaultValue: \(defaultValue.map { "\($0)" } ?? "nil")", "      Properties:"]
                + properties.map { "        " + $0.debugDescription }).joined(separator: "\n")
        }
    }
}

// MARK: - Relationships

extension Schema {
    public final class Relationship: SchemaProperty, CustomDebugStringConvertible, @unchecked Sendable {
        public var name = ""
        public var originalName: String
        public var keypath: AnyKeyPath?
        public var options: [Option]
        public var valueType: any Any.Type = Any.self
        public var destination = ""
        public var deleteRule: DeleteRule
        public var inverseName: String?
        public var inverseKeyPath: AnyKeyPath?
        public var minimumModelCount: Int?
        public var maximumModelCount: Int?
        public var hashModifier: String?

        public var isToOneRelationship: Bool { !(_unwrapped(valueType) is any _ListValue.Type) }

        public enum DeleteRule: String, Codable { case noAction, nullify, cascade, deny }

        public struct Option: Codable, Hashable, CustomDebugStringConvertible, Sendable {
            var _isUnique = false
            public static var unique: Option { Option(_isUnique: true) }
            public var debugDescription: String { "unique" }
        }

        public init(_ options: Option..., deleteRule: DeleteRule = .nullify, minimumModelCount: Int? = 0, maximumModelCount: Int? = 0,
                    originalName: String? = nil, inverse: AnyKeyPath? = nil, hashModifier: String? = nil) {
            (self.options, self.deleteRule, self.originalName) = (options, deleteRule, originalName ?? "")
            (self.minimumModelCount, self.maximumModelCount) = (minimumModelCount, maximumModelCount)
            (inverseKeyPath, self.hashModifier) = (inverse, hashModifier)
        }

        /// The relationship back: the one that was asked for here or there, or else the only one there is
        /// between the two that no other was asked for.
        func findInverse(from entity: Entity, in entities: [String: Entity]) {
            guard inverseName == nil, let other = entities[destination] else { return }
            func pair(_ inverse: Relationship) {
                (inverseName, inverseKeyPath) = (inverse.name, inverse.keypath)
                (inverse.inverseName, inverse.inverseKeyPath) = (name, keypath)
            }
            let back = other.relationshipsByName.values
            if let path = inverseKeyPath {
                if let inverse = back.first(where: { $0.keypath == path }) { pair(inverse) }
            } else if let asking = back.first(where: { $0.inverseKeyPath != nil && $0.inverseKeyPath == keypath }) {
                pair(asking)
            } else {
                let mine = entity.relationshipsByName.values.filter { $0.destination == destination && $0.inverseName == nil && $0.inverseKeyPath == nil }
                let theirs = back.filter { $0.destination == entity.name && $0.inverseName == nil && $0.inverseKeyPath == nil }
                // (two to many are only each other's when one of them says so)
                if mine.count == 1, theirs.count == 1, let inverse = theirs.first, inverse !== self, isToOneRelationship || inverse.isToOneRelationship { pair(inverse) }
            }
        }

        private enum CodingKeys: CodingKey {
            case deleteRule, destination, hashModifier, inverseName, maximumModelCount, minimumModelCount, name, options, originalName, valueTypeName
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            deleteRule = try container.decode(DeleteRule.self, forKey: .deleteRule)
            minimumModelCount = try container.decodeIfPresent(Int.self, forKey: .minimumModelCount)
            maximumModelCount = try container.decodeIfPresent(Int.self, forKey: .maximumModelCount)
            originalName = try container.decode(String.self, forKey: .originalName)
            hashModifier = try container.decodeIfPresent(String.self, forKey: .hashModifier)
            name = try container.decode(String.self, forKey: .name)
            options = try container.decode([Option].self, forKey: .options)
            destination = try container.decode(String.self, forKey: .destination)
            inverseName = try container.decodeIfPresent(String.self, forKey: .inverseName)
            valueType = _TypeName.decode(try container.decode(String.self, forKey: .valueTypeName))
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(deleteRule, forKey: .deleteRule)
            try container.encode(destination, forKey: .destination)
            try container.encode(hashModifier, forKey: .hashModifier)
            try container.encodeIfPresent(inverseName, forKey: .inverseName)
            try container.encode(maximumModelCount, forKey: .maximumModelCount)
            try container.encode(minimumModelCount, forKey: .minimumModelCount)
            try container.encode(name, forKey: .name)
            try container.encode(options, forKey: .options)
            try container.encode(originalName, forKey: .originalName)
            try container.encode(_TypeName.encode(valueType), forKey: .valueTypeName)
        }

        public var isUnique: Bool { options.contains { $0._isUnique } }
        public var isAttribute: Bool { false }
        public var isRelationship: Bool { true }
        public var isTransient: Bool { false }

        public static func == (lhs: Relationship, rhs: Relationship) -> Bool {
            lhs === rhs || lhs.name == rhs.name && lhs.originalName == rhs.originalName && lhs.options == rhs.options && lhs.valueType == rhs.valueType
                && lhs.destination == rhs.destination && lhs.deleteRule == rhs.deleteRule && lhs.inverseName == rhs.inverseName
                && lhs.minimumModelCount == rhs.minimumModelCount && lhs.maximumModelCount == rhs.maximumModelCount && lhs.hashModifier == rhs.hashModifier
        }

        public func hash(into hasher: inout Hasher) {
            hasher.combine(name)
            hasher.combine(destination)
        }

        public var debugDescription: String {
            "Relationship - name: \(name), options: \(options), valueType: \(valueType), destination: \(destination), inverseName: \(inverseName ?? " nil"), inverseKeypath: \(inverseKeyPath.map { "Optional(\($0))" } ?? "nil")"
        }
    }
}

// MARK: - Indices and constraints

/// What #Index and #Unique describe: properties, by their names.
protocol _NamedPaths {
    var names: [[String]] { get }
    var isConstraint: Bool { get }
}

private func names<T: PersistentModel>(_ paths: [PartialKeyPath<T>]) -> [String] {
    paths.map { _ModelTypes.name(of: $0, in: T.self) ?? "\($0)" }
}

private func paths<T: PersistentModel>(_ names: some Sequence<String>, _ type: T.Type) -> [PartialKeyPath<T>] {
    names.compactMap { name in _ModelTypes.properties(of: type).first { $0.name == name }?.keypath as? PartialKeyPath<T> }
}

extension Schema {
    public final class Index<T>: SchemaProperty, CustomDebugStringConvertible, Hashable, Codable, _NamedPaths where T: PersistentModel {
        public enum Types<P> where P: PersistentModel {
            case binary([PartialKeyPath<P>])
            case rtree([PartialKeyPath<P>])
        }

        public var name: String { get { "Schema.Index" } set {} }
        public var originalName: String { get { "Schema.Index" } set {} }
        public var valueType: any Any.Type { get { [Types<T>].self } set {} }
        public var isUnique: Bool { false }
        public let indices: [Types<T>]

        public init(_ indices: Types<T>...) { self.indices = indices }
        public init(_ binaryIndices: [PartialKeyPath<T>]...) { indices = binaryIndices.map(Types.binary) }

        var isConstraint: Bool { false }
        var names: [[String]] {
            indices.map { index in
                switch index {
                case .binary(let paths): ["binary"] + SwiftData.names(paths)
                case .rtree(let paths): ["rtree"] + SwiftData.names(paths)
                }
            }
        }

        public static func == (lhs: Index<T>, rhs: Index<T>) -> Bool { lhs.names == rhs.names }
        public func hash(into hasher: inout Hasher) { hasher.combine(names) }
        public var debugDescription: String { "Index - indices: \(indices)" }

        public enum CodingKeys: CodingKey { case indices }
        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(names, forKey: .indices)
        }
        public init(from decoder: any Decoder) throws {
            indices = try decoder.container(keyedBy: CodingKeys.self).decode([[String]].self, forKey: .indices).map { names in
                names.first == "rtree" ? .rtree(paths(names.dropFirst(), T.self)) : .binary(paths(names.dropFirst(), T.self))
            }
        }
    }

    public final class Unique<T>: SchemaProperty, CustomDebugStringConvertible, Hashable, Codable, _NamedPaths where T: PersistentModel {
        public var name: String { get { "Schema.Unique" } set {} }
        public var originalName: String { get { "Schema.Unique" } set {} }
        public var valueType: any Any.Type { get { [[PartialKeyPath<T>]].self } set {} }
        public var isUnique: Bool { true }
        public let constraints: [[PartialKeyPath<T>]]

        public init(_ constraints: [PartialKeyPath<T>]...) { self.constraints = constraints }

        var isConstraint: Bool { true }
        var names: [[String]] { constraints.map { SwiftData.names($0) } }

        public static func == (lhs: Unique<T>, rhs: Unique<T>) -> Bool { lhs.names == rhs.names }
        public func hash(into hasher: inout Hasher) { hasher.combine(names) }
        public var debugDescription: String { "Unique - constraints: \(constraints)" }

        public enum CodingKeys: CodingKey { case constraints }
        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(names, forKey: .constraints)
        }
        public init(from decoder: any Decoder) throws {
            constraints = try decoder.container(keyedBy: CodingKeys.self).decode([[String]].self, forKey: .constraints).map { paths($0, T.self) }
        }
    }
}

// MARK: - Versions and migrations

public protocol VersionedSchema: SendableMetatype {
    static var models: [any PersistentModel.Type] { get }
    static var versionIdentifier: Schema.Version { get }
}

public protocol SchemaMigrationPlan: SendableMetatype {
    static var schemas: [any VersionedSchema.Type] { get }
    static var stages: [MigrationStage] { get }
}

public enum MigrationStage: Sendable {
    case lightweight(fromVersion: any VersionedSchema.Type, toVersion: any VersionedSchema.Type)
    @preconcurrency case custom(fromVersion: any VersionedSchema.Type, toVersion: any VersionedSchema.Type,
                                willMigrate: (@Sendable (_ context: ModelContext) throws -> Void)?, didMigrate: (@Sendable (_ context: ModelContext) throws -> Void)?)
}
