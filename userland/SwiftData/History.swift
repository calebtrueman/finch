// SPDX-License-Identifier: MIT OR Apache-2.0
//
// A store's history: what each save inserted, updated and deleted, from Core Data's.

import CoreData
import Foundation

public protocol HistoryTransaction: Hashable, Identifiable, Sendable {
    associatedtype TokenType: Comparable, Hashable, Identifiable, Sendable
    associatedtype TransactionIdentifier: Comparable, Hashable, Sendable
    var timestamp: Date { get }
    var changes: [HistoryChange] { get }
    var token: Self.TokenType { get }
    var transactionIdentifier: Self.TransactionIdentifier { get }
    var storeIdentifier: String { get }
    var author: String? { get }
}

public enum HistoryChange: Sendable {
    case insert(any HistoryInsert)
    case update(any HistoryUpdate)
    case delete(any HistoryDelete)

    public var changedPersistentIdentifier: PersistentIdentifier {
        switch self {
        case .insert(let change): change.changedPersistentIdentifier
        case .update(let change): change.changedPersistentIdentifier
        case .delete(let change): change.changedPersistentIdentifier
        }
    }
}

public protocol HistoryInsert<Model>: Sendable {
    associatedtype Model: PersistentModel
    associatedtype TransactionIdentifier: Comparable, Hashable, Sendable
    associatedtype ChangeIdentifier: Comparable, Hashable, Sendable
    var changeIdentifier: Self.ChangeIdentifier { get }
    var transactionIdentifier: Self.TransactionIdentifier { get }
    var changedPersistentIdentifier: PersistentIdentifier { get }
}

public protocol HistoryUpdate<Model>: Sendable {
    associatedtype Model: PersistentModel
    associatedtype TransactionIdentifier: Comparable, Hashable, Sendable
    associatedtype ChangeIdentifier: Comparable, Hashable, Sendable
    typealias PropertyUpdate = PartialKeyPath<Self.Model> & Sendable
    var changeIdentifier: Self.ChangeIdentifier { get }
    var transactionIdentifier: Self.TransactionIdentifier { get }
    var changedPersistentIdentifier: PersistentIdentifier { get }
    var updatedAttributes: [any PropertyUpdate] { get }
}

public protocol HistoryDelete<Model>: Sendable {
    associatedtype Model: PersistentModel
    associatedtype TransactionIdentifier: Comparable, Hashable, Sendable
    associatedtype ChangeIdentifier: Comparable, Hashable, Sendable
    var changeIdentifier: Self.ChangeIdentifier { get }
    var transactionIdentifier: Self.TransactionIdentifier { get }
    var changedPersistentIdentifier: PersistentIdentifier { get }
    var tombstone: HistoryTombstone<Self.Model> { get }
}

public protocol HistoryToken: Comparable, Decodable, Encodable, Hashable, Identifiable, Sendable {
    associatedtype TokenType: Decodable, Encodable, Hashable, Sendable
    var tokenValue: Self.TokenType? { get }
}

/// What was asked to be kept of a model that was deleted.
public struct HistoryTombstone<Model>: Sequence, @unchecked Sendable where Model: PersistentModel {
    public typealias Element = Any
    let values: [String: Any]

    public struct Iterator: IteratorProtocol {
        public typealias Element = Any
        var values: Dictionary<String, Any>.Values.Iterator
        public mutating func next() -> Any? { values.next() }
    }

    public subscript(keyPath: PartialKeyPath<Model>) -> (any Sendable)? {
        guard let name = _ModelTypes.name(of: keyPath, in: Model.self), let value = values[name] else { return nil }
        return .some(value as any Sendable)
    }

    public func makeIterator() -> Iterator { Iterator(values: values.values.makeIterator()) }
}

public struct HistoryDescriptor<TransactionType> where TransactionType: HistoryTransaction {
    public var predicate: Predicate<TransactionType>?
    public var fetchLimit: UInt64 = 0
    public var sortBy: [SortDescriptor<TransactionType>]
    public init(predicate: Predicate<TransactionType>? = nil) { self.init(predicate: predicate, sortBy: []) }
    public init(predicate: Predicate<TransactionType>? = nil, sortBy: [SortDescriptor<TransactionType>] = []) { (self.predicate, self.sortBy) = (predicate, sortBy) }
}

