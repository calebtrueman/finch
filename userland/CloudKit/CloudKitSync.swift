// SPDX-License-Identifier: MIT OR Apache-2.0
// CKSyncEngine: its state, events and options. Finch has no iCloud account, so an engine
// keeps the changes that wait and says so to its delegate, and syncing fails as not signed in.
@_exported import CloudKit
import Foundation
import os

/// Texts as macOS's: a record as in "<CKRecord Type name:(zone:owner)>".
private func text(_ id: CKRecordZone.ID) -> String { "\(id.zoneName):\(id.ownerName)" }
private func text(_ id: CKRecord.ID) -> String { "\(id.recordName):(\(text(id.zoneID)))" }
private func text(_ record: CKRecord) -> String { "<CKRecord \(record.recordType) \(text(record.recordID))>" }
private func text(_ error: CKError) -> String { "\(error as NSError)" }
private func text<ID>(_ errors: [ID: CKError]) -> String { "\(errors.mapValues { $0 as NSError })" }
private func text(_ group: CKOperationGroup) -> String {
    "group=\(group.name ?? "") groupID=\(group.operationGroupID)"
}

final public class CKSyncEngine: Sendable {
    final public let database: CKDatabase
    final public let state: State

    public init(_ configuration: Configuration) {
        database = configuration.database
        state = State(configuration.stateSerialization)
        state.attach(self, configuration.delegate)
    }

    private var signedOut: Error {
        CKError(.notAuthenticated, userInfo: [NSLocalizedDescriptionKey: "Not authenticated"])
    }

    final public func fetchChanges(_ options: FetchChangesOptions = .init()) async throws { throw signedOut }
    final public func sendChanges(_ options: SendChangesOptions = .init()) async throws { throw signedOut }
    final public func cancelOperations() async {}
}

extension CKSyncEngine: CustomStringConvertible {
    final public var description: String { "<CKSyncEngine database=\(database)>" }
}

extension CKSyncEngine {
    public struct Configuration: Sendable {
        public var database: CKDatabase
        public var stateSerialization: State.Serialization?
        public var delegate: any CKSyncEngineDelegate
        public var automaticallySync: Bool = true
        public var subscriptionID: CKSubscription.ID?

        public init(
            database: CKDatabase, stateSerialization: State.Serialization?, delegate: any CKSyncEngineDelegate
        ) {
            self.database = database
            self.stateSerialization = stateSerialization
            self.delegate = delegate
        }
    }
}

extension CKSyncEngine.Configuration: CustomStringConvertible {
    public var description: String {
        "<Configuration database=\(database) automaticallySync=\(automaticallySync)"
            + (subscriptionID.map { " subscriptionID=\($0)" } ?? "") + ">"
    }
}

public protocol CKSyncEngineDelegate: AnyObject, Sendable {
    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async
    func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch?
    func nextFetchChangesOptions(
        _ context: CKSyncEngine.FetchChangesContext, syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.FetchChangesOptions
}

extension CKSyncEngineDelegate {
    public func nextFetchChangesOptions(
        _ context: CKSyncEngine.FetchChangesContext, syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.FetchChangesOptions { context.options }
}

// MARK: - State

extension CKSyncEngine {
    final public class State: Sendable {
        /// What a serialization keeps.
        fileprivate struct Saved {
            var records: [PendingRecordZoneChange] = []
            var databases: [PendingDatabaseChange] = []
            var untracked = false
            var unfetched: [CKRecordZone.ID] = []
        }

        private struct Kept: @unchecked Sendable {
            var saved = Saved()
            weak var engine: CKSyncEngine?
            weak var delegate: (any CKSyncEngineDelegate)?
            /// An update is on its way to the delegate, and will have what has changed until then.
            var updating = false
        }

        private let kept: OSAllocatedUnfairLock<Kept>

        init(_ serialization: Serialization?) {
            kept = OSAllocatedUnfairLock(uncheckedState: Kept(saved: serialization.flatMap { Saved($0.data) } ?? Saved()))
        }

        func attach(_ engine: CKSyncEngine, _ delegate: any CKSyncEngineDelegate) {
            kept.withLock {
                $0.engine = engine
                $0.delegate = delegate
            }
        }

