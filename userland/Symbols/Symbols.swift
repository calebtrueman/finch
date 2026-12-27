// SPDX-License-Identifier: MIT OR Apache-2.0
// Symbols' Swift types: symbol effects, their options and the marker protocols that say how
// an effect may be used. Values to Apple's ABI; the stored properties have Apple's names and
// order, which printing, dumping and hashing show. The members marked @_spi are the ones
// SwiftUI and AppKit use to turn an effect into its Objective-C object and back; the two that
// give RenderBox's private animation values (rbAnimation, rbOptions) aren't here.
//
// Built by userland/Symbols/build.sh.
@_exported import Symbols
import Foundation

@_silgen_name("FinchSymbolsMakeOptions")
private func makeOptions(_ speed: Double, _ behavior: Int, _ count: Int, _ hasDelay: Bool, _ delay: Double,
                         _ continuous: Bool) -> __NSSymbolEffectOptions

/// A private property of one of the Objective-C classes (NSSymbolEffect.m).
private func number(_ object: NSObject, _ key: String) -> Int { object.value(forKey: key) as? Int ?? 0 }
/// Their three-way properties: 0 unset, 1 yes, 2 no.
private func flag(_ object: NSObject, _ key: String) -> Bool? {
    switch number(object, key) {
    case 1: return true
    case 2: return false
    default: return nil
    }
}

// MARK: - The protocol and its configuration

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
public protocol SymbolEffect: Hashable, Sendable {
    var configuration: SymbolEffectConfiguration { get }
}

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
public struct SymbolEffectConfiguration: Hashable, Sendable {
    @_spi(Symbols) public enum Effect: Hashable, Sendable {
        case pulse(PulseSymbolEffect)
        case bounce(BounceSymbolEffect)
        case variableColor(VariableColorSymbolEffect)
        case scale(ScaleSymbolEffect)
        case appear(AppearSymbolEffect)
        case disappear(DisappearSymbolEffect)
        case replace(ReplaceSymbolEffect)
        case automatic(AutomaticSymbolEffect)
        case wiggle(WiggleSymbolEffect)
        case rotate(RotateSymbolEffect)
        case breathe(BreatheSymbolEffect)
        case magicReplace(MagicReplaceSymbolEffect)
        case drawOn(DrawOnSymbolEffect)
        case drawOff(DrawOffSymbolEffect)
    }
    @_spi(Symbols) public var effect: Effect
    @_spi(Symbols) public init(effect: Effect) { self.effect = effect }
}

@available(macOS 26.0, iOS 26.0, tvOS 26.0, watchOS 26.0, visionOS 26.0, *)
@_spi(Symbols) public enum DrawLayerBehavior: Hashable, Sendable {
    case byLayer
    case wholeSymbol
    case individually
}

// MARK: - Effects

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
extension SymbolEffect where Self == PulseSymbolEffect {
    @_alwaysEmitIntoClient public static var pulse: PulseSymbolEffect { PulseSymbolEffect() }
}

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
public struct PulseSymbolEffect: SymbolEffect {
    @_spi(Symbols) public var isLayered: Bool?

    @usableFromInline internal init() { isLayered = nil }
    private func with(_ change: (inout Self) -> Void) -> Self {
        var copy = self
        change(&copy)
        return copy
    }
    public var byLayer: PulseSymbolEffect { with { $0.isLayered = true } }
    public var wholeSymbol: PulseSymbolEffect { with { $0.isLayered = false } }
    public var configuration: SymbolEffectConfiguration { SymbolEffectConfiguration(effect: .pulse(self)) }

    @_spi(Symbols) public init(objcEffect: __NSSymbolPulseEffect) {
        isLayered = flag(objcEffect, "_layerBehavior")
    }
    @_spi(Symbols) public var objcRepresentation: __NSSymbolPulseEffect {
        let e = __NSSymbolPulseEffect()
        switch isLayered {
        case true?: return e.withByLayer()
        case false?: return e.withWholeSymbol()
        case nil: return e
        }
    }
}

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
extension SymbolEffect where Self == BounceSymbolEffect {
    @_alwaysEmitIntoClient public static var bounce: BounceSymbolEffect { BounceSymbolEffect() }
}

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
public struct BounceSymbolEffect: SymbolEffect {
    @_spi(Symbols) public var isUp: Bool?
    @_spi(Symbols) public var isLayered: Bool?

    @usableFromInline internal init() { isUp = nil; isLayered = nil }
    private func with(_ change: (inout Self) -> Void) -> Self {
        var copy = self
        change(&copy)
        return copy
    }
    public var up: BounceSymbolEffect { with { $0.isUp = true } }
    public var down: BounceSymbolEffect { with { $0.isUp = false } }
    public var byLayer: BounceSymbolEffect { with { $0.isLayered = true } }
    public var wholeSymbol: BounceSymbolEffect { with { $0.isLayered = false } }
    public var configuration: SymbolEffectConfiguration { SymbolEffectConfiguration(effect: .bounce(self)) }

    @_spi(Symbols) public init(objcEffect: __NSSymbolBounceEffect) {
        isUp = flag(objcEffect, "_direction")
        isLayered = flag(objcEffect, "_layerBehavior")
    }
    @_spi(Symbols) public var objcRepresentation: __NSSymbolBounceEffect {
        let c = __NSSymbolBounceEffect.self
        let e = isUp.map { $0 ? c.bounceUp() : c.bounceDown() } ?? c.init()
        switch isLayered {
        case true?: return e.withByLayer()
        case false?: return e.withWholeSymbol()
        case nil: return e
        }
    }
}

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
extension SymbolEffect where Self == VariableColorSymbolEffect {
    @_alwaysEmitIntoClient public static var variableColor: VariableColorSymbolEffect { VariableColorSymbolEffect() }
}

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
public struct VariableColorSymbolEffect: SymbolEffect {
    @_spi(Symbols) public var isReversing: Bool?
    @_spi(Symbols) public var isIterative: Bool?
    @_spi(Symbols) public var hasReveal: Bool?