public protocol HistoryProviding {
    associatedtype HistoryType: HistoryTransaction
    static var historyType: Self.HistoryType.Type { get }
    func fetchHistory(_ descriptor: HistoryDescriptor<Self.HistoryType>) throws -> [Self.HistoryType]
    func deleteHistory(_ descriptor: HistoryDescriptor<Self.HistoryType>) throws
}

// MARK: - The default store's

public struct DefaultHistoryToken: HistoryToken, Codable {
    public typealias TokenType = [String: Int64]
    public typealias ID = Int
    let storeTokens: [String: Int64]

    public var id: Int { hashValue }
    public var tokenValue: TokenType? { storeTokens }

    public static func < (lhs: DefaultHistoryToken, rhs: DefaultHistoryToken) -> Bool {
        lhs.storeTokens.contains { store, value in rhs.storeTokens[store].map { value < $0 } ?? false }
            && !lhs.storeTokens.contains { store, value in rhs.storeTokens[store].map { value > $0 } ?? false }
    }
}

public struct DefaultHistoryTransaction: HistoryTransaction {
    public typealias TransactionIdentifier = Int64
    public typealias TokenType = DefaultHistoryToken
    public typealias ID = Int64
    public var id: Int64 { transactionIdentifier }
    public let timestamp: Date
    public let changes: [HistoryChange]
    public let token: DefaultHistoryToken
    public let transactionIdentifier: Int64
    public let storeIdentifier: String
    public let bundleIdentifier: String
    public let processIdentifier: String
    public let author: String?

    public static func == (lhs: DefaultHistoryTransaction, rhs: DefaultHistoryTransaction) -> Bool {
        lhs.transactionIdentifier == rhs.transactionIdentifier && lhs.storeIdentifier == rhs.storeIdentifier
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(transactionIdentifier)
        hasher.combine(storeIdentifier)
    }
}

private func isSame(_ a: (Int64, Int64, PersistentIdentifier), _ b: (Int64, Int64, PersistentIdentifier)) -> Bool { a == b }

public struct DefaultHistoryInsert<Model>: HistoryInsert where Model: PersistentModel {
    public typealias TransactionIdentifier = Int64
    public typealias ChangeIdentifier = Int64
    public let changeIdentifier: Int64
    public let transactionIdentifier: Int64
    public let changedPersistentIdentifier: PersistentIdentifier
}

public struct DefaultHistoryUpdate<Model>: HistoryUpdate where Model: PersistentModel {
    public typealias TransactionIdentifier = Int64
    public typealias ChangeIdentifier = Int64
    public typealias PropertyUpdate = PartialKeyPath<Model> & Sendable
    public let changeIdentifier: Int64
    public let transactionIdentifier: Int64
    public let changedPersistentIdentifier: PersistentIdentifier
    public let updatedAttributes: [any PropertyUpdate]
}

public struct DefaultHistoryDelete<Model>: HistoryDelete where Model: PersistentModel {
    public typealias TransactionIdentifier = Int64
    public typealias ChangeIdentifier = Int64
    public let changeIdentifier: Int64
    public let transactionIdentifier: Int64
    public let changedPersistentIdentifier: PersistentIdentifier
    public let tombstone: HistoryTombstone<Model>
}

extension DefaultHistoryInsert: Hashable {
    public static func == (lhs: DefaultHistoryInsert<Model>, rhs: DefaultHistoryInsert<Model>) -> Bool {
        isSame((lhs.changeIdentifier, lhs.transactionIdentifier, lhs.changedPersistentIdentifier), (rhs.changeIdentifier, rhs.transactionIdentifier, rhs.changedPersistentIdentifier))
    }
    public func hash(into hasher: inout Hasher) { hasher.combine(changeIdentifier) }
}

extension DefaultHistoryUpdate: Hashable {
    public static func == (lhs: DefaultHistoryUpdate<Model>, rhs: DefaultHistoryUpdate<Model>) -> Bool {
        isSame((lhs.changeIdentifier, lhs.transactionIdentifier, lhs.changedPersistentIdentifier), (rhs.changeIdentifier, rhs.transactionIdentifier, rhs.changedPersistentIdentifier))
    }
    public func hash(into hasher: inout Hasher) { hasher.combine(changeIdentifier) }
}

extension DefaultHistoryDelete: Hashable {
    public static func == (lhs: DefaultHistoryDelete<Model>, rhs: DefaultHistoryDelete<Model>) -> Bool {
        isSame((lhs.changeIdentifier, lhs.transactionIdentifier, lhs.changedPersistentIdentifier), (rhs.changeIdentifier, rhs.transactionIdentifier, rhs.changedPersistentIdentifier))
    }
    public func hash(into hasher: inout Hasher) { hasher.combine(changeIdentifier) }
}

