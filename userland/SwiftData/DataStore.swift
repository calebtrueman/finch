// SPDX-License-Identifier: MIT OR Apache-2.0
//
// What a context asks of a store: snapshots of models for a fetch, and what is saved; a store may be
// SwiftData's own (DefaultStore.swift) or a developer's.

import Foundation

public typealias DataStoreSnapshotValue = Codable & Sendable

public protocol DataStoreConfiguration: Hashable {
    associatedtype Store: DataStore where Self == Self.Store.Configuration
    var name: String { get }
    var schema: Schema? { get set }
    func validate() throws
}

extension DataStoreConfiguration {
    public func validate() throws {}
}

public protocol DataStore: AnyObject {
    associatedtype Configuration: DataStoreConfiguration where Self == Self.Configuration.Store
    associatedtype Snapshot: DataStoreSnapshot
    var identifier: String { get }
    var schema: Schema { get }
    var configuration: Self.Configuration { get }
    init(_ configuration: Self.Configuration, migrationPlan: (any SchemaMigrationPlan.Type)?) throws
    func erase() throws
    func fetch<T>(_ request: DataStoreFetchRequest<T>) throws -> DataStoreFetchResult<T, Self.Snapshot> where T: PersistentModel
    func fetchCount<T>(_ request: DataStoreFetchRequest<T>) throws -> Int where T: PersistentModel
    func fetchIdentifiers<T>(_ request: DataStoreFetchRequest<T>) throws -> [PersistentIdentifier] where T: PersistentModel
    func save(_ request: DataStoreSaveChangesRequest<Self.Snapshot>) throws -> DataStoreSaveChangesResult<Self.Snapshot>
    func initializeState(for editingState: EditingState)
    func invalidateState(for editingState: EditingState)
    func cachedSnapshots(for persistentIdentifiers: [PersistentIdentifier], editingState: EditingState) throws -> [PersistentIdentifier: Self.Snapshot]
}

extension DataStore {
    public func fetchCount<T>(_ request: DataStoreFetchRequest<T>) throws -> Int where T: PersistentModel { try fetchIdentifiers(request).count }
    public func fetchIdentifiers<T>(_ request: DataStoreFetchRequest<T>) throws -> [PersistentIdentifier] where T: PersistentModel {
        try fetch(request).fetchedSnapshots.map(\.persistentIdentifier)
    }
    public func erase() throws { throw DataStoreError.unsupportedFeature }
    public func initializeState(for editingState: EditingState) {}
    public func invalidateState(for editingState: EditingState) {}
    public func cachedSnapshots(for persistentIdentifiers: [PersistentIdentifier], editingState: EditingState) throws -> [PersistentIdentifier: Self.Snapshot] { [:] }
}

public protocol DataStoreBatching: DataStore {
    func delete<T>(_ request: DataStoreBatchDeleteRequest<T>) throws where T: PersistentModel
}

public enum DataStoreError: Error {
    case unsupportedFeature
    case preferInMemoryFilter
    case preferInMemorySort
    case invalidPredicate
}

public struct EditingState: Identifiable, Sendable {
    public typealias ID = UUID
    public let id = UUID()
    public var author: String?
}

public struct DataStoreFetchRequest<T>: Sendable where T: PersistentModel {
    public let editingState: EditingState
    public let descriptor: FetchDescriptor<T>
}

public struct DataStoreFetchResult<ModelType, SnapshotType>: Sendable where ModelType: PersistentModel, SnapshotType: DataStoreSnapshot {
    public let descriptor: FetchDescriptor<ModelType>
    public let fetchedSnapshots: [SnapshotType]
    public let relatedSnapshots: [PersistentIdentifier: SnapshotType]

    public init(descriptor: FetchDescriptor<ModelType>, fetchedSnapshots: [SnapshotType], relatedSnapshots: [PersistentIdentifier: SnapshotType] = [:]) {
        (self.descriptor, self.fetchedSnapshots, self.relatedSnapshots) = (descriptor, fetchedSnapshots, relatedSnapshots)
    }
}

public struct DataStoreSaveChangesRequest<SnapshotType>: Sendable where SnapshotType: DataStoreSnapshot {
    public let inserted: [SnapshotType]
    public let updated: [SnapshotType]
    public let deleted: [SnapshotType]
    public let editingState: EditingState
}

public final class DataStoreSaveChangesResult<T>: Sendable where T: DataStoreSnapshot {
    public let remappedIdentifiers: [PersistentIdentifier: PersistentIdentifier]
    public let storeIdentifier: String
    public let snapshotsToReregister: [PersistentIdentifier: T]

    public init(for storeIdentifier: String, remappedIdentifiers: [PersistentIdentifier: PersistentIdentifier] = [:], snapshotsToReregister: [PersistentIdentifier: T] = [:]) {
        (self.storeIdentifier, self.remappedIdentifiers, self.snapshotsToReregister) = (storeIdentifier, remappedIdentifiers, snapshotsToReregister)
    }
}

