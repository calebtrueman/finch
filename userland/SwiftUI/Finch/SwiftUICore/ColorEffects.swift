// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Colour effects (grayscale, saturation, contrast, brightness, hue rotation, inversion,
// multiplication, luminance to alpha), transforms, and the visual effects built from them.
// Each colour effect is a graphics filter in the display list, which QuartzCore and AppKit
// draw through (userland/QuartzCore/CAFilterDrawing.m).

public import Foundation
import OpenAttributeGraphShims
public import OpenCoreGraphicsShims

// MARK: - Colour effects

@available(OpenSwiftUI_v1_0, *)
@frozen
public struct _GrayscaleEffect: Equatable {
    public var amount: Double

    @inlinable
    nonisolated public init(amount: Double) {
        self.amount = amount
    }

    public var animatableData: Double {
        get { amount }
        set { amount = newValue }
    }

    public static func == (a: _GrayscaleEffect, b: _GrayscaleEffect) -> Bool { a.amount == b.amount }

    public typealias AnimatableData = Double
    public typealias Body = Never
}

@available(OpenSwiftUI_v1_0, *)
extension _GrayscaleEffect: RendererEffect {
    package func effectValue(size: CGSize) -> DisplayList.Effect { .filter(.grayscale(amount)) }
}

@available(OpenSwiftUI_v1_0, *)
extension View {
    @inlinable
    nonisolated public func grayscale(_ amount: Double) -> some View {
        return modifier(_GrayscaleEffect(amount: amount))
    }
}

@available(OpenSwiftUI_v1_0, *)
@frozen
public struct _SaturationEffect: Equatable {
    public var amount: Double

    @inlinable
    nonisolated public init(amount: Double) {
        self.amount = amount
    }

    public var animatableData: Double {
        get { amount }
        set { amount = newValue }
    }

    public static func == (a: _SaturationEffect, b: _SaturationEffect) -> Bool { a.amount == b.amount }

    public typealias AnimatableData = Double
    public typealias Body = Never
}

@available(OpenSwiftUI_v1_0, *)
extension _SaturationEffect: RendererEffect {
    package func effectValue(size: CGSize) -> DisplayList.Effect { .filter(.saturation(amount)) }
}

@available(OpenSwiftUI_v1_0, *)
extension View {
    @inlinable
    nonisolated public func saturation(_ amount: Double) -> some View {
        return modifier(_SaturationEffect(amount: amount))
    }
}

@available(OpenSwiftUI_v1_0, *)
@frozen
public struct _ContrastEffect: Equatable {
    public var amount: Double

    @inlinable
    nonisolated public init(amount: Double) {
        self.amount = amount
    }

    public var animatableData: Double {
        get { amount }
        set { amount = newValue }
    }

    public static func == (a: _ContrastEffect, b: _ContrastEffect) -> Bool { a.amount == b.amount }

    public typealias AnimatableData = Double
    public typealias Body = Never
}

@available(OpenSwiftUI_v1_0, *)
extension _ContrastEffect: RendererEffect {
    package func effectValue(size: CGSize) -> DisplayList.Effect { .filter(.contrast(amount)) }
}

@available(OpenSwiftUI_v1_0, *)
extension View {
    @inlinable
    nonisolated public func contrast(_ amount: Double) -> some View {
        return modifier(_ContrastEffect(amount: amount))
    }
}

@available(OpenSwiftUI_v1_0, *)
@frozen
public struct _BrightnessEffect: Equatable {
    public var amount: Double

    @inlinable
    nonisolated public init(amount: Double) {
        self.amount = amount
    }

    public var animatableData: Double {
        get { amount }
        set { amount = newValue }
    }

    public static func == (a: _BrightnessEffect, b: _BrightnessEffect) -> Bool { a.amount == b.amount }

    public typealias AnimatableData = Double
    public typealias Body = Never
}

