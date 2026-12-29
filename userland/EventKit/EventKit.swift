// SPDX-License-Identifier: MIT OR Apache-2.0
// The Swift half: the typed message of a store's changes.
@_exported import EventKit
import Foundation

extension EKEventStore {
    @available(macOS 26, *)
    public struct EventStoreChanged: NotificationCenter.MainActorMessage {
        public typealias Subject = EKEventStore
        public static var name: Notification.Name { .EKEventStoreChanged }
        public init() {}

        @MainActor public static func makeMessage(_ notification: Notification) -> EventStoreChanged? {
            EventStoreChanged()
        }

        @MainActor public static func makeNotification(_ message: EventStoreChanged) -> Notification {
            Notification(name: name, object: nil, userInfo: [
                "EKEventStoreCalendarDataChangedUserInfoKey": 1, "EKEventStoreRemindersDataChangedUserInfoKey": 1, "EKEventStoreChangeTypeUserInfoKey": 0,
            ])
        }
    }
}

@available(macOS 26, *)
extension NotificationCenter.MessageIdentifier where Self == NotificationCenter.BaseMessageIdentifier<EKEventStore.EventStoreChanged> {
    public static var changed: NotificationCenter.BaseMessageIdentifier<EKEventStore.EventStoreChanged> { .init() }
}
