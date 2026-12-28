// SPDX-License-Identifier: MIT OR Apache-2.0
//
// The rest of CoreData's Swift interface: coordinators, attribute and concurrency types, the
// keys of a context's notifications, and what an error says.

import Foundation

@_silgen_name("CDCoordinatorPerformBlock")
private func _finchPerform(_ coordinator: NSPersistentStoreCoordinator, _ block: @escaping @convention(block) () -> Void)

@_silgen_name("CDCoordinatorPerformBlockAndWait")
private func _finchPerformAndWait(_ coordinator: NSPersistentStoreCoordinator, _ block: @convention(block) () -> Void)

// MARK: - Coordinators

@available(macOS 12.0, *)
extension NSMigrationManager {
    public func migrateStore(from sourceURL: URL, type sourceType: NSPersistentStore.StoreType, options sourceOptions: [AnyHashable: Any]? = nil,
                             mapping: NSMappingModel, to destinationURL: URL, type destinationType: NSPersistentStore.StoreType,
                             options destinationOptions: [AnyHashable: Any]? = nil) throws {
        try migrateStore(from: sourceURL, sourceType: sourceType.rawValue, options: sourceOptions, with: mapping,
                         toDestinationURL: destinationURL, destinationType: destinationType.rawValue, destinationOptions: destinationOptions)
    }
}

@available(macOS 15, *)
extension NSPersistentStoreCoordinator {
    /// The id that a string of one (its URI's) is of.
    public func managedObjectID(for string: String) -> NSManagedObjectID? {
        URL(string: string).flatMap { managedObjectID(forURIRepresentation: $0) }
    }
}

@available(macOS 12.0, *)
extension NSPersistentStoreCoordinator {
    public class func registerStoreClass(_ storeClass: AnyClass?, type: NSPersistentStore.StoreType) {
        registerStoreClass(storeClass, forStoreType: type.rawValue)
    }

    public class func metadataForPersistentStore(type storeType: NSPersistentStore.StoreType, at storeURL: URL,
                                                 options: [AnyHashable: Any]? = nil) throws -> [String: Any] {
        try metadataForPersistentStore(ofType: storeType.rawValue, at: storeURL, options: options)
    }

    public class func setMetadata(_ metadata: [String: Any]?, type storeType: NSPersistentStore.StoreType, at storeURL: URL,
                                  options: [AnyHashable: Any]? = nil) throws {
        try setMetadata(metadata, forPersistentStoreOfType: storeType.rawValue, at: storeURL, options: options)
    }

    public func migratePersistentStore(_ store: NSPersistentStore, to storeURL: URL, options: [AnyHashable: Any]? = nil,
                                       type storeType: NSPersistentStore.StoreType) throws -> NSPersistentStore {
        try migratePersistentStore(store, to: storeURL, options: options, withType: storeType.rawValue)
    }

    @preconcurrency public func performAndWait<T>(_ block: @Sendable () throws -> T) rethrows -> T {
        try _finchRethrowing({ body in _finchPerformAndWait(self, body) }, block, rescue: { throw $0 })
    }

    @preconcurrency public func perform<T>(_ block: @escaping @Sendable () throws -> T) async rethrows -> T {
        let result: Result<T, Error> = await withCheckedContinuation { continuation in
            _finchPerform(self) { continuation.resume(returning: Result { try block() }) }
        }
        return try _finchRethrowing({ $0() }, { try result.get() }, rescue: { throw $0 })
    }
}

/// What `work` returns or throws, done within `run`.
func _finchRethrowing<T>(_ run: (() -> Void) -> Void, _ work: () throws -> T, rescue: (Error) throws -> T) rethrows -> T {
    var result: Result<T, Error>!
    withoutActuallyEscaping(work) { work in run { result = Result { try work() } } }
    switch result! {
    case let .success(value): return value
    case let .failure(error): return try rescue(error)
    }
}

@available(macOS 12.0, *)
extension NSPersistentContainer {
    public func performBackgroundTask<T>(_ block: @escaping (NSManagedObjectContext) throws -> T) async rethrows -> T {
        let result: Result<T, Error> = await withCheckedContinuation { continuation in
            performBackgroundTask { context in continuation.resume(returning: Result { try block(context) }) }
        }
        return try _finchRethrowing({ $0() }, { try result.get() }, rescue: { throw $0 })
    }
}

// MARK: - Attributes

@available(macOS 12.0, *)
extension NSAttributeDescription {
    public struct AttributeType: RawRepresentable, Hashable {
        public var rawValue: NSAttributeType
        public init(rawValue: NSAttributeType) { self.rawValue = rawValue }
        public typealias RawValue = NSAttributeType
    }

    public var type: AttributeType {
        get { AttributeType(rawValue: attributeType) }
        set { attributeType = newValue.rawValue }
    }
}

