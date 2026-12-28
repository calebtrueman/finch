// SPDX-License-Identifier: MIT OR Apache-2.0
// finch-coredata-overlay-test: CoreData's Swift side (its error codes, attribute types, store types,
// coordinator, container and context calls) and requests for a store's persistent history
// (diff Apple's and Finch's). The codes' list is from tools/gen-coredata-errors.py's.
import CoreData

func image() -> String {
    var info = Dl_info()
    dladdr(unsafeBitCast(NSManagedObjectContext.self as AnyClass, to: UnsafeRawPointer.self), &info)
    return String(cString: info.dli_fname)
}

func codes() {
    let all: [(String, CocoaError.Code)] = [
        ("managedObjectValidation", .managedObjectValidation),
        ("validationMultipleErrors", .validationMultipleErrors),
        ("validationRelationshipLacksMinimumCount", .validationRelationshipLacksMinimumCount),
        ("validationRelationshipExceedsMaximumCount", .validationRelationshipExceedsMaximumCount),
        ("validationRelationshipDeniedDelete", .validationRelationshipDeniedDelete),
        ("validationNumberTooLarge", .validationNumberTooLarge),
        ("validationNumberTooSmall", .validationNumberTooSmall),
        ("validationDateTooLate", .validationDateTooLate),
        ("validationDateTooSoon", .validationDateTooSoon),
        ("validationInvalidDate", .validationInvalidDate),
        ("validationStringTooLong", .validationStringTooLong),
        ("validationStringTooShort", .validationStringTooShort),
        ("validationStringPatternMatching", .validationStringPatternMatching),
        ("managedObjectContextLocking", .managedObjectContextLocking),
        ("persistentStoreCoordinatorLocking", .persistentStoreCoordinatorLocking),
        ("managedObjectReferentialIntegrity", .managedObjectReferentialIntegrity),
        ("managedObjectExternalRelationship", .managedObjectExternalRelationship),
        ("managedObjectMerge", .managedObjectMerge),
        ("managedObjectConstraintMerge", .managedObjectConstraintMerge),
        ("persistentStoreInvalidType", .persistentStoreInvalidType),
        ("persistentStoreTypeMismatch", .persistentStoreTypeMismatch),
        ("persistentStoreIncompatibleSchema", .persistentStoreIncompatibleSchema),
        ("persistentStoreSave", .persistentStoreSave),
        ("persistentStoreIncompleteSave", .persistentStoreIncompleteSave),
        ("persistentStoreSaveConflicts", .persistentStoreSaveConflicts),
        ("coreData", .coreData),
        ("persistentStoreOperation", .persistentStoreOperation),
        ("persistentStoreOpen", .persistentStoreOpen),
        ("persistentStoreTimeout", .persistentStoreTimeout),
        ("persistentStoreUnsupportedRequestType", .persistentStoreUnsupportedRequestType),
        ("persistentStoreIncompatibleVersionHash", .persistentStoreIncompatibleVersionHash),
        ("migration", .migration),
        ("migrationCancelled", .migrationCancelled),
        ("migrationMissingSourceModel", .migrationMissingSourceModel),
        ("migrationMissingMappingModel", .migrationMissingMappingModel),
        ("migrationManagerSourceStore", .migrationManagerSourceStore),
        ("migrationManagerDestinationStore", .migrationManagerDestinationStore),
        ("entityMigrationPolicy", .entityMigrationPolicy),
        ("sqlite", .sqlite),
        ("inferredMappingModel", .inferredMappingModel),
        ("externalRecordImport", .externalRecordImport),
        ("managedObjectValidationError", .managedObjectValidationError),
        ("validationMultipleErrorsError", .validationMultipleErrorsError),
        ("validationMissingMandatoryPropertyError", .validationMissingMandatoryPropertyError),
        ("validationRelationshipLacksMinimumCountError", .validationRelationshipLacksMinimumCountError),
        ("validationRelationshipExceedsMaximumCountError", .validationRelationshipExceedsMaximumCountError),
        ("validationRelationshipDeniedDeleteError", .validationRelationshipDeniedDeleteError),
        ("validationNumberTooLargeError", .validationNumberTooLargeError),
        ("validationNumberTooSmallError", .validationNumberTooSmallError),
        ("validationDateTooLateError", .validationDateTooLateError),
        ("validationDateTooSoonError", .validationDateTooSoonError),
        ("validationInvalidDateError", .validationInvalidDateError),
        ("validationStringTooLongError", .validationStringTooLongError),
        ("validationStringTooShortError", .validationStringTooShortError),
        ("validationStringPatternMatchingError", .validationStringPatternMatchingError),
        ("managedObjectContextLockingError", .managedObjectContextLockingError),
        ("persistentStoreCoordinatorLockingError", .persistentStoreCoordinatorLockingError),
        ("managedObjectReferentialIntegrityError", .managedObjectReferentialIntegrityError),
        ("managedObjectExternalRelationshipError", .managedObjectExternalRelationshipError),
        ("managedObjectMergeError", .managedObjectMergeError),
        ("managedObjectConstraintMergeError", .managedObjectConstraintMergeError),
        ("persistentStoreInvalidTypeError", .persistentStoreInvalidTypeError),
        ("persistentStoreTypeMismatchError", .persistentStoreTypeMismatchError),
        ("persistentStoreIncompatibleSchemaError", .persistentStoreIncompatibleSchemaError),
        ("persistentStoreSaveError", .persistentStoreSaveError),
        ("persistentStoreIncompleteSaveError", .persistentStoreIncompleteSaveError),
        ("persistentStoreSaveConflictsError", .persistentStoreSaveConflictsError),
        ("coreDataError", .coreDataError),
        ("persistentStoreOperationError", .persistentStoreOperationError),
        ("persistentStoreOpenError", .persistentStoreOpenError),
        ("persistentStoreTimeoutError", .persistentStoreTimeoutError),
        ("persistentStoreUnsupportedRequestTypeError", .persistentStoreUnsupportedRequestTypeError),
        ("persistentStoreIncompatibleVersionHashError", .persistentStoreIncompatibleVersionHashError),
        ("migrationError", .migrationError),
        ("migrationCancelledError", .migrationCancelledError),
        ("migrationMissingSourceModelError", .migrationMissingSourceModelError),
        ("migrationMissingMappingModelError", .migrationMissingMappingModelError),
        ("migrationManagerSourceStoreError", .migrationManagerSourceStoreError),
        ("migrationManagerDestinationStoreError", .migrationManagerDestinationStoreError),
        ("entityMigrationPolicyError", .entityMigrationPolicyError),
        ("sqliteError", .sqliteError),
        ("inferredMappingModelError", .inferredMappingModelError),
        ("externalRecordImportError", .externalRecordImportError),
    ]
    for (name, code) in all { print("code", name, code.rawValue) }
    let errors: [(String, CocoaError.Code)] = [
        ("managedObjectValidation", CocoaError.managedObjectValidation),
        ("validationMultipleErrors", CocoaError.validationMultipleErrors),
        ("validationMissingMandatoryProperty", CocoaError.validationMissingMandatoryProperty),
        ("validationRelationshipLacksMinimumCount", CocoaError.validationRelationshipLacksMinimumCount),
        ("validationRelationshipExceedsMaximumCount", CocoaError.validationRelationshipExceedsMaximumCount),
        ("validationRelationshipDeniedDelete", CocoaError.validationRelationshipDeniedDelete),
        ("validationNumberTooLarge", CocoaError.validationNumberTooLarge),
        ("validationNumberTooSmall", CocoaError.validationNumberTooSmall),
        ("validationDateTooLate", CocoaError.validationDateTooLate),
        ("validationDateTooSoon", CocoaError.validationDateTooSoon),
        ("validationInvalidDate", CocoaError.validationInvalidDate),
        ("validationStringTooLong", CocoaError.validationStringTooLong),
        ("validationStringTooShort", CocoaError.validationStringTooShort),
        ("validationStringPatternMatching", CocoaError.validationStringPatternMatching),
        ("managedObjectContextLocking", CocoaError.managedObjectContextLocking),
        ("persistentStoreCoordinatorLocking", CocoaError.persistentStoreCoordinatorLocking),
        ("managedObjectReferentialIntegrity", CocoaError.managedObjectReferentialIntegrity),
        ("managedObjectExternalRelationship", CocoaError.managedObjectExternalRelationship),
        ("managedObjectMerge", CocoaError.managedObjectMerge),
        ("managedObjectConstraintMerge", CocoaError.managedObjectConstraintMerge),
        ("persistentStoreInvalidType", CocoaError.persistentStoreInvalidType),
        ("persistentStoreTypeMismatch", CocoaError.persistentStoreTypeMismatch),
        ("persistentStoreIncompatibleSchema", CocoaError.persistentStoreIncompatibleSchema),
        ("persistentStoreSave", CocoaError.persistentStoreSave),
        ("persistentStoreIncompleteSave", CocoaError.persistentStoreIncompleteSave),
        ("persistentStoreSaveConflicts", CocoaError.persistentStoreSaveConflicts),
        ("coreData", CocoaError.coreData),
        ("persistentStoreOperation", CocoaError.persistentStoreOperation),
        ("persistentStoreOpen", CocoaError.persistentStoreOpen),
        ("persistentStoreTimeout", CocoaError.persistentStoreTimeout),
        ("persistentStoreUnsupportedRequestType", CocoaError.persistentStoreUnsupportedRequestType),
        ("persistentStoreIncompatibleVersionHash", CocoaError.persistentStoreIncompatibleVersionHash),
        ("migration", CocoaError.migration),
        ("migrationCancelled", CocoaError.migrationCancelled),
        ("migrationMissingSourceModel", CocoaError.migrationMissingSourceModel),
        ("migrationMissingMappingModel", CocoaError.migrationMissingMappingModel),
        ("migrationManagerSourceStore", CocoaError.migrationManagerSourceStore),
        ("migrationManagerDestinationStore", CocoaError.migrationManagerDestinationStore),
        ("entityMigrationPolicy", CocoaError.entityMigrationPolicy),
        ("sqlite", CocoaError.sqlite),
        ("inferredMappingModel", CocoaError.inferredMappingModel),
        ("externalRecordImport", CocoaError.externalRecordImport),
        ("managedObjectValidationError", CocoaError.managedObjectValidationError),
        ("validationMultipleErrorsError", CocoaError.validationMultipleErrorsError),
        ("validationMissingMandatoryPropertyError", CocoaError.validationMissingMandatoryPropertyError),
        ("validationRelationshipLacksMinimumCountError", CocoaError.validationRelationshipLacksMinimumCountError),
        ("validationRelationshipExceedsMaximumCountError", CocoaError.validationRelationshipExceedsMaximumCountError),
        ("validationRelationshipDeniedDeleteError", CocoaError.validationRelationshipDeniedDeleteError),
        ("validationNumberTooLargeError", CocoaError.validationNumberTooLargeError),
        ("validationNumberTooSmallError", CocoaError.validationNumberTooSmallError),
        ("validationDateTooLateError", CocoaError.validationDateTooLateError),
        ("validationDateTooSoonError", CocoaError.validationDateTooSoonError),
        ("validationInvalidDateError", CocoaError.validationInvalidDateError),
        ("validationStringTooLongError", CocoaError.validationStringTooLongError),
        ("validationStringTooShortError", CocoaError.validationStringTooShortError),
        ("validationStringPatternMatchingError", CocoaError.validationStringPatternMatchingError),
        ("managedObjectContextLockingError", CocoaError.managedObjectContextLockingError),
        ("persistentStoreCoordinatorLockingError", CocoaError.persistentStoreCoordinatorLockingError),
        ("managedObjectReferentialIntegrityError", CocoaError.managedObjectReferentialIntegrityError),
        ("managedObjectExternalRelationshipError", CocoaError.managedObjectExternalRelationshipError),
        ("managedObjectMergeError", CocoaError.managedObjectMergeError),
        ("managedObjectConstraintMergeError", CocoaError.managedObjectConstraintMergeError),
        ("persistentStoreInvalidTypeError", CocoaError.persistentStoreInvalidTypeError),
        ("persistentStoreTypeMismatchError", CocoaError.persistentStoreTypeMismatchError),
        ("persistentStoreIncompatibleSchemaError", CocoaError.persistentStoreIncompatibleSchemaError),
        ("persistentStoreSaveError", CocoaError.persistentStoreSaveError),
        ("persistentStoreIncompleteSaveError", CocoaError.persistentStoreIncompleteSaveError),
        ("persistentStoreSaveConflictsError", CocoaError.persistentStoreSaveConflictsError),
        ("coreDataError", CocoaError.coreDataError),
        ("persistentStoreOperationError", CocoaError.persistentStoreOperationError),
        ("persistentStoreOpenError", CocoaError.persistentStoreOpenError),
        ("persistentStoreTimeoutError", CocoaError.persistentStoreTimeoutError),
        ("persistentStoreUnsupportedRequestTypeError", CocoaError.persistentStoreUnsupportedRequestTypeError),
        ("persistentStoreIncompatibleVersionHashError", CocoaError.persistentStoreIncompatibleVersionHashError),
        ("migrationError", CocoaError.migrationError),
        ("migrationCancelledError", CocoaError.migrationCancelledError),
        ("migrationMissingSourceModelError", CocoaError.migrationMissingSourceModelError),
        ("migrationMissingMappingModelError", CocoaError.migrationMissingMappingModelError),
        ("migrationManagerSourceStoreError", CocoaError.migrationManagerSourceStoreError),
        ("migrationManagerDestinationStoreError", CocoaError.migrationManagerDestinationStoreError),
        ("entityMigrationPolicyError", CocoaError.entityMigrationPolicyError),
        ("sqliteError", CocoaError.sqliteError),
        ("inferredMappingModelError", CocoaError.inferredMappingModelError),
        ("externalRecordImportError", CocoaError.externalRecordImportError),
    ]
    for (name, code) in errors { print("error", name, code.rawValue) }
    let info: [String: Any] = [NSValidationKeyErrorKey: "name", NSValidationValueErrorKey: 3, NSAffectedObjectsErrorKey: ["o"], NSValidationPredicateErrorKey: NSPredicate(value: true)]
    let error = CocoaError(.validationNumberTooLarge, userInfo: info)
    print("info", error.validationKey ?? "nil", error.validationValue ?? "nil", error.affectedObjects?.count ?? -1, error.validationPredicate ?? "nil", error.affectedStores == nil, error.persistentStoreSaveConflicts == nil)
}