        private func change(_ body: @Sendable (inout Saved) -> Void) {
            let tell = kept.withLock { kept in
                body(&kept.saved)
                defer { kept.updating = kept.engine != nil }
                return kept.engine != nil && !kept.updating
            }
            if tell { Task { await self.update() } }
        }

        private func update() async {
            let (saved, engine, delegate) = kept.withLockUnchecked { kept in
                kept.updating = false
                return (kept.saved, kept.engine, kept.delegate)
            }
            guard let engine, let delegate else { return }
            await delegate.handleEvent(
                .stateUpdate(.init(stateSerialization: Serialization(data: saved.data))), syncEngine: engine)
        }

        final public var pendingRecordZoneChanges: [PendingRecordZoneChange] {
            kept.withLockUnchecked { $0.saved.records }
        }
        final public var pendingDatabaseChanges: [PendingDatabaseChange] {
            kept.withLockUnchecked { $0.saved.databases }
        }
        final public var hasPendingUntrackedChanges: Bool {
            get { kept.withLock { $0.saved.untracked } }
            set { change { $0.untracked = newValue } }
        }
        final public var zoneIDsWithUnfetchedServerChanges: [CKRecordZone.ID] {
            kept.withLockUnchecked { $0.saved.unfetched }
        }

        /// A record or zone has one change waiting: a later one takes the earlier's place, last in line.
        final public func add(pendingRecordZoneChanges: [PendingRecordZoneChange]) {
            change { saved in
                let ids = Set(pendingRecordZoneChanges.map(\.recordID))
                saved.records.removeAll { ids.contains($0.recordID) }
                saved.records += pendingRecordZoneChanges.latest(by: \.recordID)
            }
        }
        final public func remove(pendingRecordZoneChanges: [PendingRecordZoneChange]) {
            change { saved in saved.records.removeAll { pendingRecordZoneChanges.contains($0) } }
        }
        final public func add(pendingDatabaseChanges: [PendingDatabaseChange]) {
            change { saved in
                let ids = Set(pendingDatabaseChanges.map(\.zoneID))
                saved.databases.removeAll { ids.contains($0.zoneID) }
                saved.databases += pendingDatabaseChanges.latest(by: \.zoneID)
            }
        }
        final public func remove(pendingDatabaseChanges: [PendingDatabaseChange]) {
            change { saved in saved.databases.removeAll { pendingDatabaseChanges.contains($0) } }
        }

        public struct Serialization: Codable, Sendable {
            let data: Data

            init(data: Data) { self.data = data }

            private enum CodingKeys: String, CodingKey { case data }

            public func encode(to encoder: any Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(data, forKey: .data)
            }

            public init(from decoder: any Decoder) throws {
                data = try decoder.container(keyedBy: CodingKeys.self).decode(Data.self, forKey: .data)
            }
        }
    }

    public enum PendingRecordZoneChange: Sendable {
        case saveRecord(CKRecord.ID)
        case deleteRecord(CKRecord.ID)

        fileprivate var recordID: CKRecord.ID {
            switch self {
            case .saveRecord(let id), .deleteRecord(let id): return id
            }
        }
        fileprivate var saves: Bool {
            if case .saveRecord = self { return true }
            return false
        }
    }

    public enum PendingDatabaseChange: Sendable {
        case saveZone(CKRecordZone)
        case deleteZone(CKRecordZone.ID)

        fileprivate var zoneID: CKRecordZone.ID {
            switch self {
            case .saveZone(let zone): return zone.zoneID
            case .deleteZone(let id): return id
            }
        }
    }
}

extension Array {
    /// Of those with the same key, the last.
    fileprivate func latest<Key: Hashable>(by key: (Element) -> Key) -> [Element] {
        var seen = Set<Key>()
        return reversed().filter { seen.insert(key($0)).inserted }.reversed()
    }
}

/// The archive in a serialization, in the names the Objective-C engine's has.
extension CKSyncEngine.State.Saved {
    fileprivate init?(_ data: Data) {
        let classes = [
            NSDictionary.self, NSArray.self, NSString.self, NSNumber.self, CKRecord.ID.self, CKRecordZone.ID.self,
        ]
        guard
            let saved = try? NSKeyedUnarchiver.unarchivedObject(ofClasses: classes, from: data) as? [String: Any]
        else { return nil }
        records = zip(
            saved["recordIDs"] as? [CKRecord.ID] ?? [], saved["recordChangeTypes"] as? [Int] ?? []
        ).map { $1 == 0 ? .saveRecord($0) : .deleteRecord($0) }
        databases = zip(
            saved["databaseZoneIDs"] as? [CKRecordZone.ID] ?? [], saved["databaseChangeTypes"] as? [Int] ?? []
        ).map { $1 == 0 ? .saveZone(CKRecordZone(zoneID: $0)) : .deleteZone($0) }
        untracked = saved["hasPendingUntrackedChanges"] as? Bool ?? false
        unfetched = saved["unfetchedZoneIDs"] as? [CKRecordZone.ID] ?? []
    }