@available(OpenSwiftUI_v1_0, *)
extension _BrightnessEffect: RendererEffect {
    package func effectValue(size: CGSize) -> DisplayList.Effect { .filter(.brightness(amount)) }
}

@available(OpenSwiftUI_v1_0, *)
extension View {
    @inlinable
    nonisolated public func brightness(_ amount: Double) -> some View {
        return modifier(_BrightnessEffect(amount: amount))
    }
}

@available(OpenSwiftUI_v1_0, *)
@frozen
public struct _ColorInvertEffect: Equatable {
    @inlinable
    nonisolated public init() {}

    public static func == (a: _ColorInvertEffect, b: _ColorInvertEffect) -> Bool { true }

    public typealias AnimatableData = EmptyAnimatableData
    public typealias Body = Never
}

@available(OpenSwiftUI_v1_0, *)
extension _ColorInvertEffect: RendererEffect {
    package func effectValue(size: CGSize) -> DisplayList.Effect { .filter(.colorInvert) }
}

@available(OpenSwiftUI_v1_0, *)
extension View {
    @inlinable
    nonisolated public func colorInvert() -> some View {
        return modifier(_ColorInvertEffect())
    }
}

@available(OpenSwiftUI_v1_0, *)
@frozen
public struct _LuminanceToAlphaEffect: Equatable {
    @inlinable
    nonisolated public init() {}

    public static func == (a: _LuminanceToAlphaEffect, b: _LuminanceToAlphaEffect) -> Bool { true }

    public typealias AnimatableData = EmptyAnimatableData
    public typealias Body = Never
}

@available(OpenSwiftUI_v1_0, *)
extension _LuminanceToAlphaEffect: RendererEffect {
    package func effectValue(size: CGSize) -> DisplayList.Effect { .filter(.luminanceToAlpha) }
}

@available(OpenSwiftUI_v1_0, *)
extension View {
    @inlinable
    nonisolated public func luminanceToAlpha() -> some View {
        return modifier(_LuminanceToAlphaEffect())
    }
}

@available(OpenSwiftUI_v1_0, *)
@frozen
public struct _HueRotationEffect: Equatable {
    public var angle: Angle

    @inlinable
    nonisolated public init(angle: Angle) {
        self.angle = angle
    }

    public var animatableData: Angle.AnimatableData {
        get { angle.animatableData }
        set { angle.animatableData = newValue }
    }

    public static func == (a: _HueRotationEffect, b: _HueRotationEffect) -> Bool { a.angle == b.angle }

    public typealias AnimatableData = Angle.AnimatableData
    public typealias Body = Never
}

@available(OpenSwiftUI_v1_0, *)
extension _HueRotationEffect: RendererEffect {
    package func effectValue(size: CGSize) -> DisplayList.Effect { .filter(.hueRotation(angle)) }
}

@available(OpenSwiftUI_v1_0, *)
extension View {
    @inlinable
    nonisolated public func hueRotation(_ angle: Angle) -> some View {
        return modifier(_HueRotationEffect(angle: angle))
    }
}

@available(OpenSwiftUI_v2_0, *)
@frozen
public struct _ColorMatrixEffect {
    public var matrix: _ColorMatrix

    @inlinable
    public init(matrix: _ColorMatrix) {
        self.matrix = matrix
    }

    public typealias AnimatableData = EmptyAnimatableData
    public typealias Body = Never
}

@available(OpenSwiftUI_v2_0, *)
extension _ColorMatrixEffect: RendererEffect {
    package func effectValue(size: CGSize) -> DisplayList.Effect {
        .filter(.colorMatrix(matrix, premultiplied: false))
    }
}

/// The components of a resolved colour as animatable data: linear red, green and blue, and opacity.
private typealias ColorData = AnimatablePair<Float, AnimatablePair<Float, AnimatablePair<Float, Float>>>