    @usableFromInline internal init() { isReversing = nil; isIterative = nil; hasReveal = nil }
    private func with(_ change: (inout Self) -> Void) -> Self {
        var copy = self
        change(&copy)
        return copy
    }
    public var reversing: VariableColorSymbolEffect { with { $0.isReversing = true } }
    public var nonReversing: VariableColorSymbolEffect { with { $0.isReversing = false } }
    public var cumulative: VariableColorSymbolEffect { with { $0.isIterative = false } }
    public var iterative: VariableColorSymbolEffect { with { $0.isIterative = true } }
    public var hideInactiveLayers: VariableColorSymbolEffect { with { $0.hasReveal = true } }
    public var dimInactiveLayers: VariableColorSymbolEffect { with { $0.hasReveal = false } }
    public var configuration: SymbolEffectConfiguration { SymbolEffectConfiguration(effect: .variableColor(self)) }

    @_spi(Symbols) public init(objcEffect: __NSSymbolVariableColorEffect) {
        isReversing = flag(objcEffect, "_playbackStyle")
        isIterative = flag(objcEffect, "_fillStyle")
        hasReveal = flag(objcEffect, "_inactiveStyle")
    }
    @_spi(Symbols) public var objcRepresentation: __NSSymbolVariableColorEffect {
        var e = __NSSymbolVariableColorEffect()
        if let isReversing { e = isReversing ? e.withReversing() : e.withNonReversing() }
        if let isIterative { e = isIterative ? e.withIterative() : e.withCumulative() }
        if let hasReveal { e = hasReveal ? e.withHideInactiveLayers() : e.withDimInactiveLayers() }
        return e
    }
}

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
extension SymbolEffect where Self == ScaleSymbolEffect {
    @_alwaysEmitIntoClient public static var scale: ScaleSymbolEffect { ScaleSymbolEffect() }
}

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
public struct ScaleSymbolEffect: SymbolEffect {
    @_spi(Symbols) public var isUp: Bool?
    @_spi(Symbols) public var isLayered: Bool?

    @usableFromInline internal init() { isUp = nil; isLayered = nil }
    private func with(_ change: (inout Self) -> Void) -> Self {
        var copy = self
        change(&copy)
        return copy
    }
    public var up: ScaleSymbolEffect { with { $0.isUp = true } }
    public var down: ScaleSymbolEffect { with { $0.isUp = false } }
    public var byLayer: ScaleSymbolEffect { with { $0.isLayered = true } }
    public var wholeSymbol: ScaleSymbolEffect { with { $0.isLayered = false } }
    public var configuration: SymbolEffectConfiguration { SymbolEffectConfiguration(effect: .scale(self)) }

    @_spi(Symbols) public init(objcEffect: __NSSymbolScaleEffect) {
        isUp = flag(objcEffect, "_level")
        isLayered = flag(objcEffect, "_layerBehavior")
    }
    @_spi(Symbols) public var objcRepresentation: __NSSymbolScaleEffect {
        let c = __NSSymbolScaleEffect.self
        let e = isUp.map { $0 ? c.scaleUp() : c.scaleDown() } ?? c.init()
        switch isLayered {
        case true?: return e.withByLayer()
        case false?: return e.withWholeSymbol()
        case nil: return e
        }
    }
}

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
extension SymbolEffect where Self == AppearSymbolEffect {
    @_alwaysEmitIntoClient public static var appear: AppearSymbolEffect { AppearSymbolEffect() }
}

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
public struct AppearSymbolEffect: SymbolEffect {
    @_spi(Symbols) public var isUp: Bool?
    @_spi(Symbols) public var isLayered: Bool?

    @usableFromInline internal init() { isUp = nil; isLayered = nil }
    private func with(_ change: (inout Self) -> Void) -> Self {
        var copy = self
        change(&copy)
        return copy
    }
    public var up: AppearSymbolEffect { with { $0.isUp = true } }
    public var down: AppearSymbolEffect { with { $0.isUp = false } }
    public var byLayer: AppearSymbolEffect { with { $0.isLayered = true } }
    public var wholeSymbol: AppearSymbolEffect { with { $0.isLayered = false } }
    public var configuration: SymbolEffectConfiguration { SymbolEffectConfiguration(effect: .appear(self)) }

    @_spi(Symbols) public init(objcEffect: __NSSymbolAppearEffect) {
        isUp = flag(objcEffect, "_style")
        isLayered = flag(objcEffect, "_layerBehavior")
    }
    @_spi(Symbols) public var objcRepresentation: __NSSymbolAppearEffect {
        let c = __NSSymbolAppearEffect.self
        let e = isUp.map { $0 ? c.appearUp() : c.appearDown() } ?? c.init()
        switch isLayered {
        case true?: return e.withByLayer()
        case false?: return e.withWholeSymbol()
        case nil: return e
        }
    }
}

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
extension SymbolEffect where Self == DisappearSymbolEffect {
    @_alwaysEmitIntoClient public static var disappear: DisappearSymbolEffect { DisappearSymbolEffect() }
}

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
public struct DisappearSymbolEffect: SymbolEffect {
    @_spi(Symbols) public var isUp: Bool?
    @_spi(Symbols) public var isLayered: Bool?