    fileprivate var data: Data {
        let saved: [String: Any] = [
            "recordIDs": records.map(\.recordID), "recordChangeTypes": records.map { $0.saves ? 0 : 1 },
            "databaseZoneIDs": databases.map(\.zoneID),
            "databaseChangeTypes": databases.map { change in
                if case .saveZone = change { return 0 }
                return 1
            },
            "hasPendingUntrackedChanges": untracked, "unfetchedZoneIDs": unfetched,
        ]
        return (try? NSKeyedArchiver.archivedData(withRootObject: saved, requiringSecureCoding: true)) ?? Data()
    }
}

extension CKSyncEngine.PendingRecordZoneChange: Hashable, CustomStringConvertible {
    public var description: String { "\(saves ? "save" : "delete")(\(recordID))" }
}

extension CKSyncEngine.PendingDatabaseChange: Hashable, CustomStringConvertible {
    /// (zones to save are the same change when they're the same zone)
    public static func == (lhs: CKSyncEngine.PendingDatabaseChange, rhs: CKSyncEngine.PendingDatabaseChange) -> Bool {
        switch (lhs, rhs) {
        case (.saveZone, .saveZone), (.deleteZone, .deleteZone): return lhs.zoneID == rhs.zoneID
        default: return false
        }
    }
    public var description: String {
        switch self {
        case .saveZone(let zone): return "save(\(zone))"
        case .deleteZone(let id): return "delete(\(id))"
        }
    }
    public func hash(into hasher: inout Hasher) {
        if case .saveZone = self { hasher.combine(0) } else { hasher.combine(1) }
        hasher.combine(zoneID)
    }
}

// MARK: - Batches

extension CKSyncEngine {
    public struct RecordZoneChangeBatch: Sendable {
        public var recordsToSave: [CKRecord]
        public var recordIDsToDelete: [CKRecord.ID]
        public var atomicByZone: Bool

        /// As many of the changes as one request takes: 250, with about 1.5 MB of fields.
        public init?(
            pendingChanges: [PendingRecordZoneChange], recordProvider: @Sendable (CKRecord.ID) async -> CKRecord?
        ) async {
            self.init()
            var size = 0
            for change in pendingChanges {
                guard recordsToSave.count + recordIDsToDelete.count < 250 else { break }
                switch change {
                case .deleteRecord(let id): recordIDsToDelete.append(id)
                case .saveRecord(let id):
                    guard let record = await recordProvider(id) else { continue }
                    size += record.fieldSize
                    if size > 1_572_864, !(recordsToSave.isEmpty && recordIDsToDelete.isEmpty) { return }
                    recordsToSave.append(record)
                }
            }
            if recordsToSave.isEmpty && recordIDsToDelete.isEmpty { return nil }
        }

        public init(recordsToSave: [CKRecord] = [], recordIDsToDelete: [CKRecord.ID] = [], atomicByZone: Bool = false) {
            self.recordsToSave = recordsToSave
            self.recordIDsToDelete = recordIDsToDelete
            self.atomicByZone = atomicByZone
        }
    }
}

extension CKRecord {
    /// About what the fields take in a request; an asset's file goes separately.
    fileprivate var fieldSize: Int {
        func size(_ value: Any?) -> Int {
            switch value {
            case let data as NSData: return data.length
            case let string as NSString: return string.lengthOfBytes(using: NSUTF8StringEncoding)
            case let array as NSArray: return array.reduce(0) { $0 + size($1) }
            default: return 8
            }
        }
        return allKeys().reduce(0) { $0 + $1.utf8.count + size(object(forKey: $1)) }
    }
}

extension CKSyncEngine.RecordZoneChangeBatch: CustomStringConvertible {
    public var description: String {
        "<RecordZoneChangeBatch \(atomicByZone ? "atomicByZone=1 " : "")recordsToSave=\(recordsToSave.map { text($0) })"
            + " recordIDsToDelete=\(recordIDsToDelete)>"
    }
}

// MARK: - Options

extension CKSyncEngine {
    private static func group(_ name: String) -> CKOperationGroup {
        let group = CKOperationGroup()
        group.name = "CKSyncEngine-\(name)-Manual"
        return group
    }

