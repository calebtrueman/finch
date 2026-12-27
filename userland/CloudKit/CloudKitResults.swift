// SPDX-License-Identifier: MIT OR Apache-2.0
// The operations' callbacks with Results. Each is the Objective-C callback of the same
// step, so whichever was set last is the one that's called.
@_exported import CloudKit
import Foundation

/// An operation's answer as a Result; one with neither a value nor an error is an internal error.
private func result<T>(_ value: T?, _ error: Error?) -> Result<T, Error> {
    if let error { return .failure(error) }
    if let value { return .success(value) }
    return .failure(CKError(.internalError))
}

private func result(_ error: Error?) -> Result<Void, Error> {
    if let error { return .failure(error) }
    return .success(())
}

extension Result where Failure == Error {
    fileprivate var value: Success? {
        if case .success(let value) = self { return value }
        return nil
    }
    fileprivate var error: Error? {
        if case .failure(let error) = self { return error }
        return nil
    }
}

@nonobjc extension CKQueryOperation {
    public var recordMatchedBlock: ((_ recordID: CKRecord.ID, _ recordResult: Result<CKRecord, Error>) -> Void)? {
        get { __recordMatchedBlock.map { block in { block($0, $1.value, $1.error) } } }
        set { __recordMatchedBlock = newValue.map { block in { block($0, result($1, $2)) } } }
    }
    public var queryResultBlock: ((_ operationResult: Result<CKQueryOperation.Cursor?, Error>) -> Void)? {
        get { queryCompletionBlock.map { block in { block($0.value ?? nil, $0.error) } } }
        set {
            queryCompletionBlock = newValue.map { block in
                { cursor, error in block(error.map { .failure($0) } ?? .success(cursor)) }
            }
        }
    }
}

@nonobjc extension CKFetchRecordsOperation {
    public var perRecordResultBlock: ((_ recordID: CKRecord.ID, _ recordResult: Result<CKRecord, Error>) -> Void)? {
        get { perRecordCompletionBlock.map { block in { block($1.value, $0, $1.error) } } }
        set {
            perRecordCompletionBlock = newValue.map { block in
                { record, recordID, error in
                    guard let recordID = recordID ?? record?.recordID else { return }
                    block(recordID, result(record, error))
                }
            }
        }
    }
    public var fetchRecordsResultBlock: ((_ operationResult: Result<Void, Error>) -> Void)? {
        get { fetchRecordsCompletionBlock.map { block in { block(nil, $0.error) } } }
        set { fetchRecordsCompletionBlock = newValue.map { block in { block(result($1)) } } }
    }
}

@nonobjc extension CKFetchRecordZoneChangesOperation {
    public var recordWasChangedBlock: ((_ recordID: CKRecord.ID, _ recordResult: Result<CKRecord, Error>) -> Void)? {
        get { __recordWasChangedBlock.map { block in { block($0, $1.value, $1.error) } } }
        set { __recordWasChangedBlock = newValue.map { block in { block($0, result($1, $2)) } } }
    }
    public var recordZoneFetchResultBlock:
        (
            (
                _ recordZoneID: CKRecordZone.ID,
                _ fetchChangesResult: Result<
                    (serverChangeToken: CKServerChangeToken, clientChangeTokenData: Data?, moreComing: Bool), Error
                >
            ) -> Void
        )?
    {
        get {
            recordZoneFetchCompletionBlock.map { block in
                { zoneID, result in
                    let value = result.value
                    block(
                        zoneID, value?.serverChangeToken, value?.clientChangeTokenData, value?.moreComing ?? false,
                        result.error)
                }
            }
        }
        set {
            recordZoneFetchCompletionBlock = newValue.map { block in
                { zoneID, token, data, more, error in
                    block(zoneID, result(token.map { ($0, data, more) }, error))
                }
            }
        }
    }
    public var fetchRecordZoneChangesResultBlock: ((_ operationResult: Result<Void, Error>) -> Void)? {
        get { fetchRecordZoneChangesCompletionBlock.map { block in { block($0.error) } } }
        set { fetchRecordZoneChangesCompletionBlock = newValue.map { block in { block(result($0)) } } }
    }
}

@nonobjc extension CKModifyRecordsOperation {
    public var perRecordSaveBlock: ((_ recordID: CKRecord.ID, _ saveResult: Result<CKRecord, Error>) -> Void)? {
        get { __perRecordSaveBlock.map { block in { block($0, $1.value, $1.error) } } }
        set { __perRecordSaveBlock = newValue.map { block in { block($0, result($1, $2)) } } }
    }
    public var perRecordDeleteBlock: ((_ recordID: CKRecord.ID, _ deleteResult: Result<Void, Error>) -> Void)? {
        get { __perRecordDeleteBlock.map { block in { block($0, $1.error) } } }
        set { __perRecordDeleteBlock = newValue.map { block in { block($0, result($1)) } } }
    }
    public var modifyRecordsResultBlock: ((_ operationResult: Result<Void, Error>) -> Void)? {
        get { modifyRecordsCompletionBlock.map { block in { block(nil, nil, $0.error) } } }
        set { modifyRecordsCompletionBlock = newValue.map { block in { block(result($2)) } } }
    }
}

