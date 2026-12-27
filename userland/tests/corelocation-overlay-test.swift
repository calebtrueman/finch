// SPDX-License-Identifier: MIT OR Apache-2.0
// CoreLocation's Swift overlay: conditions, beacon constraints and regions, coordinates in
// NSValues, errors. With the argument "live" (not on a Mac: it would ask its user for their
// location), monitors and live updates too, which on Finch say that Location Services are off.
import CoreLocation
import Foundation

let uuid = UUID(uuidString: "00112233-4455-6677-8899-AABBCCDDEEFF")!

/// MapKit's method, which Apple's bridge of coordinates needs to be there.
extension NSValue {
    @objc(valueWithMKCoordinate:) class func finchValue(_ coordinate: CLLocationCoordinate2D) -> NSValue {
        var coordinate = coordinate
        return NSValue(bytes: &coordinate, objCType: "{CLLocationCoordinate2D=dd}")
    }
}

func json(_ value: some Encodable) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "none"
}

func decoded<T: Decodable>(_ type: T.Type, _ text: String) -> String {
    do { return "\(try JSONDecoder().decode(type, from: Data(text.utf8)))" } catch { return "threw" }
}

func archived<T: NSObject & NSSecureCoding>(_ value: T) -> String {
    guard let data = try? NSKeyedArchiver.archivedData(withRootObject: value, requiringSecureCoding: true),
        let back = try? NSKeyedUnarchiver.unarchivedObject(ofClass: T.self, from: data)
    else { return "not archived" }
    return "\(back) \(back == value)"
}

func values() {
    let circle = CLMonitor.CircularGeographicCondition(center: CLLocationCoordinate2D(latitude: 1.5, longitude: -200), radius: -3)
    print(circle, json(circle), decoded(CLMonitor.CircularGeographicCondition.self, json(circle)))
    for beacon in [CLMonitor.BeaconIdentityCondition(uuid: uuid), .init(uuid: uuid, major: 5), .init(uuid: uuid, major: 5, minor: 6)] {
        print(beacon, json(beacon))
    }
    print(decoded(CLMonitor.BeaconIdentityCondition.self, json(CLMonitor.BeaconIdentityCondition(uuid: uuid, major: 7, minor: 8))))
    print(decoded(CLMonitor.BeaconIdentityCondition.self, "{}"), decoded(CLMonitor.CircularGeographicCondition.self, "{\"latitude\":1}"))
    for constraint in [CLBeaconIdentityConstraint(uuid: uuid), .init(uuid: uuid, major: 5), .init(uuid: uuid, major: 5, minor: 6)] {
        print(constraint, constraint.uuid, constraint.major as Any, constraint.minor as Any, archived(constraint))
    }
    print(
        "equal", CLBeaconIdentityConstraint(uuid: uuid, major: 5) == CLBeaconIdentityConstraint(uuid: uuid, major: 5),
        CLBeaconIdentityConstraint(uuid: uuid, major: 5) == CLBeaconIdentityConstraint(uuid: uuid))
    let region = CLBeaconRegion(uuid: uuid, major: 5, minor: 6, identifier: "region")
    print(
        region, region.beaconIdentityConstraint, region.uuid, region.major as Any, region.minor as Any, region.notifyEntryStateOnDisplay,
        region.notifyOnEntry)
    let circular = CLCircularRegion(center: CLLocationCoordinate2D(latitude: 1, longitude: 2), radius: 4, identifier: "x")
    print(
        "alternate", CLError(.denied).alternateRegion as Any,
        CLError(.regionMonitoringResponseDelayed, userInfo: [kCLErrorUserInfoAlternateRegionKey: circular]).alternateRegion?.identifier as Any)
    print(
        "configurations", CLLocationUpdate.LiveConfiguration.airborne, CLLocationUpdate.LiveConfiguration.default == .fitness,
        CLMonitor.Event.State.unmonitored.rawValue)
    let value = CLLocationCoordinate2D(latitude: 1, longitude: 2) as NSValue
    print(
        "value", String(cString: value.objCType), value as! CLLocationCoordinate2D, NSNumber(value: 1) as NSValue as? CLLocationCoordinate2D as Any)
}

func live() async throws {
    let coordinate = CLLocationCoordinate2D(latitude: 1, longitude: 2) as NSValue
    print("value", coordinate as! CLLocationCoordinate2D)
    for try await update in CLLocationUpdate.liveUpdates(.fitness) {
        print("update", update.location as Any, update.authorizationDenied, update.authorizationDeniedGlobally, update.stationary)
        break
    }
    let waiting = Task {
        var updates = 0
        for try await _ in CLLocationUpdate.liveUpdates() { updates += 1 }
        return updates
    }
    try await Task.sleep(for: .milliseconds(200))
    waiting.cancel()
    print("cancelled after", try await waiting.value)
    let monitor = await CLMonitor("test")
    await monitor.add(
        CLMonitor.CircularGeographicCondition(center: CLLocationCoordinate2D(latitude: 1, longitude: 2), radius: 3), identifier: "circle")
    await monitor.add(CLMonitor.BeaconIdentityCondition(uuid: uuid, major: 4), identifier: "beacon", assuming: .unsatisfied)
    print("identifiers", await monitor.identifiers.sorted())
    var seen = 0
    for try await event in await monitor.events {
        print("event", event.identifier, event.state.rawValue, event.refinement as Any, event.authorizationDenied, event.conditionUnsupported)
        seen += 1
        if seen == 2 { break }
    }
    let record = await monitor.record(for: "beacon")
    print("record", record?.condition as Any, record?.lastEvent.state.rawValue as Any)
    await monitor.remove("beacon")
    print("removed", await monitor.identifiers, await monitor.record(for: "beacon") == nil)
}

func image() -> String {
    var image = Dl_info()
    dladdr(unsafeBitCast(CLMonitor.Event.self as Any.Type, to: UnsafeRawPointer.self), &image)
    return String(cString: image.dli_fname)
}

@main struct CoreLocationOverlayTest {
    static func main() async throws {
        print("image", image())
        values()
        if CommandLine.arguments.contains("live") { try await live() }
    }
}
