// SPDX-License-Identifier: MIT OR Apache-2.0
//
// SwiftData's own store: a Core Data store with a model made of the schema, so that what is in it is
// where macOS has it.

import CoreData
import Foundation

public final class DefaultStore: DataStore, DataStoreBatching {
    public typealias Configuration = ModelConfiguration
    public typealias Snapshot = DefaultSnapshot

    public let name: String
    public let schema: Schema
    public let configuration: ModelConfiguration
    let model: NSManagedObjectModel
    let coordinator: NSPersistentStoreCoordinator
    private nonisolated(unsafe) var store: NSPersistentStore!
    /// What each context reads with.
    private let readers = _Guarded([UUID: NSManagedObjectContext]())
    private let replaced = _Guarded(Set<PersistentIdentifier>())

    public var identifier: String { store.identifier }

    public convenience init(_ configuration: ModelConfiguration, migrationPlan: (any SchemaMigrationPlan.Type)? = nil) throws {
        try self.init(configuration, migrationPlan, isMigrating: false)
    }

    private init(_ configuration: ModelConfiguration, _ plan: (any SchemaMigrationPlan.Type)?, isMigrating: Bool) throws {
        guard let schema = configuration.schema else { throw SwiftDataError.unknownSchema }
        (name, self.schema, self.configuration) = (configuration.name, schema, configuration)
        model = try schema.managedModel()
        if !isMigrating, let plan, !configuration.isStoredInMemoryOnly { try DefaultStore.migrate(configuration, to: schema, model, plan) }
        coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try open()
        _OpenStores.add(coordinator)
    }

    private func open() throws {
        let url = configuration.url
        if !configuration.isStoredInMemoryOnly {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        let description = NSPersistentStoreDescription(url: url)
        description.type = NSSQLiteStoreType
        description.isReadOnly = !configuration.allowsSave
        description.shouldMigrateStoreAutomatically = true
        description.shouldInferMappingModelAutomatically = true
        description.setOption(true as NSNumber, forKey: NSPersistentHistoryTrackingKey)
        description.setOption(true as NSNumber, forKey: NSPersistentStoreRemoteChangeNotificationPostOptionKey)
        do {
            store = try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: url, options: description.options)
        } catch {
            NSLog("SwiftData: the store at %@ can't be opened: %@", url.path, "\(error)")
            throw SwiftDataError.loadIssueModelContainer
        }
    }

    // MARK: Migration

    /// Takes a store of an earlier version through the plan's stages to the schema's.
    private static func migrate(_ configuration: ModelConfiguration, to schema: Schema, _ model: NSManagedObjectModel, _ plan: any SchemaMigrationPlan.Type) throws {
        guard FileManager.default.fileExists(atPath: configuration.url.path) else { return }
        func metadata() throws -> [String: Any] {
            do { return try NSPersistentStoreCoordinator.metadataForPersistentStore(ofType: NSSQLiteStoreType, at: configuration.url) } catch { throw SwiftDataError.loadIssueModelContainer }
        }
        let first = try metadata()
        guard !model.isConfiguration(withName: nil, compatibleWithStoreMetadata: first) else { return }
        let versions = try plan.schemas.map { ($0, try Schema(versionedSchema: $0).managedModel()) }
        guard var now = versions.first(where: { $0.1.isConfiguration(withName: nil, compatibleWithStoreMetadata: first) })?.0 else { throw SwiftDataError.unknownSchema }
        guard now.versionIdentifier < schema.version else { throw SwiftDataError.backwardMigration }
        func container(_ version: any VersionedSchema.Type) throws -> ModelContainer {
            try ModelContainer(for: Schema(versionedSchema: version), configurations: [ModelConfiguration(configuration.name, url: configuration.url)])
        }
        while now.versionIdentifier < schema.version {
            guard let stage = plan.stages.first(where: { $0.from == now }) else { return }
            if case .custom(_, let next, let will, let did) = stage {
                if let will { try will(ModelContext(try container(now))) }
                let context = ModelContext(try container(next))
                if let did { try did(context) }
                now = next
            } else {
                now = stage.to
                _ = try container(now)
            }
        }
    }

    // MARK: Reading

