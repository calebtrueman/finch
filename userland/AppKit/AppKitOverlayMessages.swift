// SPDX-License-Identifier: MIT OR Apache-2.0
// The typed notification-center messages for NSWorkspace's and NSApplication's
// notifications (Apple's overlay API since macOS 26): a message is its notification's
// name and what the notification carries; one that lacks it makes no message.
import AppKit
import Foundation

@available(macOS 26.0, *)
private func workspaceNotification(_ name: Notification.Name, _ info: [AnyHashable : Any]? = nil) -> Notification {
  Notification(name: name, object: NSWorkspace.shared, userInfo: info)
}

@available(macOS 26.0, *)
extension NSWorkspace {
  public struct DidHideApplicationMessage : NotificationCenter.MainActorMessage {
    public typealias Subject = NSWorkspace
    public static var name: Notification.Name { NSWorkspace.didHideApplicationNotification }
    public var application: NSRunningApplication
    public init(application: NSRunningApplication) { self.application = application }
    @MainActor public static func makeMessage(_ notification: Notification) -> DidHideApplicationMessage? {
      (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication).map { .init(application: $0) }
    }
    @MainActor public static func makeNotification(_ message: DidHideApplicationMessage) -> Notification {
      workspaceNotification(name, [NSWorkspace.applicationUserInfoKey: message.application])
    }
  }

  public struct DidUnhideApplicationMessage : NotificationCenter.MainActorMessage {
    public typealias Subject = NSWorkspace
    public static var name: Notification.Name { NSWorkspace.didUnhideApplicationNotification }
    public var application: NSRunningApplication
    public init(application: NSRunningApplication) { self.application = application }
    @MainActor public static func makeMessage(_ notification: Notification) -> DidUnhideApplicationMessage? {
      (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication).map { .init(application: $0) }
    }
    @MainActor public static func makeNotification(_ message: DidUnhideApplicationMessage) -> Notification {
      workspaceNotification(name, [NSWorkspace.applicationUserInfoKey: message.application])
    }
  }

  public struct WillLaunchApplicationMessage : NotificationCenter.MainActorMessage {
    public typealias Subject = NSWorkspace
    public static var name: Notification.Name { NSWorkspace.willLaunchApplicationNotification }
    public var application: NSRunningApplication
    public init(application: NSRunningApplication) { self.application = application }
    @MainActor public static func makeMessage(_ notification: Notification) -> WillLaunchApplicationMessage? {
      (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication).map { .init(application: $0) }
    }
    @MainActor public static func makeNotification(_ message: WillLaunchApplicationMessage) -> Notification {
      workspaceNotification(name, [NSWorkspace.applicationUserInfoKey: message.application])
    }
  }

  public struct DidLaunchApplicationMessage : NotificationCenter.MainActorMessage {
    public typealias Subject = NSWorkspace
    public static var name: Notification.Name { NSWorkspace.didLaunchApplicationNotification }
    public var application: NSRunningApplication
    public init(application: NSRunningApplication) { self.application = application }
    @MainActor public static func makeMessage(_ notification: Notification) -> DidLaunchApplicationMessage? {
      (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication).map { .init(application: $0) }
    }
    @MainActor public static func makeNotification(_ message: DidLaunchApplicationMessage) -> Notification {
      workspaceNotification(name, [NSWorkspace.applicationUserInfoKey: message.application])
    }
  }

  public struct DidTerminateApplicationMessage : NotificationCenter.MainActorMessage {
    public typealias Subject = NSWorkspace
    public static var name: Notification.Name { NSWorkspace.didTerminateApplicationNotification }
    public var application: NSRunningApplication
    public init(application: NSRunningApplication) { self.application = application }
    @MainActor public static func makeMessage(_ notification: Notification) -> DidTerminateApplicationMessage? {
      (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication).map { .init(application: $0) }
    }
    @MainActor public static func makeNotification(_ message: DidTerminateApplicationMessage) -> Notification {
      workspaceNotification(name, [NSWorkspace.applicationUserInfoKey: message.application])
    }
  }

