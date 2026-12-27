// SPDX-License-Identifier: MIT OR Apache-2.0
// Containers and databases as Swift asks them: many items at once, a Result for each.
@_exported import CloudKit
import Foundation

/// The items' results as an operation hands them over, one after the other.
private final class Collected<Key: Hashable, Value>: @unchecked Sendable {
    var results: [Key: Result<Value, Error>] = [:]
}

private final class List<Element>: @unchecked Sendable {
    var elements: [Element] = []
}

/// What an operation as a whole came to: that some items failed is in their own results.
private func whole<T>(_ result: Result<Void, Error>, _ value: @autoclosure () -> T) -> Result<T, Error> {
    if case .failure(let error) = result, (error as? CKError)?.code != .partialFailure { return .failure(error) }
    return .success(value())
}

private func async<T>(_ start: (@escaping @Sendable (Result<T, Error>) -> Void) -> Void) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        start { continuation.resume(with: $0) }
    }
}

private func async<T>(_ start: (@escaping @Sendable (T?, Error?) -> Void) -> Void) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        start { value, error in
            if let value {
                continuation.resume(returning: value)
            } else {
                continuation.resume(throwing: error ?? CKError(.internalError))
            }
        }
    }
}

extension NSObject {
    /// A container or database like this one whose operations take these where they set nothing.
    fileprivate func finchConfigured<T>(_ configuration: CKOperation.Configuration?, _ group: CKOperationGroup?) -> T {
        perform(NSSelectorFromString("_finchConfiguredWithConfiguration:group:"), with: configuration, with: group)
            .takeUnretainedValue() as! T
    }
}

// MARK: - Containers

extension CKContainer {
    public func allLongLivedOperationIDs() async throws -> [CKOperation.ID] {
        try await async { fetchAllLongLivedOperationIDs(completionHandler: $0) }
    }

    public func longLivedOperation(for operationID: CKOperation.ID) async throws -> CKOperation? {
        try await withCheckedThrowingContinuation { continuation in
            fetchLongLivedOperation(withID: operationID) { operation, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: operation) }
            }
        }
    }
}

@nonobjc extension CKContainer {
    @discardableResult
    public func configuredWith<R>(
        configuration: CKOperation.Configuration? = nil, group: CKOperationGroup? = nil,
        body: (_ configuredContainer: CKContainer) throws -> R
    ) rethrows -> R {
        try body(finchConfigured(configuration, group))
    }

    @discardableResult
    @preconcurrency
    public func configuredWith<R>(
        configuration: CKOperation.Configuration? = nil, group: CKOperationGroup? = nil,
        body: @Sendable (_ configuredContainer: CKContainer) async throws -> R
    ) async rethrows -> R {
        try await body(finchConfigured(configuration, group))
    }

    private func identities<Key: Hashable>(
        _ infos: [CKUserIdentity.LookupInfo], _ key: @escaping (CKUserIdentity.LookupInfo) -> Key?,
        _ completionHandler: @escaping @Sendable (Result<[Key: CKUserIdentity], Error>) -> Void
    ) {
        let found = List<(Key, CKUserIdentity)>()
        let operation = CKDiscoverUserIdentitiesOperation(userIdentityLookupInfos: infos)
        operation.userIdentityDiscoveredBlock = { identity, info in
            if let key = key(info) { found.elements.append((key, identity)) }
        }
        operation.discoverUserIdentitiesResultBlock = {
            completionHandler(whole($0, Dictionary(found.elements) { $1 }))
        }
        add(operation)
    }

    @preconcurrency
    public func discoverUserIdentities(
        forEmailAddresses emails: [String],
        completionHandler: @escaping @Sendable (Result<[String: CKUserIdentity], Error>) -> Void
    ) {
        identities(emails.map { .init(emailAddress: $0) }, { $0.emailAddress }, completionHandler)
    }

    public func userIdentities(forEmailAddresses emails: [String]) async throws -> [String: CKUserIdentity] {
        try await async { discoverUserIdentities(forEmailAddresses: emails, completionHandler: $0) }
    }

