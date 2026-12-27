// SPDX-License-Identifier: MIT OR Apache-2.0
//
// The symbolEffect modifiers, the transitions between symbols and of symbols, to Apple's
// interface; SwiftUICore's SymbolEffects.swift draws them.

@_spi(ForOpenSwiftUIOnly)
public import SwiftUICore
public import Symbols

// MARK: - Reading the effects

/// Symbols keeps what an effect is to itself; in Finch's, the configuration holds the effect
/// as a case with the effect's own value.
private struct EffectReader {
    var name = ""
    private var fields: [String: Any] = [:]

    init(_ configuration: SymbolEffectConfiguration) {
        guard let effect = Mirror(reflecting: configuration).descendant("effect"),
              let (name, value) = Mirror(reflecting: effect).children.first.map({ ($0.label ?? "", $0.value) }) else { return }
        self.name = name
        for child in Mirror(reflecting: value).children {
            guard let label = child.label else { continue }
            // an optional's value, or none
            let mirror = Mirror(reflecting: child.value)
            fields[label] = mirror.displayStyle == .optional ? mirror.children.first?.value : child.value
        }
    }

    func flag(_ name: String) -> Bool? { fields[name] as? Bool }

    /// The effect's style: its case, and the case's value.
    var style: (name: String, value: Any?) {
        guard let style = fields["style"] else { return ("", nil) }
        if let child = Mirror(reflecting: style).children.first { return (child.label ?? "", child.value) }
        return (String(describing: style), nil)
    }

    var replaceStyle: _FinchSymbolEffect.ReplaceStyle {
        switch style.name {
        case "upUp": .upUp
        case "offUp": .offUp
        default: .downUp
        }
    }

    var kind: _FinchSymbolEffect.Kind? {
        switch name {
        case "bounce": return .bounce(down: flag("isUp") == false)
        case "pulse": return .pulse
        case "variableColor": return .variableColor(hides: flag("hasReveal") == true)
        case "scale": return .scale(flag("isUp") == nil ? 1 : flag("isUp") == true ? 1.25 : 0.5)
        case "appear": return .appear(fromLarge: flag("isUp") == false)
        case "disappear": return .disappear(toLarge: flag("isUp") == true)
        case "drawOn": return .appear(fromLarge: false)
        case "drawOff": return .disappear(toLarge: false)
        case "rotate": return .rotate(clockwise: flag("isClockwise") != false)
        case "breathe": return .breathe(fades: style.name != "scale")
        case "replace", "magicReplace", "automatic": return .replace(replaceStyle)
        case "wiggle":
            switch (style.name, style.value) {
            case let ("rotational", clockwise as Bool): return .wiggle(.turn(clockwise: clockwise))
            case let ("linear", angle as Double): return .wiggle(.angle(angle))
            case let ("localized", isForward as Bool): return .wiggle(isForward ? .forward : .backward)
            // what Apple's does with most symbols
            default: return .wiggle(.turn(clockwise: true))
            }
        default: return nil
        }
    }
}

private func effect(_ configuration: SymbolEffectConfiguration, _ options: SymbolEffectOptions, isIndefinite: Bool) -> _FinchSymbolEffect {
    let mirror = Mirror(reflecting: options)
    func field(_ name: String) -> Any? {
        guard let value = mirror.descendant(name) else { return nil }
        let inner = Mirror(reflecting: value)
        return inner.displayStyle == .optional ? inner.children.first?.value : value
    }
    // by itself, an effect that is on goes on
    var repeats: Int? = isIndefinite ? 0 : nil
    if let option = field("repeat") {
        repeats = Mirror(reflecting: option).children.first?.value as? Int ?? 0
    }
    return _FinchSymbolEffect(kind: EffectReader(configuration).kind ?? .scale(1), speed: field("speed") as? Double ?? 1,
                              repeats: repeats, delay: field("repeatDelay") as? Double,
                              isContinuous: field("prefersContinuous") as? Bool ?? false)
}

// MARK: - Modifiers

@available(macOS 14.0, *)
extension View {
    nonisolated public func symbolEffect<T>(_ effect: T, options: SymbolEffectOptions = .default, isActive: Bool = true) -> some View
        where T: IndefiniteSymbolEffect, T: SymbolEffect {
        modifier(_IndefiniteSymbolEffectModifier(effect: effect, options: options, isActive: isActive))
    }

    nonisolated public func symbolEffect<T, U>(_ effect: T, options: SymbolEffectOptions = .default, value: U) -> some View
        where T: DiscreteSymbolEffect, T: SymbolEffect, U: Equatable {
        modifier(_DiscreteSymbolEffectModifier(effect: effect, options: options, value: value))
    }
}

@available(macOS 14.0, *)
@frozen
public struct _IndefiniteSymbolEffectModifier: ViewModifier, _GraphInputsModifier {
    @usableFromInline var config: SymbolEffectConfiguration
    @usableFromInline var options: SymbolEffectOptions
    @usableFromInline var isActive: Bool

    init<T>(effect: T, options: SymbolEffectOptions, isActive: Bool) where T: IndefiniteSymbolEffect, T: SymbolEffect {
        config = effect.configuration
        self.options = options
        self.isActive = isActive
    }

    public static func _makeInputs(modifier: _GraphValue<Self>, inputs: inout _GraphInputs) {
        inputs._finchAddSymbolEffect(modifier) {
            _FinchSymbolEffectRequest(effect($0.config, $0.options, isIndefinite: true), isActive: $0.isActive)
        }
    }

