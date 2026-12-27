// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Control prominence, to Apple's interface. The button styles use the increased value for
// the prominent AppKit bezel.

@available(OpenSwiftUI_v3_0, *)
@frozen
public enum Prominence: Hashable, Sendable {
    case standard
    case increased
}

@_silgen_name("$s7SwiftUI10ProminenceO8standardyA2CmF")
public func _finchProminenceStandard(_ type: Prominence.Type) -> Prominence { .standard }

@_silgen_name("$s7SwiftUI10ProminenceO9increasedyA2CmF")
public func _finchProminenceIncreased(_ type: Prominence.Type) -> Prominence { .increased }

@_silgen_name("$s7SwiftUI10ProminenceO9increasedyA2CmFWC")
public func _finchProminenceIncreasedForApps(_ type: Prominence.Type) -> Prominence { .increased }

private struct HeaderProminenceKey: EnvironmentKey {
    static var defaultValue: Prominence { .standard }
}

@available(OpenSwiftUI_v3_0, *)
extension EnvironmentValues {
    /// How prominent section headers are.
    public var headerProminence: Prominence {
        get { self[HeaderProminenceKey.self] }
        set { self[HeaderProminenceKey.self] = newValue }
    }
}

@available(OpenSwiftUI_v3_0, *)
@available(macOS 12.0, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension View {
    nonisolated public func headerProminence(_ prominence: Prominence) -> some View {
        environment(\.headerProminence, prominence)
    }
}

/// How prominent the background behind a view is: increased in a selected row, whose
/// content takes the colours that read on the selection.
@available(OpenSwiftUI_v5_0, *)
public struct BackgroundProminence: Hashable, Sendable {
    enum Guts: Hashable, Sendable {
        case standard, increased
    }

    var guts: Guts

    public static let standard = BackgroundProminence(guts: .standard)
    public static let increased = BackgroundProminence(guts: .increased)
}

private struct BackgroundProminenceKey: EnvironmentKey {
    static var defaultValue: BackgroundProminence { .standard }
}

@available(OpenSwiftUI_v5_0, *)
extension EnvironmentValues {
    public var backgroundProminence: BackgroundProminence {
        get { self[BackgroundProminenceKey.self] }
        set { self[BackgroundProminenceKey.self] = newValue }
    }
}