public struct DataStoreBatchDeleteRequest<T>: Sendable where T: PersistentModel {
    public let editingState: EditingState
    public let predicate: Predicate<T>?
    public let includeSubclasses: Bool
}

// MARK: - Snapshots

public protocol DataStoreSnapshot: Decodable, Encodable, Sendable {
    var persistentIdentifier: PersistentIdentifier { get }
    init(from: any BackingData, relatedBackingDatas: inout [PersistentIdentifier: any BackingData])
    func copy(persistentIdentifier: PersistentIdentifier, remappedIdentifiers: [PersistentIdentifier: PersistentIdentifier]?) -> Self
}

public enum DataStoreSnapshotCodingKey: CodingKey {
    case persistentIdentifier
    case modeledProperty(String)

    public var stringValue: String {
        switch self {
        case .persistentIdentifier: "persistentIdentifier"
        case .modeledProperty(let name): name
        }
    }

    public init?(stringValue: String) { self = stringValue == "persistentIdentifier" ? .persistentIdentifier : .modeledProperty(stringValue) }
    public var intValue: Int? { nil }
    public init?(intValue: Int) { nil }
}

/// A model's attributes, and the identifiers of the models it is related to.
public struct DefaultSnapshot: DataStoreSnapshot {
    public let persistentIdentifier: PersistentIdentifier
    // (values of attributes: Codable all of them, or kept by a transformer)
    nonisolated(unsafe) var values: [String: Any] = [:]
    var related: [String: [PersistentIdentifier]] = [:]
    /// Which of them are other than in the store, if that is known.
    var changed: Set<String>?
    /// Tells what else it is related to, from the store.
    var more: (@Sendable (String) -> [PersistentIdentifier])?
    nonisolated(unsafe) var type: any PersistentModel.Type

    init(_ id: PersistentIdentifier, _ type: any PersistentModel.Type) { (persistentIdentifier, self.type) = (id, type) }

    public init(from backingData: any BackingData, relatedBackingDatas: inout [PersistentIdentifier: any BackingData]) {
        guard let state = (backingData as? any _StateHolder)?.state else { fatalError("A snapshot can only be made of SwiftData's own backing data") }
        self.init(state.id, state.type)
        let schema = _TypeSchema.of(type)
        for attribute in schema.attributes where !attribute.isEphemeral {
            if let value = state.value(attribute.name) ?? schema.defaults[attribute.name] { values[attribute.name] = value }
        }
        for relationship in schema.relationships {
            let links = state.links(relationship.name)
            related[relationship.name] = links.map(\.state.id)
            for link in links { relatedBackingDatas[link.state.id] = link.state.backing }
        }
        if state.contents.phase == .registered { changed = state.contents.changed }
    }

    func related(_ name: String) -> [PersistentIdentifier] { related[name] ?? more?(name) ?? [] }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: DataStoreSnapshotCodingKey.self)
        let id = try container.decode(PersistentIdentifier.self, forKey: .persistentIdentifier)
        guard let type = _ModelTypes.type(named: id.entityName) else { throw SwiftDataError.unknownSchema }
        self.init(id, type)
        let schema = _TypeSchema.of(type)
        for attribute in schema.attributes where !attribute.isEphemeral {
            let key = DataStoreSnapshotCodingKey.modeledProperty(attribute.name)
            guard container.contains(key) else { continue }
            if attribute.isTransformable {
                if let data = try container.decodeIfPresent(Data.self, forKey: key) { values[attribute.name] = try attribute.value(attribute.transformed(back: data)) }
            } else if let type = attribute.valueType as? any Decodable.Type {
                values[attribute.name] = try container.decode(type, forKey: key)
            }
        }
        for relationship in schema.relationships {
            let key = DataStoreSnapshotCodingKey.modeledProperty(relationship.name)
            guard container.contains(key) else { continue }
            related[relationship.name] = relationship.isToOneRelationship ? try container.decodeIfPresent(PersistentIdentifier.self, forKey: key).map { [$0] } ?? []
                : try container.decodeIfPresent([PersistentIdentifier].self, forKey: key) ?? []
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: DataStoreSnapshotCodingKey.self)
        try container.encode(persistentIdentifier, forKey: .persistentIdentifier)
        let schema = _TypeSchema.of(type)
        for attribute in schema.attributes where !attribute.isEphemeral {
            let key = DataStoreSnapshotCodingKey.modeledProperty(attribute.name)
            guard let value = _flat(values[attribute.name]) else { try container.encodeNil(forKey: key); continue }
            if attribute.isTransformable {
                try container.encode(attribute.transformed(value), forKey: key)
            } else if let value = value as? any Encodable {
                try container.encode(value, forKey: key)
            }
        }
        for relationship in schema.relationships {
            let key = DataStoreSnapshotCodingKey.modeledProperty(relationship.name), ids = related(relationship.name)
            if relationship.isToOneRelationship { try container.encode(ids.first, forKey: key) } else { try container.encode(ids, forKey: key) }
        }
    }

    public func copy(persistentIdentifier: PersistentIdentifier, remappedIdentifiers: [PersistentIdentifier: PersistentIdentifier]? = [:]) -> DefaultSnapshot {
        var copy = DefaultSnapshot(persistentIdentifier, type)
        (copy.values, copy.changed) = (values, changed)
        for relationship in _TypeSchema.of(type).relationships {
            copy.related[relationship.name] = related(relationship.name).map { remappedIdentifiers?[$0] ?? $0 }
        }
        return copy
    }
}

