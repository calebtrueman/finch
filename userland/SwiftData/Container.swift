// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Containers: the stores that their configurations describe, opened (and migrated) for a schema.

import CoreData
import Foundation

public struct ModelConfiguration: Identifiable, Hashable {
    public typealias ID = URL
    public let url: URL
    public let name: String
    public let groupAppContainerIdentifier: String?
    public let cloudKitContainerIdentifier: String?
    public let groupContainer: GroupContainer
    public let cloudKitDatabase: CloudKitDatabase
    public var schema: Schema?
    public let allowsSave: Bool
    public let isStoredInMemoryOnly: Bool

    public struct CloudKitDatabase {
        let _automatic: Bool
        let _none: Bool
        let _privateDBName: String?
        public static var automatic: CloudKitDatabase { CloudKitDatabase(_automatic: true, _none: false, _privateDBName: nil) }
        public static var none: CloudKitDatabase { CloudKitDatabase(_automatic: false, _none: true, _privateDBName: nil) }
        public static func `private`(_ privateDBName: String) -> CloudKitDatabase { CloudKitDatabase(_automatic: false, _none: false, _privateDBName: privateDBName) }
    }

    public struct GroupContainer {
        let _automatic: Bool
        let _none: Bool
        let _identifier: String?
        public static var automatic: GroupContainer { GroupContainer(_automatic: true, _none: false, _identifier: nil) }
        public static var none: GroupContainer { GroupContainer(_automatic: false, _none: true, _identifier: nil) }
        public static func identifier(_ groupName: String) -> GroupContainer { GroupContainer(_automatic: false, _none: false, _identifier: groupName) }
    }

    public init(isStoredInMemoryOnly: Bool = false) { self.init(nil, schema: nil, isStoredInMemoryOnly: isStoredInMemoryOnly) }

    public init(for forTypes: any PersistentModel.Type..., isStoredInMemoryOnly: Bool = false) {
        self.init(nil, schema: Schema(forTypes), isStoredInMemoryOnly: isStoredInMemoryOnly)
    }

    public init(_ name: String? = nil, schema: Schema? = nil, isStoredInMemoryOnly: Bool = false, allowsSave: Bool = true,
                groupContainer: GroupContainer = .automatic, cloudKitDatabase: CloudKitDatabase = .automatic) {
        let store = name ?? "default"
        var directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        if let group = groupContainer._identifier, let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
            directory = container.appendingPathComponent("Library/Application Support")
        }
        self.init(url: isStoredInMemoryOnly ? URL(fileURLWithPath: "/dev/null") : directory.appendingPathComponent(store + ".store"), name: store, schema: schema,
                  allowsSave: allowsSave, isStoredInMemoryOnly: isStoredInMemoryOnly, groupContainer: groupContainer, cloudKitDatabase: cloudKitDatabase)
    }

    public init(_ name: String? = nil, schema: Schema? = nil, url: URL, allowsSave: Bool = true, cloudKitDatabase: CloudKitDatabase = .automatic) {
        self.init(url: url, name: name ?? "default", schema: schema, allowsSave: allowsSave,
                  isStoredInMemoryOnly: false, groupContainer: .none, cloudKitDatabase: cloudKitDatabase)
    }

    private init(url: URL, name: String, schema: Schema?, allowsSave: Bool, isStoredInMemoryOnly: Bool, groupContainer: GroupContainer, cloudKitDatabase: CloudKitDatabase) {
        (self.url, self.name, self.schema, self.allowsSave, self.isStoredInMemoryOnly) = (url, name, schema, allowsSave, isStoredInMemoryOnly)
        (self.groupContainer, self.cloudKitDatabase) = (groupContainer, cloudKitDatabase)
        (groupAppContainerIdentifier, cloudKitContainerIdentifier) = (groupContainer._identifier, cloudKitDatabase._privateDBName)
    }

    public var id: URL { url }
    public static func == (lhs: ModelConfiguration, rhs: ModelConfiguration) -> Bool { lhs.url == rhs.url && lhs.name == rhs.name && lhs.schema == rhs.schema }
    public func hash(into hasher: inout Hasher) {
        hasher.combine(url)
        hasher.combine(name)
    }
}

extension ModelConfiguration: CustomDebugStringConvertible {
    public var debugDescription: String {
        """
        ModelConfiguration
        name: \(name)
        url: \(url)
        allowsSave: \(allowsSave)
        isStoredInMemoryOnly: \(isStoredInMemoryOnly)
        cloudKitDatabase: \(cloudKitDatabase)
        cloudKitContainerIdentifier: \(String(describing: cloudKitContainerIdentifier))
        groupContainer: \(groupContainer)
        groupAppContainerIdentifier: \(String(describing: groupAppContainerIdentifier))
        """
    }
}