  public struct DidActivateApplicationMessage : NotificationCenter.MainActorMessage {
    public typealias Subject = NSWorkspace
    public static var name: Notification.Name { NSWorkspace.didActivateApplicationNotification }
    public var application: NSRunningApplication
    public init(application: NSRunningApplication) { self.application = application }
    @MainActor public static func makeMessage(_ notification: Notification) -> DidActivateApplicationMessage? {
      (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication).map { .init(application: $0) }
    }
    @MainActor public static func makeNotification(_ message: DidActivateApplicationMessage) -> Notification {
      workspaceNotification(name, [NSWorkspace.applicationUserInfoKey: message.application])
    }
  }

  public struct DidDeactivateApplicationMessage : NotificationCenter.MainActorMessage {
    public typealias Subject = NSWorkspace
    public static var name: Notification.Name { NSWorkspace.didDeactivateApplicationNotification }
    public var application: NSRunningApplication
    public init(application: NSRunningApplication) { self.application = application }
    @MainActor public static func makeMessage(_ notification: Notification) -> DidDeactivateApplicationMessage? {
      (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication).map { .init(application: $0) }
    }
    @MainActor public static func makeNotification(_ message: DidDeactivateApplicationMessage) -> Notification {
      workspaceNotification(name, [NSWorkspace.applicationUserInfoKey: message.application])
    }
  }