    public typealias Body = Never
}

@available(*, unavailable) extension _IndefiniteSymbolEffectModifier: Sendable {}

@available(macOS 14.0, *)
@frozen
public struct _DiscreteSymbolEffectModifier<T>: ViewModifier, _GraphInputsModifier where T: Equatable {
    @usableFromInline var config: SymbolEffectConfiguration
    @usableFromInline var options: SymbolEffectOptions
    @usableFromInline var value: T

    init<U>(effect: U, options: SymbolEffectOptions, value: T) where U: DiscreteSymbolEffect, U: SymbolEffect {
        config = effect.configuration
        self.options = options
        self.value = value
    }

    public static func _makeInputs(modifier: _GraphValue<Self>, inputs: inout _GraphInputs) {
        inputs._finchAddSymbolEffect(modifier) {
            _FinchSymbolEffectRequest(effect($0.config, $0.options, isIndefinite: false), value: $0.value)
        }
    }

    public typealias Body = Never
}

@available(*, unavailable) extension _DiscreteSymbolEffectModifier: Sendable {}

@available(macOS 15.0, *)
@frozen
public struct _ConditionalSymbolEffectModifier: ViewModifier, _GraphInputsModifier {
    @usableFromInline var config: SymbolEffectConfiguration
    @usableFromInline var options: SymbolEffectOptions
    @usableFromInline var condition: Bool

    init<U>(effect: U, options: SymbolEffectOptions, condition: Bool) where U: DiscreteSymbolEffect, U: SymbolEffect {
        config = effect.configuration
        self.options = options
        self.condition = condition
    }

    public static func _makeInputs(modifier: _GraphValue<Self>, inputs: inout _GraphInputs) {
        inputs._finchAddSymbolEffect(modifier) {
            _FinchSymbolEffectRequest(effect($0.config, $0.options, isIndefinite: false), condition: $0.condition)
        }
    }

    public typealias Body = Never
}

@available(*, unavailable) extension _ConditionalSymbolEffectModifier: Sendable {}

@available(macOS 14.0, *)
extension View {
    nonisolated public func symbolEffectsRemoved(_ isEnabled: Bool = true) -> some View {
        modifier(_SymbolEffectsRemovedModifier(isEnabled: isEnabled))
    }
}

@available(macOS 14.0, *)
@frozen
public struct _SymbolEffectsRemovedModifier: ViewModifier, _GraphInputsModifier {
    @usableFromInline var isEnabled: Bool

    init(isEnabled: Bool) { self.isEnabled = isEnabled }

    public static func _makeInputs(modifier: _GraphValue<Self>, inputs: inout _GraphInputs) {
        inputs._finchRemoveSymbolEffects(modifier) { $0.isEnabled }
    }

    public typealias Body = Never
}


// MARK: - Transitions

@available(macOS 14.0, *)
extension ContentTransition {
    public static func symbolEffect<T>(_ effect: T, options: SymbolEffectOptions = .default) -> ContentTransition
        where T: ContentTransitionSymbolEffect, T: SymbolEffect {
        ._finchSymbolReplace(EffectReader(effect.configuration).replaceStyle,
                             speed: Mirror(reflecting: options).descendant("speed") as? Double ?? 1)
    }

    public static var symbolEffect: ContentTransition { symbolEffect(.automatic) }
}

/// A symbol comes and goes with its effect: appearing and disappearing, as a transition's
/// phases are.
@available(macOS 14.0, *)
@frozen
@MainActor
@preconcurrency
public struct SymbolEffectTransition: Transition {
    @usableFromInline @MainActor @preconcurrency var config: SymbolEffectConfiguration
    @usableFromInline @MainActor @preconcurrency var options: SymbolEffectOptions

    @MainActor
    @preconcurrency
    public init<T>(effect: T, options: SymbolEffectOptions) where T: SymbolEffect, T: TransitionSymbolEffect {
        config = effect.configuration
        self.options = options
    }

    @MainActor
    @preconcurrency
    public func body(content: Content, phase: TransitionPhase) -> some View {
        let reader = EffectReader(config)
        // an appearance grows from small (large, for one that goes down); a disappearance shrinks
        let away = switch reader.name {
        case "appear": reader.flag("isUp") == false ? 1.25 : 0.75
        case "disappear": reader.flag("isUp") == true ? 1.25 : 0.75
        default: 0.75
        }
        return content.scaleEffect(phase.isIdentity ? 1 : away).opacity(phase.isIdentity ? 1 : 0)
    }

    @MainActor @preconcurrency public static let properties = TransitionProperties(hasMotion: true)

    @MainActor
    @preconcurrency
    public func _makeContentTransition(transition: inout _Transition_ContentTransition) {
        if case .hasContentTransition = transition.operation { transition.result = .bool(false) }
    }
}

@available(*, unavailable) extension SymbolEffectTransition: Sendable {}

@available(macOS 14.0, *)
extension Transition where Self == SymbolEffectTransition {
    @MainActor
    @preconcurrency
    public static func symbolEffect<T>(_ effect: T, options: SymbolEffectOptions = .default) -> SymbolEffectTransition
        where T: SymbolEffect, T: TransitionSymbolEffect {
        SymbolEffectTransition(effect: effect, options: options)
    }

    @MainActor @preconcurrency public static var symbolEffect: SymbolEffectTransition { symbolEffect(.automatic) }
}