    @preconcurrency
    public func discoverUserIdentities(
        forPhoneNumbers phoneNumbers: [String],
        completionHandler: @escaping @Sendable (Result<[String: CKUserIdentity], Error>) -> Void
    ) {
        identities(phoneNumbers.map { .init(phoneNumber: $0) }, { $0.phoneNumber }, completionHandler)
    }

    public func userIdentities(forPhoneNumbers phoneNumbers: [String]) async throws -> [String: CKUserIdentity] {
        try await async { discoverUserIdentities(forPhoneNumbers: phoneNumbers, completionHandler: $0) }
    }

    @preconcurrency
    public func discoverUserIdentities(
        forUserRecordIDs userRecordIDs: [CKRecord.ID],
        completionHandler: @escaping @Sendable (Result<[CKRecord.ID: CKUserIdentity], Error>) -> Void
    ) {
        identities(userRecordIDs.map { .init(userRecordID: $0) }, { $0.userRecordID }, completionHandler)
    }

    public func userIdentities(
        forUserRecordIDs userRecordIDs: [CKRecord.ID]
    ) async throws -> [CKRecord.ID: CKUserIdentity] {
        try await async { discoverUserIdentities(forUserRecordIDs: userRecordIDs, completionHandler: $0) }
    }

    private func participants<Key: Hashable>(
        _ infos: [CKUserIdentity.LookupInfo], _ key: @escaping (CKUserIdentity.LookupInfo) -> Key?,
        _ completionHandler: @escaping @Sendable (Result<[Key: Result<CKShare.Participant, Error>], Error>) -> Void
    ) {
        let found = Collected<Key, CKShare.Participant>()
        let operation = CKFetchShareParticipantsOperation(userIdentityLookupInfos: infos)
        operation.perShareParticipantResultBlock = { info, result in
            if let key = key(info) { found.results[key] = result }
        }
        operation.fetchShareParticipantsResultBlock = { completionHandler(whole($0, found.results)) }
        add(operation)
    }

    @preconcurrency
    public func fetchShareParticipants(
        forEmailAddresses emails: [String],
        completionHandler: @escaping @Sendable (Result<[String: Result<CKShare.Participant, Error>], Error>) -> Void
    ) {
        participants(emails.map { .init(emailAddress: $0) }, { $0.emailAddress }, completionHandler)
    }

    public func shareParticipants(
        forEmailAddresses emails: [String]
    ) async throws -> [String: Result<CKShare.Participant, Error>] {
        try await async { fetchShareParticipants(forEmailAddresses: emails, completionHandler: $0) }
    }

    @preconcurrency
    public func fetchShareParticipants(
        forPhoneNumbers phoneNumbers: [String],
        completionHandler: @escaping @Sendable (Result<[String: Result<CKShare.Participant, Error>], Error>) -> Void
    ) {
        participants(phoneNumbers.map { .init(phoneNumber: $0) }, { $0.phoneNumber }, completionHandler)
    }

    public func shareParticipants(
        forPhoneNumbers phoneNumbers: [String]
    ) async throws -> [String: Result<CKShare.Participant, Error>] {
        try await async { fetchShareParticipants(forPhoneNumbers: phoneNumbers, completionHandler: $0) }
    }

    @preconcurrency
    public func fetchShareParticipants(
        forUserRecordIDs userRecordIDs: [CKRecord.ID],
        completionHandler:
            @escaping @Sendable (Result<[CKRecord.ID: Result<CKShare.Participant, Error>], Error>) ->
            Void
    ) {
        participants(userRecordIDs.map { .init(userRecordID: $0) }, { $0.userRecordID }, completionHandler)
    }

    public func shareParticipants(
        forUserRecordIDs userRecordIDs: [CKRecord.ID]
    ) async throws -> [CKRecord.ID: Result<CKShare.Participant, Error>] {
        try await async { fetchShareParticipants(forUserRecordIDs: userRecordIDs, completionHandler: $0) }
    }

    public func shareParticipants(
        for lookupInfos: [CKUserIdentity.LookupInfo]
    ) async throws -> [CKUserIdentity.LookupInfo: Result<CKShare.Participant, Error>] {
        try await async { participants(lookupInfos, { $0 }, $0) }
    }