@nonobjc extension CKAcceptSharesOperation {
    public var perShareResultBlock: ((_ metadata: CKShare.Metadata, _ metadataResult: Result<CKShare, Error>) -> Void)? {
        get { perShareCompletionBlock.map { block in { block($0, $1.value, $1.error) } } }
        set { perShareCompletionBlock = newValue.map { block in { block($0, result($1, $2)) } } }
    }
    public var acceptSharesResultBlock: ((_ operationResult: Result<Void, Error>) -> Void)? {
        get { acceptSharesCompletionBlock.map { block in { block($0.error) } } }
        set { acceptSharesCompletionBlock = newValue.map { block in { block(result($0)) } } }
    }
}

@nonobjc extension CKFetchShareMetadataOperation {
    public var perShareMetadataResultBlock: ((_ shareURL: URL, _ shareMetadataResult: Result<CKShare.Metadata, Error>) -> Void)?
    {
        get { perShareMetadataBlock.map { block in { block($0, $1.value, $1.error) } } }
        set { perShareMetadataBlock = newValue.map { block in { block($0, result($1, $2)) } } }
    }
    public var fetchShareMetadataResultBlock: ((_ operationResult: Result<Void, Error>) -> Void)? {
        get { fetchShareMetadataCompletionBlock.map { block in { block($0.error) } } }
        set { fetchShareMetadataCompletionBlock = newValue.map { block in { block(result($0)) } } }
    }
}

@nonobjc extension CKShareRequestAccessOperation {
    public var perShareAccessRequestResultBlock: ((URL, Result<Void, Error>) -> Void)? {
        get { __perShareAccessRequestCompletionBlock.map { block in { block($0, $1.error) } } }
        set { __perShareAccessRequestCompletionBlock = newValue.map { block in { block($0, result($1)) } } }
    }
    public var shareAccessRequestResultBlock: ((Result<Void, Error>) -> Void)? {
        get { __shareRequestAccessCompletionBlock.map { block in { block($0.error) } } }
        set { __shareRequestAccessCompletionBlock = newValue.map { block in { block(result($0)) } } }
    }
}

@nonobjc extension CKFetchSubscriptionsOperation {
    public var perSubscriptionResultBlock: ((_ subscriptionID: CKSubscription.ID, _ subscriptionResult: Result<CKSubscription, Error>) -> Void)?
    {
        get { __perSubscriptionCompletionBlock.map { block in { block($0, $1.value, $1.error) } } }
        set { __perSubscriptionCompletionBlock = newValue.map { block in { block($0, result($1, $2)) } } }
    }
    public var fetchSubscriptionsResultBlock: ((_ operationResult: Result<Void, Error>) -> Void)? {
        get { __fetchSubscriptionCompletionBlock.map { block in { block(nil, $0.error) } } }
        set { __fetchSubscriptionCompletionBlock = newValue.map { block in { block(result($1)) } } }
    }
}

@nonobjc extension CKModifySubscriptionsOperation {
    public var perSubscriptionSaveBlock: ((_ subscriptionID: CKSubscription.ID, _ saveResult: Result<CKSubscription, Error>) -> Void)?
    {
        get { __perSubscriptionSaveBlock.map { block in { block($0, $1.value, $1.error) } } }
        set { __perSubscriptionSaveBlock = newValue.map { block in { block($0, result($1, $2)) } } }
    }
    public var perSubscriptionDeleteBlock: ((_ subscriptionID: CKSubscription.ID, _ deleteResult: Result<Void, Error>) -> Void)?
    {
        get { __perSubscriptionDeleteBlock.map { block in { block($0, $1.error) } } }
        set { __perSubscriptionDeleteBlock = newValue.map { block in { block($0, result($1)) } } }
    }
    public var modifySubscriptionsResultBlock: ((_ operationResult: Result<Void, Error>) -> Void)? {
        get { __modifySubscriptionsCompletionBlock.map { block in { block(nil, nil, $0.error) } } }
        set { __modifySubscriptionsCompletionBlock = newValue.map { block in { block(result($2)) } } }
    }
}

@nonobjc extension CKFetchDatabaseChangesOperation {
    public var fetchDatabaseChangesResultBlock:
        ((_ operationResult: Result<(serverChangeToken: CKServerChangeToken, moreComing: Bool), Error>) -> Void)?
    {
        get {
            fetchDatabaseChangesCompletionBlock.map { block in
                { block($0.value?.serverChangeToken, $0.value?.moreComing ?? false, $0.error) }
            }
        }
        set {
            fetchDatabaseChangesCompletionBlock = newValue.map { block in
                { token, more, error in block(result(token.map { ($0, more) }, error)) }
            }
        }
    }
}

