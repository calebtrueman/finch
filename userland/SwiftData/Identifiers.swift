// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Persistent identifiers, which are Core Data's object identifiers in SwiftData's own store, a key
// of the developer's in a store of theirs, and temporary until a model is saved; and the errors.

import CoreData
import Foundation

private let temporaryPrefix = "x-swiftdata"

/// An identifier that isn't Core Data's: a temporary one, or a store's own.
protocol PersistentIdentifierImplementation: Sendable {
    var entityName: String { get }
    var storeIdentifier: String? { get }
    var primaryKey: String { get }
    var isTemporary: Bool { get }
    var uriRepresentation: URL { get }
    func encodeKey(to container: inout KeyedEncodingContainer<PersistentIdentifier.Keys>) throws
}

struct TemporaryPersistentIdentifierImplementation: PersistentIdentifierImplementation {
    var entityName: String
    var primaryKey = UUID().uuidString
    var storeIdentifier: String? { nil }
    var isTemporary: Bool { true }
    var uriRepresentation: URL { URL(string: "\(temporaryPrefix)://\(entityName)/\(primaryKey)")! }
    func encodeKey(to container: inout KeyedEncodingContainer<PersistentIdentifier.Keys>) throws {}
}

final class GenericPersistentIdentifierImplementation<T: Comparable & CustomStringConvertible & Codable & Hashable>: PersistentIdentifierImplementation, @unchecked Sendable {
    var entityName: String
    var storeIdentifier: String?
    var typedPrimaryKey: T
    init(entityName: String, storeIdentifier: String?, typedPrimaryKey: T) { (self.entityName, self.storeIdentifier, self.typedPrimaryKey) = (entityName, storeIdentifier, typedPrimaryKey) }
    var primaryKey: String { typedPrimaryKey.description }
    var isTemporary: Bool { false }
    var uriRepresentation: URL { URL(string: "developer-provided://\(storeIdentifier ?? "")/\(entityName)/")!.appendingPathComponent(primaryKey) }
    func encodeKey(to container: inout KeyedEncodingContainer<PersistentIdentifier.Keys>) throws { try container.encode(typedPrimaryKey, forKey: .typedPrimaryKey) }
}

/// A store's key that was read back, of which only its text is known to be the same.
private struct AnyKey: Comparable, CustomStringConvertible, Codable, Hashable {
    var description: String
    var number: Int64?
    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        number = try? container.decode(Int64.self)
        description = try number.map(String.init) ?? container.decode(String.self)
    }
    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        if let number { try container.encode(number) } else { try container.encode(description) }
    }
    static func < (a: AnyKey, b: AnyKey) -> Bool {
        if let a = a.number, let b = b.number { return a < b }
        return a.description < b.description
    }
}

public struct PersistentIdentifier: Hashable, Identifiable, Equatable, Comparable, Codable, Sendable {
    enum PersistentIdentifierBacking: @unchecked Sendable {
        case managedObjectID(NSManagedObjectID)
        case persistentIdentifierImplementation(any PersistentIdentifierImplementation)

        var uri: URL {
            switch self {
            case .managedObjectID(let id): id.uriRepresentation()
            case .persistentIdentifierImplementation(let implementation): implementation.uriRepresentation
            }
        }
    }

    public struct ID: Hashable, Equatable, Sendable {
        let backing: PersistentIdentifierBacking
        public static func == (lhs: ID, rhs: ID) -> Bool { lhs.backing.uri == rhs.backing.uri }
        public func hash(into hasher: inout Hasher) { hasher.combine(backing.uri) }
    }

    enum Keys: CodingKey { case implementation, entityName, isTemporary, primaryKey, storeIdentifier, typedPrimaryKey, uriRepresentation }

    public let id: ID

    init(_ objectID: NSManagedObjectID) { id = ID(backing: .managedObjectID(objectID)) }
    init(_ implementation: any PersistentIdentifierImplementation) { id = ID(backing: .persistentIdentifierImplementation(implementation)) }
    init(temporary entityName: String) { self.init(TemporaryPersistentIdentifierImplementation(entityName: entityName)) }

    public var entityName: String {
        switch id.backing {
        case .managedObjectID(let id): id.entity.name ?? ""
        case .persistentIdentifierImplementation(let implementation): implementation.entityName
        }
    }

    public var storeIdentifier: String? {
        switch id.backing {
        case .managedObjectID(let id): id.isTemporaryID ? nil : id.persistentStore?.identifier ?? id.uriRepresentation().host
        case .persistentIdentifierImplementation(let implementation): implementation.storeIdentifier
        }
    }

    var primaryKey: String {
        switch id.backing {
        case .managedObjectID(let id): id.uriRepresentation().lastPathComponent
        case .persistentIdentifierImplementation(let implementation): implementation.primaryKey
        }
    }

    var isTemporary: Bool {
        switch id.backing {
        case .managedObjectID(let id): id.isTemporaryID
        case .persistentIdentifierImplementation(let implementation): implementation.isTemporary
        }
    }

    public static func identifier<T>(for storeIdentifier: String, entityName: String, primaryKey: T) throws -> PersistentIdentifier
        where T: Comparable, T: CustomStringConvertible, T: Decodable, T: Encodable, T: Hashable {
        PersistentIdentifier(GenericPersistentIdentifierImplementation(entityName: entityName, storeIdentifier: storeIdentifier, typedPrimaryKey: primaryKey))
    }