    @preconcurrency
    public func fetchShareMetadatas(
        for urls: [URL],
        completionHandler: @escaping @Sendable (Result<[URL: Result<CKShare.Metadata, Error>], Error>) -> Void
    ) {
        let found = Collected<URL, CKShare.Metadata>()
        let operation = CKFetchShareMetadataOperation(shareURLs: urls)
        operation.perShareMetadataResultBlock = { found.results[$0] = $1 }
        operation.fetchShareMetadataResultBlock = { completionHandler(whole($0, found.results)) }
        add(operation)
    }

    public func shareMetadatas(for urls: [URL]) async throws -> [URL: Result<CKShare.Metadata, Error>] {
        try await async { fetchShareMetadatas(for: urls, completionHandler: $0) }
    }

    @preconcurrency
    public func accept(
        _ metadatas: [CKShare.Metadata],
        completionHandler: @escaping @Sendable (Result<[CKShare.Metadata: Result<CKShare, Error>], Error>) -> Void
    ) {
        let accepted = Collected<CKShare.Metadata, CKShare>()
        let operation = CKAcceptSharesOperation(shareMetadatas: metadatas)
        operation.perShareResultBlock = { accepted.results[$0] = $1 }
        operation.acceptSharesResultBlock = { completionHandler(whole($0, accepted.results)) }
        add(operation)
    }

    public func accept(_ metadatas: [CKShare.Metadata]) async throws -> [CKShare.Metadata: Result<CKShare, Error>] {
        try await async { accept(metadatas, completionHandler: $0) }
    }

    public func requestShareAccess(for urls: [URL]) async throws -> [URL: Result<Void, Error>] {
        try await async { (completionHandler: @escaping @Sendable (Result<[URL: Result<Void, Error>], Error>) -> Void) in
            let requested = Collected<URL, Void>()
            let operation = CKShareRequestAccessOperation(shareURLs: urls)
            operation.perShareAccessRequestResultBlock = { requested.results[$0] = $1 }
            operation.shareAccessRequestResultBlock = { completionHandler(whole($0, requested.results)) }
            add(operation)
        }
    }
}

// MARK: - Databases

@nonobjc extension CKDatabase {
    @_disfavoredOverload
    public func records(matching query: CKQuery, inZoneWith zoneID: CKRecordZone.ID?) async throws -> [CKRecord] {
        try await async { perform(query, inZoneWith: zoneID, completionHandler: $0) }
    }
}

extension CKDatabase {
    public func subscription(for subscriptionID: CKSubscription.ID) async throws -> CKSubscription {
        try await async { fetch(withSubscriptionID: subscriptionID, completionHandler: $0) }
    }

    @discardableResult
    public func deleteSubscription(withID subscriptionID: CKSubscription.ID) async throws -> CKSubscription.ID {
        try await async { delete(withSubscriptionID: subscriptionID, completionHandler: $0) }
    }
}

@nonobjc extension CKDatabase {
    @discardableResult
    public func configuredWith<R>(
        configuration: CKOperation.Configuration? = nil, group: CKOperationGroup? = nil,
        body: (_ configuredDatabase: CKDatabase) throws -> R
    ) rethrows -> R {
        try body(finchConfigured(configuration, group))
    }

    @discardableResult
    @preconcurrency
    public func configuredWith<R>(
        configuration: CKOperation.Configuration? = nil, group: CKOperationGroup? = nil,
        body: @Sendable (_ configuredDatabase: CKDatabase) async throws -> R
    ) async rethrows -> R {
        try await body(finchConfigured(configuration, group))
    }

    @preconcurrency
    public func fetch(
        withRecordIDs recordIDs: [CKRecord.ID], desiredKeys: [CKRecord.FieldKey]? = nil,
        completionHandler: @escaping @Sendable (Result<[CKRecord.ID: Result<CKRecord, Error>], Error>) -> Void
    ) {
        let found = Collected<CKRecord.ID, CKRecord>()
        let operation = CKFetchRecordsOperation(recordIDs: recordIDs)
        operation.desiredKeys = desiredKeys
        operation.perRecordResultBlock = { found.results[$0] = $1 }
        operation.fetchRecordsResultBlock = { completionHandler(whole($0, found.results)) }
        add(operation)
    }