@nonobjc extension CKFetchRecordZonesOperation {
    public var perRecordZoneResultBlock: ((_ recordZoneID: CKRecordZone.ID, _ recordZoneResult: Result<CKRecordZone, Error>) -> Void)?
    {
        get { __perRecordZoneCompletionBlock.map { block in { block($0, $1.value, $1.error) } } }
        set { __perRecordZoneCompletionBlock = newValue.map { block in { block($0, result($1, $2)) } } }
    }
    public var fetchRecordZonesResultBlock: ((_ operationResult: Result<Void, Error>) -> Void)? {
        get { fetchRecordZonesCompletionBlock.map { block in { block(nil, $0.error) } } }
        set { fetchRecordZonesCompletionBlock = newValue.map { block in { block(result($1)) } } }
    }
}

@nonobjc extension CKModifyRecordZonesOperation {
    public var perRecordZoneSaveBlock: ((_ recordZoneID: CKRecordZone.ID, _ saveResult: Result<CKRecordZone, Error>) -> Void)?
    {
        get { __perRecordZoneSaveBlock.map { block in { block($0, $1.value, $1.error) } } }
        set { __perRecordZoneSaveBlock = newValue.map { block in { block($0, result($1, $2)) } } }
    }
    public var perRecordZoneDeleteBlock: ((_ recordZoneID: CKRecordZone.ID, _ deleteResult: Result<Void, Error>) -> Void)?
    {
        get { __perRecordZoneDeleteBlock.map { block in { block($0, $1.error) } } }
        set { __perRecordZoneDeleteBlock = newValue.map { block in { block($0, result($1)) } } }
    }
    public var modifyRecordZonesResultBlock: ((_ operationResult: Result<Void, Error>) -> Void)? {
        get { modifyRecordZonesCompletionBlock.map { block in { block(nil, nil, $0.error) } } }
        set { modifyRecordZonesCompletionBlock = newValue.map { block in { block(result($2)) } } }
    }
}

@nonobjc extension CKFetchWebAuthTokenOperation {
    public var fetchWebAuthTokenResultBlock: ((_ operationResult: Result<String, Error>) -> Void)? {
        get { fetchWebAuthTokenCompletionBlock.map { block in { block($0.value, $0.error) } } }
        set { fetchWebAuthTokenCompletionBlock = newValue.map { block in { block(result($0, $1)) } } }
    }
}

@nonobjc extension CKDiscoverAllUserIdentitiesOperation {
    public var discoverAllUserIdentitiesResultBlock: ((_ operationResult: Result<Void, Error>) -> Void)? {
        get { discoverAllUserIdentitiesCompletionBlock.map { block in { block($0.error) } } }
        set { discoverAllUserIdentitiesCompletionBlock = newValue.map { block in { block(result($0)) } } }
    }
}

@nonobjc extension CKDiscoverUserIdentitiesOperation {
    public var discoverUserIdentitiesResultBlock: ((_ operationResult: Result<Void, Error>) -> Void)? {
        get { discoverUserIdentitiesCompletionBlock.map { block in { block($0.error) } } }
        set { discoverUserIdentitiesCompletionBlock = newValue.map { block in { block(result($0)) } } }
    }
}

@nonobjc extension CKFetchShareParticipantsOperation {
    public var perShareParticipantResultBlock:
        (
            (_ lookupInfo: CKUserIdentity.LookupInfo, _ shareParticipantResult: Result<CKShare.Participant, Error>) ->
                Void
        )?
    {
        get { __perShareParticipantCompletionBlock.map { block in { block($0, $1.value, $1.error) } } }
        set { __perShareParticipantCompletionBlock = newValue.map { block in { block($0, result($1, $2)) } } }
    }
    public var fetchShareParticipantsResultBlock: ((_ operationResult: Result<Void, Error>) -> Void)? {
        get { fetchShareParticipantsCompletionBlock.map { block in { block($0.error) } } }
        set { fetchShareParticipantsCompletionBlock = newValue.map { block in { block(result($0)) } } }
    }
}

@nonobjc extension CKSystemSharingUIObserver {
    @preconcurrency
    public var systemSharingUIDidSaveShareBlock: (@Sendable (_ recordID: CKRecord.ID, _ saveResult: Result<CKShare, Error>) -> Void)?
    {
        get { __systemSharingUIDidSaveShareBlock.map { block in { block($0, $1.value, $1.error) } } }
        set { __systemSharingUIDidSaveShareBlock = newValue.map { block in { block($0, result($1, $2)) } } }
    }
    @preconcurrency
    public var systemSharingUIDidStopSharingBlock: (@Sendable (_ recordID: CKRecord.ID, _ deleteResult: Result<Void, Error>) -> Void)?
    {
        get { __systemSharingUIDidStopSharingBlock.map { block in { block($0, $1.error) } } }
        set { __systemSharingUIDidStopSharingBlock = newValue.map { block in { block($0, result($1)) } } }
    }
}
