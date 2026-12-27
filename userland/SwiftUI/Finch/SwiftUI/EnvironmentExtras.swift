// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Environment values about the app and its windows, and the button that opens its settings,
// to Apple's interface.

public import Foundation
public import SwiftUICore

@available(macOS 14.0, *)
@preconcurrency
@MainActor
public struct OpenSettingsAction {
    /// Shows the window of the app's Settings scene, if it has one.
    public func callAsFunction() { _FinchSettingsWindow.show() }
}

@available(macOS 14.0, *)
public struct SettingsLink<Label>: View where Label: View {
    var label: Label

    public init() where Label == DefaultSettingsLinkLabel { label = DefaultSettingsLinkLabel() }

    public init(@ViewBuilder label: () -> Label) { self.label = label() }

    @MainActor
    @preconcurrency
    public var body: some View {
        Button { _FinchSettingsWindow.show() } label: { label }
    }
}

@available(*, unavailable) extension SettingsLink: Sendable {}

@available(macOS 14.0, *)
public struct DefaultSettingsLinkLabel: View {
    @MainActor
    @preconcurrency
    public var body: some View { Text("Open Settings…") }
}

@available(*, unavailable) extension DefaultSettingsLinkLabel: Sendable {}

@available(macOS 14.0, *)
public struct TabBarPlacement: Hashable {
    enum Placement { case topBar, sidebar, bottomBar, ornament, pageIndicator }
    var placement: Placement

    public static let topBar = TabBarPlacement(placement: .topBar)
    public static let sidebar = TabBarPlacement(placement: .sidebar)
    public static let bottomBar = TabBarPlacement(placement: .bottomBar)
    public static let ornament = TabBarPlacement(placement: .ornament)
    public static let pageIndicator = TabBarPlacement(placement: .pageIndicator)
}

@available(*, unavailable) extension TabBarPlacement: Sendable {}

@available(macOS 14.0, *)
public enum TabViewBottomAccessoryPlacement: Hashable, Sendable {
    case inline
    case expanded
}

@available(macOS 14.0, *)
public struct DocumentConfiguration {
    var _isEditable: Bool
    var _fileURL: URL?

    public var isEditable: Bool { _isEditable }
    public var fileURL: URL? { _fileURL }
}

@available(*, unavailable) extension DocumentConfiguration: Sendable {}

private struct _FinchTabBarPlacementKey: EnvironmentKey {
    static var defaultValue: TabBarPlacement? { nil }
}

private struct _FinchDocumentConfigurationKey: EnvironmentKey {
    static var defaultValue: DocumentConfiguration? { nil }
}

private struct _FinchScrollDisabledKey: EnvironmentKey {
    static var defaultValue: Bool { false }
}

@available(macOS 13.0, *)
extension EnvironmentValues {
    public var isScrollEnabled: Bool {
        get { !self[_FinchScrollDisabledKey.self] }
        set { self[_FinchScrollDisabledKey.self] = !newValue }
    }

    /// Whether the app has scenes that open more windows.
    public var supportsMultipleWindows: Bool { MainActor.assumeIsolated { _FinchWindows.supportsMultipleWindows } }

    @available(macOS 14.0, *)
    @MainActor
    public var openSettings: OpenSettingsAction { OpenSettingsAction() }

    @available(macOS 14.0, *)
    public var tabBarPlacement: TabBarPlacement? { _finchTabBarPlacement }

    /// Finch's tab views show sections in a sidebar only.
    @available(macOS 14.0, *)
    public var isTabBarShowingSections: Bool { false }

    /// A phone's accessory below the tabs.
    @available(macOS 14.0, *)
    public var tabViewBottomAccessoryPlacement: TabViewBottomAccessoryPlacement? { nil }

    @available(macOS 14.0, *)
    public var documentConfiguration: DocumentConfiguration? { _finchDocumentConfiguration }

    /// Whether scenes can be shown on another device.
    @available(macOS 15.0, *)
    public var supportsRemoteScenes: Bool { true }

    var _finchTabBarPlacement: TabBarPlacement? {
        get { self[_FinchTabBarPlacementKey.self] }
        set { self[_FinchTabBarPlacementKey.self] = newValue }
    }

    var _finchDocumentConfiguration: DocumentConfiguration? {
        get { self[_FinchDocumentConfigurationKey.self] }
        set { self[_FinchDocumentConfigurationKey.self] = newValue }
    }
}
