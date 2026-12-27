// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Buttons on glass, to Apple's interface: a capsule of glass, tinted for a prominent one.

public import SwiftUICore

@available(macOS 15.0, *)
public struct GlassButtonStyle: PrimitiveButtonStyle {
    var glass: Glass

    public init() { glass = .regular }
    public init(_ glass: Glass) { self.glass = glass }

    @MainActor
    @preconcurrency
    public func makeBody(configuration: Configuration) -> some View {
        _FinchButtonStyleHost(style: _FinchGlassButtonStyle(glass: glass, isProminent: false), configuration: configuration)
    }
}

@available(*, unavailable) extension GlassButtonStyle: Sendable {}

@available(macOS 15.0, *)
public struct GlassProminentButtonStyle: PrimitiveButtonStyle {
    public init() {}

    @MainActor
    @preconcurrency
    public func makeBody(configuration: Configuration) -> some View {
        _FinchButtonStyleHost(style: _FinchGlassButtonStyle(glass: .regular, isProminent: true), configuration: configuration)
    }
}

@available(*, unavailable) extension GlassProminentButtonStyle: Sendable {}

@available(macOS 15.0, *)
extension PrimitiveButtonStyle where Self == GlassButtonStyle {
    @MainActor @preconcurrency public static var glass: GlassButtonStyle { .init() }

    @MainActor @preconcurrency public static func glass(_ glass: Glass) -> Self { .init(glass) }
}

@available(macOS 15.0, *)
extension PrimitiveButtonStyle where Self == GlassProminentButtonStyle {
    @MainActor @preconcurrency public static var glassProminent: GlassProminentButtonStyle { .init() }
}