extension ModelConfiguration: DataStoreConfiguration {
    public typealias Store = DefaultStore

    public func validate() throws {
        if name.contains("/") || name.contains(":") { throw SwiftDataError.configurationFileNameContainsInvalidCharacters }
        if url.lastPathComponent.utf8.count > 255 { throw SwiftDataError.configurationFileNameTooLong }
    }
}

extension ModelConfiguration: Sendable {}
extension ModelConfiguration.GroupContainer: Sendable {}
extension ModelConfiguration.CloudKitDatabase: Sendable {}

public class ModelContainer: Equatable, @unchecked Sendable {
    public final let schema: Schema
    public final let migrationPlan: (any SchemaMigrationPlan.Type)?
    public var configurations: Set<ModelConfiguration>
    final let stores: [any _StoreAccess]
    private var main: ModelContext?

    private static func open(_ given: [any DataStoreConfiguration], _ schema: Schema, _ plan: (any SchemaMigrationPlan.Type)?) throws -> (configurations: Set<ModelConfiguration>, stores: [any _StoreAccess]) {
        var configurations = given, named = Set<String>()
        if configurations.isEmpty { configurations = [ModelConfiguration(schema: schema)] }
        for index in configurations.indices {
            try configurations[index].validate()
            if let own = configurations[index].schema {
                if !own.entities.isEmpty, !own.entities.contains(where: { schema.entitiesByName[$0.name] != nil }) { throw SwiftDataError.configurationSchemaNotFoundInContainerSchema }
            } else {
                configurations[index].schema = schema
            }
            let url = (configurations[index] as? ModelConfiguration)?.url.path ?? configurations[index].name
            if url != "/dev/null", !named.insert(url).inserted { throw SwiftDataError.duplicateConfiguration }
        }
        func store<C: DataStoreConfiguration>(_ configuration: C) throws -> any _StoreAccess { _StoreBox(try C.Store(configuration, migrationPlan: plan)) }
        return (Set(configurations.compactMap { $0 as? ModelConfiguration }), try configurations.map { try store($0) })
    }

    public convenience init(for forTypes: any PersistentModel.Type..., migrationPlan: (any SchemaMigrationPlan.Type)? = nil, configurations: ModelConfiguration...) throws {
        try self.init(for: Schema(forTypes), migrationPlan: migrationPlan, configurations: configurations)
    }

    public convenience init(for givenSchema: Schema, migrationPlan: (any SchemaMigrationPlan.Type)? = nil, configurations: ModelConfiguration...) throws {
        try self.init(for: givenSchema, migrationPlan: migrationPlan, configurations: configurations)
    }

    public init(for givenSchema: Schema, migrationPlan: (any SchemaMigrationPlan.Type)? = nil, configurations: [ModelConfiguration]) throws {
        (schema, self.migrationPlan) = (givenSchema, migrationPlan)
        (self.configurations, stores) = try Self.open(configurations, givenSchema, migrationPlan)
    }

    public convenience init(for forTypes: any PersistentModel.Type..., configurations: any DataStoreConfiguration...) throws {
        try self.init(for: Schema(forTypes), configurations: configurations)
    }

    public init(for givenSchema: Schema, configurations: [any DataStoreConfiguration]) throws {
        (schema, migrationPlan) = (givenSchema, nil)
        (self.configurations, stores) = try Self.open(configurations, givenSchema, nil)
    }

    @MainActor public var mainContext: ModelContext {
        if let main { return main }
        let context = ModelContext(self)
        context.autosaveEnabled = true
        main = context
        return context
    }

    public static func == (lhs: ModelContainer, rhs: ModelContainer) -> Bool { lhs === rhs }

    final func store(for id: PersistentIdentifier) -> (any _StoreAccess)? {
        if stores.count == 1 { return stores[0] }
        if let store = id.storeIdentifier { return stores.first { $0.identifier == store } }
        return stores.first { $0.has(id.entityName) }
    }

    @available(*, deprecated, message: "Use erase() instead")
    public func deleteAllData() { try? erase() }

    public func erase() throws { for store in stores { try store.erase() } }
}

// MARK: - Any store