extension Color.Resolved {
    fileprivate var components: ColorData {
        get { ColorData(linearRed, AnimatablePair(linearGreen, AnimatablePair(linearBlue, opacity))) }
        set {
            linearRed = newValue.first
            linearGreen = newValue.second.first
            linearBlue = newValue.second.second.first
            opacity = newValue.second.second.second
        }
    }
}

@available(OpenSwiftUI_v1_0, *)
@frozen
@MainActor
@preconcurrency
public struct _ColorMultiplyEffect: EnvironmentalModifier, Equatable {
    public var color: Color

    @inlinable
    nonisolated public init(color: Color) {
        self.color = color
    }

    nonisolated public func resolve(in environment: EnvironmentValues) -> _Resolved {
        _Resolved(color: color.resolve(in: environment))
    }

    public static var _requiresMainThread: Bool { false }

    @usableFromInline
    var _requiresMainThread: Bool { false }

    public struct _Resolved: RendererEffect {
        var color: Color.Resolved

        public typealias AnimatableData = AnimatablePair<Float, AnimatablePair<Float, AnimatablePair<Float, Float>>>

        public var animatableData: AnimatableData {
            get { color.components }
            set { color.components = newValue }
        }

        package func effectValue(size: CGSize) -> DisplayList.Effect { .filter(.colorMultiply(color)) }

        public typealias Body = Never
    }

    nonisolated public static func == (a: _ColorMultiplyEffect, b: _ColorMultiplyEffect) -> Bool { a.color == b.color }

    public typealias Body = Never
    public typealias ResolvedModifier = _Resolved
}

@available(*, unavailable) extension _ColorMultiplyEffect: Sendable {}
@available(*, unavailable) extension _ColorMultiplyEffect._Resolved: Sendable {}

@available(OpenSwiftUI_v1_0, *)
extension View {
    @inlinable
    nonisolated public func colorMultiply(_ color: Color) -> some View {
        return modifier(_ColorMultiplyEffect(color: color))
    }
}

@available(OpenSwiftUI_v1_0, *)
@frozen
@MainActor
@preconcurrency
public struct _ColorMonochromeEffect: EnvironmentalModifier {
    public var color: Color
    public var amount: Double
    public var bias: Double

    @inlinable
    public init(color: Color, amount: Double = 1, bias: Double = 0) {
        self.color = color
        self.bias = bias
        self.amount = amount
    }

    nonisolated public func resolve(in environment: EnvironmentValues) -> _Resolved {
        _Resolved(color: color.resolve(in: environment), amount: Float(amount), bias: Float(bias))
    }

    public static var _requiresMainThread: Bool { false }

    @usableFromInline
    var _requiresMainThread: Bool { false }

    public struct _Resolved: RendererEffect {
        var color: Color.Resolved
        var amount: Float
        var bias: Float

        public typealias AnimatableData =
            AnimatablePair<Float, AnimatablePair<Float, AnimatablePair<Float, AnimatablePair<Float, AnimatablePair<Float, Float>>>>>

        public var animatableData: AnimatableData {
            get {
                AnimatablePair(color.linearRed, AnimatablePair(color.linearGreen, AnimatablePair(color.linearBlue,
                    AnimatablePair(color.opacity, AnimatablePair(amount, bias)))))
            }
            set {
                color.linearRed = newValue.first
                color.linearGreen = newValue.second.first
                color.linearBlue = newValue.second.second.first
                color.opacity = newValue.second.second.second.first
                amount = newValue.second.second.second.second.first
                bias = newValue.second.second.second.second.second
            }
        }

        package func effectValue(size: CGSize) -> DisplayList.Effect {
            .filter(.colorMonochrome(.init(color: color, amount: amount, bias: bias)))
        }

        public typealias Body = Never
    }

    public typealias Body = Never
    public typealias ResolvedModifier = _Resolved
}

@available(*, unavailable) extension _ColorMonochromeEffect: Sendable {}
@available(*, unavailable) extension _ColorMonochromeEffect._Resolved: Sendable {}