    @usableFromInline internal init() { isUp = nil; isLayered = nil }
    private func with(_ change: (inout Self) -> Void) -> Self {
        var copy = self
        change(&copy)
        return copy
    }
    public var up: DisappearSymbolEffect { with { $0.isUp = true } }
    public var down: DisappearSymbolEffect { with { $0.isUp = false } }
    public var byLayer: DisappearSymbolEffect { with { $0.isLayered = true } }
    public var wholeSymbol: DisappearSymbolEffect { with { $0.isLayered = false } }
    public var configuration: SymbolEffectConfiguration { SymbolEffectConfiguration(effect: .disappear(self)) }

    @_spi(Symbols) public init(objcEffect: __NSSymbolDisappearEffect) {
        isUp = flag(objcEffect, "_style")
        isLayered = flag(objcEffect, "_layerBehavior")
    }
    @_spi(Symbols) public var objcRepresentation: __NSSymbolDisappearEffect {
        let c = __NSSymbolDisappearEffect.self
        let e = isUp.map { $0 ? c.disappearUp() : c.disappearDown() } ?? c.init()
        switch isLayered {
        case true?: return e.withByLayer()
        case false?: return e.withWholeSymbol()
        case nil: return e
        }
    }
}

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
extension SymbolEffect where Self == ReplaceSymbolEffect {
    @_alwaysEmitIntoClient public static var replace: ReplaceSymbolEffect { ReplaceSymbolEffect() }
}

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
public struct ReplaceSymbolEffect: SymbolEffect {
    @_spi(Symbols) public enum ReplaceStyle: Hashable, Sendable {
        case downUp
        case upUp
        case offUp
    }

    @_spi(Symbols) public var style: ReplaceStyle?
    @_spi(Symbols) public var isLayered: Bool?

    @usableFromInline internal init() { style = nil; isLayered = nil }
    private func with(_ change: (inout Self) -> Void) -> Self {
        var copy = self
        change(&copy)
        return copy
    }
    public var downUp: ReplaceSymbolEffect { with { $0.style = .downUp } }
    public var upUp: ReplaceSymbolEffect { with { $0.style = .upUp } }
    public var offUp: ReplaceSymbolEffect { with { $0.style = .offUp } }
    public var byLayer: ReplaceSymbolEffect { with { $0.isLayered = true } }
    public var wholeSymbol: ReplaceSymbolEffect { with { $0.isLayered = false } }
    public var configuration: SymbolEffectConfiguration { SymbolEffectConfiguration(effect: .replace(self)) }

    @_spi(Symbols) public init(objcEffect: __NSSymbolReplaceContentTransition) {
        switch number(objcEffect, "_style") {
        case 1: style = .downUp
        case 2: style = .upUp
        case 3: style = .offUp
        default: style = nil
        }
        isLayered = flag(objcEffect, "_layerBehavior")
    }
    @_spi(Symbols) public var objcRepresentation: __NSSymbolReplaceContentTransition {
        let c = __NSSymbolReplaceContentTransition.self
        let e: __NSSymbolReplaceContentTransition
        switch style {
        case .downUp?: e = c.replaceDownUp()
        case .upUp?: e = c.replaceUpUp()
        case .offUp?: e = c.replaceOffUp()
        case nil: e = c.init()
        }
        switch isLayered {
        case true?: return e.withByLayer()
        case false?: return e.withWholeSymbol()
        case nil: return e
        }
    }
}

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
extension SymbolEffect where Self == AutomaticSymbolEffect {
    @_alwaysEmitIntoClient public static var automatic: AutomaticSymbolEffect { AutomaticSymbolEffect() }
}

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
public struct AutomaticSymbolEffect: SymbolEffect {
    @usableFromInline internal init() {}
    public var configuration: SymbolEffectConfiguration { SymbolEffectConfiguration(effect: .automatic(self)) }

    @_spi(Symbols) public init(objcEffect: __NSSymbolAutomaticContentTransition) {
    }
    @_spi(Symbols) public var objcRepresentation: __NSSymbolAutomaticContentTransition {
        __NSSymbolAutomaticContentTransition()
    }
}

@available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
extension SymbolEffect where Self == WiggleSymbolEffect {
    @_alwaysEmitIntoClient public static var wiggle: WiggleSymbolEffect { WiggleSymbolEffect() }
}

@available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
public struct WiggleSymbolEffect: SymbolEffect {
    @_spi(Symbols) public enum WiggleStyle: Hashable, Sendable {
        /// Clockwise first, or not.
        case rotational(Bool)
        /// Towards an angle in degrees, clockwise from the x axis.
        case linear(Double)
        /// Forward or backward, as the language reads.
        case localized(Bool)
    }

    @_spi(Symbols) public var style: WiggleStyle?
    @_spi(Symbols) public var isLayered: Bool?

    @usableFromInline internal init() { style = nil; isLayered = nil }
    private func with(_ change: (inout Self) -> Void) -> Self {
        var copy = self
        change(&copy)
        return copy
    }
    public var clockwise: WiggleSymbolEffect { with { $0.style = .rotational(true) } }
    public var counterClockwise: WiggleSymbolEffect { with { $0.style = .rotational(false) } }
    public var left: WiggleSymbolEffect { with { $0.style = .linear(180) } }
    public var right: WiggleSymbolEffect { with { $0.style = .linear(0) } }
    public var up: WiggleSymbolEffect { with { $0.style = .linear(-90) } }
    public var down: WiggleSymbolEffect { with { $0.style = .linear(90) } }
    public var forward: WiggleSymbolEffect { with { $0.style = .localized(true) } }
    public var backward: WiggleSymbolEffect { with { $0.style = .localized(false) } }
    public var byLayer: WiggleSymbolEffect { with { $0.isLayered = true } }
    public var wholeSymbol: WiggleSymbolEffect { with { $0.isLayered = false } }
    /// Towards an angle in degrees, clockwise from the x axis.
    public func custom(angle: Double) -> WiggleSymbolEffect { with { $0.style = .linear(angle) } }
    public var configuration: SymbolEffectConfiguration { SymbolEffectConfiguration(effect: .wiggle(self)) }