extension DefaultStore: HistoryProviding {
    public typealias HistoryType = DefaultHistoryTransaction
    public static var historyType: DefaultHistoryTransaction.Type { DefaultHistoryTransaction.self }

    private func transactions(_ descriptor: HistoryDescriptor<DefaultHistoryTransaction>, _ context: NSManagedObjectContext) throws -> [(DefaultHistoryTransaction, NSPersistentHistoryTransaction)] {
        let result = try context.execute(NSPersistentHistoryChangeRequest.fetchHistory(after: nil as NSPersistentHistoryToken?)) as? NSPersistentHistoryResult
        var all = (result?.result as? [NSPersistentHistoryTransaction] ?? []).map { (transaction($0), $0) }
        if let predicate = descriptor.predicate { all = try all.filter { try predicate.evaluate($0.0) } }
        if !descriptor.sortBy.isEmpty { all.sort { descriptor.sortBy.compare($0.0, $1.0) == .orderedAscending } }
        return descriptor.fetchLimit > 0 ? Array(all.prefix(Int(descriptor.fetchLimit))) : all
    }

    private func transaction(_ transaction: NSPersistentHistoryTransaction) -> DefaultHistoryTransaction {
        DefaultHistoryTransaction(timestamp: transaction.timestamp, changes: (transaction.changes ?? []).compactMap { change($0, transaction.transactionNumber) },
                                  token: DefaultHistoryToken(storeTokens: [transaction.storeID: transaction.transactionNumber]),
                                  transactionIdentifier: transaction.transactionNumber, storeIdentifier: transaction.storeID, bundleIdentifier: transaction.bundleID,
                                  processIdentifier: transaction.processID, author: transaction.author)
    }

    private func change(_ change: NSPersistentHistoryChange, _ transaction: Int64) -> HistoryChange? {
        let id = PersistentIdentifier(change.changedObjectID)
        func typed<M: PersistentModel>(_ type: M.Type) -> HistoryChange {
            switch change.changeType {
            case .insert:
                return .insert(DefaultHistoryInsert<M>(changeIdentifier: change.changeID, transactionIdentifier: transaction, changedPersistentIdentifier: id))
            case .delete:
                let attributes = Dictionary(uniqueKeysWithValues: _TypeSchema.of(type).attributes.map { ($0.name, $0) })
                let kept = (change.tombstone ?? [:]).reduce(into: [String: Any]()) { values, each in
                    if let name = each.key as? String, let attribute = attributes[name], let value = try? attribute.value(each.value) { values[name] = value }
                }
                return .delete(DefaultHistoryDelete<M>(changeIdentifier: change.changeID, transactionIdentifier: transaction, changedPersistentIdentifier: id, tombstone: HistoryTombstone(values: kept)))
            default:
                let paths = (change.updatedProperties ?? []).compactMap { property in _ModelTypes.path(of: property.name, in: type) as? PartialKeyPath<M> }
                return .update(DefaultHistoryUpdate<M>(changeIdentifier: change.changeID, transactionIdentifier: transaction, changedPersistentIdentifier: id,
                                                       updatedAttributes: paths.map { unsafeBitCast($0, to: (any PartialKeyPath<M> & Sendable).self) }))
            }
        }
        return schema.type(named: id.entityName).map { typed($0) }
    }

    public func fetchHistory(_ descriptor: HistoryDescriptor<DefaultHistoryTransaction>) throws -> [DefaultHistoryTransaction] {
        let context = newContext()
        return try context.performAndWait { try transactions(descriptor, context).map(\.0) }
    }

    /// Core Data's history is only deleted up to a point: up to the last transaction asked for.
    public func deleteHistory(_ descriptor: HistoryDescriptor<DefaultHistoryTransaction>) throws {
        let context = newContext()
        try context.performAndWait {
            guard let last = try transactions(descriptor, context).max(by: { $0.0.id < $1.0.id }) else { return }
            let next = try transactions(HistoryDescriptor(), context).filter { $0.0.id > last.0.id }.min { $0.0.id < $1.0.id }
            let request = next.map { NSPersistentHistoryChangeRequest.deleteHistory(before: $0.1) } ?? NSPersistentHistoryChangeRequest.deleteHistory(before: Date.distantFuture)
            try context.execute(request)
        }
    }
}