/// What a context needs of a store, whatever its type, with snapshots as SwiftData's own.
protocol _StoreAccess: AnyObject {
    var identifier: String { get }
    var historyType: Any.Type? { get }
    /// Core Data's, for a store of SwiftData's.
    var coordinator: NSPersistentStoreCoordinator? { get }
    func has(_ entity: String) -> Bool
    func initialize(_ state: EditingState)
    func invalidate(_ state: EditingState)
    func erase() throws
    func check<T: PersistentModel>(_ descriptor: FetchDescriptor<T>) throws
    func fetch<T: PersistentModel>(_ descriptor: FetchDescriptor<T>, _ context: ModelContext) throws -> [DefaultSnapshot]
    func count<T: PersistentModel>(_ descriptor: FetchDescriptor<T>, _ context: ModelContext) throws -> Int
    func identifiers<T: PersistentModel>(_ descriptor: FetchDescriptor<T>, _ context: ModelContext) throws -> [PersistentIdentifier]
    func load(_ id: PersistentIdentifier, _ type: any PersistentModel.Type, _ state: EditingState) throws -> DefaultSnapshot?
    func load(_ ids: [PersistentIdentifier], _ state: EditingState) throws -> [DefaultSnapshot]
    func save(inserted: [_ModelState], updated: [_ModelState], deleted: [_ModelState], _ state: EditingState) throws -> _Saved
    func delete<T: PersistentModel>(_ request: DataStoreBatchDeleteRequest<T>) throws
    func history<T: HistoryTransaction>(_ descriptor: HistoryDescriptor<T>) throws -> [T]
    func deleteHistory<T: HistoryTransaction>(_ descriptor: HistoryDescriptor<T>) throws
}

struct _Saved {
    var remapped: [PersistentIdentifier: PersistentIdentifier]
    var reregistered: [DefaultSnapshot]
    /// What was in the store already when models that have to be the only one of their kind came.
    var replaced: Set<PersistentIdentifier>
}

private final class _StoreBox<S: DataStore>: _StoreAccess {
    let store: S
    init(_ store: S) { self.store = store }

    var identifier: String { store.identifier }
    var coordinator: NSPersistentStoreCoordinator? { (store as? DefaultStore)?.coordinator }
    func has(_ entity: String) -> Bool { store.schema.entitiesByName[entity] != nil }
    func initialize(_ state: EditingState) { store.initializeState(for: state) }
    func invalidate(_ state: EditingState) { store.invalidateState(for: state) }
    func erase() throws { try store.erase() }

    func check<T: PersistentModel>(_ descriptor: FetchDescriptor<T>) throws { try (store as? DefaultStore)?.check(descriptor) }

    /// Asks the store. What it would rather not filter or sort is done here.
    private func ask<T: PersistentModel>(_ descriptor: FetchDescriptor<T>, _ context: ModelContext) throws -> [DefaultSnapshot] {
        func result(_ descriptor: FetchDescriptor<T>) throws -> [DefaultSnapshot] {
            let result = try store.fetch(DataStoreFetchRequest(editingState: context.editingState, descriptor: descriptor))
            return try result.fetchedSnapshots.map(_defaultSnapshot)
        }
        var plain = descriptor
        for _ in 0..<2 {
            do {
                let snapshots = try result(plain)
                guard plain != descriptor || (plain.predicate == nil) != (descriptor.predicate == nil) || plain.sortBy.count != descriptor.sortBy.count else { return snapshots }
                return try finish(snapshots, plain, descriptor, context)
            } catch DataStoreError.preferInMemoryFilter where plain.predicate != nil {
                (plain.predicate, plain.fetchLimit, plain.fetchOffset) = (nil, nil, nil)
            } catch DataStoreError.preferInMemorySort where !plain.sortBy.isEmpty {
                (plain.sortBy, plain.fetchLimit, plain.fetchOffset) = ([], nil, nil)
            }
        }
        return try finish(try result(plain), plain, descriptor, context)
    }

    private func finish<T: PersistentModel>(_ snapshots: [DefaultSnapshot], _ plain: FetchDescriptor<T>, _ asked: FetchDescriptor<T>, _ context: ModelContext) throws -> [DefaultSnapshot] {
        var found = snapshots.compactMap { snapshot in (context.stateForEvaluation(snapshot).model as? T).map { (snapshot, $0) } }
        if plain.predicate == nil, let predicate = asked.predicate { found = try found.filter { try predicate.evaluate($0.1) } }
        if plain.sortBy.isEmpty, !asked.sortBy.isEmpty { found.sort { asked.sortBy.compare($0.1, $1.1) == .orderedAscending } }
        if plain.fetchOffset == nil, let offset = asked.fetchOffset { found = Array(found.dropFirst(offset)) }
        if plain.fetchLimit == nil, let limit = asked.fetchLimit, limit > 0 { found = Array(found.prefix(limit)) }
        return found.map(\.0)
    }

