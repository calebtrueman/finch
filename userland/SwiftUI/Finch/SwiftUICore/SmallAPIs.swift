// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Single functions of SwiftUICore's public types, to Apple's interface.

public import Foundation
public import OpenCoreGraphicsShims

@available(OpenSwiftUI_v7_0, *)
extension OpenURLAction.Result {
    /// The system's handling, in the app itself if `prefersInApp`: Finch opens links in the
    /// browser either way.
    public static func systemAction(_ url: URL? = nil, prefersInApp: Bool) -> OpenURLAction.Result {
        OpenURLAction.Result(actionResult: .systemAction(url: url))
    }
}

@available(OpenSwiftUI_v7_0, *)
extension OpenURLAction {
    public func callAsFunction(_ url: URL, prefersInApp: Bool) {
        callAsFunction(url)
    }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension View {
    public func onOpenURL(prefersInApp: Bool) -> some View {
        transformEnvironment(\.openURL) { action in
            let open = action
            action = OpenURLAction { url in
                open(url, prefersInApp: prefersInApp)
                return .handled
            }
        }
    }
}

@available(OpenSwiftUI_v5_0, *)
extension ContentTransition {
    /// Digits that roll up or down as the value grows or falls.
    public static func numericText(value: Double) -> ContentTransition {
        .init(storage: .named(.init(name: .numericText(.init(direction: .automatic(value: Float(value)))))))
    }
}

@available(OpenSwiftUI_v5_0, *)
extension Image {
    /// An image drawn when it's needed, at any scale.
    public init(size: CGSize, label: Text? = nil, opaque: Bool = false, colorMode: ColorRenderingMode = .nonLinear,
                renderer: @escaping (inout GraphicsContext) -> Void) {
        let scale: CGFloat = 2
        let context = CGContext(data: nil, width: max(Int((size.width * scale).rounded(.up)), 1),
                                height: max(Int((size.height * scale).rounded(.up)), 1), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: colorMode == .linear ? CGColorSpace.linearSRGB : CGColorSpace.sRGB)!,
                                bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue)!
        context.translateBy(x: 0, y: CGFloat(context.height))
        context.scaleBy(x: scale, y: -scale)
        GraphicsContext.renderingTo(cgContext: context, environment: EnvironmentValues(), deviceScale: scale) { graphics in
            renderer(&graphics)
        }
        let image = context.makeImage()!
        if let label {
            self.init(image, scale: scale, orientation: .up, label: label)
        } else {
            self.init(decorative: image, scale: scale, orientation: .up)
        }
    }
}

@available(OpenSwiftUI_v3_0, *)
extension AccessibilityCustomContentKey {
    @available(OpenSwiftUI_v4_0, *)
    @_disfavoredOverload
    public init(_ label: LocalizedStringResource) {
        self.init(Text(label), id: label.key)
    }
}

extension EmptyModifier {
    public func body(content: _ViewModifier_Content<EmptyModifier>) -> Never {
        preconditionFailure("body() should not be called on EmptyModifier")
    }
}

@available(OpenSwiftUI_v5_0, *)
extension Animation {
    public static func timingCurve(_ curve: UnitCurve, duration: TimeInterval) -> Animation {
        if case let .bezier(start, end) = curve.function {
            return .timingCurve(start.x, start.y, end.x, end.y, duration: duration)
        }
        return Animation(UnitCurveAnimation(curve: curve, duration: duration))
    }

    public static func spring(_ spring: Spring, blendDuration: TimeInterval = 0.0) -> Animation {
        .spring(response: spring.response, dampingFraction: spring.dampingRatio, blendDuration: blendDuration)
    }

    public static func interpolatingSpring(_ spring: Spring, initialVelocity: Double = 0.0) -> Animation {
        .interpolatingSpring(mass: spring.mass, stiffness: spring.stiffness, damping: spring.damping, initialVelocity: initialVelocity)
    }
}

@available(OpenSwiftUI_v1_0, *)
extension Transaction {
    private struct ContinuousKey: TransactionKey { static var defaultValue: Bool { false } }

    /// Whether the change is part of a continuous interaction, such as a drag.
    public var isContinuous: Bool {
        get { self[ContinuousKey.self] }
        set { self[ContinuousKey.self] = newValue }
    }
}

/// Whether a row of an outline has no children, and whether a parent's are shown.
@available(OpenSwiftUI_v2_0, *)
@usableFromInline
package struct IsLeafTraitKey: _ViewTraitKey {
    @inlinable
    package static var defaultValue: Bool { true }
}

@available(OpenSwiftUI_v2_0, *)
@usableFromInline
package struct IsExpandedTraitKey: _ViewTraitKey {
    @inlinable
    package static var defaultValue: Binding<Bool>? { nil }
}

@available(*, unavailable) extension IsLeafTraitKey: Sendable {}
@available(*, unavailable) extension IsExpandedTraitKey: Sendable {}

/// Glass shapes that belong together. Finch's glass is each view's own, so nothing joins or morphs.
@available(OpenSwiftUI_v7_0, *)
extension View {
    @MainActor
    @preconcurrency
    public func glassEffectUnion(id: (some Hashable & Sendable)?, namespace: Namespace.ID) -> some View { self }

    nonisolated public func glassEffectID(_ id: (some Hashable & Sendable)?, in namespace: Namespace.ID) -> some View { self }
}

@available(OpenSwiftUI_v7_0, *)
extension DefaultGlassEffectShape {
    nonisolated public func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }
}

@available(OpenSwiftUI_v3_0, *)
extension Material {
    /// The material of bars.
    public static let bar = Material.regular
}

@available(OpenSwiftUI_v6_0, *)
extension LayoutSubview {
    public var containerValues: ContainerValues { ContainerValues(base: proxy.traits ?? .init()) }
}

// MARK: - Groups of other content

extension Group {
    /// For SwiftUI's groups of rotor entries, table rows and the like.
    package nonisolated init(_finchContent content: Content) {
        self.init(_content: content)
    }
}

@available(OpenSwiftUI_v3_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 26.0)
extension ShapeStyle {
    @inlinable
    public func opacity(_ opacity: Double) -> some ShapeStyle { _OpacityShapeStyle(style: self, opacity: Float(opacity)) }
}

extension CGPoint {
    /// Whether a coordinate is negative.
    @inlinable package var isNegative: Bool { x < 0 || y < 0 }

    /// The point, with 0 for a negative coordinate.
    @inlinable package var flushingNegatives: CGPoint { CGPoint(x: max(x, 0), y: max(y, 0)) }
}
