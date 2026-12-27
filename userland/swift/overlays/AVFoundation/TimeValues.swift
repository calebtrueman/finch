// SPDX-License-Identifier: MIT OR Apache-2.0
// CMTime, CMTimeRange and CMTimeMapping as NSValues: `value as? CMTime`. Built apart from the
// rest of the overlay (userland/swift/overlays.sh), without importing AVFoundation, whose SDK
// interface has these conformances already.
import Foundation
import CoreMedia

private func bytes<T>(_ source: NSValue, as type: T.Type, named name: String) -> T? {
    var size = 0
    NSGetSizeAndAlignment(source.objCType, &size, nil)
    guard String(cString: source.objCType) == name, size == MemoryLayout<T>.size else { return nil }
    return withUnsafeTemporaryAllocation(of: T.self, capacity: 1) {
        source.getValue($0.baseAddress!, size: size)
        return $0[0]
    }
}

extension CMTime: _ObjectiveCBridgeable {
    public typealias _ObjectiveCType = NSValue
    public func _bridgeToObjectiveC() -> NSValue {
        withUnsafePointer(to: self) { NSValue(bytes: $0, objCType: "{?=qiIq}") }
    }
    public static func _forceBridgeFromObjectiveC(_ source: NSValue, result: inout CMTime?) {
        precondition(_conditionallyBridgeFromObjectiveC(source, result: &result), "NSValue does not contain the right type to bridge to CMTime")
    }
    public static func _conditionallyBridgeFromObjectiveC(_ source: NSValue, result: inout CMTime?) -> Bool {
        result = bytes(source, as: CMTime.self, named: "{?=qiIq}")
        return result != nil
    }
    public static func _unconditionallyBridgeFromObjectiveC(_ source: NSValue?) -> CMTime {
        var result: CMTime?
        if let source { _forceBridgeFromObjectiveC(source, result: &result) }
        return result ?? CMTime()
    }
}

extension CMTimeRange: _ObjectiveCBridgeable {
    public typealias _ObjectiveCType = NSValue
    public func _bridgeToObjectiveC() -> NSValue {
        withUnsafePointer(to: self) { NSValue(bytes: $0, objCType: "{?={?=qiIq}{?=qiIq}}") }
    }
    public static func _forceBridgeFromObjectiveC(_ source: NSValue, result: inout CMTimeRange?) {
        precondition(_conditionallyBridgeFromObjectiveC(source, result: &result), "NSValue does not contain the right type to bridge to CMTimeRange")
    }
    public static func _conditionallyBridgeFromObjectiveC(_ source: NSValue, result: inout CMTimeRange?) -> Bool {
        result = bytes(source, as: CMTimeRange.self, named: "{?={?=qiIq}{?=qiIq}}")
        return result != nil
    }
    public static func _unconditionallyBridgeFromObjectiveC(_ source: NSValue?) -> CMTimeRange {
        var result: CMTimeRange?
        if let source { _forceBridgeFromObjectiveC(source, result: &result) }
        return result ?? CMTimeRange()
    }
}

extension CMTimeMapping: _ObjectiveCBridgeable {
    public typealias _ObjectiveCType = NSValue
    public func _bridgeToObjectiveC() -> NSValue {
        withUnsafePointer(to: self) { NSValue(bytes: $0, objCType: "{?={?={?=qiIq}{?=qiIq}}{?={?=qiIq}{?=qiIq}}}") }
    }
    public static func _forceBridgeFromObjectiveC(_ source: NSValue, result: inout CMTimeMapping?) {
        precondition(_conditionallyBridgeFromObjectiveC(source, result: &result), "NSValue does not contain the right type to bridge to CMTimeMapping")
    }
    public static func _conditionallyBridgeFromObjectiveC(_ source: NSValue, result: inout CMTimeMapping?) -> Bool {
        result = bytes(source, as: CMTimeMapping.self, named: "{?={?={?=qiIq}{?=qiIq}}{?={?=qiIq}{?=qiIq}}}")
        return result != nil
    }
    public static func _unconditionallyBridgeFromObjectiveC(_ source: NSValue?) -> CMTimeMapping {
        var result: CMTimeMapping?
        if let source { _forceBridgeFromObjectiveC(source, result: &result) }
        return result ?? CMTimeMapping()
    }
}