    public func records(
        for ids: [CKRecord.ID], desiredKeys: [CKRecord.FieldKey]? = nil
    ) async throws -> [CKRecord.ID: Result<CKRecord, Error>] {
        try await async { fetch(withRecordIDs: ids, desiredKeys: desiredKeys, completionHandler: $0) }
    }

    @preconcurrency
    public func modifyRecords(
        saving recordsToSave: [CKRecord], deleting recordIDsToDelete: [CKRecord.ID],
        savePolicy: CKModifyRecordsOperation.RecordSavePolicy = .ifServerRecordUnchanged, atomically: Bool = true,
        completionHandler:
            @escaping @Sendable (
                Result<
                    (
                        saveResults: [CKRecord.ID: Result<CKRecord, Error>],
                        deleteResults: [CKRecord.ID: Result<Void, Error>]
                    ), Error
                >
            ) -> Void
    ) {
        let saved = Collected<CKRecord.ID, CKRecord>()
        let deleted = Collected<CKRecord.ID, Void>()
        let operation = CKModifyRecordsOperation(recordsToSave: recordsToSave, recordIDsToDelete: recordIDsToDelete)
        operation.savePolicy = savePolicy
        operation.isAtomic = atomically
        operation.perRecordSaveBlock = { saved.results[$0] = $1 }
        operation.perRecordDeleteBlock = { deleted.results[$0] = $1 }
        operation.modifyRecordsResultBlock = { completionHandler(whole($0, (saved.results, deleted.results))) }
        add(operation)
    }

    public func modifyRecords(
        saving recordsToSave: [CKRecord], deleting recordIDsToDelete: [CKRecord.ID],
        savePolicy: CKModifyRecordsOperation.RecordSavePolicy = .ifServerRecordUnchanged, atomically: Bool = true
    ) async throws -> (
        saveResults: [CKRecord.ID: Result<CKRecord, Error>], deleteResults: [CKRecord.ID: Result<Void, Error>]
    ) {
        try await async {
            modifyRecords(
                saving: recordsToSave, deleting: recordIDsToDelete, savePolicy: savePolicy, atomically: atomically,
                completionHandler: $0)
        }
    }

    private func run(
        _ operation: CKQueryOperation, _ desiredKeys: [CKRecord.FieldKey]?, _ resultsLimit: Int,
        _ completionHandler:
            @escaping @Sendable (
                Result<
                    (matchResults: [(CKRecord.ID, Result<CKRecord, Error>)], queryCursor: CKQueryOperation.Cursor?), Error
                >
            ) -> Void
    ) {
        let matches = List<(CKRecord.ID, Result<CKRecord, Error>)>()
        operation.desiredKeys = desiredKeys
        operation.resultsLimit = resultsLimit
        operation.recordMatchedBlock = { matches.elements.append(($0, $1)) }
        operation.queryResultBlock = { completionHandler($0.map { (matches.elements, $0) }) }
        add(operation)
    }

    @preconcurrency
    public func fetch(
        withQuery query: CKQuery, inZoneWith zoneID: CKRecordZone.ID? = nil, desiredKeys: [CKRecord.FieldKey]? = nil,
        resultsLimit: Int = CKQueryOperation.maximumResults,
        completionHandler:
            @escaping @Sendable (
                Result<
                    (matchResults: [(CKRecord.ID, Result<CKRecord, Error>)], queryCursor: CKQueryOperation.Cursor?), Error
                >
            ) -> Void
    ) {
        let operation = CKQueryOperation(query: query)
        operation.zoneID = zoneID
        run(operation, desiredKeys, resultsLimit, completionHandler)
    }

