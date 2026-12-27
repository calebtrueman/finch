/* SPDX-License-Identifier: MIT OR Apache-2.0 */
// CloudKit's Swift half: fields, results, options, pending changes and events, compared with
// macOS's. With "live" (Finch only: macOS's needs an entitled app and would use the account
// that's signed in), databases and a sync engine without an account.
import CloudKit
import CoreLocation
import Darwin

func image(_ symbol: String) -> String {
    var info = Dl_info()
    guard let address = dlsym(dlopen(nil, RTLD_NOW), symbol), dladdr(address, &info) != 0 else { return "none" }
    return String(cString: info.dli_fname)
}

/// The text without addresses and group identifiers.
func masked(_ value: Any) -> String {
    "\(value)".replacing(#/0x[0-9a-f]+/#, with: "P").replacing(#/groupID=[0-9A-F]+/#, with: "groupID=G")
}

func check(_ name: String, _ value: Any?) { print(name, value.map { masked($0) } ?? "nil") }

func code(_ error: Error?) -> String { (error as? CKError).map { "CKError \($0.code.rawValue)" } ?? "\(error as Any)" }

func outcome<T>(_ result: Result<T, Error>) -> String {
    switch result {
    case .success(let value): return "success \(masked(value))"
    case .failure(let error): return "failure \(code(error))"
    }
}

let one = CKRecordZone.ID(zoneName: "One")
let two = CKRecordZone.ID(zoneName: "Two")
let a = CKRecord.ID(recordName: "a", zoneID: one)
let b = CKRecord.ID(recordName: "b", zoneID: two)

func fields() {
    let record = CKRecord(recordType: "Bird", recordID: a)
    record["name"] = "finch"
    record["legs"] = 2
    record["weight"] = 14.5
    record["sings"] = true
    record["seen"] = Date(timeIntervalSinceReferenceDate: 0)
    record["photo"] = Data([1, 2, 3])
    record["colours"] = ["red", "brown"]
    record["place"] = CLLocation(latitude: 1, longitude: 2)
    record["nest"] = CKRecord.Reference(recordID: b, action: .deleteSelf)
    let name: String? = record["name"]
    let legs: Int? = record["legs"]
    let small: Int8? = record["legs"]
    let weight: Double? = record["weight"]
    let sings: Bool? = record["sings"]
    let photo: Data? = record["photo"]
    let colours: [String]? = record["colours"]
    let missing: String? = record["none"]
    check("fields", [name as Any, legs as Any, small as Any, weight as Any, sings as Any, photo as Any])
    check("list", colours)
    let place: CLLocation? = record["place"], nest: CKRecord.Reference? = record["nest"]
    check("objects", [place?.coordinate.latitude as Any, nest?.recordID.recordName as Any])
    check("missing", missing)
    let number = record["legs"] as (any CKRecordValueProtocol)?
    let half = record["weight"] as (any CKRecordValueProtocol)?
    check("natural", [type(of: number!), type(of: half!)])
    check("keys", record.allKeys().sorted())
    check("changed", record.changedKeys().sorted())
    check("iterated", record.map(\.0).sorted())
    record["name"] = nil as String?
    check("removed", record.allKeys().contains("name"))
    check("type", record.recordType)
    check("made", CKRecord(recordType: "Bird").recordID.zoneID.zoneName)
    check(
        "system",
        [
            CKRecord.SystemType.userRecord, CKRecord.SystemType.share, CKRecord.SystemFieldKey.parent,
            CKRecord.SystemFieldKey.share, CKRecord.SystemFieldKey.recordID, CKRecord.SystemFieldKey.creationDate,
            CKRecord.SystemFieldKey.modificationDate, CKRecord.SystemFieldKey.creatorUserRecordID,
            CKRecord.SystemFieldKey.lastModifiedUserRecordID, CKShare.SystemFieldKey.title,
            CKShare.SystemFieldKey.thumbnailImageData, CKShare.SystemFieldKey.shareType,
        ])
    check("default", [CKRecordZone.ID.defaultZoneName, CKRecordZone.ID.default.ownerName])
    check("query", CKQuery(recordType: "Bird", predicate: NSPredicate(value: true)).recordType)

    let error = CKError(
        .partialFailure,
        userInfo: [
            CKPartialErrorsByItemIDKey: [a: CKError(.zoneNotFound) as NSError], CKErrorRetryAfterKey: 3.5,
            CKRecordChangedErrorServerRecordKey: record,
        ])
    check("error", [error.partialErrorsByItemID?.count as Any, error.retryAfterSeconds as Any])
    check("records", [error.serverRecord === record, error.clientRecord == nil, error.ancestorRecord == nil])
}

func subscriptions() {
    let query = CKQuerySubscription(recordType: "Bird", predicate: NSPredicate(value: true), subscriptionID: "q")
    check("subscription", [query.subscriptionID, query.recordType as Any, query.querySubscriptionOptions.rawValue])
    let zone = CKRecordZoneSubscription(zoneID: one, subscriptionID: "z")
    zone.recordType = "Bird"
    check("zone", [zone.subscriptionID, zone.recordType as Any, zone.zoneID.zoneName])
    let database = CKDatabaseSubscription(subscriptionID: "d")
    check("database", [database.subscriptionID, database.recordType as Any])
    let info = CKSubscription.NotificationInfo(
        alertBody: "body", alertLocalizationKey: "key", alertLocalizationArgs: ["name"], title: "title",
        soundName: "ping", desiredKeys: ["name", "legs"], shouldBadge: true)
    check("info", [info.alertBody as Any, info.alertLocalizationArgs as Any, info.title as Any, info.soundName as Any])
    check("info", [info.desiredKeys as Any, info.shouldBadge, info.shouldSendContentAvailable, info.category as Any])
}

func results() {
    let record = CKRecord(recordType: "Bird", recordID: a)
    let failed = CKError(.zoneNotFound)
    let modify = CKModifyRecordsOperation(recordsToSave: [record], recordIDsToDelete: [b])
    check("none", modify.perRecordSaveBlock == nil && modify.modifyRecordsResultBlock == nil)
    modify.perRecordSaveBlock = { check("saved \($0.recordName)", outcome($1.map(\.recordType))) }
    modify.perRecordDeleteBlock = { check("deleted \($0.recordName)", outcome($1)) }
    modify.modifyRecordsResultBlock = { check("modified", outcome($0)) }
    modify.perRecordSaveBlock?(a, .success(record))
    modify.perRecordSaveBlock?(a, .failure(failed))
    modify.perRecordDeleteBlock?(b, .success(()))
    modify.perRecordDeleteBlock?(b, .failure(failed))
    modify.modifyRecordsResultBlock?(.success(()))
    modify.modifyRecordsResultBlock?(.failure(failed))
    modify.perRecordSaveBlock = nil
    check("cleared", modify.perRecordSaveBlock == nil)

    let fetch = CKFetchRecordsOperation(recordIDs: [a])
    fetch.desiredKeys = ["name"]
    fetch.perRecordResultBlock = { check("fetched \($0.recordName)", outcome($1.map(\.recordType))) }
    fetch.perRecordResultBlock?(a, .success(record))
    fetch.perRecordResultBlock?(a, .failure(failed))
    check("keys", fetch.desiredKeys)
    let query = CKQueryOperation(query: CKQuery(recordType: "Bird", predicate: NSPredicate(value: true)))
    query.queryResultBlock = { check("queried", outcome($0)) }
    query.queryResultBlock?(.success(nil))
    query.queryResultBlock?(.failure(failed))
    query.recordMatchedBlock = { check("matched \($0.recordName)", outcome($1.map(\.recordType))) }
    query.recordMatchedBlock?(a, .success(record))
    let zones = CKFetchRecordZoneChangesOperation(
        recordZoneIDs: [one],
        configurationsByRecordZoneID: [one: .init(resultsLimit: 5, desiredKeys: ["name"])])
    check("zones", [zones.recordZoneIDs?.count as Any, zones.configurationsByRecordZoneID?[one]?.resultsLimit as Any])
    zones.recordZoneFetchResultBlock = { check("zone \($0.zoneName)", outcome($1)) }
    zones.recordZoneFetchResultBlock?(one, .failure(failed))
    zones.recordWithIDWasDeletedBlock = { check("gone \($0.recordName)", $1) }
    zones.recordWithIDWasDeletedBlock?(a, "Bird")
    let saving = CKModifySubscriptionsOperation(subscriptionsToSave: [], subscriptionIDsToDelete: ["q"])
    check("subscriptions", saving.subscriptionIDsToDelete)
    saving.modifySubscriptionsResultBlock = { check("subscribed", outcome($0)) }
    saving.modifySubscriptionsResultBlock?(.success(()))
}

func options() async {
    typealias Fetch = CKSyncEngine.FetchChangesOptions
    typealias Send = CKSyncEngine.SendChangesOptions
    let group = CKOperationGroup()
    group.name = "group"
    for scope in [Fetch.Scope.all, .allExcluding([one]), .zoneIDs([one, two]), .zoneIDs([])] {
        check("fetch", [scope, Fetch(scope: scope, operationGroup: group), scope.contains(one), scope.contains(two)])
    }
    for scope in [Send.Scope.all, .allExcluding([one]), .zoneIDs([one]), .recordIDs([a]), .recordIDs([a, b])] {
        check("send", [scope, Send(scope: scope, operationGroup: group), scope.contains(a), scope.contains(b)])
        check("pending", [scope.contains(.saveRecord(a)), scope.contains(.deleteRecord(b))])
    }
    check("equal", [Fetch.Scope.zoneIDs([one, two]) == .zoneIDs([two, one]), Fetch.Scope.all == .allExcluding([])])
    check("groups", [Fetch().operationGroup.name as Any, Send().operationGroup.name as Any])
    check("reasons", [CKSyncEngine.SyncReason.manual, .scheduled])

    let record = CKRecord(recordType: "Bird", recordID: a)
    typealias Batch = CKSyncEngine.RecordZoneChangeBatch
    check("batch", Batch())
    check("batch", Batch(recordsToSave: [record], recordIDsToDelete: [b], atomicByZone: true))
    let some = await Batch(pendingChanges: [.saveRecord(a), .deleteRecord(b), .saveRecord(b)]) {
        $0 == a ? record : nil
    }
    check("provided", some)
    check("empty", await Batch(pendingChanges: []) { _ in nil })
    check("none", await Batch(pendingChanges: [.saveRecord(a)]) { _ in nil })
    let ids = (0..<600).map { CKRecord.ID(recordName: "r\($0)") }
    check("deletes", await Batch(pendingChanges: ids.map { .deleteRecord($0) }) { _ in nil }?.recordIDsToDelete.count)
    let large = await Batch(pendingChanges: ids.map { .saveRecord($0) }) {
        let record = CKRecord(recordType: "Bird", recordID: $0)
        record["photo"] = Data(count: 100_000)
        return record
    }
    check("large", large?.recordsToSave.count)
    check("changes", [CKSyncEngine.PendingRecordZoneChange.saveRecord(a), .deleteRecord(a)])
    check("zone changes", CKSyncEngine.PendingDatabaseChange.deleteZone(one))
    let zone = CKSyncEngine.PendingDatabaseChange.saveZone(CKRecordZone(zoneID: one))
    check("same", [zone == .saveZone(CKRecordZone(zoneID: one)), zone == .deleteZone(one)])
    typealias User = CKSyncEngine.Event.AccountChange.ChangeType
    check("users", [User.signIn(currentUser: a) == .signIn(currentUser: a), User.signIn(currentUser: a) == .signOut(previousUser: a)])
    typealias Saved = CKSyncEngine.State.Serialization
    for text in ["{}", "[]", #"{"data":""}"#] {
        do {
            let saved = try JSONDecoder().decode(Saved.self, from: Data(text.utf8))
            check("decoded", String(decoding: try JSONEncoder().encode(saved), as: UTF8.self))
        } catch DecodingError.keyNotFound(let key, _) {
            check("no key", key.stringValue)
        } catch DecodingError.typeMismatch { check("mismatch", text) } catch { check("error", error) }
    }
}

final class Delegate: CKSyncEngineDelegate, @unchecked Sendable {
    var last: CKSyncEngine.State.Serialization?
    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        if case .stateUpdate(let update) = event { last = update.stateSerialization }
    }
    func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? { nil }
}

