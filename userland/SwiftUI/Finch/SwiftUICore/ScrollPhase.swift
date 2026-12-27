// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Small public enumerations and values of SwiftUICore's, to Apple's interface.

public import Foundation

/// What a scroll view's scrolling comes from at the moment.
@available(OpenSwiftUI_v6_0, *)
@frozen
public enum ScrollPhase: Equatable {
    case idle
    case tracking
    case interacting
    case decelerating
    case animating

    public var isScrolling: Bool { self != .idle }
}

@available(OpenSwiftUI_v6_0, *)
extension ScrollPhase: Sendable, Hashable {}

@available(OpenSwiftUI_v6_0, *)
extension ScrollPhase: CustomDebugStringConvertible {
    public var debugDescription: String {
        switch self {
        case .idle: "idle"
        case .tracking: "tracking"
        case .interacting: "interacting"
        case .decelerating: "decelerating"
        case .animating: "animating"
        }
    }
}

/// Where the wearer's recentring of a headset's view is.
@available(OpenSwiftUI_v7_0, *)
public enum WorldRecenterPhase: Sendable {
    case began
    case ended
}

/// A left or right hand.
@available(OpenSwiftUI_v6_0, *)
@frozen
public enum Chirality: Hashable, Sendable {
    case left
    case right
}

/// How wide buttons are: their label's width, or all they are offered.
@available(OpenSwiftUI_v7_0, *)
public struct ButtonSizing: Hashable, Sendable {
    enum Value: Hashable { case automatic, flexible, fitted }
    var value: Value

    public static var automatic: ButtonSizing { ButtonSizing(value: .automatic) }
    public static var flexible: ButtonSizing { ButtonSizing(value: .flexible) }
    public static var fitted: ButtonSizing { ButtonSizing(value: .fitted) }

    package var isFlexible: Bool { value == .flexible }
}