    @_spi(Symbols) public init(objcEffect: __NSSymbolWiggleEffect) {
        switch number(objcEffect, "_style") {
        case 1: style = .rotational(true)
        case 2: style = .rotational(false)
        case 3: style = .linear(objcEffect.value(forKey: "_angle") as? Double ?? 0)
        case 4: style = .localized(true)
        case 5: style = .localized(false)
        default: style = nil
        }
        isLayered = flag(objcEffect, "_layerBehavior")
    }
    @_spi(Symbols) public var objcRepresentation: __NSSymbolWiggleEffect {
        let c = __NSSymbolWiggleEffect.self
        let e: __NSSymbolWiggleEffect
        switch style {
        case .rotational(let clockwise)?: e = clockwise ? c.wiggleClockwise() : c.wiggleCounterClockwise()
        case .linear(let angle)?: e = c.wiggleCustomAngleEffect(angle)
        case .localized(let forward)?: e = forward ? c.wiggleForward() : c.wiggleBackward()
        case nil: e = c.init()
        }
        switch isLayered {
        case true?: return e.withByLayer()
        case false?: return e.withWholeSymbol()
        case nil: return e
        }
    }
}

@available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
extension SymbolEffect where Self == RotateSymbolEffect {
    @_alwaysEmitIntoClient public static var rotate: RotateSymbolEffect { RotateSymbolEffect() }
}

@available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
public struct RotateSymbolEffect: SymbolEffect {
    @_spi(Symbols) public var isClockwise: Bool?
    @_spi(Symbols) public var isLayered: Bool?

    @usableFromInline internal init() { isClockwise = nil; isLayered = nil }
    private func with(_ change: (inout Self) -> Void) -> Self {
        var copy = self
        change(&copy)
        return copy
    }
    public var clockwise: RotateSymbolEffect { with { $0.isClockwise = true } }
    public var counterClockwise: RotateSymbolEffect { with { $0.isClockwise = false } }
    public var byLayer: RotateSymbolEffect { with { $0.isLayered = true } }
    public var wholeSymbol: RotateSymbolEffect { with { $0.isLayered = false } }
    public var configuration: SymbolEffectConfiguration { SymbolEffectConfiguration(effect: .rotate(self)) }

    @_spi(Symbols) public init(objcEffect: __NSSymbolRotateEffect) {
        isClockwise = flag(objcEffect, "_isClockwise")
        isLayered = flag(objcEffect, "_layerBehavior")
    }
    @_spi(Symbols) public var objcRepresentation: __NSSymbolRotateEffect {
        let c = __NSSymbolRotateEffect.self
        let e = isClockwise.map { $0 ? c.rotateClockwise() : c.rotateCounterClockwise() } ?? c.init()
        switch isLayered {
        case true?: return e.withByLayer()
        case false?: return e.withWholeSymbol()
        case nil: return e
        }
    }
}

@available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
extension SymbolEffect where Self == BreatheSymbolEffect {
    @_alwaysEmitIntoClient public static var breathe: BreatheSymbolEffect { BreatheSymbolEffect() }
}

@available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
public struct BreatheSymbolEffect: SymbolEffect {
    @_spi(Symbols) public enum BreatheStyle: Hashable, Sendable {
        case dim
        case scale
    }

    @_spi(Symbols) public var style: BreatheStyle?
    @_spi(Symbols) public var isLayered: Bool?

    @usableFromInline internal init() { style = nil; isLayered = nil }
    private func with(_ change: (inout Self) -> Void) -> Self {
        var copy = self
        change(&copy)
        return copy
    }
    public var pulse: BreatheSymbolEffect { with { $0.style = .dim } }
    public var plain: BreatheSymbolEffect { with { $0.style = .scale } }
    @_spi(Symbols) public var dim: BreatheSymbolEffect { with { $0.style = .dim } }
    @_spi(Symbols) public var scale: BreatheSymbolEffect { with { $0.style = .scale } }
    public var byLayer: BreatheSymbolEffect { with { $0.isLayered = true } }
    public var wholeSymbol: BreatheSymbolEffect { with { $0.isLayered = false } }
    public var configuration: SymbolEffectConfiguration { SymbolEffectConfiguration(effect: .breathe(self)) }

    @_spi(Symbols) public init(objcEffect: __NSSymbolBreatheEffect) {
        style = flag(objcEffect, "_style").map { $0 ? .dim : .scale }
        isLayered = flag(objcEffect, "_layerBehavior")
    }
    @_spi(Symbols) public var objcRepresentation: __NSSymbolBreatheEffect {
        let c = __NSSymbolBreatheEffect.self
        let e = style.map { $0 == .dim ? c.breathePulse() : c.breathePlain() } ?? c.init()
        switch isLayered {
        case true?: return e.withByLayer()
        case false?: return e.withWholeSymbol()
        case nil: return e
        }
    }
}

@available(macOS 26.0, iOS 26.0, tvOS 26.0, watchOS 26.0, visionOS 26.0, *)
private func drawLayerBehavior(_ effect: NSObject) -> DrawLayerBehavior? {
    switch number(effect, "_layerBehavior") {
    case 1: return .byLayer
    case 2: return .wholeSymbol
    case 3: return .individually
    default: return nil
    }
}