@available(OpenSwiftUI_v1_0, *)
@frozen
@MainActor
@preconcurrency
public struct _AlphaThresholdEffect: EnvironmentalModifier {
    public var color: Color
    public var amount: Double

    public init(color: Color = .black, amount: Double = 0.5) {
        self.color = color
        self.amount = amount
    }

    nonisolated public func resolve(in environment: EnvironmentValues) -> _Resolved {
        _Resolved(color: color.resolve(in: environment), amount: Float(amount))
    }

    nonisolated public static var _requiresMainThread: Bool { false }

    public struct _Resolved: RendererEffect {
        var color: Color.Resolved
        var amount: Float

        public typealias AnimatableData = AnimatablePair<Float, AnimatablePair<Float, AnimatablePair<Float, AnimatablePair<Float, Float>>>>

        public var animatableData: AnimatableData {
            get {
                AnimatablePair(color.linearRed, AnimatablePair(color.linearGreen, AnimatablePair(color.linearBlue,
                    AnimatablePair(color.opacity, amount))))
            }
            set {
                color.linearRed = newValue.first
                color.linearGreen = newValue.second.first
                color.linearBlue = newValue.second.second.first
                color.opacity = newValue.second.second.second.first
                amount = newValue.second.second.second.second
            }
        }

        package func effectValue(size: CGSize) -> DisplayList.Effect {
            .filter(.alphaThreshold(.init(color: color, amount: amount)))
        }

        public typealias Body = Never
    }

    public typealias Body = Never
    public typealias ResolvedModifier = _Resolved
}

@available(*, unavailable) extension _AlphaThresholdEffect: Sendable {}
@available(*, unavailable) extension _AlphaThresholdEffect._Resolved: Sendable {}

// MARK: - Transforms

@available(OpenSwiftUI_v1_0, *)
@frozen
public struct _TransformEffect: GeometryEffect, Equatable {
    public var transform: CGAffineTransform

    @inlinable
    nonisolated public init(transform: CGAffineTransform) {
        self.transform = transform
    }

    public func effectValue(size: CGSize) -> ProjectionTransform { ProjectionTransform(transform) }

    public static func == (a: _TransformEffect, b: _TransformEffect) -> Bool { a.transform == b.transform }

    public typealias AnimatableData = EmptyAnimatableData
    public typealias Body = Never
}

@available(OpenSwiftUI_v1_0, *)
extension View {
    @inlinable
    nonisolated public func transformEffect(_ transform: CGAffineTransform) -> some View {
        return modifier(_TransformEffect(transform: transform))
    }
}

// MARK: - VisualEffect

/// Changes to a view's look that don't change its layout, made from its geometry.
@available(OpenSwiftUI_v5_0, *)
public protocol VisualEffect: Sendable, Animatable {
    static func _makeVisualEffect(effect: _GraphValue<Self>, inputs: _ViewInputs,
                                  body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs

    @available(OpenSwiftUI_v6_0, *)
    static func _makeTransform(effect: _GraphValue<Self>, inputs: _ViewInputs) -> _VisualEffectTransformOutputs
}

@available(OpenSwiftUI_v6_0, *)
public struct _VisualEffectTransformOutputs {}

@available(*, unavailable) extension _VisualEffectTransformOutputs: Sendable {}

@available(OpenSwiftUI_v5_0, *)
extension VisualEffect {
    @available(OpenSwiftUI_v6_0, *)
    public static func _makeTransform(effect: _GraphValue<Self>, inputs: _ViewInputs) -> _VisualEffectTransformOutputs {
        _VisualEffectTransformOutputs()
    }

    @inlinable
    package func combining<Effect>(_ effect: Effect) -> ModifiedContent<Self, Effect> where Effect: VisualEffect {
        ModifiedContent(content: self, modifier: effect)
    }
}

@available(OpenSwiftUI_v5_0, *)
public struct EmptyVisualEffect: VisualEffect {
    public init() {}