    @preconcurrency
    public func fetch(
        withCursor queryCursor: CKQueryOperation.Cursor, desiredKeys: [CKRecord.FieldKey]? = nil,
        resultsLimit: Int = CKQueryOperation.maximumResults,
        completionHandler:
            @escaping @Sendable (
                Result<
                    (matchResults: [(CKRecord.ID, Result<CKRecord, Error>)], queryCursor: CKQueryOperation.Cursor?), Error
                >
            ) -> Void
    ) {
        run(CKQueryOperation(cursor: queryCursor), desiredKeys, resultsLimit, completionHandler)
    }

    public func records(
        matching query: CKQuery, inZoneWith zoneID: CKRecordZone.ID? = nil, desiredKeys: [CKRecord.FieldKey]? = nil,
        resultsLimit: Int = CKQueryOperation.maximumResults
    ) async throws -> (
        matchResults: [(CKRecord.ID, Result<CKRecord, Error>)], queryCursor: CKQueryOperation.Cursor?
    ) {
        try await async {
            fetch(
                withQuery: query, inZoneWith: zoneID, desiredKeys: desiredKeys, resultsLimit: resultsLimit,
                completionHandler: $0)
        }
    }

    public func records(
        continuingMatchFrom queryCursor: CKQueryOperation.Cursor, desiredKeys: [CKRecord.FieldKey]? = nil,
        resultsLimit: Int = CKQueryOperation.maximumResults
    ) async throws -> (
        matchResults: [(CKRecord.ID, Result<CKRecord, Error>)], queryCursor: CKQueryOperation.Cursor?
    ) {
        try await async {
            fetch(withCursor: queryCursor, desiredKeys: desiredKeys, resultsLimit: resultsLimit, completionHandler: $0)
        }
    }

    @preconcurrency
    public func fetch(
        withRecordZoneIDs zoneIDs: [CKRecordZone.ID],
        completionHandler: @escaping @Sendable (Result<[CKRecordZone.ID: Result<CKRecordZone, Error>], Error>) -> Void
    ) {
        let found = Collected<CKRecordZone.ID, CKRecordZone>()
        let operation = CKFetchRecordZonesOperation(recordZoneIDs: zoneIDs)
        operation.perRecordZoneResultBlock = { found.results[$0] = $1 }
        operation.fetchRecordZonesResultBlock = { completionHandler(whole($0, found.results)) }
        add(operation)
    }

    public func recordZones(
        for ids: [CKRecordZone.ID]
    ) async throws -> [CKRecordZone.ID: Result<CKRecordZone, Error>] {
        try await async { fetch(withRecordZoneIDs: ids, completionHandler: $0) }
    }

    @preconcurrency
    public func modifyRecordZones(
        saving recordZonesToSave: [CKRecordZone], deleting recordZoneIDsToDelete: [CKRecordZone.ID],
        completionHandler:
            @escaping @Sendable (
                Result<
                    (
                        saveResults: [CKRecordZone.ID: Result<CKRecordZone, Error>],
                        deleteResults: [CKRecordZone.ID: Result<Void, Error>]
                    ), Error
                >
            ) -> Void
    ) {
        let saved = Collected<CKRecordZone.ID, CKRecordZone>()
        let deleted = Collected<CKRecordZone.ID, Void>()
        let operation = CKModifyRecordZonesOperation(
            recordZonesToSave: recordZonesToSave, recordZoneIDsToDelete: recordZoneIDsToDelete)
        operation.perRecordZoneSaveBlock = { saved.results[$0] = $1 }
        operation.perRecordZoneDeleteBlock = { deleted.results[$0] = $1 }
        operation.modifyRecordZonesResultBlock = { completionHandler(whole($0, (saved.results, deleted.results))) }
        add(operation)
    }

    public func modifyRecordZones(
        saving recordZonesToSave: [CKRecordZone], deleting recordZoneIDsToDelete: [CKRecordZone.ID]
    ) async throws -> (
        saveResults: [CKRecordZone.ID: Result<CKRecordZone, Error>],
        deleteResults: [CKRecordZone.ID: Result<Void, Error>]
    ) {
        try await async {
            modifyRecordZones(saving: recordZonesToSave, deleting: recordZoneIDsToDelete, completionHandler: $0)
        }
    }