@available(macOS 26.0, iOS 26.0, tvOS 26.0, watchOS 26.0, visionOS 26.0, *)
extension SymbolEffect where Self == DrawOnSymbolEffect {
    @_alwaysEmitIntoClient public static var drawOn: DrawOnSymbolEffect { DrawOnSymbolEffect() }
}

@available(macOS 26.0, iOS 26.0, tvOS 26.0, watchOS 26.0, visionOS 26.0, *)
public struct DrawOnSymbolEffect: SymbolEffect {
    @_spi(Symbols) public var layerBehavior: DrawLayerBehavior?

    @usableFromInline internal init() { layerBehavior = nil }
    private func with(_ change: (inout Self) -> Void) -> Self {
        var copy = self
        change(&copy)
        return copy
    }
    public var byLayer: DrawOnSymbolEffect { with { $0.layerBehavior = .byLayer } }
    public var wholeSymbol: DrawOnSymbolEffect { with { $0.layerBehavior = .wholeSymbol } }
    public var individually: DrawOnSymbolEffect { with { $0.layerBehavior = .individually } }
    public var configuration: SymbolEffectConfiguration { SymbolEffectConfiguration(effect: .drawOn(self)) }

    @_spi(Symbols) public init(objcEffect: __NSSymbolDrawOnEffect) {
        layerBehavior = drawLayerBehavior(objcEffect)
    }
    @_spi(Symbols) public var objcRepresentation: __NSSymbolDrawOnEffect {
        let e = __NSSymbolDrawOnEffect()
        switch layerBehavior {
        case .byLayer?: return e.withByLayer()
        case .wholeSymbol?: return e.withWholeSymbol()
        case .individually?: return e.withIndividually()
        case nil: return e
        }
    }
}

@available(macOS 26.0, iOS 26.0, tvOS 26.0, watchOS 26.0, visionOS 26.0, *)
extension SymbolEffect where Self == DrawOffSymbolEffect {
    @_alwaysEmitIntoClient public static var drawOff: DrawOffSymbolEffect { DrawOffSymbolEffect() }
}

@available(macOS 26.0, iOS 26.0, tvOS 26.0, watchOS 26.0, visionOS 26.0, *)
public struct DrawOffSymbolEffect: SymbolEffect {
    @_spi(Symbols) public var layerBehavior: DrawLayerBehavior?
    @_spi(Symbols) public var isReversed: Bool?

    @usableFromInline internal init() { layerBehavior = nil; isReversed = nil }
    private func with(_ change: (inout Self) -> Void) -> Self {
        var copy = self
        change(&copy)
        return copy
    }
    public var byLayer: DrawOffSymbolEffect { with { $0.layerBehavior = .byLayer } }
    public var wholeSymbol: DrawOffSymbolEffect { with { $0.layerBehavior = .wholeSymbol } }
    public var individually: DrawOffSymbolEffect { with { $0.layerBehavior = .individually } }
    public var reversed: DrawOffSymbolEffect { with { $0.isReversed = true } }
    public var nonReversed: DrawOffSymbolEffect { with { $0.isReversed = false } }
    public var configuration: SymbolEffectConfiguration { SymbolEffectConfiguration(effect: .drawOff(self)) }

    @_spi(Symbols) public init(objcEffect: __NSSymbolDrawOffEffect) {
        layerBehavior = drawLayerBehavior(objcEffect)
        isReversed = flag(objcEffect, "_isReversed")
    }
    @_spi(Symbols) public var objcRepresentation: __NSSymbolDrawOffEffect {
        var e = __NSSymbolDrawOffEffect()
        if let isReversed { e = isReversed ? e.withReversed() : e.withNonReversed() }
        switch layerBehavior {
        case .byLayer?: return e.withByLayer()
        case .wholeSymbol?: return e.withWholeSymbol()
        case .individually?: return e.withIndividually()
        case nil: return e
        }
    }
}

@available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
@_spi(Symbols) public struct MagicReplaceSymbolEffect: SymbolEffect {
    @_spi(Symbols) public var fallback: ReplaceSymbolEffect
    @_spi(Symbols) public static var replace: ReplaceSymbolEffect { ReplaceSymbolEffect() }
    internal init(fallback: ReplaceSymbolEffect) { self.fallback = fallback }
    public var configuration: SymbolEffectConfiguration { SymbolEffectConfiguration(effect: .magicReplace(self)) }
    @_spi(Symbols) public var objcRepresentation: __NSSymbolMagicReplaceContentTransition {
        __NSSymbolReplaceContentTransition.magicTransition(withFallback: fallback.objcRepresentation)
    }
}

extension ReplaceSymbolEffect {
    @available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
    public struct MagicReplace: SymbolEffect {
        private var _backing: MagicReplaceSymbolEffect
        internal init(fallback: ReplaceSymbolEffect) { _backing = MagicReplaceSymbolEffect(fallback: fallback) }
        public var configuration: SymbolEffectConfiguration { _backing.configuration }
        @_spi(Symbols) public var fallback: ReplaceSymbolEffect {
            get { _backing.fallback }
            set { _backing.fallback = newValue }
        }
        @_spi(Symbols) public init(objcEffect: __NSSymbolMagicReplaceContentTransition) {
            let fallback = objcEffect.value(forKey: "_fallback") as? __NSSymbolReplaceContentTransition
            self.init(fallback: fallback.map { ReplaceSymbolEffect(objcEffect: $0) } ?? ReplaceSymbolEffect())
        }
        @_spi(Symbols) public var objcRepresentation: __NSSymbolMagicReplaceContentTransition { _backing.objcRepresentation }
    }
    @available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
    public func magic(fallback: ReplaceSymbolEffect) -> MagicReplace { MagicReplace(fallback: fallback) }
    @available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
    @_spi(Symbols) @_disfavoredOverload public func magic(fallback: ReplaceSymbolEffect) -> MagicReplaceSymbolEffect {
        MagicReplaceSymbolEffect(fallback: fallback)
    }
    @available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
    public static var downUp: ReplaceSymbolEffect { ReplaceSymbolEffect().downUp }
    @available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
    public static var upUp: ReplaceSymbolEffect { ReplaceSymbolEffect().upUp }
    @available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
    public static var offUp: ReplaceSymbolEffect { ReplaceSymbolEffect().offUp }
}