    public static func _makeVisualEffect(effect: _GraphValue<EmptyVisualEffect>, inputs: _ViewInputs,
                                         body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        body(_Graph(), inputs)
    }

    public typealias AnimatableData = EmptyAnimatableData
}

@available(OpenSwiftUI_v5_0, *)
extension ModifiedContent: Animatable where Content: Animatable, Modifier: Animatable {
    public var animatableData: AnimatablePair<Content.AnimatableData, Modifier.AnimatableData> {
        get { AnimatablePair(content.animatableData, modifier.animatableData) }
        set {
            content.animatableData = newValue.first
            modifier.animatableData = newValue.second
        }
    }

    public typealias AnimatableData = AnimatablePair<Content.AnimatableData, Modifier.AnimatableData>
}

@available(OpenSwiftUI_v5_0, *)
extension ModifiedContent: VisualEffect where Content: VisualEffect, Modifier: VisualEffect {
    public static func _makeVisualEffect(effect: _GraphValue<ModifiedContent<Content, Modifier>>, inputs: _ViewInputs,
                                         body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        Modifier._makeVisualEffect(effect: effect[offset: { .of(&$0.modifier) }], inputs: inputs) { _, inputs in
            Content._makeVisualEffect(effect: effect[offset: { .of(&$0.content) }], inputs: inputs, body: body)
        }
    }
}

/// A view modifier (an effect that leaves layout alone) as a visual effect.
struct _FinchModifierVisualEffect<Modifier>: VisualEffect, @unchecked Sendable where Modifier: ViewModifier, Modifier: Animatable {
    var modifier: Modifier

    var animatableData: Modifier.AnimatableData {
        get { modifier.animatableData }
        set { modifier.animatableData = newValue }
    }

    static func _makeVisualEffect(effect: _GraphValue<Self>, inputs: _ViewInputs,
                                  body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        Modifier._makeView(modifier: effect[offset: { .of(&$0.modifier) }], inputs: inputs, body: body)
    }
}

/// An effect whose colour or shader is resolved in the environment, as a visual effect.
struct _FinchResolvedVisualEffect<Modifier>: VisualEffect, @unchecked Sendable where Modifier: EnvironmentalModifier {
    var modifier: Modifier

    static func _makeVisualEffect(effect: _GraphValue<Self>, inputs: _ViewInputs,
                                  body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        Modifier._makeView(modifier: effect[offset: { .of(&$0.modifier) }], inputs: inputs, body: body)
    }
}

@available(OpenSwiftUI_v5_0, *)
extension VisualEffect {
    private func applying<M>(_ modifier: M) -> ModifiedContent<Self, _FinchModifierVisualEffect<M>>
        where M: ViewModifier, M: Animatable {
        combining(_FinchModifierVisualEffect(modifier: modifier))
    }

    public func offset(_ offset: CGSize) -> some VisualEffect { applying(_OffsetEffect(offset: offset)) }

    public func offset(x: CGFloat = 0, y: CGFloat = 0) -> some VisualEffect {
        applying(_OffsetEffect(offset: CGSize(width: x, height: y)))
    }

    public func scaleEffect(_ scale: CGSize, anchor: UnitPoint = .center) -> some VisualEffect {
        applying(_ScaleEffect(scale: scale, anchor: anchor))
    }

    public func scaleEffect(_ scale: CGFloat, anchor: UnitPoint = .center) -> some VisualEffect {
        applying(_ScaleEffect(scale: CGSize(width: scale, height: scale), anchor: anchor))
    }

    public func scaleEffect(x: CGFloat = 1.0, y: CGFloat = 1.0, anchor: UnitPoint = .center) -> some VisualEffect {
        applying(_ScaleEffect(scale: CGSize(width: x, height: y), anchor: anchor))
    }

    public func rotationEffect(_ angle: Angle, anchor: UnitPoint = .center) -> some VisualEffect {
        applying(_RotationEffect(angle: angle, anchor: anchor))
    }