    func newContext() -> NSManagedObjectContext {
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        return context
    }

    private func reader(_ state: EditingState) -> NSManagedObjectContext {
        readers { readers in
            if let reader = readers[state.id] { return reader }
            let reader = newContext()
            readers[state.id] = reader
            return reader
        }
    }

    public func initializeState(for editingState: EditingState) {}
    public func invalidateState(for editingState: EditingState) { readers { $0[editingState.id] = nil } }

    func objectID(_ id: PersistentIdentifier) -> NSManagedObjectID? {
        if case .managedObjectID(let id) = id.id.backing, id.persistentStore === store { return id }
        guard !id.isTemporary, id.id.backing.uri.scheme == "x-coredata" else { return nil }
        return coordinator.managedObjectID(forURIRepresentation: id.id.backing.uri)
    }

    private func snapshot(_ object: NSManagedObject, _ context: NSManagedObjectContext) throws -> DefaultSnapshot {
        let name = object.entity.name ?? ""
        guard let type = schema.type(named: name) else { throw SwiftDataError.unknownSchema }
        var snapshot = DefaultSnapshot(PersistentIdentifier(object.objectID), type)
        for attribute in _TypeSchema.of(type).attributes where !attribute.isEphemeral {
            if let value = try attribute.value(object.value(forKey: attribute.name)) { snapshot.values[attribute.name] = value }
        }
        nonisolated(unsafe) let kept = object
        snapshot.more = { name in
            context.performAndWait {
                switch kept.value(forKey: name) {
                case let one as NSManagedObject: [PersistentIdentifier(one.objectID)]
                case let many as NSSet: many.compactMap { ($0 as? NSManagedObject).map { PersistentIdentifier($0.objectID) } }.sorted()
                default: []
                }
            }
        }
        return snapshot
    }