    @preconcurrency
    public func fetch(
        withSubscriptionIDs subscriptionIDs: [CKSubscription.ID],
        completionHandler:
            @escaping @Sendable (Result<[CKSubscription.ID: Result<CKSubscription, Error>], Error>) ->
            Void
    ) {
        let found = Collected<CKSubscription.ID, CKSubscription>()
        let operation = CKFetchSubscriptionsOperation(subscriptionIDs: subscriptionIDs)
        operation.perSubscriptionResultBlock = { found.results[$0] = $1 }
        operation.fetchSubscriptionsResultBlock = { completionHandler(whole($0, found.results)) }
        add(operation)
    }

    public func subscriptions(
        for ids: [CKSubscription.ID]
    ) async throws -> [CKSubscription.ID: Result<CKSubscription, Error>] {
        try await async { fetch(withSubscriptionIDs: ids, completionHandler: $0) }
    }

    @preconcurrency
    public func modifySubscriptions(
        saving subscriptionsToSave: [CKSubscription], deleting subscriptionIDsToDelete: [CKSubscription.ID],
        completionHandler:
            @escaping @Sendable (
                Result<
                    (
                        saveResults: [CKSubscription.ID: Result<CKSubscription, Error>],
                        deleteResults: [CKSubscription.ID: Result<Void, Error>]
                    ), Error
                >
            ) -> Void
    ) {
        let saved = Collected<CKSubscription.ID, CKSubscription>()
        let deleted = Collected<CKSubscription.ID, Void>()
        let operation = CKModifySubscriptionsOperation(
            subscriptionsToSave: subscriptionsToSave, subscriptionIDsToDelete: subscriptionIDsToDelete)
        operation.perSubscriptionSaveBlock = { saved.results[$0] = $1 }
        operation.perSubscriptionDeleteBlock = { deleted.results[$0] = $1 }
        operation.modifySubscriptionsResultBlock = { completionHandler(whole($0, (saved.results, deleted.results))) }
        add(operation)
    }

    public func modifySubscriptions(
        saving subscriptionsToSave: [CKSubscription], deleting subscriptionIDsToDelete: [CKSubscription.ID]
    ) async throws -> (
        saveResults: [CKSubscription.ID: Result<CKSubscription, Error>],
        deleteResults: [CKSubscription.ID: Result<Void, Error>]
    ) {
        try await async {
            modifySubscriptions(saving: subscriptionsToSave, deleting: subscriptionIDsToDelete, completionHandler: $0)
        }
    }
}

// MARK: - Changes

@nonobjc extension CKDatabase {
    public enum DatabaseChange {
        public struct Modification: Sendable, Hashable {
            public internal(set) var zoneID: CKRecordZone.ID
        }

        public struct Deletion: Sendable, Hashable {
            public internal(set) var zoneID: CKRecordZone.ID
            public internal(set) var reason: Reason

            public enum Reason: Sendable, Hashable {
                case deleted
                case purged
                case encryptedDataReset
            }

            public var purged: Bool { reason == .purged }
        }
    }

    public enum RecordZoneChange {
        public struct Modification: Sendable, Hashable {
            public internal(set) var record: CKRecord
        }

        public struct Deletion: Sendable, Hashable {
            public internal(set) var recordID: CKRecord.ID
            public internal(set) var recordType: CKRecord.RecordType
        }
    }

