import Foundation
// SPDX-License-Identifier: MIT OR Apache-2.0
// Intents' Swift half, as far as macOS has it (the rest is for car, media, ride and workout
// intents, which its headers mark unavailable here): shortcuts as an enumeration, optional
// values in resolution results, and the focus status.
@_exported import Intents

public enum INShortcut: ReferenceConvertible {
    public typealias ReferenceType = INShortcutReference

    case intent(INIntent)
    case userActivity(NSUserActivity)

    /// Nil for an intent that can't be a shortcut, as the reference type decides.
    public init?(intent: INIntent) {
        guard INShortcutReference(intent: intent) != nil else { return nil }
        self = .intent(intent)
    }

    public init(userActivity: NSUserActivity) { self = .userActivity(userActivity) }

    public var intent: INIntent? {
        if case .intent(let intent) = self { intent } else { nil }
    }

    public var userActivity: NSUserActivity? {
        if case .userActivity(let activity) = self { activity } else { nil }
    }

    private var reference: INShortcutReference {
        switch self {
        case .intent(let intent):
            guard let reference = INShortcutReference(intent: intent) else { fatalError("\(intent) can't be a shortcut") }
            return reference
        case .userActivity(let activity): return INShortcutReference(userActivity: activity)
        }
    }

    public var description: String { reference.description }
    public var debugDescription: String { reference.debugDescription }
    public func hash(into hasher: inout Hasher) { hasher.combine(reference) }
    public static func == (a: INShortcut, b: INShortcut) -> Bool { a.reference == b.reference }

    // MARK: Bridging

    public typealias _ObjectiveCType = INShortcutReference

    @_semantics("convertToObjectiveC") public func _bridgeToObjectiveC() -> INShortcutReference { reference }

    public static func _forceBridgeFromObjectiveC(_ source: INShortcutReference, result: inout INShortcut?) {
        if !_conditionallyBridgeFromObjectiveC(source, result: &result) { fatalError("\(source) has neither an intent nor a user activity") }
    }

    public static func _conditionallyBridgeFromObjectiveC(_ source: INShortcutReference, result: inout INShortcut?) -> Bool {
        result = source.intent.map(INShortcut.intent) ?? source.userActivity.map(INShortcut.userActivity)
        return result != nil
    }

    @_effects(readonly) public static func _unconditionallyBridgeFromObjectiveC(_ source: INShortcutReference?) -> INShortcut {
        var result: INShortcut?
        guard let source else { fatalError("no shortcut to bridge") }
        _forceBridgeFromObjectiveC(source, result: &result)
        return result!
    }
}

extension INBooleanResolutionResult {
    @nonobjc public static func confirmationRequired(with valueToConfirm: Bool?) -> Self {
        __confirmationRequiredWithValue(toConfirm: valueToConfirm.map { NSNumber(value: $0) })
    }
}

extension INIntegerResolutionResult {
    @nonobjc public static func confirmationRequired(with valueToConfirm: Int?) -> Self {
        __confirmationRequiredWithValue(toConfirm: valueToConfirm.map { NSNumber(value: $0) })
    }
}

extension INDoubleResolutionResult {
    @nonobjc public static func confirmationRequired(with valueToConfirm: Double?) -> Self {
        __confirmationRequiredWithValue(toConfirm: valueToConfirm.map { NSNumber(value: $0) })
    }
}

extension INFocusStatus {
    @nonobjc public convenience init(isFocused: Bool? = nil) { self.init(__isFocused: isFocused.map { NSNumber(value: $0) }) }
    @nonobjc public final var isFocused: Bool? { __isFocused?.boolValue }
}

// MARK: - Images of an intent's parameters

public protocol _INIntentSetImageKeyPath {}

extension _INIntentSetImageKeyPath {
    @available(macOS, unavailable)
    public func setImage<Value>(_ image: INImage?, forParameterNamed parameterName: KeyPath<Self, Value>) { fatalError("unavailable") }
    @available(macOS, unavailable)
    public func image<Value>(forParameterNamed parameterName: KeyPath<Self, Value>) -> INImage? { fatalError("unavailable") }
}

public protocol INIntentSetImageKeyPath: _INIntentSetImageKeyPath {}

extension INIntent: INIntentSetImageKeyPath {}