    private func request<T: PersistentModel>(_ descriptor: FetchDescriptor<T>) throws -> NSFetchRequest<NSFetchRequestResult> {
        let request = NSFetchRequest<NSFetchRequestResult>(entityName: _entityName(T.self))
        request.predicate = try descriptor.predicate.map { try _PredicateConverter(self).convert($0) }
        request.sortDescriptors = try descriptor.sortBy.map { sort in
            guard let path = sort.keyPath, let key = _PredicateConverter.key(path, in: T.self) else { throw SwiftDataError.unsupportedSortDescriptor }
            let isAscending = sort.order == .forward
            return switch sort.stringComparator {
            case .some(.localizedStandard): NSSortDescriptor(key: key, ascending: isAscending, selector: #selector(NSString.localizedStandardCompare(_:)))
            case .some(.localized): NSSortDescriptor(key: key, ascending: isAscending, selector: #selector(NSString.localizedCompare(_:)))
            default: NSSortDescriptor(key: key, ascending: isAscending)
            }
        }
        if let limit = descriptor.fetchLimit { request.fetchLimit = limit }
        if let offset = descriptor.fetchOffset { request.fetchOffset = offset }
        return request
    }

    func check<T: PersistentModel>(_ descriptor: FetchDescriptor<T>) throws { _ = try request(descriptor) }

    public func fetch<T>(_ request: DataStoreFetchRequest<T>) throws -> DataStoreFetchResult<T, DefaultSnapshot> where T: PersistentModel {
        let context = reader(request.editingState), fetch = try self.request(request.descriptor)
        fetch.returnsObjectsAsFaults = false
        fetch.shouldRefreshRefetchedObjects = true
        fetch.relationshipKeyPathsForPrefetching = request.descriptor.relationshipKeyPathsForPrefetching.compactMap { _PredicateConverter.key($0, in: T.self) }
        let snapshots = try context.performAndWait { try context.fetch(fetch).compactMap { $0 as? NSManagedObject }.map { try snapshot($0, context) } }
        return DataStoreFetchResult(descriptor: request.descriptor, fetchedSnapshots: snapshots)
    }

    public func fetchCount<T>(_ request: DataStoreFetchRequest<T>) throws -> Int where T: PersistentModel {
        let context = reader(request.editingState), fetch = try self.request(request.descriptor)
        return try context.performAndWait { try context.count(for: fetch) }
    }

    public func fetchIdentifiers<T>(_ request: DataStoreFetchRequest<T>) throws -> [PersistentIdentifier] where T: PersistentModel {
        let context = reader(request.editingState), fetch = try self.request(request.descriptor)
        fetch.resultType = .managedObjectIDResultType
        return try context.performAndWait { try context.fetch(fetch).compactMap { ($0 as? NSManagedObjectID).map { PersistentIdentifier($0) } } }
    }

    public func cachedSnapshots(for persistentIdentifiers: [PersistentIdentifier], editingState: EditingState) throws -> [PersistentIdentifier: DefaultSnapshot] {
        let context = reader(editingState)
        return try context.performAndWait {
            try persistentIdentifiers.reduce(into: [:]) { found, id in
                guard let objectID = objectID(id), let object = try? context.existingObject(with: objectID) else { return }
                found[id] = try snapshot(object, context)
            }
        }
    }

    // MARK: Saving

    func takeReplaced() -> Set<PersistentIdentifier> { replaced { all in defer { all = [] }; return all } }

    /// An object that a new one would be the same as, by what has to be different in every one.
    private func same(as snapshot: DefaultSnapshot, _ entity: NSEntityDescription, _ values: [String: Any], _ objects: [PersistentIdentifier: NSManagedObject],
                      _ context: NSManagedObjectContext) throws -> NSManagedObject? {
        var each: NSEntityDescription? = entity
        while let level = each {
            for constraint in level.uniquenessConstraints {
                let names = constraint.compactMap { $0 as? String ?? ($0 as? NSPropertyDescription)?.name }
                var parts: [NSPredicate] = []
                for name in names {
                    let value: Any? = entity.relationshipsByName[name] == nil ? values[name]
                        : snapshot.related(name).first.flatMap { id in objects[id] ?? objectID(id).map { context.object(with: $0) } }
                    // (nothing isn't the same as nothing)
                    guard let value else { break }
                    parts.append(NSPredicate(format: "%K == %@", name, value as! CVarArg))
                }
                guard parts.count == names.count else { continue }
                let fetch = NSFetchRequest<NSManagedObject>(entityName: level.name ?? "")
                fetch.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: parts)
                if let found = try context.fetch(fetch).first(where: { !$0.isDeleted }) { return found }
            }
            each = level.superentity
        }
        return nil
    }

    public func save(_ request: DataStoreSaveChangesRequest<DefaultSnapshot>) throws -> DataStoreSaveChangesResult<DefaultSnapshot> {
        let context = newContext()
        context.transactionAuthor = request.editingState.author
        context.mergePolicy = NSMergePolicy.mergeByPropertyObjectTrump
        let result = try context.performAndWait { () -> DataStoreSaveChangesResult<DefaultSnapshot> in
            var objects: [PersistentIdentifier: NSManagedObject] = [:], found = Set<PersistentIdentifier>()
            func object(_ id: PersistentIdentifier) -> NSManagedObject? {
                if let object = objects[id] { return object }
                guard let objectID = objectID(id), let object = try? context.existingObject(with: objectID) else { return nil }
                objects[id] = object
                return object
            }
            func stored(_ snapshot: DefaultSnapshot, only names: Set<String>? = nil) throws -> [String: Any] {
                var values: [String: Any] = [:]
                for attribute in _TypeSchema.of(snapshot.type).attributes where !attribute.isEphemeral && names?.contains(attribute.name) != false {
                    values[attribute.name] = try attribute.stored(snapshot.values[attribute.name]) ?? NSNull()
                }
                return values
            }
            func write(_ values: [String: Any], to object: NSManagedObject) {
                for (name, value) in values {
                    let new = value is NSNull ? nil : value as AnyObject, old = object.value(forKey: name) as AnyObject?
                    if !(new?.isEqual(old) ?? (old == nil)) { object.setValue(new, forKey: name) }
                }
            }
            for snapshot in request.deleted {
                guard let object = object(snapshot.persistentIdentifier) else { continue }
                // (macOS deletes a model though a rule of its denies that)
                for (name, relationship) in object.entity.relationshipsByName where relationship.deleteRule == .denyDeleteRule { object.setValue(nil, forKey: name) }
                context.delete(object)
            }
            for snapshot in request.updated {
                guard let object = object(snapshot.persistentIdentifier) else { continue }
                write(try stored(snapshot, only: snapshot.changed), to: object)
            }
            for snapshot in request.inserted {
                guard let entity = model.entitiesByName[snapshot.persistentIdentifier.entityName] else { throw SwiftDataError.unknownSchema }
                let values = try stored(snapshot)
                let old = try same(as: snapshot, entity, values.filter { !($0.value is NSNull) }, objects, context)
                if old != nil { found.insert(snapshot.persistentIdentifier) }
                let object = old ?? NSManagedObject(entity: entity, insertInto: context)
                objects[snapshot.persistentIdentifier] = object
                write(values, to: object)
            }
            for snapshot in request.inserted + request.updated {
                guard let object = objects[snapshot.persistentIdentifier] else { continue }
                for (name, relationship) in object.entity.relationshipsByName where snapshot.changed?.contains(name) != false {
                    var others = Set(snapshot.related(name).compactMap(object(_:)))
                    if relationship.isToMany {
                        let now = object.value(forKey: name) as? Set<NSManagedObject> ?? []
                        // (one that took another's place has what that had, too)
                        if found.contains(snapshot.persistentIdentifier) { others.formUnion(now) }
                        if others != now { object.setValue(others as NSSet, forKey: name) }
                    } else if object.value(forKey: name) as? NSManagedObject != others.first {
                        object.setValue(others.first, forKey: name)
                    }
                }
            }
            if context.hasChanges { try context.save() }
            let remapped = Dictionary(uniqueKeysWithValues: request.inserted.compactMap { snapshot in
                objects[snapshot.persistentIdentifier].map { (snapshot.persistentIdentifier, PersistentIdentifier($0.objectID)) }
            })
            replaced { $0 = Set(found.compactMap { remapped[$0] }) }
            return DataStoreSaveChangesResult(for: identifier, remappedIdentifiers: remapped)
        }
        // what the context reads from now on is what it saved
        if let reader = readers({ $0[request.editingState.id] }) { reader.performAndWait { reader.refreshAllObjects() } }
        return result
    }

    public func delete<T>(_ request: DataStoreBatchDeleteRequest<T>) throws where T: PersistentModel {
        let fetch = NSFetchRequest<NSFetchRequestResult>(entityName: _entityName(T.self))
        fetch.predicate = try request.predicate.map { try _PredicateConverter(self).convert($0) }
        fetch.includesSubentities = request.includeSubclasses
        let context = newContext()
        context.transactionAuthor = request.editingState.author
        _ = try context.performAndWait { try context.execute(NSBatchDeleteRequest(fetchRequest: fetch)) }
    }

    public func erase() throws {
        readers { $0 = [:] }
        do {
            try coordinator.remove(store)
            if !configuration.isStoredInMemoryOnly { try coordinator.destroyPersistentStore(at: configuration.url, ofType: NSSQLiteStoreType, options: nil) }
        } catch { throw SwiftDataError.loadIssueModelContainer }
        try open()
    }
}

extension DefaultStore: @unchecked Sendable {}

extension MigrationStage {
    var from: any VersionedSchema.Type {
        switch self {
        case .lightweight(let from, _), .custom(let from, _, _, _): from
        }
    }
    var to: any VersionedSchema.Type {
        switch self {
        case .lightweight(_, let to), .custom(_, let to, _, _): to
        }
    }
}

// MARK: - The managed object model

extension Schema {
    /// Core Data's model of the schema.
    func managedModel() throws -> NSManagedObjectModel {
        let model = NSManagedObjectModel(), made = entities.reduce(into: [String: NSEntityDescription]()) { made, entity in
            let description = NSEntityDescription()
            (description.name, description.managedObjectClassName) = (entity.name, "NSManagedObject")
            made[entity.name] = description
        }
        for entity in entities {
            let description = made[entity.name]!
            let inherited = Set(entity.inheritedProperties.map(\.name))
            description.properties = try entity.storedProperties.filter { !inherited.contains($0.name) }.compactMap { property -> NSPropertyDescription? in
                if let attribute = property as? Attribute { return try attribute.description() }
                guard let relationship = property as? Relationship, let destination = made[relationship.destination] else { return nil }
                let result = NSRelationshipDescription()
                result.name = relationship.name
                result.destinationEntity = destination
                result.isOptional = relationship.isOptional
                result.minCount = relationship.isToOneRelationship ? 0 : relationship.minimumModelCount ?? 0
                result.maxCount = relationship.isToOneRelationship ? 1 : relationship.maximumModelCount ?? 0
                result.deleteRule = switch relationship.deleteRule {
                case .noAction: .noActionDeleteRule
                case .nullify: .nullifyDeleteRule
                case .cascade: .cascadeDeleteRule
                case .deny: .denyDeleteRule
                }
                if !relationship.originalName.isEmpty, relationship.originalName != relationship.name { result.renamingIdentifier = relationship.originalName }
                result.versionHashModifier = relationship.hashModifier
                return result
            }
        }
        for entity in entities {
            let description = made[entity.name]!
            for relationship in entity.relationships {
                guard let inverse = relationship.inverseName, let mine = description.propertiesByName[relationship.name] as? NSRelationshipDescription else { continue }
                mine.inverseRelationship = made[relationship.destination]?.propertiesByName[inverse] as? NSRelationshipDescription
            }
            description.subentities = entity.subentities.sorted { $0.name < $1.name }.compactMap { made[$0.name] }
        }
        model.entities = entities.map { made[$0.name]! }
        for entity in entities {
            let description = made[entity.name]!, above = entity.superentity?.uniquenessConstraints ?? []
            let constraints = entity.uniquenessConstraints.filter { !above.contains($0) }
            if !constraints.isEmpty { description.uniquenessConstraints = constraints }
            description.indexes = entity.indices.compactMap { index in
                let kind = index.first == "rtree" ? "RTree" : "Binary", names = index.first == "rtree" || index.first == "binary" ? Array(index.dropFirst()) : index
                let elements = names.compactMap { name in
                    description.propertiesByName[name].map { NSFetchIndexElementDescription(property: $0, collationType: kind == "RTree" ? .rTree : .binary) }
                }
                return elements.count == names.count && !names.isEmpty ? NSFetchIndexDescription(name: "SwiftDataIndexOn\(kind)\(names.joined())", elements: elements) : nil
            }
            for index in entity.indices where index.count == 2 && index[0] == "binary" { description.propertiesByName[index[1]]?.isIndexed = true }
        }
        model.versionIdentifiers = [version.description]
        return model
    }
}

extension Schema.Attribute {
    /// (all the parts of something that may be missing may be)
    fileprivate func description(mayBeMissing: Bool = false) throws -> NSAttributeDescription {
        let result: NSAttributeDescription
        if let composite = self as? Schema.CompositeAttribute {
            let description = NSCompositeAttributeDescription()
            description.elements = try composite.properties.map { try $0.description(mayBeMissing: mayBeMissing || isOptional) }
            result = description
        } else {
            result = NSAttributeDescription()
            result.attributeType = isTransformable ? .transformableAttributeType : _attributeType(valueType) ?? .binaryDataAttributeType
            if isTransformable { result.valueTransformerName = options.first { $0._isTransformable }?._tranformableName }
        }
        result.name = name
        result.isOptional = isOptional || mayBeMissing
        // (a literal may have come as an array of anything)
        if let defaultValue, let stored = try stored(_open(valueType, Typed(defaultValue)) ?? defaultValue) { result.defaultValue = _unwrapped(valueType) is any UnsignedInteger.Type ? defaultValue : stored }
        result.isTransient = isEphemeral
        for option in options {
            if option._storeExternally { result.allowsExternalBinaryDataStorage = true }
            if option._allowsCloudEncryption { result.allowsCloudEncryption = true }
            if option._tombstone { result.preservesValueInHistoryOnDeletion = true }
            if option._spotlight { result.isIndexedBySpotlight = true }
        }
        if !originalName.isEmpty, originalName != name { result.renamingIdentifier = originalName }
        result.versionHashModifier = hashModifier
        return result
    }
}
