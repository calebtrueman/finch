// SPDX-License-Identifier: MIT OR Apache-2.0
// finch-swift-messages-test: Foundation's typed notification messages: each one's
// name, what it reads out of a notification, the notification it makes, and posting and
// observing them. For the diff between Apple's Foundation and Finch's.
import Foundation

let center = NotificationCenter()

func describe(_ n: Notification) -> String {
    let info = (n.userInfo ?? [:]).map { "\($0.key)=\(type(of: $0.value)):\($0.value)" }.sorted().joined(separator: ", ")
        .replacing(#/0x[0-9a-f]+/#, with: "0x")
    return "\(n.name.rawValue) object \(n.object == nil ? "nil" : "\(type(of: n.object!))") info \(n.userInfo == nil ? "nil" : "[\(info)]")"
}

func asynchronous<M: NotificationCenter.AsyncMessage>(_ type: M.Type, _ infos: [[AnyHashable: Any]?] = [nil, [:]], object: Any? = nil) {
    print(type, type.name.rawValue)
    for info in infos {
        let n = Notification(name: type.name, object: object, userInfo: info)
        if let m = type.makeMessage(n) {
            print("  read", String(describing: m).replacing(#/0x[0-9a-f]+/#, with: "0x"))
            print("  made", describe(type.makeNotification(m)))
        } else {
            print("  not read")
        }
    }
    print("  other name", type.makeMessage(Notification(name: Notification.Name("other"))) != nil)
}

@MainActor func main<M: NotificationCenter.MainActorMessage>(_ type: M.Type, _ infos: [[AnyHashable: Any]?] = [nil, [:]], object: Any? = nil) {
    print(type, type.name.rawValue)
    for info in infos {
        let n = Notification(name: type.name, object: object, userInfo: info)
        if let m = type.makeMessage(n) {
            print("  read", String(describing: m).replacing(#/0x[0-9a-f]+/#, with: "0x"))
            print("  made", describe(type.makeNotification(m)))
        } else {
            print("  not read")
        }
    }
    print("  other name", type.makeMessage(Notification(name: Notification.Name("other"))) != nil)
}

@MainActor func run() {
    asynchronous(HTTPCookieStorage.CookiesChangedMessage.self)
    asynchronous(NSMetadataQuery.DidFinishGatheringMessage.self)
    asynchronous(NSMetadataQuery.DidStartGatheringMessage.self)
    asynchronous(Calendar.CalendarDayChangedMessage.self)
    asynchronous(ProcessInfo.PowerStateDidChangeMessage.self)
    asynchronous(ProcessInfo.ThermalStateDidChangeMessage.self)
    asynchronous(Bundle.DidLoadMessage.self, [nil, ["NSLoadedClasses": ["A"]]])
    asynchronous(UserDefaults.DidChangeMessage.self)
    asynchronous(Process.DidTerminateMessage.self)
    asynchronous(Port.DidBecomeInvalidMessage.self)
    asynchronous(FileHandle.DataAvailableMessage.self)
    main(Date.SystemClockDidChangeMessage.self)
    main(UserDefaults.SizeLimitExceededMessage.self)
    main(Locale.CurrentLocaleDidChangeMessage.self)
    main(FileManager.UbiquityIdentityDidChangeMessage.self)
    main(NSExtensionContext.DidBecomeActiveMessage.self)
    main(NSExtensionContext.DidEnterBackgroundMessage.self)
    main(NSExtensionContext.WillEnterForegroundMessage.self)
    main(NSExtensionContext.WillResignActiveMessage.self)

    let gmt = TimeZone(identifier: "GMT")!, paris = TimeZone(identifier: "Europe/Paris")!
    main(TimeZone.SystemTimeZoneDidChangeMessage.self)
    main(TimeZone.SystemTimeZoneDidChangeMessage.self, object: paris)
    main(TimeZone.SystemTimeZoneDidChangeMessage.self, object: paris as NSTimeZone)
    main(TimeZone.SystemTimeZoneDidChangeMessage.self, object: "x")
    print(describe(TimeZone.SystemTimeZoneDidChangeMessage.makeNotification(.init(previousTimeZone: gmt))))

    let item = "NSFileHandleNotificationFileHandleItem", data = "NSFileHandleNotificationDataItem", error = "NSFileHandleError"
    let null = FileHandle.nullDevice
    let shapes: [[AnyHashable: Any]?] = [
        nil, [:], [item: null], [data: Data([1, 2, 3])], [data: NSData()], [data: "x"], [item: "x"], [error: 9], [error: NSNumber(value: 9999)], [error: "x"], [error: 0],
        [error: 32, data: Data([1]), item: null], [error: 0, data: Data([1]), item: null],
        [error: POSIXError(.EPIPE)], [error: NSError(domain: NSPOSIXErrorDomain, code: 5)], [error: NSError(domain: "x", code: 5)],
        ["NSFileHandleNotificationMonitorModes": ["a"]],
    ]
    asynchronous(FileHandle.ConnectionAcceptedMessage.self, shapes)
    asynchronous(FileHandle.ReadToEndOfFileCompletionMessage.self, shapes)
    asynchronous(FileHandle.ReadCompletionMessage.self, shapes)
    print(describe(FileHandle.ReadCompletionMessage.makeNotification(.init(dataItem: .failure(POSIXError(.EIO))))))
    print(describe(FileHandle.ReadCompletionMessage.makeNotification(.init(dataItem: .success(Data([7]))))))
    print(describe(FileHandle.ReadToEndOfFileCompletionMessage.makeNotification(.init(dataItem: .failure(POSIXError(.EIO))))))
    print(describe(FileHandle.ConnectionAcceptedMessage.makeNotification(.init(fileHandleItem: .failure(POSIXError(.EMFILE))))))
    print(describe(FileHandle.ConnectionAcceptedMessage.makeNotification(.init(fileHandleItem: .success(null)))))
    var changed = FileHandle.ReadCompletionMessage(dataItem: .success(Data()))
    changed.dataItem = .failure(POSIXError(.EBADF))
    print(changed)

    let undo = ["NSUndoManagerGroupIsDiscardableKey": true]
    main(UndoManager.WillUndoChangeMessage.self)
    main(UndoManager.DidUndoChangeMessage.self, [nil, undo, ["NSUndoManagerGroupIsDiscardableKey": false], ["NSUndoManagerGroupIsDiscardableKey": "x"]])
    main(UndoManager.DidRedoChangeMessage.self, [nil, undo])
    main(UndoManager.DidCloseUndoGroupMessage.self, [nil, undo])

    // Posting and observing.
    let pipe = Pipe()
    var tokens: [NotificationCenter.ObservationToken] = []
    let seen = DispatchSemaphore(value: 0)
    tokens.append(center.addObserver(of: pipe.fileHandleForReading, for: .readCompletion) { m in
        print("observed", m.dataItem)
        seen.signal()
    })
    center.post(name: FileHandle.readCompletionNotification, object: pipe.fileHandleForReading, userInfo: [data: Data([5, 6])])
    print(seen.wait(timeout: .now() + 5) == .success)
    center.post(FileHandle.ReadCompletionMessage(dataItem: .failure(POSIXError(.EIO))), subject: pipe.fileHandleForReading)
    print(seen.wait(timeout: .now() + 5) == .success)
    center.post(name: FileHandle.readCompletionNotification, object: nil, userInfo: [data: Data([5, 6])])
    print(seen.wait(timeout: .now() + 0.3) == .success)
    tokens.append(center.addObserver(of: UserDefaults.self, for: .sizeLimitExceeded) { print("observed", $0) })
    center.post(name: UserDefaults.SizeLimitExceededMessage.name, object: UserDefaults.standard)
    center.post(UserDefaults.SizeLimitExceededMessage(), subject: .standard)
    tokens.append(center.addObserver(of: Date.self, for: .systemClockDidChange) { print("observed", $0) })
    center.post(Date.SystemClockDidChangeMessage())
    center.post(name: .NSSystemClockDidChange, object: nil)
    let raw = center.addObserver(forName: .NSFileHandleConnectionAccepted, object: nil, queue: nil) { print("raw", describe($0)) }
    center.post(FileHandle.ConnectionAcceptedMessage(fileHandleItem: .success(null)), subject: null)
    center.removeObserver(raw)
    for t in tokens { center.removeObserver(t) }
    center.post(Date.SystemClockDidChangeMessage())
    print("done")
}
MainActor.assumeIsolated { run() }