  public struct DidMountVolumeMessage : NotificationCenter.MainActorMessage {
    public typealias Subject = NSWorkspace
    public static var name: Notification.Name { NSWorkspace.didMountNotification }
    public var localizedVolumeName: String
    public var volumeURL: URL
    public init(localizedVolumeName: String, volumeURL: URL) {
      self.localizedVolumeName = localizedVolumeName
      self.volumeURL = volumeURL
    }
    @MainActor public static func makeMessage(_ notification: Notification) -> DidMountVolumeMessage? {
      guard let name = notification.userInfo?[NSWorkspace.localizedVolumeNameUserInfoKey] as? String,
            let url = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return nil }
      return .init(localizedVolumeName: name, volumeURL: url)
    }
    @MainActor public static func makeNotification(_ message: DidMountVolumeMessage) -> Notification {
      workspaceNotification(name, [NSWorkspace.localizedVolumeNameUserInfoKey: message.localizedVolumeName, NSWorkspace.volumeURLUserInfoKey: message.volumeURL])
    }
  }

  public struct WillUnmountVolumeMessage : NotificationCenter.MainActorMessage {
    public typealias Subject = NSWorkspace
    public static var name: Notification.Name { NSWorkspace.willUnmountNotification }
    public var localizedVolumeName: String
    public var volumeURL: URL
    public init(localizedVolumeName: String, volumeURL: URL) {
      self.localizedVolumeName = localizedVolumeName
      self.volumeURL = volumeURL
    }
    @MainActor public static func makeMessage(_ notification: Notification) -> WillUnmountVolumeMessage? {
      guard let name = notification.userInfo?[NSWorkspace.localizedVolumeNameUserInfoKey] as? String,
            let url = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return nil }
      return .init(localizedVolumeName: name, volumeURL: url)
    }
    @MainActor public static func makeNotification(_ message: WillUnmountVolumeMessage) -> Notification {
      workspaceNotification(name, [NSWorkspace.localizedVolumeNameUserInfoKey: message.localizedVolumeName, NSWorkspace.volumeURLUserInfoKey: message.volumeURL])
    }
  }

  public struct DidUnmountVolumeMessage : NotificationCenter.MainActorMessage {
    public typealias Subject = NSWorkspace
    public static var name: Notification.Name { NSWorkspace.didUnmountNotification }
    public var localizedVolumeName: String
    public var volumeURL: URL
    public init(localizedVolumeName: String, volumeURL: URL) {
      self.localizedVolumeName = localizedVolumeName
      self.volumeURL = volumeURL
    }
    @MainActor public static func makeMessage(_ notification: Notification) -> DidUnmountVolumeMessage? {
      guard let name = notification.userInfo?[NSWorkspace.localizedVolumeNameUserInfoKey] as? String,
            let url = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return nil }
      return .init(localizedVolumeName: name, volumeURL: url)
    }
    @MainActor public static func makeNotification(_ message: DidUnmountVolumeMessage) -> Notification {
      workspaceNotification(name, [NSWorkspace.localizedVolumeNameUserInfoKey: message.localizedVolumeName, NSWorkspace.volumeURLUserInfoKey: message.volumeURL])
    }
  }

  public struct DidRenameVolumeMessage : NotificationCenter.MainActorMessage {
    public typealias Subject = NSWorkspace
    public static var name: Notification.Name { NSWorkspace.didRenameVolumeNotification }
    public var localizedVolumeName: String
    public var volumeURL: URL
    public var oldLocalizedVolumeName: String
    public var oldVolumeURL: URL
    public init(localizedVolumeName: String, volumeURL: URL, oldLocalizedVolumeName: String, oldVolumeURL: URL) {
      self.localizedVolumeName = localizedVolumeName
      self.volumeURL = volumeURL
      self.oldLocalizedVolumeName = oldLocalizedVolumeName
      self.oldVolumeURL = oldVolumeURL
    }
    @MainActor public static func makeMessage(_ notification: Notification) -> DidRenameVolumeMessage? {
      guard let info = notification.userInfo,
            let name = info[NSWorkspace.localizedVolumeNameUserInfoKey] as? String, let url = info[NSWorkspace.volumeURLUserInfoKey] as? URL,
            let oldName = info[NSWorkspace.oldLocalizedVolumeNameUserInfoKey] as? String, let oldURL = info[NSWorkspace.oldVolumeURLUserInfoKey] as? URL
      else { return nil }
      return .init(localizedVolumeName: name, volumeURL: url, oldLocalizedVolumeName: oldName, oldVolumeURL: oldURL)
    }
    @MainActor public static func makeNotification(_ message: DidRenameVolumeMessage) -> Notification {
      workspaceNotification(name, [
        NSWorkspace.localizedVolumeNameUserInfoKey: message.localizedVolumeName, NSWorkspace.volumeURLUserInfoKey: message.volumeURL,
        NSWorkspace.oldLocalizedVolumeNameUserInfoKey: message.oldLocalizedVolumeName, NSWorkspace.oldVolumeURLUserInfoKey: message.oldVolumeURL,
      ])
    }
  }

  public struct WillSleepMessage : NotificationCenter.MainActorMessage {
    public typealias Subject = NSWorkspace
    public static var name: Notification.Name { NSWorkspace.willSleepNotification }
    public init() {}
    @MainActor public static func makeMessage(_ notification: Notification) -> WillSleepMessage? { .init() }
    @MainActor public static func makeNotification(_ message: WillSleepMessage) -> Notification { workspaceNotification(name) }
  }

  public struct DidWakeMessage : NotificationCenter.MainActorMessage {
    public typealias Subject = NSWorkspace
    public static var name: Notification.Name { NSWorkspace.didWakeNotification }
    public init() {}
    @MainActor public static func makeMessage(_ notification: Notification) -> DidWakeMessage? { .init() }
    @MainActor public static func makeNotification(_ message: DidWakeMessage) -> Notification { workspaceNotification(name) }
  }

  public struct SessionDidBecomeActiveMessage : NotificationCenter.MainActorMessage {
    public typealias Subject = NSWorkspace
    public static var name: Notification.Name { NSWorkspace.sessionDidBecomeActiveNotification }
    public init() {}
    @MainActor public static func makeMessage(_ notification: Notification) -> SessionDidBecomeActiveMessage? { .init() }
    @MainActor public static func makeNotification(_ message: SessionDidBecomeActiveMessage) -> Notification { workspaceNotification(name) }
  }

  public struct SessionDidResignActiveMessage : NotificationCenter.MainActorMessage {
    public typealias Subject = NSWorkspace
    public static var name: Notification.Name { NSWorkspace.sessionDidResignActiveNotification }
    public init() {}
    @MainActor public static func makeMessage(_ notification: Notification) -> SessionDidResignActiveMessage? { .init() }
    @MainActor public static func makeNotification(_ message: SessionDidResignActiveMessage) -> Notification { workspaceNotification(name) }
  }

  public struct DidChangeFileLabelsMessage : NotificationCenter.MainActorMessage {
    public typealias Subject = NSWorkspace
    public static var name: Notification.Name { NSWorkspace.didChangeFileLabelsNotification }
    public init() {}
    @MainActor public static func makeMessage(_ notification: Notification) -> DidChangeFileLabelsMessage? { .init() }
    @MainActor public static func makeNotification(_ message: DidChangeFileLabelsMessage) -> Notification { workspaceNotification(name) }
  }

  public struct ScreensDidSleepMessage : NotificationCenter.AsyncMessage {
    public typealias Subject = NSWorkspace
    public static var name: Notification.Name { NSWorkspace.screensDidSleepNotification }
    public init() {}
    public static func makeMessage(_ notification: Notification) -> ScreensDidSleepMessage? { .init() }
    public static func makeNotification(_ message: ScreensDidSleepMessage) -> Notification { workspaceNotification(name) }
  }

  public struct ScreensDidWakeMessage : NotificationCenter.AsyncMessage {
    public typealias Subject = NSWorkspace
    public static var name: Notification.Name { NSWorkspace.screensDidWakeNotification }
    public init() {}
    public static func makeMessage(_ notification: Notification) -> ScreensDidWakeMessage? { .init() }
    public static func makeNotification(_ message: ScreensDidWakeMessage) -> Notification { workspaceNotification(name) }
  }

  public struct ActiveSpaceDidChangeMessage : NotificationCenter.AsyncMessage {
    public typealias Subject = NSWorkspace
    public static var name: Notification.Name { NSWorkspace.activeSpaceDidChangeNotification }
    public init() {}
    public static func makeMessage(_ notification: Notification) -> ActiveSpaceDidChangeMessage? { .init() }
    public static func makeNotification(_ message: ActiveSpaceDidChangeMessage) -> Notification { workspaceNotification(name) }
  }

  public struct AccessibilityDisplayOptionsDidChangeMessage : NotificationCenter.MainActorMessage {
    public typealias Subject = NSWorkspace
    public static var name: Notification.Name { NSWorkspace.accessibilityDisplayOptionsDidChangeNotification }
    public init() {}
    @MainActor public static func makeMessage(_ notification: Notification) -> AccessibilityDisplayOptionsDidChangeMessage? { .init() }
    @MainActor public static func makeNotification(_ message: AccessibilityDisplayOptionsDidChangeMessage) -> Notification { workspaceNotification(name) }
  }
}