// MARK: - Options

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
public struct SymbolEffectOptions: Hashable, Sendable {
    @_spi(Symbols) public enum RepeatOption: Hashable, Sendable {
        case indefinite
        case count(Int)
    }
    @_spi(Symbols) public var speed: Double
    @_spi(Symbols) public var `repeat`: RepeatOption?
    @_spi(Symbols) public var prefersContinuous: Bool
    @_spi(Symbols) public var repeatDelay: Double?

    private init() {
        speed = 1
        prefersContinuous = false
    }
    /// These options repeating some other way: unlike the Objective-C class's, Swift's forget
    /// the delay that was set before.
    private func repeating(_ option: RepeatOption?, delay: Double? = nil, continuous: Bool = false) -> SymbolEffectOptions {
        var options = self
        options.repeat = option
        options.repeatDelay = delay
        options.prefersContinuous = continuous
        return options
    }

    public static var `default`: SymbolEffectOptions { SymbolEffectOptions() }
    public static func speed(_ speed: Double) -> SymbolEffectOptions { SymbolEffectOptions().speed(speed) }
    public func speed(_ speed: Double) -> SymbolEffectOptions {
        var options = self
        options.speed = speed
        return options
    }
    @available(macOS, introduced: 14.0, deprecated: 100000.0, renamed: "SymbolEffectOptions.RepeatBehavior.periodic(_:delay:)")
    @available(iOS, introduced: 17.0, deprecated: 100000.0, renamed: "SymbolEffectOptions.RepeatBehavior.periodic(_:delay:)")
    @available(tvOS, introduced: 17.0, deprecated: 100000.0, renamed: "SymbolEffectOptions.RepeatBehavior.periodic(_:delay:)")
    @available(watchOS, introduced: 10.0, deprecated: 100000.0, renamed: "SymbolEffectOptions.RepeatBehavior.periodic(_:delay:)")
    @available(visionOS, introduced: 1.0, deprecated: 100000.0, renamed: "SymbolEffectOptions.RepeatBehavior.periodic(_:delay:)")
    public static func `repeat`(_ count: Int?) -> SymbolEffectOptions { SymbolEffectOptions().repeat(count) }
    @available(macOS, introduced: 14.0, deprecated: 100000.0, renamed: "SymbolEffectOptions.RepeatBehavior.periodic(_:delay:)")
    @available(iOS, introduced: 17.0, deprecated: 100000.0, renamed: "SymbolEffectOptions.RepeatBehavior.periodic(_:delay:)")
    @available(tvOS, introduced: 17.0, deprecated: 100000.0, renamed: "SymbolEffectOptions.RepeatBehavior.periodic(_:delay:)")
    @available(watchOS, introduced: 10.0, deprecated: 100000.0, renamed: "SymbolEffectOptions.RepeatBehavior.periodic(_:delay:)")
    @available(visionOS, introduced: 1.0, deprecated: 100000.0, renamed: "SymbolEffectOptions.RepeatBehavior.periodic(_:delay:)")
    public func `repeat`(_ count: Int?) -> SymbolEffectOptions { repeating(count.map { .count($0) }) }
    @available(macOS, introduced: 14.0, deprecated: 100000.0, renamed: "SymbolEffectOptions.RepeatBehavior.periodic")
    @available(iOS, introduced: 17.0, deprecated: 100000.0, renamed: "SymbolEffectOptions.RepeatBehavior.periodic")
    @available(tvOS, introduced: 17.0, deprecated: 100000.0, renamed: "SymbolEffectOptions.RepeatBehavior.periodic")
    @available(watchOS, introduced: 10.0, deprecated: 100000.0, renamed: "SymbolEffectOptions.RepeatBehavior.periodic")
    @available(visionOS, introduced: 1.0, deprecated: 100000.0, renamed: "SymbolEffectOptions.RepeatBehavior.periodic")
    public static var repeating: SymbolEffectOptions { SymbolEffectOptions().repeating }
    @available(macOS, introduced: 14.0, deprecated: 100000.0, renamed: "SymbolEffectOptions.RepeatBehavior.periodic")
    @available(iOS, introduced: 17.0, deprecated: 100000.0, renamed: "SymbolEffectOptions.RepeatBehavior.periodic")
    @available(tvOS, introduced: 17.0, deprecated: 100000.0, renamed: "SymbolEffectOptions.RepeatBehavior.periodic")
    @available(watchOS, introduced: 10.0, deprecated: 100000.0, renamed: "SymbolEffectOptions.RepeatBehavior.periodic")
    @available(visionOS, introduced: 1.0, deprecated: 100000.0, renamed: "SymbolEffectOptions.RepeatBehavior.periodic")
    public var repeating: SymbolEffectOptions { repeating(.indefinite) }
    public static var nonRepeating: SymbolEffectOptions { SymbolEffectOptions().nonRepeating }
    public var nonRepeating: SymbolEffectOptions { repeating(.count(1)) }