func attribute(_ name: String, _ type: NSAttributeDescription.AttributeType) -> NSAttributeDescription {
    let attribute = NSAttributeDescription()
    (attribute.name, attribute.type, attribute.isOptional) = (name, type, true)
    return attribute
}

func types() {
    let types: [NSAttributeDescription.AttributeType] = [.undefined, .integer16, .integer32, .integer64, .decimal, .double, .float, .string, .boolean, .date, .binaryData, .uuid, .uri, .transformable, .objectID, .composite]
    print("types", types.map(\.rawValue.rawValue), attribute("a", .uuid).attributeType.rawValue)
    print("stores", NSPersistentStore.StoreType.sqlite.rawValue, NSPersistentStore.StoreType.inMemory.rawValue, NSPersistentStore.StoreType.binary.rawValue, NSPersistentStore.StoreType.xml.rawValue)
    print("queues", NSManagedObjectContext.ConcurrencyType.mainQueue.rawValue.rawValue, NSManagedObjectContext.ConcurrencyType.privateQueue.rawValue.rawValue)
    print("notices", NSManagedObjectContext.willSaveObjectsNotification.rawValue, NSManagedObjectContext.didSaveObjectIDsNotification.rawValue, NSManagedObjectContext.NotificationKey.deletedObjectIDs.rawValue)
}