@available(macOS 26.0, *)
extension NotificationCenter.MessageIdentifier where Self == NotificationCenter.BaseMessageIdentifier<NSWorkspace.DidHideApplicationMessage> {
  @_alwaysEmitIntoClient public static var didHideApplication: NotificationCenter.BaseMessageIdentifier<NSWorkspace.DidHideApplicationMessage> { .init() }
}

@available(macOS 26.0, *)
extension NotificationCenter.MessageIdentifier where Self == NotificationCenter.BaseMessageIdentifier<NSWorkspace.DidUnhideApplicationMessage> {
  @_alwaysEmitIntoClient public static var didUnhideApplication: NotificationCenter.BaseMessageIdentifier<NSWorkspace.DidUnhideApplicationMessage> { .init() }
}

@available(macOS 26.0, *)
extension NotificationCenter.MessageIdentifier where Self == NotificationCenter.BaseMessageIdentifier<NSWorkspace.WillLaunchApplicationMessage> {
  @_alwaysEmitIntoClient public static var willLaunchApplication: NotificationCenter.BaseMessageIdentifier<NSWorkspace.WillLaunchApplicationMessage> { .init() }
}

@available(macOS 26.0, *)
extension NotificationCenter.MessageIdentifier where Self == NotificationCenter.BaseMessageIdentifier<NSWorkspace.DidLaunchApplicationMessage> {
  @_alwaysEmitIntoClient public static var didLaunchApplication: NotificationCenter.BaseMessageIdentifier<NSWorkspace.DidLaunchApplicationMessage> { .init() }
}