    @_spi(Symbols) public static func `repeat`(_ count: Int?, delay: Double) -> SymbolEffectOptions {
        SymbolEffectOptions().repeat(count, delay: delay)
    }
    @_spi(Symbols) public func `repeat`(_ count: Int?, delay: Double) -> SymbolEffectOptions {
        repeating(count.map { .count($0) } ?? .indefinite, delay: delay)
    }
    @_spi(Symbols) public static func repeating(delay: Double) -> SymbolEffectOptions {
        SymbolEffectOptions().repeating(delay: delay)
    }
    @_spi(Symbols) public func repeating(delay: Double) -> SymbolEffectOptions { repeating(.indefinite, delay: delay) }

    @_spi(Symbols) public init(objcRepresentation options: __NSSymbolEffectOptions) {
        speed = options.value(forKey: "_speed") as? Double ?? 1
        switch number(options, "_repeatBehavior") {
        case 1: `repeat` = .indefinite
        case 2: `repeat` = .count(number(options, "_repeatCount"))
        default: `repeat` = nil
        }
        prefersContinuous = options.value(forKey: "_prefersContinuous") as? Bool ?? false
        repeatDelay = options.value(forKey: "_repeatDelay") as? Double
    }
    @_spi(Symbols) public var objcRepresentation: __NSSymbolEffectOptions {
        let behavior: Int, count: Int
        switch `repeat` {
        case nil: (behavior, count) = (0, 1)
        case .indefinite?: (behavior, count) = (1, 1)
        case .count(let n)?: (behavior, count) = (2, n)
        }
        return makeOptions(speed, behavior, count, repeatDelay != nil, repeatDelay ?? 0, prefersContinuous)
    }
}

extension SymbolEffectOptions {
    /// The behaviour's older, private spelling, which it still wraps.
    @available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
    @_spi(Symbols) public struct _RepeatStyle {
        fileprivate var _prefersContinuous: Bool
        fileprivate var _delay: Double?
        fileprivate var _count: RepeatOption
        @_spi(Symbols) public static var periodic: _RepeatStyle { periodic(nil, delay: nil) }
        @_spi(Symbols) public static func periodic(_ count: Int? = nil, delay: Double? = nil) -> _RepeatStyle {
            _RepeatStyle(_prefersContinuous: false, _delay: delay, _count: count.map { .count($0) } ?? .indefinite)
        }
        @_spi(Symbols) public static var continuous: _RepeatStyle {
            _RepeatStyle(_prefersContinuous: true, _delay: nil, _count: .indefinite)
        }
    }
    @available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
    public struct RepeatBehavior {
        fileprivate var _backing: _RepeatStyle
        public static var periodic: RepeatBehavior { RepeatBehavior(_backing: .periodic) }
        public static func periodic(_ count: Int? = nil, delay: Double? = nil) -> RepeatBehavior {
            RepeatBehavior(_backing: .periodic(count, delay: delay))
        }
        public static var continuous: RepeatBehavior { RepeatBehavior(_backing: .continuous) }
    }
    @available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
    public func `repeat`(_ behavior: RepeatBehavior) -> SymbolEffectOptions { _repeat(behavior._backing) }
    @available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
    public static func `repeat`(_ behavior: RepeatBehavior) -> SymbolEffectOptions { SymbolEffectOptions().repeat(behavior) }
    @available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
    @_spi(Symbols) public func _repeat(_ style: _RepeatStyle) -> SymbolEffectOptions {
        repeating(style._count, delay: style._delay, continuous: style._prefersContinuous)
    }
    @available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
    @_spi(Symbols) public static func _repeat(_ style: _RepeatStyle) -> SymbolEffectOptions { SymbolEffectOptions()._repeat(style) }
}

// MARK: - How an effect may be used

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
@_marker public protocol TransitionSymbolEffect {}
@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
extension AppearSymbolEffect: TransitionSymbolEffect {}
@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
extension DisappearSymbolEffect: TransitionSymbolEffect {}
@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
extension AutomaticSymbolEffect: TransitionSymbolEffect {}
@available(macOS 26.0, iOS 26.0, tvOS 26.0, watchOS 26.0, visionOS 26.0, *)
extension DrawOnSymbolEffect: TransitionSymbolEffect {}
@available(macOS 26.0, iOS 26.0, tvOS 26.0, watchOS 26.0, visionOS 26.0, *)
extension DrawOffSymbolEffect: TransitionSymbolEffect {}

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
@_marker public protocol ContentTransitionSymbolEffect {}
@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
extension ReplaceSymbolEffect: ContentTransitionSymbolEffect {}
@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
extension AutomaticSymbolEffect: ContentTransitionSymbolEffect {}
@available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
extension ReplaceSymbolEffect.MagicReplace: ContentTransitionSymbolEffect {}
@available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
extension MagicReplaceSymbolEffect: ContentTransitionSymbolEffect {}

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
@_marker public protocol IndefiniteSymbolEffect {}
@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
extension PulseSymbolEffect: IndefiniteSymbolEffect {}
@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
extension VariableColorSymbolEffect: IndefiniteSymbolEffect {}
@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
extension ScaleSymbolEffect: IndefiniteSymbolEffect {}
@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
extension AppearSymbolEffect: IndefiniteSymbolEffect {}
@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
extension DisappearSymbolEffect: IndefiniteSymbolEffect {}
@available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
extension WiggleSymbolEffect: IndefiniteSymbolEffect {}
@available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
extension RotateSymbolEffect: IndefiniteSymbolEffect {}
@available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
extension BreatheSymbolEffect: IndefiniteSymbolEffect {}
@available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
extension BounceSymbolEffect: IndefiniteSymbolEffect {}
@available(macOS 26.0, iOS 26.0, tvOS 26.0, watchOS 26.0, visionOS 26.0, *)
extension DrawOnSymbolEffect: IndefiniteSymbolEffect {}
@available(macOS 26.0, iOS 26.0, tvOS 26.0, watchOS 26.0, visionOS 26.0, *)
extension DrawOffSymbolEffect: IndefiniteSymbolEffect {}

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
@_marker public protocol DiscreteSymbolEffect {}
@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
extension BounceSymbolEffect: DiscreteSymbolEffect {}
@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
extension PulseSymbolEffect: DiscreteSymbolEffect {}
@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
extension VariableColorSymbolEffect: DiscreteSymbolEffect {}
@available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
extension WiggleSymbolEffect: DiscreteSymbolEffect {}
@available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
extension RotateSymbolEffect: DiscreteSymbolEffect {}
@available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
extension BreatheSymbolEffect: DiscreteSymbolEffect {}