    @preconcurrency
    public func fetchDatabaseChanges(
        since changeToken: CKServerChangeToken?, resultsLimit: Int? = nil,
        completionHandler:
            @escaping @Sendable (
                Result<
                    (
                        modifications: [DatabaseChange.Modification], deletions: [DatabaseChange.Deletion],
                        changeToken: CKServerChangeToken, moreComing: Bool
                    ), Error
                >
            ) -> Void
    ) {
        let modified = List<DatabaseChange.Modification>()
        let deleted = List<DatabaseChange.Deletion>()
        let operation = CKFetchDatabaseChangesOperation(previousServerChangeToken: changeToken)
        if let resultsLimit { operation.resultsLimit = resultsLimit }
        operation.fetchAllChanges = false
        operation.recordZoneWithIDChangedBlock = { modified.elements.append(.init(zoneID: $0)) }
        operation.recordZoneWithIDWasDeletedBlock = { deleted.elements.append(.init(zoneID: $0, reason: .deleted)) }
        operation.recordZoneWithIDWasPurgedBlock = { deleted.elements.append(.init(zoneID: $0, reason: .purged)) }
        operation.recordZoneWithIDWasDeletedDueToUserEncryptedDataResetBlock = {
            deleted.elements.append(.init(zoneID: $0, reason: .encryptedDataReset))
        }
        operation.fetchDatabaseChangesResultBlock = {
            completionHandler($0.map { (modified.elements, deleted.elements, $0.serverChangeToken, $0.moreComing) })
        }
        add(operation)
    }

    public func databaseChanges(
        since changeToken: CKServerChangeToken?, resultsLimit: Int? = nil
    ) async throws -> (
        modifications: [DatabaseChange.Modification], deletions: [DatabaseChange.Deletion],
        changeToken: CKServerChangeToken, moreComing: Bool
    ) {
        try await async { fetchDatabaseChanges(since: changeToken, resultsLimit: resultsLimit, completionHandler: $0) }
    }

    @preconcurrency
    public func fetchRecordZoneChanges(
        inZoneWith zoneID: CKRecordZone.ID, since changeToken: CKServerChangeToken?,
        desiredKeys: [CKRecord.FieldKey]? = nil, resultsLimit: Int? = nil,
        completionHandler:
            @escaping @Sendable (
                Result<
                    (
                        modificationResultsByID: [CKRecord.ID: Result<RecordZoneChange.Modification, Error>],
                        deletions: [RecordZoneChange.Deletion], changeToken: CKServerChangeToken, moreComing: Bool
                    ), Error
                >
            ) -> Void
    ) {
        let modified = Collected<CKRecord.ID, RecordZoneChange.Modification>()
        let deleted = List<RecordZoneChange.Deletion>()
        let zone = List<(serverChangeToken: CKServerChangeToken, clientChangeTokenData: Data?, moreComing: Bool)>()
        let failure = List<Error>()
        let operation = CKFetchRecordZoneChangesOperation(
            recordZoneIDs: [zoneID],
            configurationsByRecordZoneID: [
                zoneID: .init(
                    previousServerChangeToken: changeToken, resultsLimit: resultsLimit, desiredKeys: desiredKeys)
            ])
        operation.fetchAllChanges = false
        operation.recordWasChangedBlock = { id, result in
            modified.results[id] = result.map { .init(record: $0) }
        }
        operation.recordWithIDWasDeletedBlock = { deleted.elements.append(.init(recordID: $0, recordType: $1)) }
        operation.recordZoneFetchResultBlock = { _, result in
            switch result {
            case .success(let value): zone.elements.append(value)
            case .failure(let error): failure.elements.append(error)
            }
        }
        operation.fetchRecordZoneChangesResultBlock = { result in
            // (the one zone's error says more than the operation's partial failure)
            if let error = failure.elements.last { return completionHandler(.failure(error)) }
            completionHandler(
                result.flatMap {
                    guard let last = zone.elements.last else { return .failure(CKError(.internalError)) }
                    return .success((modified.results, deleted.elements, last.serverChangeToken, last.moreComing))
                })
        }
        add(operation)
    }

    public func recordZoneChanges(
        inZoneWith zoneID: CKRecordZone.ID, since changeToken: CKServerChangeToken?,
        desiredKeys: [CKRecord.FieldKey]? = nil, resultsLimit: Int? = nil
    ) async throws -> (
        modificationResultsByID: [CKRecord.ID: Result<RecordZoneChange.Modification, Error>],
        deletions: [RecordZoneChange.Deletion], changeToken: CKServerChangeToken, moreComing: Bool
    ) {
        try await async {
            fetchRecordZoneChanges(
                inZoneWith: zoneID, since: changeToken, desiredKeys: desiredKeys, resultsLimit: resultsLimit,
                completionHandler: $0)
        }
    }
}