func model() -> NSManagedObjectModel {
    let entity = NSEntityDescription()
    entity.name = "T"
    entity.properties = [attribute("name", .string), attribute("number", .integer64)]
    let model = NSManagedObjectModel()
    model.entities = [entity]
    return model
}

func stores(_ directory: URL) async throws {
    let first = directory.appendingPathComponent("first.sqlite"), second = directory.appendingPathComponent("second.sqlite"), third = directory.appendingPathComponent("third.xml")
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model())
    let store = try coordinator.addPersistentStore(type: .sqlite, at: first)
    try NSPersistentStoreCoordinator.setMetadata(["mine": "yes"].merging(coordinator.metadata(for: store)) { a, _ in a }, type: .sqlite, at: first)
    print("metadata", try NSPersistentStoreCoordinator.metadataForPersistentStore(type: .sqlite, at: first)["mine"] ?? "nil")
    let context = NSManagedObjectContext(.privateQueue)
    context.persistentStoreCoordinator = coordinator
    let id: NSManagedObjectID = try await context.perform {
        let object = NSEntityDescription.insertNewObject(forEntityName: "T", into: context)
        object.setValue("one", forKey: "name")
        try context.save()
        return object.objectID
    }
    print("id", coordinator.managedObjectID(for: id.uriRepresentation().absoluteString) == id)
    print("performed", coordinator.performAndWait { coordinator.persistentStores.count }, await coordinator.perform { coordinator.persistentStores.count })
    let moved = try coordinator.migratePersistentStore(store, to: second, type: .sqlite)
    print("migrated", moved.type, coordinator.persistentStores.count, moved.url == second)
    _ = try coordinator.migratePersistentStore(moved, to: third, type: .xml)
    print("then", coordinator.persistentStores.map(\.type))

    let container = NSPersistentContainer(name: "T", managedObjectModel: model())
    container.persistentStoreDescriptions = [NSPersistentStoreDescription(url: second)]
    container.loadPersistentStores { _, error in print("loaded", error == nil) }
    print("task", try await container.performBackgroundTask { context in
        try context.fetch(NSFetchRequest<NSManagedObject>(entityName: "T")).map { $0.value(forKey: "name") as? String ?? "nil" }
    })
}

