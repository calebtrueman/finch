// SPDX-License-Identifier: MIT OR Apache-2.0
// Monitors of conditions, over the Objective-C ones.
@_exported import CoreLocation
import Foundation

@available(macOS 14.0, *)
public protocol CLCondition: Decodable, Encodable, Sendable {}

/// Conditions as Objective-C has them, and back.
@available(macOS 14.0, *)
private func bridged(_ condition: any CLCondition) -> __CLCondition {
    switch condition {
    case let circle as CLMonitor.CircularGeographicCondition:
        return __CLCircularGeographicCondition(center: circle.center, radius: circle.radius)
    case let beacon as CLMonitor.BeaconIdentityCondition:
        switch (beacon.major, beacon.minor) {
        case (let major?, let minor?): return __CLBeaconIdentityCondition(uuid: beacon.uuid, major: major, minor: minor)
        case (let major?, nil): return __CLBeaconIdentityCondition(uuid: beacon.uuid, major: major)
        default: return __CLBeaconIdentityCondition(uuid: beacon.uuid)
        }
    default: fatalError("CLMonitor can't monitor a \(type(of: condition))")
    }
}

@available(macOS 14.0, *)
private func bridged(_ condition: __CLCondition) -> (any CLCondition)? {
    switch condition {
    case let circle as __CLCircularGeographicCondition: return CLMonitor.CircularGeographicCondition(center: circle.center, radius: circle.radius)
    case let beacon as __CLBeaconIdentityCondition:
        return CLMonitor.BeaconIdentityCondition(
            uuid: beacon.uuid, optionalMajor: beacon.__major?.uint16Value, optionalMinor: beacon.__minor?.uint16Value)
    default: return nil
    }
}

@available(macOS 14.0, *)
public actor CLMonitor {
    private let monitor: __CLMonitor
    public let events: Events

    public var identifiers: [String] { monitor.monitoredIdentifiers }

    public init(_ name: String) async {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: Event.self, throwing: (any Error).self)
        events = Events(stream: stream)
        let queue = DispatchQueue(label: "org.finch.CoreLocation.monitor")
        let configuration = __CLMonitorConfiguration.config(withMonitorName: name, queue: queue) { _, event in continuation.yield(Event(event)) }
        monitor = await withUnsafeContinuation { opened in __CLMonitor.__request(with: configuration) { opened.resume(returning: $0) } }
    }

    public func add(_ Condition: any CLCondition, identifier: String) {
        monitor.addCondition(forMonitoring: bridged(Condition), identifier: identifier)
    }

    public func add(_ condition: any CLCondition, identifier: String, assuming state: Event.State) {
        monitor.addCondition(forMonitoring: bridged(condition), identifier: identifier, assumedState: state)
    }

    public func remove(_ identifier: String) { monitor.removeConditionFromMonitoring(withIdentifier: identifier) }

    public func record(for identifier: String) -> Record? {
        guard let record = monitor.monitoringRecord(forIdentifier: identifier), let condition = bridged(record.condition) else { return nil }
        return Record(lastEvent: Event(record.lastEvent), condition: condition)
    }

    public struct Record: Sendable {
        public let lastEvent: Event
        public let condition: any CLCondition
    }

    public struct Event: Sendable {
        public typealias State = __CLMonitoringState
        nonisolated(unsafe) private let event: __CLMonitoringEvent
        public let refinement: (any CLCondition)?

        fileprivate init(_ event: __CLMonitoringEvent) {
            self.event = event
            refinement = event.refinement.flatMap { bridged($0) }
        }

        public var identifier: String { event.identifier }
        public var state: State { event.state }
        public var date: Date { event.date }
        @available(macOS 15.0, *) public var authorizationDenied: Bool { event.authorizationDenied }
        @available(macOS 15.0, *) public var authorizationDeniedGlobally: Bool { event.authorizationDeniedGlobally }
        @available(macOS 15.0, *) public var authorizationRestricted: Bool { event.authorizationRestricted }
        @available(macOS 15.0, *) public var insufficientlyInUse: Bool { event.insufficientlyInUse }
        @available(macOS 15.0, *) public var accuracyLimited: Bool { event.accuracyLimited }
        @available(macOS 15.0, *) public var conditionUnsupported: Bool { event.conditionUnsupported }
        @available(macOS 15.0, *) public var conditionLimitExceeded: Bool { event.conditionLimitExceeded }
        @available(macOS 15.0, *) public var persistenceUnavailable: Bool { event.persistenceUnavailable }
        @available(macOS 15.0, *) public var serviceSessionRequired: Bool { event.serviceSessionRequired }
        @available(macOS 15.0, *) public var authorizationRequestInProgress: Bool { event.authorizationRequestInProgress }
    }

    /// Every event from the monitor's opening on, for one iteration at a time.
    public struct Events: AsyncSequence, Sendable {
        public typealias Element = Event
        fileprivate let stream: AsyncThrowingStream<Event, any Error>

        public struct Iterator: AsyncIteratorProtocol {
            public typealias Element = Events.Element
            fileprivate var events: AsyncThrowingStream<Event, any Error>.Iterator

            public mutating func next() async throws -> Element? { try await events.next() }
        }

        public func makeAsyncIterator() -> Iterator { Iterator(events: stream.makeAsyncIterator()) }
    }

    public struct CircularGeographicCondition: CLCondition, Sendable {
        public let center: CLLocationCoordinate2D
        public let radius: CLLocationDistance

        private enum CodingKeys: String, CodingKey { case latitude, longitude, radius }

        public init(center: CLLocationCoordinate2D, radius: CLLocationDistance) {
            self.center = center
            self.radius = radius
        }

        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            center = CLLocationCoordinate2D(
                latitude: try values.decode(Double.self, forKey: .latitude), longitude: try values.decode(Double.self, forKey: .longitude))
            radius = try values.decode(Double.self, forKey: .radius)
        }

        public func encode(to encoder: any Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(center.latitude, forKey: .latitude)
            try values.encode(center.longitude, forKey: .longitude)
            try values.encode(radius, forKey: .radius)
        }
    }
}

@available(macOS 14.0, *)
extension CLMonitor {
    /// Any beacon with the UUID, or with the major value too, or with both.
    public struct BeaconIdentityCondition: CLCondition, Sendable {
        public let uuid: UUID
        public let major: UInt16?
        public let minor: UInt16?

        private enum CodingKeys: String, CodingKey { case uuid, major, minor }

        public init(uuid: UUID) { self.init(uuid: uuid, optionalMajor: nil, optionalMinor: nil) }
        public init(uuid: UUID, major: UInt16) { self.init(uuid: uuid, optionalMajor: major, optionalMinor: nil) }
        public init(uuid: UUID, major: UInt16, minor: UInt16) { self.init(uuid: uuid, optionalMajor: major, optionalMinor: minor) }

        fileprivate init(uuid: UUID, optionalMajor: UInt16?, optionalMinor: UInt16?) {
            self.uuid = uuid
            major = optionalMajor
            minor = optionalMinor
        }

        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            uuid = try values.decode(UUID.self, forKey: .uuid)
            major = try values.decodeIfPresent(UInt16.self, forKey: .major)
            minor = try values.decodeIfPresent(UInt16.self, forKey: .minor)
        }

        /// Values that aren't there are written too, as null.
        public func encode(to encoder: any Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(uuid, forKey: .uuid)
            try values.encode(major, forKey: .major)
            try values.encode(minor, forKey: .minor)
        }
    }
}
