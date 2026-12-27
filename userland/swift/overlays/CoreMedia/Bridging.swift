// SPDX-License-Identifier: MIT OR Apache-2.0
// What the rest of CoreMedia's overlay is built on: initializers for Core Foundation
// classes, constants that bridge to CFString or NSNumber, and OSStatus as errors.
@_exported import CoreMedia
import Foundation

/// Throws a status that isn't noErr.
func check(_ status: OSStatus) throws {
    if status != noErr { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
}

/// The object a CoreMedia call creates.
func make<T>(_ body: (inout T?) -> OSStatus) throws -> T {
    var made: T?
    try check(body(&made))
    guard let made else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(kCMFormatDescriptionError_AllocationFailed)) }
    return made
}

/// Core Foundation's classes can't be given initializers in Swift directly; a protocol
/// they conform to can, by replacing self with an object made in C.
public protocol _CMInitTrampoline<T> {
    associatedtype T: AnyObject
    init(referencing: T)
}

extension _CMInitTrampoline {
    init(referencing object: T) { self = object as! Self }
}

public protocol _CMObjectiveCBridgeableWithRawValue: Hashable, RawRepresentable, _ObjectiveCBridgeable {}

extension _CMObjectiveCBridgeableWithRawValue where RawValue: Hashable {
    public func hash(into hasher: inout Hasher) { hasher.combine(rawValue) }
}

extension _CMObjectiveCBridgeableWithRawValue where RawValue == CFString, _ObjectiveCType == CFString {
    public func _bridgeToObjectiveC() -> CFString { rawValue }

    public static func _forceBridgeFromObjectiveC(_ source: CFString, result: inout Self?) { result = Self(rawValue: source) }

    public static func _conditionallyBridgeFromObjectiveC(_ source: CFString, result: inout Self?) -> Bool {
        result = Self(rawValue: source)
        return result != nil
    }

    public static func _unconditionallyBridgeFromObjectiveC(_ source: CFString?) -> Self { Self(rawValue: source!)! }
}

extension _CMObjectiveCBridgeableWithRawValue where RawValue: _ObjectiveCBridgeable, _ObjectiveCType == RawValue._ObjectiveCType {
    public func _bridgeToObjectiveC() -> _ObjectiveCType { rawValue._bridgeToObjectiveC() }

    public static func _forceBridgeFromObjectiveC(_ source: _ObjectiveCType, result: inout Self?) {
        result = Self(rawValue: RawValue._unconditionallyBridgeFromObjectiveC(source))
    }

    public static func _conditionallyBridgeFromObjectiveC(_ source: _ObjectiveCType, result: inout Self?) -> Bool {
        var raw: RawValue?
        guard RawValue._conditionallyBridgeFromObjectiveC(source, result: &raw), let raw else { return false }
        result = Self(rawValue: raw)
        return result != nil
    }

    public static func _unconditionallyBridgeFromObjectiveC(_ source: _ObjectiveCType?) -> Self {
        Self(rawValue: RawValue._unconditionallyBridgeFromObjectiveC(source))!
    }
}