@available(macOS 12.0, *)
extension NSAttributeDescription.AttributeType {
    public static let undefined = Self(rawValue: .undefinedAttributeType)
    public static let integer16 = Self(rawValue: .integer16AttributeType)
    public static let integer32 = Self(rawValue: .integer32AttributeType)
    public static let integer64 = Self(rawValue: .integer64AttributeType)
    public static let decimal = Self(rawValue: .decimalAttributeType)
    public static let double = Self(rawValue: .doubleAttributeType)
    public static let float = Self(rawValue: .floatAttributeType)
    public static let string = Self(rawValue: .stringAttributeType)
    public static let boolean = Self(rawValue: .booleanAttributeType)
    public static let date = Self(rawValue: .dateAttributeType)
    public static let binaryData = Self(rawValue: .binaryDataAttributeType)
    public static let uuid = Self(rawValue: .UUIDAttributeType)
    public static let uri = Self(rawValue: .URIAttributeType)
    public static let transformable = Self(rawValue: .transformableAttributeType)
    public static let objectID = Self(rawValue: .objectIDAttributeType)
    @available(macOS 14.0, *)
    public static let composite = Self(rawValue: .compositeAttributeType)
}

@available(macOS 12.0, *)
extension NSExpressionDescription {
    public var resultType: NSAttributeDescription.AttributeType {
        get { .init(rawValue: expressionResultType) }
        set { expressionResultType = newValue.rawValue }
    }
}

// MARK: - Contexts

@available(macOS 15.0, *)
extension NSManagedObject {
    nonisolated public subscript(key: String) -> Any? {
        get { value(forKey: key) }
        set { setValue(newValue, forKey: key) }
    }
}

@available(macOS 10.4, *)
extension NSManagedObjectContext {
    @available(macOS 10.5, *)
    public static let willSaveObjectsNotification = Notification.Name("NSManagingContextWillSaveChangesNotification")
    @available(macOS 10.12, *)
    public static let didSaveObjectIDsNotification = Notification.Name("NSManagedObjectContextDidSaveObjectIDsNotification")

    @available(macOS 12.0, *)
    @_disfavoredOverload
    nonisolated public func fetch(_ request: NSFetchRequest<any NSFetchRequestResult>) throws -> [Any] {
        let objects: [any NSFetchRequestResult] = try fetch(request)
        return objects
    }

    public enum NotificationKey: String {
        @available(macOS 10.12, *) case queryGeneration = "newQueryGeneration"
        @available(macOS 10.5, *) case invalidatedAllObjects = "invalidatedAll"
        case insertedObjects = "inserted"
        case updatedObjects = "updated"
        case deletedObjects = "deleted"
        @available(macOS 10.5, *) case refreshedObjects = "refreshed"
        @available(macOS 10.5, *) case invalidatedObjects = "invalidated"
        @available(macOS 10.12, *) case insertedObjectIDs = "inserted_objectIDs"
        @available(macOS 10.12, *) case updatedObjectIDs = "updated_objectIDs"
        @available(macOS 10.12, *) case deletedObjectIDs = "deleted_objectIDs"
        @available(macOS 10.12, *) case refreshedObjectIDs = "refreshed_objectIDs"
        @available(macOS 10.12, *) case invalidatedObjectIDs = "invalidated_objectIDs"
    }
}

@available(macOS 12.0, *)
extension NSManagedObjectContext {
    public struct ConcurrencyType: RawRepresentable, Hashable {
        public var rawValue: NSManagedObjectContextConcurrencyType
        public init(rawValue: NSManagedObjectContextConcurrencyType) { self.rawValue = rawValue }
        public typealias RawValue = NSManagedObjectContextConcurrencyType
    }

    nonisolated public convenience init(_ type: ConcurrencyType) {
        self.init(concurrencyType: type.rawValue)
    }
}

@available(macOS 12.0, *)
extension NSManagedObjectContext.ConcurrencyType {
    public static let privateQueue = Self(rawValue: .privateQueueConcurrencyType)
    public static let mainQueue = Self(rawValue: .mainQueueConcurrencyType)
}

@available(macOS 14, *)
extension NSLightweightMigrationStage {
    public convenience init(_ checksums: [String]) {
        self.init(__versionChecksums: checksums)
    }
}

// MARK: - Errors

extension CocoaError {
    public var validationObject: Any? { userInfo[NSValidationObjectErrorKey] }
    public var validationKey: String? { userInfo[NSValidationKeyErrorKey] as? String }
    public var validationPredicate: NSPredicate? { userInfo[NSValidationPredicateErrorKey] as? NSPredicate }
    public var validationValue: Any? { userInfo[NSValidationValueErrorKey] }
    public var affectedStores: [AnyObject]? { userInfo[NSAffectedStoresErrorKey] as? [AnyObject] }
    public var affectedObjects: [AnyObject]? { userInfo[NSAffectedObjectsErrorKey] as? [AnyObject] }
    public var persistentStoreSaveConflicts: [NSMergeConflict]? { userInfo[NSPersistentStoreSaveConflictsErrorKey] as? [NSMergeConflict] }
}