    public struct FetchChangesOptions: Sendable {
        private var _scope: Scope
        private var _operationGroup: CKOperationGroup
        public var scope: Scope {
            get { _scope }
            set { _scope = newValue }
        }
        public var operationGroup: CKOperationGroup {
            get { _operationGroup }
            set { _operationGroup = newValue }
        }
        public var prioritizedZoneIDs: [CKRecordZone.ID] = []

        public enum Scope: Sendable {
            case all
            case allExcluding([CKRecordZone.ID])
            case zoneIDs([CKRecordZone.ID])

            public func contains(_ zoneID: CKRecordZone.ID) -> Bool {
                switch self {
                case .all: return true
                case .allExcluding(let ids): return !ids.contains(zoneID)
                case .zoneIDs(let ids): return ids.contains(zoneID)
                }
            }
        }

        public init(scope: Scope = .all, operationGroup: CKOperationGroup? = nil) {
            _scope = scope
            _operationGroup = operationGroup ?? CKSyncEngine.group("FetchChanges")
        }
    }

    public struct FetchChangesContext: Sendable {
        public let reason: SyncReason
        public let options: FetchChangesOptions
    }

    public struct SendChangesOptions: Sendable {
        private var _scope: Scope
        private var _operationGroup: CKOperationGroup
        public var scope: Scope {
            get { _scope }
            set { _scope = newValue }
        }
        public var operationGroup: CKOperationGroup {
            get { _operationGroup }
            set { _operationGroup = newValue }
        }

        public enum Scope: Sendable {
            case all
            case allExcluding([CKRecordZone.ID])
            case zoneIDs([CKRecordZone.ID])
            case recordIDs([CKRecord.ID])

            public func contains(_ recordID: CKRecord.ID) -> Bool {
                switch self {
                case .all: return true
                case .allExcluding(let ids): return !ids.contains(recordID.zoneID)
                case .zoneIDs(let ids): return ids.contains(recordID.zoneID)
                case .recordIDs(let ids): return ids.contains(recordID)
                }
            }

            public func contains(_ pendingChange: PendingRecordZoneChange) -> Bool { contains(pendingChange.recordID) }
        }

        public init(scope: Scope = .all, operationGroup: CKOperationGroup? = nil) {
            _scope = scope
            _operationGroup = operationGroup ?? CKSyncEngine.group("SendChanges")
        }
    }

    public struct SendChangesContext: Sendable {
        public let reason: SyncReason
        public let options: SendChangesOptions
    }

