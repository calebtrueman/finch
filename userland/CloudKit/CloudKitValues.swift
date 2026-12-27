// SPDX-License-Identifier: MIT OR Apache-2.0
// What the open overlay (Swift 5.2.5's CloudKit sources) hasn't: which types can be sent
// between tasks, the keys that became properties, and one-time links.
@_exported import CloudKit
import Foundation

@nonobjc extension CKAsset: @unchecked Sendable {}
@nonobjc extension CKAllowedSharingOptions: @unchecked Sendable {}
@nonobjc extension CKDatabaseSubscription: @unchecked Sendable {}
@nonobjc extension CKNotification.ID: @unchecked Sendable {}
extension CKQuery: @unchecked Sendable {}
@nonobjc extension CKQuerySubscription: @unchecked Sendable {}
@nonobjc extension CKRecord: @unchecked Sendable {}
@nonobjc extension CKRecordZone: @unchecked Sendable {}
@nonobjc extension CKRecordZone.ID: @unchecked Sendable {}
@nonobjc extension CKRecordZoneSubscription: @unchecked Sendable {}
@nonobjc extension CKShare: @unchecked Sendable {}
@nonobjc extension CKShare.Metadata: @unchecked Sendable {}
@nonobjc extension CKShare.Participant: @unchecked Sendable {}
@nonobjc extension CKSubscription: @unchecked Sendable {}
@nonobjc extension CKSubscription.NotificationInfo: @unchecked Sendable {}
@nonobjc extension CKSystemSharingUIObserver: @unchecked Sendable {}
@nonobjc extension CKUserIdentity: @unchecked Sendable {}
@nonobjc extension CKUserIdentity.LookupInfo: @unchecked Sendable {}
@nonobjc extension CKQueryOperation.Cursor: @unchecked Sendable {}
@nonobjc extension CKFetchRecordZoneChangesOperation.ZoneConfiguration: @unchecked Sendable {}
@nonobjc extension CKOperation.Configuration: @unchecked Sendable {}
@nonobjc extension CKOperationGroup: @unchecked Sendable {}

@nonobjc extension CKShare {
    public func oneTimeURL(for participantID: CKShare.Participant.ID) -> URL? {
        __oneTimeURL(forParticipantID: participantID)
    }
}

extension CKShare.Participant {
    public typealias ID = String
}

@nonobjc extension CKShare.Participant {
    @backDeployed(before: macOS 15.0)
    final public var participantID: CKShare.Participant.ID { __participantID }
}

// MARK: - The names of before nested types were imported nested

@nonobjc extension CKContainer {
    public enum Application {
        public typealias Permissions = CKContainer.ApplicationPermissions
        public typealias PermissionStatus = CKContainer.ApplicationPermissionStatus
        public typealias PermissionBlock = CKContainer.ApplicationPermissionBlock
    }
}
public typealias CKContainer_Application_Permissions = CKContainer.ApplicationPermissions
public typealias CKContainer_Application_PermissionStatus = CKContainer.ApplicationPermissionStatus
public typealias CKContainer_Application_PermissionBlock = CKContainer.ApplicationPermissionBlock

@nonobjc extension CKRecord.Reference {
    public typealias Action = CKRecord.ReferenceAction
}
public typealias CKRecord_Reference_Action = CKRecord.ReferenceAction

@nonobjc extension CKShare.Participant {
    public typealias AcceptanceStatus = CKShare.ParticipantAcceptanceStatus
    public typealias Permission = CKShare.ParticipantPermission
    public typealias Role = CKShare.ParticipantRole
}
public typealias CKShare_Participant_AcceptanceStatus = CKShare.ParticipantAcceptanceStatus
public typealias CKShare_Participant_Permission = CKShare.ParticipantPermission
public typealias CKShare_Participant_Role = CKShare.ParticipantRole

extension CKSubscription {
    public typealias ID = String
}

@nonobjc extension CKOperation {
    public typealias ID = String
}

// MARK: - Newer declarations

extension CKRecord.SystemFieldKey {
    @backDeployed(before: macOS 14.0)
    public static var recordID: CKRecord.FieldKey { __CKRecordRecordIDKey as CKRecord.FieldKey }
    @backDeployed(before: macOS 14.0)
    public static var creatorUserRecordID: CKRecord.FieldKey { __CKRecordCreatorUserRecordIDKey as CKRecord.FieldKey }
    @backDeployed(before: macOS 14.0)
    public static var creationDate: CKRecord.FieldKey { __CKRecordCreationDateKey as CKRecord.FieldKey }
    @backDeployed(before: macOS 14.0)
    public static var lastModifiedUserRecordID: CKRecord.FieldKey {
        __CKRecordLastModifiedUserRecordIDKey as CKRecord.FieldKey
    }
    @backDeployed(before: macOS 14.0)
    public static var modificationDate: CKRecord.FieldKey { __CKRecordModificationDateKey as CKRecord.FieldKey }
}