// MARK: - Between Swift and Objective-C

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
extension SymbolEffect {
    /// The effect as AppKit's methods take it; nil for a content transition.
    @_spi(Symbols) public var objcEffect: __NSSymbolEffect? {
        switch configuration.effect {
        case .pulse(let e): return e.objcRepresentation
        case .bounce(let e): return e.objcRepresentation
        case .variableColor(let e): return e.objcRepresentation
        case .scale(let e): return e.objcRepresentation
        case .appear(let e): return e.objcRepresentation
        case .disappear(let e): return e.objcRepresentation
        case .wiggle(let e): return e.objcRepresentation
        case .rotate(let e): return e.objcRepresentation
        case .breathe(let e): return e.objcRepresentation
        case .drawOn(let e): return e.objcRepresentation
        case .drawOff(let e): return e.objcRepresentation
        case .replace, .automatic, .magicReplace: return nil
        }
    }
    /// The content transition; nil for an effect.
    @_spi(Symbols) public var objcTransition: __NSSymbolContentTransition? {
        switch configuration.effect {
        case .replace(let e): return e.objcRepresentation
        case .automatic(let e): return e.objcRepresentation
        case .magicReplace(let e): return e.objcRepresentation
        default: return nil
        }
    }
}

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
extension __NSSymbolEffect {
    @_spi(Symbols) public var swiftDiscreteEffect: (any DiscreteSymbolEffect & SymbolEffect)? {
        switch self {
        case let e as __NSSymbolPulseEffect: return PulseSymbolEffect(objcEffect: e)
        case let e as __NSSymbolBounceEffect: return BounceSymbolEffect(objcEffect: e)
        case let e as __NSSymbolVariableColorEffect: return VariableColorSymbolEffect(objcEffect: e)
        case let e as __NSSymbolWiggleEffect: return WiggleSymbolEffect(objcEffect: e)
        case let e as __NSSymbolRotateEffect: return RotateSymbolEffect(objcEffect: e)
        case let e as __NSSymbolBreatheEffect: return BreatheSymbolEffect(objcEffect: e)
        default: return nil
        }
    }
    @_spi(Symbols) public var swiftIndefiniteEffect: (any IndefiniteSymbolEffect & SymbolEffect)? {
        switch self {
        case let e as __NSSymbolPulseEffect: return PulseSymbolEffect(objcEffect: e)
        case let e as __NSSymbolBounceEffect: return BounceSymbolEffect(objcEffect: e)
        case let e as __NSSymbolVariableColorEffect: return VariableColorSymbolEffect(objcEffect: e)
        case let e as __NSSymbolScaleEffect: return ScaleSymbolEffect(objcEffect: e)
        case let e as __NSSymbolAppearEffect: return AppearSymbolEffect(objcEffect: e)
        case let e as __NSSymbolDisappearEffect: return DisappearSymbolEffect(objcEffect: e)
        case let e as __NSSymbolWiggleEffect: return WiggleSymbolEffect(objcEffect: e)
        case let e as __NSSymbolRotateEffect: return RotateSymbolEffect(objcEffect: e)
        case let e as __NSSymbolBreatheEffect: return BreatheSymbolEffect(objcEffect: e)
        case let e as __NSSymbolDrawOnEffect: return DrawOnSymbolEffect(objcEffect: e)
        case let e as __NSSymbolDrawOffEffect: return DrawOffSymbolEffect(objcEffect: e)
        default: return nil
        }
    }
    @_spi(Symbols) public var swiftTransitionEffect: (any SymbolEffect & TransitionSymbolEffect)? {
        switch self {
        case let e as __NSSymbolAppearEffect: return AppearSymbolEffect(objcEffect: e)
        case let e as __NSSymbolDisappearEffect: return DisappearSymbolEffect(objcEffect: e)
        case let e as __NSSymbolDrawOnEffect: return DrawOnSymbolEffect(objcEffect: e)
        case let e as __NSSymbolDrawOffEffect: return DrawOffSymbolEffect(objcEffect: e)
        default: return nil
        }
    }
}

@available(macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, *)
extension __NSSymbolContentTransition {
    @_spi(Symbols) public var swiftContentTransitionEffect: (any ContentTransitionSymbolEffect & SymbolEffect)? {
        switch self {
        case let e as __NSSymbolReplaceContentTransition: return ReplaceSymbolEffect(objcEffect: e)
        case let e as __NSSymbolMagicReplaceContentTransition: return ReplaceSymbolEffect.MagicReplace(objcEffect: e)
        case let e as __NSSymbolAutomaticContentTransition: return AutomaticSymbolEffect(objcEffect: e)
        default: return nil
        }
    }
}