    /// (an identifier of a store that isn't open is known by what it says)
    private struct Known: PersistentIdentifierImplementation {
        var entityName: String, storeIdentifier: String?, primaryKey: String, isTemporary: Bool, uriRepresentation: URL
        func encodeKey(to container: inout KeyedEncodingContainer<Keys>) throws {}
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self).nestedContainer(keyedBy: Keys.self, forKey: .implementation)
        let entityName = try container.decode(String.self, forKey: .entityName), store = try container.decodeIfPresent(String.self, forKey: .storeIdentifier)
        let uri = try container.decode(URL.self, forKey: .uriRepresentation)
        if container.contains(.typedPrimaryKey) {
            self.init(GenericPersistentIdentifierImplementation(entityName: entityName, storeIdentifier: store, typedPrimaryKey: try container.decode(AnyKey.self, forKey: .typedPrimaryKey)))
        } else if let id = _OpenStores.objectID(for: uri) {
            self.init(id)
        } else {
            self.init(Known(entityName: entityName, storeIdentifier: store, primaryKey: try container.decode(String.self, forKey: .primaryKey),
                            isTemporary: try container.decode(Bool.self, forKey: .isTemporary), uriRepresentation: uri))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var outer = encoder.container(keyedBy: Keys.self)
        var container = outer.nestedContainer(keyedBy: Keys.self, forKey: .implementation)
        try container.encode(entityName, forKey: .entityName)
        try container.encode(isTemporary, forKey: .isTemporary)
        try container.encode(primaryKey, forKey: .primaryKey)
        try container.encodeIfPresent(storeIdentifier, forKey: .storeIdentifier)
        try container.encode(id.backing.uri, forKey: .uriRepresentation)
        if case .persistentIdentifierImplementation(let implementation) = id.backing { try implementation.encodeKey(to: &container) }
    }

    public static func == (lhs: PersistentIdentifier, rhs: PersistentIdentifier) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    public static func < (lhs: PersistentIdentifier, rhs: PersistentIdentifier) -> Bool {
        func order(_ id: PersistentIdentifier) -> (String, String, Int, String) {
            let key = id.primaryKey
            return (id.storeIdentifier ?? "", id.entityName, Int(key.drop { $0 == "p" }) ?? 0, key)
        }
        return order(lhs) < order(rhs)
    }
}

/// The coordinators of the containers that are open, which tell their objects' identifiers from URIs.
enum _OpenStores {
    private final class Weak { weak var value: NSPersistentStoreCoordinator?; init(_ value: NSPersistentStoreCoordinator) { self.value = value } }
    private static let coordinators = _Guarded([Weak]())

    static func add(_ coordinator: NSPersistentStoreCoordinator) {
        coordinators { $0.removeAll { $0.value == nil }; $0.append(Weak(coordinator)) }
    }

    static func objectID(for uri: URL) -> NSManagedObjectID? {
        guard uri.scheme == "x-coredata", let store = uri.host else { return nil }
        for coordinator in coordinators({ $0.compactMap(\.value) }) where coordinator.persistentStores.contains(where: { $0.identifier == store }) {
            return coordinator.managedObjectID(forURIRepresentation: uri)
        }
        return nil
    }
}

// MARK: - Errors

public struct SwiftDataError: Error, Hashable {
    enum _Error: Hashable {
        case includePendingChangesWithBatchSize, unsupportedPredicate, unsupportedKeyPath, sortingPendingChangesWithIdentifiers, unsupportedSortDescriptor
        case duplicateConfiguration, configurationFileNameTooLong, configurationFileNameContainsInvalidCharacters, configurationSchemaNotFoundInContainerSchema
        case loadIssueModelContainer, modelValidationFailure, missingModelContext, backwardMigration, unknownSchema, historyTokenExpired, invalidTransactionFetchRequest
    }

    let _error: _Error
    let _explanation: String?

    init(_ error: _Error, _ explanation: String? = nil) { (_error, _explanation) = (error, explanation) }

    public static let includePendingChangesWithBatchSize = SwiftDataError(.includePendingChangesWithBatchSize)
    public static let unsupportedPredicate = SwiftDataError(.unsupportedPredicate)
    public static let unsupportedKeyPath = SwiftDataError(.unsupportedKeyPath)
    public static let sortingPendingChangesWithIdentifiers = SwiftDataError(.sortingPendingChangesWithIdentifiers)
    public static let unsupportedSortDescriptor = SwiftDataError(.unsupportedSortDescriptor)
    public static let duplicateConfiguration = SwiftDataError(.duplicateConfiguration)
    public static let configurationFileNameTooLong = SwiftDataError(.configurationFileNameTooLong)
    public static let configurationFileNameContainsInvalidCharacters = SwiftDataError(.configurationFileNameContainsInvalidCharacters)
    public static let configurationSchemaNotFoundInContainerSchema = SwiftDataError(.configurationSchemaNotFoundInContainerSchema)
    public static let loadIssueModelContainer = SwiftDataError(.loadIssueModelContainer)
    public static let modelValidationFailure = SwiftDataError(.modelValidationFailure)
    public static let missingModelContext = SwiftDataError(.missingModelContext)
    public static let backwardMigration = SwiftDataError(.backwardMigration)
    public static let unknownSchema = SwiftDataError(.unknownSchema)
    public static let historyTokenExpired = SwiftDataError(.historyTokenExpired)
    public static let invalidTransactionFetchRequest = SwiftDataError(.invalidTransactionFetchRequest)
}

extension SwiftDataError {
    public static func ~= (lhs: SwiftDataError, rhs: any Error) -> Bool { (rhs as? SwiftDataError)?._error == lhs._error }
}
