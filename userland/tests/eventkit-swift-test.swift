// SPDX-License-Identifier: MIT OR Apache-2.0
// finch-eventkit-swift-test: EventKit's Swift half, against Apple's and Finch's to compare: the typed
// message of a store's changes, read, made, posted and observed. It uses nobody's calendars.
import EventKit

@MainActor func run() async {
    print("image:", String(cString: class_getImageName(EKEventStore.self)!))
    typealias Changed = EKEventStore.EventStoreChanged
    print(Changed.name.rawValue, Changed.name == .EKEventStoreChanged)
    print("read", Changed.makeMessage(Notification(name: .EKEventStoreChanged)) != nil, Changed.makeMessage(Notification(name: Notification.Name("other"))) != nil)
    let made = Changed.makeNotification(Changed())
    print("made", made.name.rawValue, made.object == nil, (made.userInfo ?? [:]).map { "\($0.key)=\($0.value)" }.sorted())

    let center = NotificationCenter()
    let store = EKEventStore()
    var seen = 0
    let all = center.addObserver(of: EKEventStore.self, for: .changed) { _ in seen += 1 }
    let one = center.addObserver(of: store, for: .changed) { _ in seen += 10 }
    center.post(name: .EKEventStoreChanged, object: store)
    print("seen", seen)
    center.post(name: .EKEventStoreChanged, object: nil)
    print("seen", seen)
    center.post(Changed(), subject: store)
    print("seen", seen)
    center.removeObserver(all)
    center.removeObserver(one)
    center.post(Changed(), subject: store)
    print("seen", seen)

    print(EKError(.noCalendar).code == .noCalendar, EKError.errorDomain, EKError(.noStartDate).errorCode)
    do { try store.save(EKEvent(eventStore: store), span: .thisEvent) } catch let error as EKError { print("save", error.code.rawValue) } catch { print(error) }
}
await run()