    public enum SyncReason: Sendable, Hashable {
        case scheduled
        case manual
    }
}

extension CKSyncEngine.FetchChangesOptions.Scope: Equatable {}
extension CKSyncEngine.SendChangesOptions.Scope: Equatable {}

// (the texts' brackets are macOS's, unbalanced ones too)
extension CKSyncEngine.FetchChangesOptions: CustomStringConvertible {
    public var description: String { "<FetchChangesOptions scope=\(scope) \(text(operationGroup)))>" }
}

extension CKSyncEngine.SendChangesOptions: CustomStringConvertible {
    public var description: String { "<SendChangesOptions scope=\(scope) \(text(operationGroup))>" }
}

extension CKSyncEngine.SendChangesContext: CustomStringConvertible {
    public var description: String { "<SendChangesContext reason=\(reason) options=\(options)>" }
}

extension CKSyncEngine.FetchChangesContext: CustomStringConvertible {
    public var description: String { "<FetchChangesContext reason=\(reason) options=\(options)>" }
}

extension CKSyncEngine.SyncReason: CustomStringConvertible {
    public var description: String { self == .manual ? "manual" : "scheduled" }
}

extension CKSyncEngine.SendChangesOptions.Scope: CustomStringConvertible {
    public var description: String {
        switch self {
        case .all: return "all"
        case .allExcluding(let ids): return "allExcluding(\(ids.map { text($0) }.joined(separator: ", ")))"
        case .zoneIDs(let ids): return "zoneIDs(\(ids.map { text($0) }.joined(separator: ", "))))"
        case .recordIDs(let ids): return "recordIDs(\(ids.map { text($0) }.joined(separator: ", "))"
        }
    }
}

extension CKSyncEngine.FetchChangesOptions.Scope: CustomStringConvertible {
    public var description: String {
        switch self {
        case .all: return "all"
        case .allExcluding(let ids): return "allExcluding(\(ids.map { text($0) }.joined(separator: ", ")))"
        case .zoneIDs(let ids): return "zoneIDs(\(ids.map { text($0) }.joined(separator: ", "))))"
        }
    }
}

// MARK: - Events

extension CKSyncEngine {
    public enum Event: Sendable {
        case stateUpdate(StateUpdate)
        case accountChange(AccountChange)
        case fetchedDatabaseChanges(FetchedDatabaseChanges)
        case fetchedRecordZoneChanges(FetchedRecordZoneChanges)
        case sentDatabaseChanges(SentDatabaseChanges)
        case sentRecordZoneChanges(SentRecordZoneChanges)
        case willFetchChanges(WillFetchChanges)
        case willFetchRecordZoneChanges(WillFetchRecordZoneChanges)
        case didFetchRecordZoneChanges(DidFetchRecordZoneChanges)
        case didFetchChanges(DidFetchChanges)
        case willSendChanges(WillSendChanges)
        case didSendChanges(DidSendChanges)
    }
}

extension CKSyncEngine.Event {
    public struct StateUpdate: Sendable {
        public let stateSerialization: CKSyncEngine.State.Serialization
    }

    public struct AccountChange: Sendable {
        public let changeType: ChangeType
        public enum ChangeType: Sendable {
            case signIn(currentUser: CKRecord.ID)
            case signOut(previousUser: CKRecord.ID)
            case switchAccounts(previousUser: CKRecord.ID, currentUser: CKRecord.ID)
        }
    }

    public struct FetchedDatabaseChanges: Sendable {
        public let modifications: [CKDatabase.DatabaseChange.Modification]
        public let deletions: [CKDatabase.DatabaseChange.Deletion]
    }

    public struct FetchedRecordZoneChanges: Sendable {
        public let modifications: [CKDatabase.RecordZoneChange.Modification]
        public let deletions: [CKDatabase.RecordZoneChange.Deletion]
    }

    public struct SentDatabaseChanges: Sendable {
        public let savedZones: [CKRecordZone]
        public let failedZoneSaves: [FailedZoneSave]
        public let deletedZoneIDs: [CKRecordZone.ID]
        public let failedZoneDeletes: [CKRecordZone.ID: CKError]
        public struct FailedZoneSave: Sendable {
            public let zone: CKRecordZone
            public let error: CKError
        }
    }

    public struct SentRecordZoneChanges: Sendable {
        public let savedRecords: [CKRecord]
        public let failedRecordSaves: [FailedRecordSave]
        public let deletedRecordIDs: [CKRecord.ID]
        public let failedRecordDeletes: [CKRecord.ID: CKError]
        public struct FailedRecordSave: Sendable {
            public let record: CKRecord
            public let error: CKError
        }
    }

    public struct WillFetchChanges: Sendable {
        public let context: CKSyncEngine.FetchChangesContext
    }

    public struct WillFetchRecordZoneChanges: Sendable {
        public let zoneID: CKRecordZone.ID
    }

    public struct DidFetchRecordZoneChanges: Sendable {
        public let zoneID: CKRecordZone.ID
        public let error: CKError?
    }

    public struct DidFetchChanges: Sendable {
        public let context: CKSyncEngine.FetchChangesContext
    }

    public struct WillSendChanges: Sendable {
        public let context: CKSyncEngine.SendChangesContext
    }

