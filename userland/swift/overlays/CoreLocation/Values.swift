// SPDX-License-Identifier: MIT OR Apache-2.0
// CoreLocation's Swift half: coordinates in NSValues, and what errors and beacon constraints
// say with Swift's types.
@_exported import CoreLocation
import Foundation

@available(macOS 10.15, *)
extension CLBeaconIdentityConstraint {
    public var major: UInt16? { __major?.uint16Value }
    public var minor: UInt16? { __minor?.uint16Value }
}

extension CLError {
    /// With regionMonitoringResponseDelayed, a region that can be monitored more effectively.
    public var alternateRegion: CLRegion? { userInfo[kCLErrorUserInfoAlternateRegionKey] as? CLRegion }
}

extension CLLocationCoordinate2D: _ObjectiveCBridgeable {
    /// MapKit's type for its coordinate values, which is the structure's own.
    private static let objCType = "{CLLocationCoordinate2D=dd}"

    public func _bridgeToObjectiveC() -> NSValue {
        var coordinate = self
        return NSValue(bytes: &coordinate, objCType: Self.objCType)
    }

    public static func _forceBridgeFromObjectiveC(_ source: NSValue, result: inout CLLocationCoordinate2D?) {
        precondition(_conditionallyBridgeFromObjectiveC(source, result: &result), "NSValue does not hold a CLLocationCoordinate2D")
    }

    public static func _conditionallyBridgeFromObjectiveC(_ source: NSValue, result: inout CLLocationCoordinate2D?) -> Bool {
        guard strcmp(source.objCType, objCType) == 0 else {
            result = nil
            return false
        }
        var coordinate = CLLocationCoordinate2D()
        source.getValue(&coordinate, size: MemoryLayout<CLLocationCoordinate2D>.size)
        result = coordinate
        return true
    }

    public static func _unconditionallyBridgeFromObjectiveC(_ source: NSValue?) -> CLLocationCoordinate2D {
        var result: CLLocationCoordinate2D?
        guard let source else { return CLLocationCoordinate2D() }
        _forceBridgeFromObjectiveC(source, result: &result)
        return result!
    }
}