private struct ButtonSizingKey: EnvironmentKey {
    static var defaultValue: ButtonSizing { .automatic }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension EnvironmentValues {
    public internal(set) var buttonSizing: ButtonSizing {
        get { self[ButtonSizingKey.self] }
        set { self[ButtonSizingKey.self] = newValue }
    }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension View {
    nonisolated public func buttonSizing(_ sizing: ButtonSizing) -> some View {
        environment(\.buttonSizing, sizing)
    }
}

/// When a material looks active: with its window, or always one way. Finch's materials look
/// the same in both, so the choice is kept in the environment and changes no drawing.
@available(OpenSwiftUI_v6_0, *)
public struct MaterialActiveAppearance: Sendable, Equatable {
    enum Storage { case automatic, active, inactive, matchWindow }
    var storage: Storage

    public static let automatic = MaterialActiveAppearance(storage: .automatic)
    public static let active = MaterialActiveAppearance(storage: .active)
    public static let inactive = MaterialActiveAppearance(storage: .inactive)
    public static let matchWindow = MaterialActiveAppearance(storage: .matchWindow)
}

private struct MaterialActiveAppearanceKey: EnvironmentKey {
    static var defaultValue: MaterialActiveAppearance { .automatic }
}

@available(OpenSwiftUI_v6_0, *)
extension EnvironmentValues {
    public var materialActiveAppearance: MaterialActiveAppearance {
        get { self[MaterialActiveAppearanceKey.self] }
        set { self[MaterialActiveAppearanceKey.self] = newValue }
    }
}

@available(OpenSwiftUI_v6_0, *)
extension Material {
    public func materialActiveAppearance(_ appearance: MaterialActiveAppearance) -> Material { self }
}

@available(OpenSwiftUI_v6_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension ShapeStyle {
    public func materialActiveAppearance(_ appearance: MaterialActiveAppearance) -> some ShapeStyle { self }
}

@available(OpenSwiftUI_v6_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension View {
    nonisolated public func materialActiveAppearance(_ appearance: MaterialActiveAppearance) -> some View {
        environment(\.materialActiveAppearance, appearance)
    }
}

/// Whether symbols are filled flat or with gradients made of their colours.
@available(OpenSwiftUI_v7_0, *)
public struct SymbolColorRenderingMode: Equatable, Sendable {
    enum Storage { case flat, gradient }
    var storage: Storage

    public static let flat = SymbolColorRenderingMode(storage: .flat)
    public static let gradient = SymbolColorRenderingMode(storage: .gradient)
}

private struct SymbolColorRenderingModeKey: EnvironmentKey {
    static var defaultValue: SymbolColorRenderingMode? { nil }
}

private struct SymbolVariableValueModeKey: EnvironmentKey {
    static var defaultValue: SymbolVariableValueMode? { nil }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension EnvironmentValues {
    public var symbolColorRenderingMode: SymbolColorRenderingMode? {
        get { self[SymbolColorRenderingModeKey.self] }
        set { self[SymbolColorRenderingModeKey.self] = newValue }
    }

    public var symbolVariableValueMode: SymbolVariableValueMode? {
        get { self[SymbolVariableValueModeKey.self] }
        set { self[SymbolVariableValueModeKey.self] = newValue }
    }
}

/// Finch's symbols are drawn flat, their variable values as colours.
@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension Image {
    public func symbolColorRenderingMode(_ mode: SymbolColorRenderingMode?) -> Image { self }
    public func symbolVariableValueMode(_ mode: SymbolVariableValueMode?) -> Image { self }
}

private struct AccessibilityShowBordersKey: EnvironmentKey {
    static var defaultValue: Bool { false }
}

private struct AccessibilityReduceHighlightingEffectsKey: EnvironmentKey {
    static var defaultValue: Bool { false }
}

@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension EnvironmentValues {
    /// Whether controls should show borders (System Settings, Accessibility).
    @available(OpenSwiftUI_v7_0, *)
    public internal(set) var accessibilityShowBorders: Bool {
        get { self[AccessibilityShowBordersKey.self] }
        set { self[AccessibilityShowBordersKey.self] = newValue }
    }

    @available(OpenSwiftUI_v7_0, *)
    public internal(set) var accessibilityReduceHighlightingEffects: Bool {
        get { self[AccessibilityReduceHighlightingEffectsKey.self] }
        set { self[AccessibilityReduceHighlightingEffectsKey.self] = newValue }
    }
}

// MARK: - Control sizes

@available(OpenSwiftUI_v1_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension ControlSize: Comparable {
    private var order: Int { ControlSize.allCases.firstIndex(of: self)! }

    public static func < (lhs: ControlSize, rhs: ControlSize) -> Bool { lhs.order < rhs.order }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension View {
    /// The nearest size in `range` to the one around.
    nonisolated public func controlSize<T>(_ range: T) -> some View where T: RangeExpression, T.Bound == ControlSize {
        let sizes = ControlSize.allCases.filter { range.contains($0) }
        return transformEnvironment(\.controlSize) { size in
            guard let first = sizes.first, let last = sizes.last else { return }
            size = min(max(size, first), last)
        }
    }
}

// MARK: - AnimatableValues

/// Any number of values that animate together.
@available(OpenSwiftUI_v7_0, *)
@frozen
public struct AnimatableValues<each Value>: VectorArithmetic where repeat each Value: VectorArithmetic {
    public var value: (repeat each Value)

    @inlinable
    public init(_ value: repeat each Value) {
        self.value = (repeat each value)
    }

    public init(_ _valueType: repeat (each Value).Type) {
        value = (repeat (each _valueType).zero)
    }

    @_transparent
    public static var zero: AnimatableValues<repeat each Value> {
        .init(repeat (each Value).zero)
    }

    @_transparent
    public static func += (lhs: inout AnimatableValues<repeat each Value>, rhs: AnimatableValues<repeat each Value>) {
        lhs = Self(repeat each lhs.value + each rhs.value)
    }

    @_transparent
    public static func -= (lhs: inout AnimatableValues<repeat each Value>, rhs: AnimatableValues<repeat each Value>) {
        lhs = Self(repeat each lhs.value - each rhs.value)
    }

    @_transparent
    public static func + (lhs: AnimatableValues<repeat each Value>,
                          rhs: AnimatableValues<repeat each Value>) -> AnimatableValues<repeat each Value> {
        Self(repeat each lhs.value + each rhs.value)
    }

    @_transparent
    public static func - (lhs: AnimatableValues<repeat each Value>,
                          rhs: AnimatableValues<repeat each Value>) -> AnimatableValues<repeat each Value> {
        Self(repeat each lhs.value - each rhs.value)
    }

    @_transparent
    public mutating func scale(by rhs: Double) {
        value = (repeat _finchScaled(each value, by: rhs))
    }

    @_transparent
    public var magnitudeSquared: Double {
        var sum = 0.0
        for value in repeat each value {
            sum += value.magnitudeSquared
        }
        return sum
    }

    public static func == (lhs: AnimatableValues<repeat each Value>, rhs: AnimatableValues<repeat each Value>) -> Bool {
        for (a, b) in repeat (each lhs.value, each rhs.value) {
            if a != b { return false }
        }
        return true
    }
}

@usableFromInline
func _finchScaled<V: VectorArithmetic>(_ value: V, by factor: Double) -> V {
    var value = value
    value.scale(by: factor)
    return value
}

@available(OpenSwiftUI_v7_0, *)
extension AnimatableValues: Sendable where repeat each Value: Sendable {}

/// What the Animatable macro's generated properties are typed by.
@available(OpenSwiftUI_v7_0, *)
public func _animatableMacroKind() -> AnimatableValues< > { .zero }

// MARK: - Springs of animatable values

@available(OpenSwiftUI_v5_0, *)
extension Spring {
    public func settlingDuration<V>(fromValue: V, toValue: V, initialVelocity: V, epsilon: Double) -> TimeInterval where V: Animatable {
        settlingDuration(target: toValue.animatableData - fromValue.animatableData,
                         initialVelocity: initialVelocity.animatableData, epsilon: epsilon)
    }

    public func value<V>(fromValue: V, toValue: V, initialVelocity: V, time: TimeInterval) -> V where V: Animatable {
        var result = toValue
        result.animatableData = fromValue.animatableData + value(target: toValue.animatableData - fromValue.animatableData,
                                                                 initialVelocity: initialVelocity.animatableData, time: time)
        return result
    }

    public func velocity<V>(fromValue: V, toValue: V, initialVelocity: V, time: TimeInterval) -> V where V: Animatable {
        var result = toValue
        result.animatableData = velocity(target: toValue.animatableData - fromValue.animatableData,
                                         initialVelocity: initialVelocity.animatableData, time: time)
        return result
    }

    public func force<V>(fromValue: V, toValue: V, position: V, velocity: V) -> V where V: Animatable {
        var result = toValue
        result.animatableData = force(target: toValue.animatableData - fromValue.animatableData,
                                      position: position.animatableData, velocity: velocity.animatableData)
        return result
    }
}

// MARK: - Coding

@available(OpenSwiftUI_v1_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension Angle: Codable {
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(radians)
    }

    public init(from decoder: any Decoder) throws {
        self.init(radians: try decoder.singleValueContainer().decode(Double.self))
    }
}

@available(OpenSwiftUI_v1_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension UnitPoint: Codable {
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode(x)
        try container.encode(y)
    }

    public init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        let x = try container.decode(CGFloat.self)
        self.init(x: x, y: try container.decode(CGFloat.self))
    }
}

/// A coding key made of any name.
struct _FinchCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ name: String) { stringValue = name }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

@available(OpenSwiftUI_v1_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension Font.TextStyle: Codable {
    /// As a case is by default: its name, with nothing in it.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: _FinchCodingKey.self)
        _ = container.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: _FinchCodingKey(String(describing: self)))
    }

    public init(from decoder: any Decoder) throws {
        let keys = try decoder.container(keyedBy: _FinchCodingKey.self).allKeys
        guard keys.count == 1, let style = Self.allCases.first(where: { String(describing: $0) == keys[0].stringValue }) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a text style"))
        }
        self = style
    }
}