func live() async throws {
    let container = CKContainer(identifier: "iCloud.finch.test")
    let database = container.privateCloudDatabase
    func failure(_ name: String, _ body: () async throws -> Void) async {
        do {
            try await body()
            check(name, "succeeded")
        } catch { check(name, code(error)) }
    }
    await failure("records") { _ = try await database.records(for: [a, b]) }
    await failure("modify") { _ = try await database.modifyRecords(saving: [], deleting: [a]) }
    await failure("query") {
        _ = try await database.records(matching: CKQuery(recordType: "Bird", predicate: NSPredicate(value: true)))
    }
    await failure("zones") { _ = try await database.recordZones(for: [one]) }
    await failure("modify zones") { _ = try await database.modifyRecordZones(saving: [], deleting: [one]) }
    await failure("subscriptions") { _ = try await database.subscriptions(for: ["q"]) }
    await failure("subscription") { _ = try await database.subscription(for: "q") }
    await failure("database changes") { _ = try await database.databaseChanges(since: nil) }
    await failure("zone changes") { _ = try await database.recordZoneChanges(inZoneWith: one, since: nil) }
    let url = URL(string: "https://example.com/share")!
    await failure("metadatas") { _ = try await container.shareMetadatas(for: [url]) }
    await failure("access") { _ = try await container.requestShareAccess(for: [url]) }
    await failure("participants") { _ = try await container.shareParticipants(forEmailAddresses: ["a@example.com"]) }
    await failure("operations") { _ = try await container.allLongLivedOperationIDs() }

    let configuration = CKOperation.Configuration()
    let group = CKOperationGroup()
    configuration.timeoutIntervalForRequest = 7
    group.name = "group"
    let operation = CKFetchRecordsOperation(recordIDs: [a])
    let own = CKFetchRecordsOperation(recordIDs: [a])
    own.configuration.timeoutIntervalForRequest = 9
    database.configuredWith(configuration: configuration, group: group) {
        check("configured", [$0.databaseScope == database.databaseScope, $0 !== database])
        $0.add(operation)
        $0.add(own)
    }
    let timeouts = [operation, own].map(\.configuration.timeoutIntervalForRequest)
    check("configuration", [timeouts, operation.group?.name as Any])

    let delegate = Delegate()
    let engine = CKSyncEngine(.init(database: database, stateSerialization: nil, delegate: delegate))
    let state = engine.state
    state.add(pendingRecordZoneChanges: [.saveRecord(a), .saveRecord(b), .deleteRecord(a)])
    state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: one)), .deleteZone(two)])
    state.hasPendingUntrackedChanges = true
    check("pending", state.pendingRecordZoneChanges)
    await failure("fetch") { try await engine.fetchChanges() }
    await failure("send") { try await engine.sendChanges() }
    for _ in 0..<100 where delegate.last == nil { try await Task.sleep(for: .milliseconds(20)) }
    try await Task.sleep(for: .milliseconds(100))
    let saved = try JSONEncoder().encode(delegate.last)
    let restored = CKSyncEngine(
        .init(
            database: database,
            stateSerialization: try JSONDecoder().decode(
                CKSyncEngine.State.Serialization.self, from: saved), delegate: delegate)
    ).state
    check("restored", restored.pendingRecordZoneChanges == state.pendingRecordZoneChanges)
    check("restored", restored.pendingDatabaseChanges == state.pendingDatabaseChanges)
    check("restored", restored.hasPendingUntrackedChanges)
    restored.remove(pendingRecordZoneChanges: [.saveRecord(a), .saveRecord(b)])
    check("removed", restored.pendingRecordZoneChanges)
}

@main struct Test {
    static func main() async throws {
        print("image", image("$sSo8CKRecordC8CloudKitE10recordTypeSSvg"))
        if CommandLine.arguments.contains("live") { return try await live() }
        fields()
        subscriptions()
        results()
        await options()
    }
}