extension _ModelState {
    private func backing<M: PersistentModel>(_ type: M.Type) -> any BackingData { _ModelBackingData<M>(self) }
    var backing: any BackingData {
        let kind = type
        return backing(kind)
    }

    /// Has the values of a snapshot, as they are in the store.
    func fill(_ snapshot: DefaultSnapshot) {
        (contents.values, contents.links) = (snapshot.values, [:])
        related = snapshot.related(_:)
        isLoaded = true
        saved = contents
    }
}

extension Schema.Attribute {
    private var transformer: ValueTransformer? {
        options.first { $0._isTransformable }?._tranformableName.flatMap { ValueTransformer(forName: NSValueTransformerName($0)) }
    }

    func transformed(_ value: Any) -> Data? {
        // (Core Data's own name for it stands for the transformer the other way round)
        transformer?.reverseTransformedValue(value) as? Data ?? transformer?.transformedValue(value) as? Data
    }

    func transformed(back data: Data) -> Any? { transformer?.transformedValue(data) ?? transformer?.reverseTransformedValue(data) }
}

/// A snapshot of any type as SwiftData's own.
func _defaultSnapshot(_ snapshot: any DataStoreSnapshot) throws -> DefaultSnapshot {
    if let own = snapshot as? DefaultSnapshot { return own }
    return try JSONDecoder().decode(DefaultSnapshot.self, from: JSONEncoder().encode(snapshot))
}

// MARK: - Fetching

public struct FetchDescriptor<T> where T: PersistentModel {
    public var predicate: Predicate<T>?
    public var sortBy: [SortDescriptor<T>]
    public var fetchLimit: Int?
    public var fetchOffset: Int?
    public var includePendingChanges = true
    public var propertiesToFetch: [PartialKeyPath<T>] = []
    public var relationshipKeyPathsForPrefetching: [PartialKeyPath<T>] = []

    public init(predicate: Predicate<T>? = nil, sortBy: [SortDescriptor<T>] = []) {
        self.predicate = predicate
        self.sortBy = sortBy
    }
}

extension FetchDescriptor: Equatable {
    public static func == (lhs: FetchDescriptor<T>, rhs: FetchDescriptor<T>) -> Bool {
        // (predicates have no equality of their own: what they say is compared)
        lhs.predicate.map { "\($0)" } == rhs.predicate.map { "\($0)" } && lhs.sortBy == rhs.sortBy && lhs.fetchLimit == rhs.fetchLimit
            && lhs.fetchOffset == rhs.fetchOffset && lhs.includePendingChanges == rhs.includePendingChanges
            && lhs.propertiesToFetch == rhs.propertiesToFetch && lhs.relationshipKeyPathsForPrefetching == rhs.relationshipKeyPathsForPrefetching
    }
}

extension FetchDescriptor: @unchecked Sendable {}

/// What was fetched, all of it at once or as many at a time as were asked for.
public struct FetchResultsCollection<Element>: RandomAccessCollection {
    public typealias Index = Int
    public typealias Indices = Range<Int>
    public typealias Iterator = IndexingIterator<FetchResultsCollection<Element>>
    public typealias SubSequence = Slice<FetchResultsCollection<Element>>

    private final class Batches {
        let size: Int
        let load: (Range<Int>) -> [Element]
        var loaded: (range: Range<Int>, elements: [Element]) = (0..<0, [])
        init(size: Int, load: @escaping (Range<Int>) -> [Element]) { (self.size, self.load) = (size, load) }
    }

    private let count_: Int
    private let batches: Batches

    init(count: Int, batchSize: Int, load: @escaping (Range<Int>) -> [Element]) {
        count_ = count
        batches = Batches(size: Swift.max(1, batchSize), load: load)
    }

    public var startIndex: Int { 0 }
    public var endIndex: Int { count_ }

    public subscript(position: Int) -> Element {
        if !batches.loaded.range.contains(position) {
            let start = position / batches.size * batches.size, range = start..<Swift.min(count_, start + batches.size)
            batches.loaded = (range, batches.load(range))
        }
        return batches.loaded.elements[position - batches.loaded.range.lowerBound]
    }
}