    public func rotation3DEffect(_ angle: Angle, axis: (x: CGFloat, y: CGFloat, z: CGFloat), anchor: UnitPoint = .center,
                                 anchorZ: CGFloat = 0, perspective: CGFloat = 1) -> some VisualEffect {
        applying(_Rotation3DEffect(angle: angle, axis: axis, anchor: anchor, anchorZ: anchorZ, perspective: perspective))
    }

    public func transformEffect(_ transform: ProjectionTransform) -> some VisualEffect {
        applying(_FinchProjectionEffect(transform: transform))
    }

    public func transformEffect(_ transform: CGAffineTransform) -> some VisualEffect {
        applying(_TransformEffect(transform: transform))
    }

    public func opacity(_ opacity: Double) -> some VisualEffect { applying(_OpacityEffect(opacity: opacity)) }
    public func blur(radius: CGFloat, opaque: Bool = false) -> some VisualEffect {
        applying(_BlurEffect(radius: radius, opaque: opaque))
    }
    public func blendMode(_ blendMode: BlendMode) -> some VisualEffect {
        applying(_BlendModeEffect(blendMode: blendMode))
    }
    public func brightness(_ amount: Double) -> some VisualEffect { applying(_BrightnessEffect(amount: amount)) }
    public func contrast(_ amount: Double) -> some VisualEffect { applying(_ContrastEffect(amount: amount)) }
    public func grayscale(_ amount: Double) -> some VisualEffect { applying(_GrayscaleEffect(amount: amount)) }
    public func hueRotation(_ angle: Angle) -> some VisualEffect { applying(_HueRotationEffect(angle: angle)) }
    public func saturation(_ amount: Double) -> some VisualEffect { applying(_SaturationEffect(amount: amount)) }
}

/// A projection as an effect (SwiftUI's _ProjectionEffect is in the other module).
struct _FinchProjectionEffect: GeometryEffect {
    var transform: ProjectionTransform
    func effectValue(size: CGSize) -> ProjectionTransform { transform }
    typealias AnimatableData = EmptyAnimatableData
}

@available(OpenSwiftUI_v5_0, *)
extension View {
    nonisolated public func visualEffect(
        _ effect: @escaping @Sendable (EmptyVisualEffect, GeometryProxy) -> some VisualEffect
    ) -> some View {
        modifier(_FinchVisualEffectModifier(effect: effect))
    }
}

/// The effect made from the view's geometry, and made again when that changes.
struct _FinchVisualEffectModifier<Effect>: MultiViewModifier, PrimitiveViewModifier where Effect: VisualEffect {
    var effect: @Sendable (EmptyVisualEffect, GeometryProxy) -> Effect

    nonisolated static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs,
                                      body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        guard inputs.needsGeometry || inputs.preferences.requiresDisplayList else { return body(_Graph(), inputs) }
        let value = Attribute(EffectValue(
            modifier: modifier.value, position: inputs.position, size: inputs.size, transform: inputs.transform,
            environment: inputs.environment, safeAreaInsets: inputs.safeAreaInsets, seed: 0))
        return Effect._makeVisualEffect(effect: _GraphValue(value), inputs: inputs, body: body)
    }

    private struct EffectValue: StatefulRule {
        @Attribute var modifier: _FinchVisualEffectModifier
        @Attribute var position: ViewOrigin
        @Attribute var size: ViewSize
        @Attribute var transform: ViewTransform
        @Attribute var environment: EnvironmentValues
        @OptionalAttribute var safeAreaInsets: SafeAreaInsets?
        var seed: UInt32

        typealias Value = Effect

        mutating func updateValue() {
            seed &+= 1
            let proxy = GeometryProxy(
                owner: attribute.identifier, size: $size, environment: $environment, transform: $transform,
                position: $position, safeAreaInsets: $safeAreaInsets, seed: seed)
            let effect = modifier.effect
            value = proxy.asCurrent { effect(EmptyVisualEffect(), proxy) }
        }
    }
}
