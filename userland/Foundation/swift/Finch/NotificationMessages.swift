// SPDX-License-Identifier: MIT OR Apache-2.0
// The typed notification-center messages of Foundation's notifications (Apple's overlay
// API since macOS 26): each message is its notification's name and what the notification
// carries: whether the undo group is discardable, the time zone before, or a file
// handle's data or error.

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension HTTPCookieStorage {
    public struct CookiesChangedMessage: NotificationCenter.AsyncMessage {
        public typealias Subject = HTTPCookieStorage
        public static var name: Notification.Name { Notification.Name("NSHTTPCookieManagerCookiesChangedNotification") }
        public init() {}
        public static func makeMessage(_ notification: Notification) -> CookiesChangedMessage? { .init() }
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
private func finchGroupIsDiscardable(_ n: Notification) -> Bool {
    (n.userInfo?["NSUndoManagerGroupIsDiscardableKey"] as? Bool) ?? false
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
private func finchNotification(_ name: Notification.Name, discardable: Bool) -> Notification {
    Notification(name: name, object: nil, userInfo: ["NSUndoManagerGroupIsDiscardableKey": NSNumber(value: discardable)])
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension UndoManager {
    public struct WillUndoChangeMessage: NotificationCenter.MainActorMessage, Sendable {
        public typealias Subject = UndoManager
        public static var name: Notification.Name { Notification.Name("NSUndoManagerWillUndoChangeNotification") }
        public init() {}
        @MainActor public static func makeMessage(_ notification: Notification) -> WillUndoChangeMessage? { .init() }
    }

    public struct DidUndoChangeMessage: NotificationCenter.MainActorMessage, Sendable {
        public typealias Subject = UndoManager
        public static var name: Notification.Name { Notification.Name("NSUndoManagerDidUndoChangeNotification") }
        public var groupIsDiscardable: Bool
        public init(groupIsDiscardable: Bool) { self.groupIsDiscardable = groupIsDiscardable }
        @MainActor public static func makeMessage(_ notification: Notification) -> DidUndoChangeMessage? {
            .init(groupIsDiscardable: finchGroupIsDiscardable(notification))
        }
        @MainActor public static func makeNotification(_ message: DidUndoChangeMessage) -> Notification {
            finchNotification(name, discardable: message.groupIsDiscardable)
        }
    }

    public struct WillRedoChangeMessage: NotificationCenter.MainActorMessage, Sendable {
        public typealias Subject = UndoManager
        public static var name: Notification.Name { Notification.Name("NSUndoManagerWillRedoChangeNotification") }
        public init() {}
        @MainActor public static func makeMessage(_ notification: Notification) -> WillRedoChangeMessage? { .init() }
    }

    public struct DidRedoChangeMessage: NotificationCenter.MainActorMessage, Sendable {
        public typealias Subject = UndoManager
        public static var name: Notification.Name { Notification.Name("NSUndoManagerDidRedoChangeNotification") }
        public var groupIsDiscardable: Bool
        public init(groupIsDiscardable: Bool) { self.groupIsDiscardable = groupIsDiscardable }
        @MainActor public static func makeMessage(_ notification: Notification) -> DidRedoChangeMessage? {
            .init(groupIsDiscardable: finchGroupIsDiscardable(notification))
        }
        @MainActor public static func makeNotification(_ message: DidRedoChangeMessage) -> Notification {
            finchNotification(name, discardable: message.groupIsDiscardable)
        }
    }

    public struct CheckpointMessage: NotificationCenter.MainActorMessage, Sendable {
        public typealias Subject = UndoManager
        public static var name: Notification.Name { Notification.Name("NSUndoManagerCheckpointNotification") }
        public init() {}
        @MainActor public static func makeMessage(_ notification: Notification) -> CheckpointMessage? { .init() }
    }

    public struct DidOpenUndoGroupMessage: NotificationCenter.MainActorMessage, Sendable {
        public typealias Subject = UndoManager
        public static var name: Notification.Name { Notification.Name("NSUndoManagerDidOpenUndoGroupNotification") }
        public init() {}
        @MainActor public static func makeMessage(_ notification: Notification) -> DidOpenUndoGroupMessage? { .init() }
    }

    public struct DidCloseUndoGroupMessage: NotificationCenter.MainActorMessage, Sendable {
        public typealias Subject = UndoManager
        public static var name: Notification.Name { Notification.Name("NSUndoManagerDidCloseUndoGroupNotification") }
        public var groupIsDiscardable: Bool
        public init(groupIsDiscardable: Bool) { self.groupIsDiscardable = groupIsDiscardable }
        @MainActor public static func makeMessage(_ notification: Notification) -> DidCloseUndoGroupMessage? {
            .init(groupIsDiscardable: finchGroupIsDiscardable(notification))
        }
        @MainActor public static func makeNotification(_ message: DidCloseUndoGroupMessage) -> Notification {
            finchNotification(name, discardable: message.groupIsDiscardable)
        }
    }

    public struct WillCloseUndoGroupMessage: NotificationCenter.MainActorMessage, Sendable {
        public typealias Subject = UndoManager
        public static var name: Notification.Name { Notification.Name("NSUndoManagerWillCloseUndoGroupNotification") }
        public init() {}
        @MainActor public static func makeMessage(_ notification: Notification) -> WillCloseUndoGroupMessage? { .init() }
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension NSMetadataQuery {
    public struct DidFinishGatheringMessage: NotificationCenter.AsyncMessage {
        public typealias Subject = NSMetadataQuery
        public static var name: Notification.Name { Notification.Name("NSMetadataQueryDidFinishGatheringNotification") }
        public init() {}
        public static func makeMessage(_ notification: Notification) -> DidFinishGatheringMessage? { .init() }
    }

    public struct DidStartGatheringMessage: NotificationCenter.AsyncMessage {
        public typealias Subject = NSMetadataQuery
        public static var name: Notification.Name { Notification.Name("NSMetadataQueryDidStartGatheringNotification") }
        public init() {}
        public static func makeMessage(_ notification: Notification) -> DidStartGatheringMessage? { .init() }
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension Calendar {
    public struct CalendarDayChangedMessage: NotificationCenter.AsyncMessage {
        public typealias Subject = Calendar
        public static var name: Notification.Name { Notification.Name("NSCalendarDayChangedNotification") }
        public init() {}
        public static func makeMessage(_ notification: Notification) -> CalendarDayChangedMessage? { .init() }
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension ProcessInfo {
    public struct PowerStateDidChangeMessage: NotificationCenter.AsyncMessage {
        public typealias Subject = ProcessInfo
        public static var name: Notification.Name { Notification.Name("NSProcessInfoPowerStateDidChangeNotification") }
        public init() {}
        public static func makeMessage(_ notification: Notification) -> PowerStateDidChangeMessage? { .init() }
    }

    public struct ThermalStateDidChangeMessage: NotificationCenter.AsyncMessage {
        public typealias Subject = ProcessInfo
        public static var name: Notification.Name { Notification.Name("NSProcessInfoThermalStateDidChangeNotification") }
        public init() {}
        public static func makeMessage(_ notification: Notification) -> ThermalStateDidChangeMessage? { .init() }
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension Bundle {
    public struct DidLoadMessage: NotificationCenter.AsyncMessage {
        public typealias Subject = Bundle
        public static var name: Notification.Name { Notification.Name("NSBundleDidLoadNotification") }
        public init() {}
        public static func makeMessage(_ notification: Notification) -> DidLoadMessage? { .init() }
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension UserDefaults {
    public struct DidChangeMessage: NotificationCenter.AsyncMessage {
        public typealias Subject = UserDefaults
        public static var name: Notification.Name { Notification.Name("NSUserDefaultsDidChangeNotification") }
        public init() {}
        public static func makeMessage(_ notification: Notification) -> DidChangeMessage? { .init() }
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension UserDefaults {
    public struct SizeLimitExceededMessage: NotificationCenter.MainActorMessage, Sendable {
        public typealias Subject = UserDefaults
        public static var name: Notification.Name { Notification.Name("com.apple.CFPreferences.byteCountLimitReached") }
        public init() {}
        @MainActor public static func makeMessage(_ notification: Notification) -> SizeLimitExceededMessage? { .init() }
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension Process {
    public struct DidTerminateMessage: NotificationCenter.AsyncMessage {
        public typealias Subject = Process
        public static var name: Notification.Name { Notification.Name("NSTaskDidTerminateNotification") }
        public init() {}
        public static func makeMessage(_ notification: Notification) -> DidTerminateMessage? { .init() }
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension Port {
    public struct DidBecomeInvalidMessage: NotificationCenter.AsyncMessage {
        public typealias Subject = Port
        public static var name: Notification.Name { Notification.Name("NSPortDidBecomeInvalidNotification") }
        public init() {}
        public static func makeMessage(_ notification: Notification) -> DidBecomeInvalidMessage? { .init() }
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension FileHandle {
    public struct DataAvailableMessage: NotificationCenter.AsyncMessage {
        public typealias Subject = FileHandle
        public static var name: Notification.Name { Notification.Name("NSFileHandleDataAvailableNotification") }
        public init() {}
        public static func makeMessage(_ notification: Notification) -> DataAvailableMessage? { .init() }
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension Date {
    public struct SystemClockDidChangeMessage: NotificationCenter.MainActorMessage, Sendable {
        public typealias Subject = Date
        public static var name: Notification.Name { Notification.Name("NSSystemClockDidChangeNotification") }
        public init() {}
        @MainActor public static func makeMessage(_ notification: Notification) -> SystemClockDidChangeMessage? { .init() }
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension Locale {
    public struct CurrentLocaleDidChangeMessage: NotificationCenter.MainActorMessage, Sendable {
        public typealias Subject = Locale
        public static var name: Notification.Name { Notification.Name("kCFLocaleCurrentLocaleDidChangeNotification") }
        public init() {}
        @MainActor public static func makeMessage(_ notification: Notification) -> CurrentLocaleDidChangeMessage? { .init() }
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension FileManager {
    public struct UbiquityIdentityDidChangeMessage: NotificationCenter.MainActorMessage, Sendable {
        public typealias Subject = FileManager
        public static var name: Notification.Name { Notification.Name("NSUbiquityIdentityDidChangeNotification") }
        public init() {}
        @MainActor public static func makeMessage(_ notification: Notification) -> UbiquityIdentityDidChangeMessage? { .init() }
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension NSExtensionContext {
    public struct DidBecomeActiveMessage: NotificationCenter.MainActorMessage, Sendable {
        public typealias Subject = NSExtensionContext
        public static var name: Notification.Name { Notification.Name("NSExtensionHostDidBecomeActiveNotification") }
        public init() {}
        @MainActor public static func makeMessage(_ notification: Notification) -> DidBecomeActiveMessage? { .init() }
    }

    public struct DidEnterBackgroundMessage: NotificationCenter.MainActorMessage, Sendable {
        public typealias Subject = NSExtensionContext
        public static var name: Notification.Name { Notification.Name("NSExtensionHostDidEnterBackgroundNotification") }
        public init() {}
        @MainActor public static func makeMessage(_ notification: Notification) -> DidEnterBackgroundMessage? { .init() }
    }

    public struct WillEnterForegroundMessage: NotificationCenter.MainActorMessage, Sendable {
        public typealias Subject = NSExtensionContext
        public static var name: Notification.Name { Notification.Name("NSExtensionHostWillEnterForegroundNotification") }
        public init() {}
        @MainActor public static func makeMessage(_ notification: Notification) -> WillEnterForegroundMessage? { .init() }
    }

    public struct WillResignActiveMessage: NotificationCenter.MainActorMessage, Sendable {
        public typealias Subject = NSExtensionContext
        public static var name: Notification.Name { Notification.Name("NSExtensionHostWillResignActiveNotification") }
        public init() {}
        @MainActor public static func makeMessage(_ notification: Notification) -> WillResignActiveMessage? { .init() }
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension TimeZone {
    public struct SystemTimeZoneDidChangeMessage: NotificationCenter.MainActorMessage, Sendable {
        public typealias Subject = TimeZone
        public static var name: Notification.Name { Notification.Name("kCFTimeZoneSystemTimeZoneDidChangeNotification") }
        public var previousTimeZone: TimeZone?
        public init(previousTimeZone: TimeZone?) { self.previousTimeZone = previousTimeZone }
        /// (the zone before is the notification's object)
        @MainActor public static func makeMessage(_ notification: Notification) -> SystemTimeZoneDidChangeMessage? {
            .init(previousTimeZone: notification.object as? TimeZone)
        }
    }
}

/// A file handle's notification carries what was asked for, or the error's number.
@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
private func finchFileHandleResult<T>(_ n: Notification, _ key: String) -> Result<T, POSIXError>? {
    if let number = n.userInfo?["NSFileHandleError"] as? Int, number != 0 {
        return POSIXErrorCode(rawValue: Int32(truncatingIfNeeded: number)).map { .failure(POSIXError($0)) }
    }
    return (n.userInfo?[key] as? T).map { .success($0) }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
private func finchNotification<T>(_ name: Notification.Name, _ key: String, _ result: Result<T, POSIXError>) -> Notification {
    switch result {
    case .success(let value): return Notification(name: name, object: nil, userInfo: [key: value])
    case .failure(let error): return Notification(name: name, object: nil, userInfo: ["NSFileHandleError": NSNumber(value: error.code.rawValue)])
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension FileHandle {
    public struct ConnectionAcceptedMessage: NotificationCenter.AsyncMessage {
        public typealias Subject = FileHandle
        public static var name: Notification.Name { Notification.Name("NSFileHandleConnectionAcceptedNotification") }
        public var fileHandleItem: Result<FileHandle, POSIXError>
        public init(fileHandleItem: Result<FileHandle, POSIXError>) { self.fileHandleItem = fileHandleItem }
        public static func makeMessage(_ notification: Notification) -> ConnectionAcceptedMessage? {
            finchFileHandleResult(notification, "NSFileHandleNotificationFileHandleItem").map { .init(fileHandleItem: $0) }
        }
        public static func makeNotification(_ message: ConnectionAcceptedMessage) -> Notification {
            finchNotification(name, "NSFileHandleNotificationFileHandleItem", message.fileHandleItem)
        }
    }

    public struct ReadToEndOfFileCompletionMessage: NotificationCenter.AsyncMessage {
        public typealias Subject = FileHandle
        public static var name: Notification.Name { Notification.Name("NSFileHandleReadToEndOfFileCompletionNotification") }
        public var dataItem: Result<Data, POSIXError>
        public init(dataItem: Result<Data, POSIXError>) { self.dataItem = dataItem }
        public static func makeMessage(_ notification: Notification) -> ReadToEndOfFileCompletionMessage? {
            finchFileHandleResult(notification, "NSFileHandleNotificationDataItem").map { .init(dataItem: $0) }
        }
        public static func makeNotification(_ message: ReadToEndOfFileCompletionMessage) -> Notification {
            finchNotification(name, "NSFileHandleNotificationDataItem", message.dataItem)
        }
    }

    public struct ReadCompletionMessage: NotificationCenter.AsyncMessage {
        public typealias Subject = FileHandle
        public static var name: Notification.Name { Notification.Name("NSFileHandleReadCompletionNotification") }
        public var dataItem: Result<Data, POSIXError>
        public init(dataItem: Result<Data, POSIXError>) { self.dataItem = dataItem }
        public static func makeMessage(_ notification: Notification) -> ReadCompletionMessage? {
            finchFileHandleResult(notification, "NSFileHandleNotificationDataItem").map { .init(dataItem: $0) }
        }
        public static func makeNotification(_ message: ReadCompletionMessage) -> Notification {
            finchNotification(name, "NSFileHandleNotificationDataItem", message.dataItem)
        }
    }
}