    func fetch<T: PersistentModel>(_ descriptor: FetchDescriptor<T>, _ context: ModelContext) throws -> [DefaultSnapshot] { try ask(descriptor, context) }

    func count<T: PersistentModel>(_ descriptor: FetchDescriptor<T>, _ context: ModelContext) throws -> Int {
        do { return try store.fetchCount(DataStoreFetchRequest(editingState: context.editingState, descriptor: descriptor)) }
        catch let error as DataStoreError where error == .preferInMemoryFilter || error == .preferInMemorySort { return try ask(descriptor, context).count }
    }

    func identifiers<T: PersistentModel>(_ descriptor: FetchDescriptor<T>, _ context: ModelContext) throws -> [PersistentIdentifier] {
        do { return try store.fetchIdentifiers(DataStoreFetchRequest(editingState: context.editingState, descriptor: descriptor)) }
        catch let error as DataStoreError where error == .preferInMemoryFilter || error == .preferInMemorySort { return try ask(descriptor, context).map(\.persistentIdentifier) }
    }

    func load(_ id: PersistentIdentifier, _ type: any PersistentModel.Type, _ state: EditingState) throws -> DefaultSnapshot? {
        if let cached = try store.cachedSnapshots(for: [id], editingState: state)[id] { return try _defaultSnapshot(cached) }
        func ask<T: PersistentModel>(_ type: T.Type) throws -> DefaultSnapshot? {
            func fetch(_ descriptor: FetchDescriptor<T>) throws -> DefaultSnapshot? {
                try store.fetch(DataStoreFetchRequest(editingState: state, descriptor: descriptor)).fetchedSnapshots.first { $0.persistentIdentifier == id }.map(_defaultSnapshot)
            }
            var one = FetchDescriptor<T>(predicate: #Predicate { $0.persistentModelID == id }), all = FetchDescriptor<T>()
            (one.includePendingChanges, all.includePendingChanges) = (false, false)
            do { return try fetch(one) } catch DataStoreError.preferInMemoryFilter { return try fetch(all) }
        }
        return try ask(type)
    }

    func load(_ ids: [PersistentIdentifier], _ state: EditingState) throws -> [DefaultSnapshot] {
        try store.cachedSnapshots(for: ids, editingState: state).values.map(_defaultSnapshot)
    }

    func save(inserted: [_ModelState], updated: [_ModelState], deleted: [_ModelState], _ state: EditingState) throws -> _Saved {
        var related: [PersistentIdentifier: any BackingData] = [:]
        func snapshots(_ states: [_ModelState]) -> [S.Snapshot] { states.map { S.Snapshot(from: $0.backing, relatedBackingDatas: &related) } }
        let result = try store.save(DataStoreSaveChangesRequest(inserted: snapshots(inserted), updated: snapshots(updated), deleted: snapshots(deleted), editingState: state))
        let replaced = (store as? DefaultStore)?.takeReplaced() ?? []
        return _Saved(remapped: result.remappedIdentifiers, reregistered: try result.snapshotsToReregister.values.map(_defaultSnapshot), replaced: replaced)
    }

    func delete<T: PersistentModel>(_ request: DataStoreBatchDeleteRequest<T>) throws {
        guard let store = store as? any DataStoreBatching else { throw DataStoreError.unsupportedFeature }
        try store.delete(request)
    }

    var historyType: Any.Type? {
        func type<H: HistoryProviding>(_ store: H) -> Any.Type { H.HistoryType.self }
        return (store as? any HistoryProviding).map { type($0) }
    }

    func history<T: HistoryTransaction>(_ descriptor: HistoryDescriptor<T>) throws -> [T] {
        func fetch<H: HistoryProviding>(_ store: H) throws -> [T] {
            guard let descriptor = descriptor as? HistoryDescriptor<H.HistoryType> else { throw DataStoreError.unsupportedFeature }
            return try store.fetchHistory(descriptor) as? [T] ?? []
        }
        guard let store = store as? any HistoryProviding else { throw DataStoreError.unsupportedFeature }
        return try fetch(store)
    }

    func deleteHistory<T: HistoryTransaction>(_ descriptor: HistoryDescriptor<T>) throws {
        func delete<H: HistoryProviding>(_ store: H) throws {
            guard let descriptor = descriptor as? HistoryDescriptor<H.HistoryType> else { throw DataStoreError.unsupportedFeature }
            try store.deleteHistory(descriptor)
        }
        guard let store = store as? any HistoryProviding else { throw DataStoreError.unsupportedFeature }
        try delete(store)
    }
}