@available(macOS 26.0, *)
extension NotificationCenter.MessageIdentifier where Self == NotificationCenter.BaseMessageIdentifier<NSWorkspace.DidTerminateApplicationMessage> {
  @_alwaysEmitIntoClient public static var didTerminateApplication: NotificationCenter.BaseMessageIdentifier<NSWorkspace.DidTerminateApplicationMessage> { .init() }
}

@available(macOS 26.0, *)
extension NotificationCenter.MessageIdentifier where Self == NotificationCenter.BaseMessageIdentifier<NSWorkspace.DidActivateApplicationMessage> {
  @_alwaysEmitIntoClient public static var didActivateApplication: NotificationCenter.BaseMessageIdentifier<NSWorkspace.DidActivateApplicationMessage> { .init() }
}

@available(macOS 26.0, *)
extension NotificationCenter.MessageIdentifier where Self == NotificationCenter.BaseMessageIdentifier<NSWorkspace.DidDeactivateApplicationMessage> {
  @_alwaysEmitIntoClient public static var didDeactivateApplication: NotificationCenter.BaseMessageIdentifier<NSWorkspace.DidDeactivateApplicationMessage> { .init() }
}

@available(macOS 26.0, *)
extension NotificationCenter.MessageIdentifier where Self == NotificationCenter.BaseMessageIdentifier<NSWorkspace.DidMountVolumeMessage> {
  @_alwaysEmitIntoClient public static var didMountVolume: NotificationCenter.BaseMessageIdentifier<NSWorkspace.DidMountVolumeMessage> { .init() }
}

@available(macOS 26.0, *)
extension NotificationCenter.MessageIdentifier where Self == NotificationCenter.BaseMessageIdentifier<NSWorkspace.WillUnmountVolumeMessage> {
  @_alwaysEmitIntoClient public static var willUnmountVolume: NotificationCenter.BaseMessageIdentifier<NSWorkspace.WillUnmountVolumeMessage> { .init() }
}

@available(macOS 26.0, *)
extension NotificationCenter.MessageIdentifier where Self == NotificationCenter.BaseMessageIdentifier<NSWorkspace.DidUnmountVolumeMessage> {
  @_alwaysEmitIntoClient public static var didUnmountVolume: NotificationCenter.BaseMessageIdentifier<NSWorkspace.DidUnmountVolumeMessage> { .init() }
}

@available(macOS 26.0, *)
extension NotificationCenter.MessageIdentifier where Self == NotificationCenter.BaseMessageIdentifier<NSWorkspace.DidRenameVolumeMessage> {
  @_alwaysEmitIntoClient public static var didRenameVolume: NotificationCenter.BaseMessageIdentifier<NSWorkspace.DidRenameVolumeMessage> { .init() }
}

@available(macOS 26.0, *)
extension NotificationCenter.MessageIdentifier where Self == NotificationCenter.BaseMessageIdentifier<NSWorkspace.WillSleepMessage> {
  @_alwaysEmitIntoClient public static var willSleep: NotificationCenter.BaseMessageIdentifier<NSWorkspace.WillSleepMessage> { .init() }
}

@available(macOS 26.0, *)
extension NotificationCenter.MessageIdentifier where Self == NotificationCenter.BaseMessageIdentifier<NSWorkspace.DidWakeMessage> {
  @_alwaysEmitIntoClient public static var didWake: NotificationCenter.BaseMessageIdentifier<NSWorkspace.DidWakeMessage> { .init() }
}

@available(macOS 26.0, *)
extension NotificationCenter.MessageIdentifier where Self == NotificationCenter.BaseMessageIdentifier<NSWorkspace.SessionDidBecomeActiveMessage> {
  @_alwaysEmitIntoClient public static var sessionDidBecomeActive: NotificationCenter.BaseMessageIdentifier<NSWorkspace.SessionDidBecomeActiveMessage> { .init() }
}

@available(macOS 26.0, *)
extension NotificationCenter.MessageIdentifier where Self == NotificationCenter.BaseMessageIdentifier<NSWorkspace.SessionDidResignActiveMessage> {
  @_alwaysEmitIntoClient public static var sessionDidResignActive: NotificationCenter.BaseMessageIdentifier<NSWorkspace.SessionDidResignActiveMessage> { .init() }
}