func history(_ directory: URL) throws {
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model())
    let store = try coordinator.addPersistentStore(type: .sqlite, at: directory.appendingPathComponent("history.sqlite"), options: [NSPersistentHistoryTrackingKey: true, NSPersistentStoreRemoteChangeNotificationPostOptionKey: true])
    var remote = 0
    let observer = NotificationCenter.default.addObserver(forName: .NSPersistentStoreRemoteChange, object: coordinator, queue: nil) { note in
        remote += 1
        precondition(note.userInfo?[NSPersistentHistoryTokenKey] is NSPersistentHistoryToken && note.userInfo?[NSStoreUUIDKey] as? String == store.identifier)
    }
    let context = NSManagedObjectContext(.mainQueue)
    context.persistentStoreCoordinator = coordinator
    func result(_ request: NSPersistentHistoryChangeRequest) -> Any? {
        do { return (try context.execute(request) as? NSPersistentHistoryResult)?.result } catch {
            print("  failed", (error as NSError).code)
            return nil
        }
    }
    for author in [nil, "me", nil, "me"] {
        context.transactionAuthor = author
        NSEntityDescription.insertNewObject(forEntityName: "T", into: context).setValue(author, forKey: "name")
        try context.save()
    }
    for type in [NSPersistentHistoryResultType.statusOnly, .objectIDs, .count, .transactionsOnly, .changesOnly, .transactionsAndChanges] {
        let request = NSPersistentHistoryChangeRequest.fetchHistory(after: nil as NSPersistentHistoryToken?)
        request.resultType = type
        let value = result(request)
        if let list = value as? [NSPersistentHistoryTransaction] { print("type", type.rawValue, list.map { "\($0.transactionNumber) \($0.author ?? "nil") \($0.changes?.count ?? -1)" }) }
        else if let list = value as? [NSPersistentHistoryChange] { print("type", type.rawValue, list.map { "\($0.changeType.rawValue) \($0.changedObjectID.uriRepresentation().lastPathComponent)" }.sorted()) }
        else if let number = value as? NSNumber { print("type", type.rawValue, number) }
        else { print("type", type.rawValue, value.map { ($0 as? [String: Any])?.keys.sorted() ?? ["\(($0 as? [Any])?.count ?? -1)"] } ?? ["nil"]) }
    }
    for entity in [NSPersistentHistoryTransaction.entityDescription(with: context), NSPersistentHistoryChange.entityDescription(with: context)] {
        print("entity", entity?.name ?? "nil", entity?.propertiesByName.keys.sorted() ?? [])
    }
    for format in ["author == 'me'", "author == nil", "transactionNumber > 2", "timestamp > %@"] {
        let fetch = NSFetchRequest<NSFetchRequestResult>()
        fetch.entity = NSPersistentHistoryTransaction.entityDescription(with: context)
        fetch.predicate = NSPredicate(format: format, argumentArray: [Date.distantPast])
        print("where", format, (result(NSPersistentHistoryChangeRequest.fetchHistory(withFetch: fetch)) as? [Any])?.count ?? -1)
    }
    let all = result(.fetchHistory(after: .distantPast)) as? [NSPersistentHistoryTransaction] ?? []
    print("all", all.count, "after the second", (result(.fetchHistory(after: all[1].token)) as? [Any])?.count ?? -1, "after the last", (result(.fetchHistory(after: all[3])) as? [Any])?.count ?? -1)
    print("current", coordinator.currentPersistentHistoryToken(fromStores: nil) == all[3].token, coordinator.currentPersistentHistoryToken(fromStores: [store]) == all[0].token)
    let archived = try NSKeyedArchiver.archivedData(withRootObject: all[1].token, requiringSecureCoding: true)
    print("archived", try NSKeyedUnarchiver.unarchivedObject(ofClass: NSPersistentHistoryToken.self, from: archived) == all[1].token)
    _ = result(.deleteHistory(before: all[2].token))
    print("left", (result(.fetchHistory(after: .distantPast)) as? [NSPersistentHistoryTransaction])?.map(\.transactionNumber) ?? [])
    print("expired", result(.fetchHistory(after: all[0].token)) == nil)
    _ = result(.deleteHistory(before: .distantFuture))
    print("gone", (result(.fetchHistory(after: .distantPast)) as? [Any])?.count ?? -1)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
    print("told of remote changes", remote)
    NotificationCenter.default.removeObserver(observer)
}

print("CoreData", image())
codes()
types()
let directory = FileManager.default.temporaryDirectory.appendingPathComponent("finch-coredata-overlay-\(getpid())")
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: directory) }
try await stores(directory)
try history(directory)