    public struct DidSendChanges: Sendable {
        public let context: CKSyncEngine.SendChangesContext
    }
}

extension CKSyncEngine.Event: CustomStringConvertible {
    public var description: String {
        switch self {
        case .stateUpdate(let event): return event.description
        case .accountChange(let event): return event.description
        case .fetchedDatabaseChanges(let event): return event.description
        case .fetchedRecordZoneChanges(let event): return event.description
        case .sentDatabaseChanges(let event): return event.description
        case .sentRecordZoneChanges(let event): return event.description
        case .willFetchChanges(let event): return event.description
        case .willFetchRecordZoneChanges(let event): return event.description
        case .didFetchRecordZoneChanges(let event): return event.description
        case .didFetchChanges(let event): return event.description
        case .willSendChanges(let event): return event.description
        case .didSendChanges(let event): return event.description
        }
    }
}

extension CKSyncEngine.Event.StateUpdate: CustomStringConvertible {
    public var description: String {
        "<StateUpdate stateSerialization=Serialization(data: \(stateSerialization.data.count) bytes)>"
    }
}

extension CKSyncEngine.Event.AccountChange: CustomStringConvertible {
    public var description: String {
        switch changeType {
        case .signIn(let current): return "<AccountChange signIn currentUser=\(current)>"
        case .signOut(let previous): return "<AccountChange signOut previousUser=\(previous)>"
        case .switchAccounts(let previous, let current):
            return "<AccountChange switchAccounts previousUser=\(previous)> currentUser=\(current)>"
        }
    }
}

extension CKSyncEngine.Event.AccountChange.ChangeType: Equatable {}

extension CKSyncEngine.Event.FetchedDatabaseChanges: CustomStringConvertible {
    public var description: String {
        let modified = modifications.map { "<Modification zone=\($0.zoneID)>" }.joined(separator: ", ")
        let deleted = deletions.map { "<Deletion zone=\($0.zoneID) reason=\($0.reason)>" }.joined(separator: ", ")
        return "<FetchedDatabaseChanges modifications=[\(modified)] deletions=[\(deleted)]>"
    }
}

extension CKSyncEngine.Event.FetchedRecordZoneChanges: CustomStringConvertible {
    public var description: String {
        let modified = modifications.map { "<Modification record=\(text($0.record))>" }.joined(separator: ", ")
        let deleted = deletions.map { "<Deletion recordID=\($0.recordID) recordType=\($0.recordType)>" }
            .joined(separator: ", ")
        return "<FetchedRecordZoneChanges modifications=[\(modified)] deletions=[\(deleted)]>"
    }
}

extension CKSyncEngine.Event.SentDatabaseChanges: CustomStringConvertible {
    public var description: String {
        "<SentDatabaseChanges savedZones=\(savedZones) failedZoneSaves=\(failedZoneSaves)"
            + " deletedZoneIDs=\(deletedZoneIDs) failedZoneDeletes=\(text(failedZoneDeletes))>"
    }
}

extension CKSyncEngine.Event.SentDatabaseChanges.FailedZoneSave: CustomStringConvertible {
    public var description: String { "<FailedZoneSave zone=\(zone) error=\(text(error))>" }
}

extension CKSyncEngine.Event.SentRecordZoneChanges: CustomStringConvertible {
    public var description: String {
        "<SentRecordZoneChanges savedRecords=\(savedRecords.map { text($0) }) failedRecordSaves=\(failedRecordSaves)"
            + " deletedRecordIDs=\(deletedRecordIDs) failedRecordDeletes=\(text(failedRecordDeletes))>"
    }
}

extension CKSyncEngine.Event.SentRecordZoneChanges.FailedRecordSave: CustomStringConvertible {
    public var description: String { "<FailedRecordSave record=\(text(record)) error=\(text(error))>" }
}

extension CKSyncEngine.Event.WillFetchChanges: CustomStringConvertible {
    public var description: String { "<WillFetchChanges context=\(context)>" }
}

extension CKSyncEngine.Event.WillFetchRecordZoneChanges: CustomStringConvertible {
    public var description: String { "<WillFetchRecordZoneChanges zoneID=\(zoneID)>" }
}

extension CKSyncEngine.Event.DidFetchRecordZoneChanges: CustomStringConvertible {
    public var description: String {
        "<DidFetchRecordZoneChanges zoneID=\(zoneID)" + (error.map { " error=\(text($0))" } ?? "") + ">"
    }
}

extension CKSyncEngine.Event.DidFetchChanges: CustomStringConvertible {
    public var description: String { "<DidFetchChanges context=\(context)>" }
}

extension CKSyncEngine.Event.WillSendChanges: CustomStringConvertible {
    public var description: String { "<WillSendChanges context=\(context)>" }
}

extension CKSyncEngine.Event.DidSendChanges: CustomStringConvertible {
    public var description: String { "<DidSendChanges context=\(context)>" }
}