@available(macOS 26.0, *)
extension NotificationCenter.MessageIdentifier where Self == NotificationCenter.BaseMessageIdentifier<NSWorkspace.DidChangeFileLabelsMessage> {
  @_alwaysEmitIntoClient public static var didChangeFileLabels: NotificationCenter.BaseMessageIdentifier<NSWorkspace.DidChangeFileLabelsMessage> { .init() }
}

@available(macOS 26.0, *)
extension NotificationCenter.MessageIdentifier where Self == NotificationCenter.BaseMessageIdentifier<NSWorkspace.ScreensDidSleepMessage> {
  @_alwaysEmitIntoClient public static var screensDidSleep: NotificationCenter.BaseMessageIdentifier<NSWorkspace.ScreensDidSleepMessage> { .init() }
}

@available(macOS 26.0, *)
extension NotificationCenter.MessageIdentifier where Self == NotificationCenter.BaseMessageIdentifier<NSWorkspace.ScreensDidWakeMessage> {
  @_alwaysEmitIntoClient public static var screensDidWake: NotificationCenter.BaseMessageIdentifier<NSWorkspace.ScreensDidWakeMessage> { .init() }
}

@available(macOS 26.0, *)
extension NotificationCenter.MessageIdentifier where Self == NotificationCenter.BaseMessageIdentifier<NSWorkspace.ActiveSpaceDidChangeMessage> {
  @_alwaysEmitIntoClient public static var activeSpaceDidChange: NotificationCenter.BaseMessageIdentifier<NSWorkspace.ActiveSpaceDidChangeMessage> { .init() }
}

@available(macOS 26.0, *)
extension NotificationCenter.MessageIdentifier where Self == NotificationCenter.BaseMessageIdentifier<NSWorkspace.AccessibilityDisplayOptionsDidChangeMessage> {
  @_alwaysEmitIntoClient public static var accessibilityDisplayOptionsDidChange: NotificationCenter.BaseMessageIdentifier<NSWorkspace.AccessibilityDisplayOptionsDidChangeMessage> { .init() }
}

@available(macOS 26.0, *)
extension NSApplication {
  public struct ShouldBeginSuppressingHighDynamicRangeContent : NotificationCenter.MainActorMessage {
    public typealias Subject = NSApplication
    public static var name: Notification.Name { Notification.Name("NSApplicationShouldBeginSuppressingHighDynamicRangeContentNotification") }
    @MainActor public static func makeMessage(_ notification: Notification) -> ShouldBeginSuppressingHighDynamicRangeContent? { .init() }
    @MainActor public static func makeNotification(_ message: ShouldBeginSuppressingHighDynamicRangeContent) -> Notification { Notification(name: name) }
  }
}

@available(macOS 26.0, *)
extension NotificationCenter.MessageIdentifier where Self == NotificationCenter.BaseMessageIdentifier<NSApplication.ShouldBeginSuppressingHighDynamicRangeContent> {
  public static var shouldBeginSuppressingHighDynamicRangeContent: NotificationCenter.BaseMessageIdentifier<NSApplication.ShouldBeginSuppressingHighDynamicRangeContent> { .init() }
}

@available(macOS 26.0, *)
extension NSApplication {
  public struct ShouldEndSuppressingHighDynamicRangeContent : NotificationCenter.MainActorMessage {
    public typealias Subject = NSApplication
    public static var name: Notification.Name { Notification.Name("NSApplicationShouldEndSuppressingHighDynamicRangeContentNotification") }
    @MainActor public static func makeMessage(_ notification: Notification) -> ShouldEndSuppressingHighDynamicRangeContent? { .init() }
    @MainActor public static func makeNotification(_ message: ShouldEndSuppressingHighDynamicRangeContent) -> Notification { Notification(name: name) }
  }
}

@available(macOS 26.0, *)
extension NotificationCenter.MessageIdentifier where Self == NotificationCenter.BaseMessageIdentifier<NSApplication.ShouldEndSuppressingHighDynamicRangeContent> {
  public static var shouldEndSuppressingHighDynamicRangeContent: NotificationCenter.BaseMessageIdentifier<NSApplication.ShouldEndSuppressingHighDynamicRangeContent> { .init() }
}
