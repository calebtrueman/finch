// SPDX-License-Identifier: MIT OR Apache-2.0
// Live location updates as an asynchronous sequence, over CLLocationUpdater.
@_exported import CoreLocation
import Foundation

@available(macOS 14.0, *)
public struct CLLocationUpdate: Sendable {
    nonisolated(unsafe) fileprivate let update: __CLUpdate

    public var location: CLLocation? { update.location }
    @available(*, deprecated, renamed: "stationary")
    public var isStationary: Bool { update.isStationary }
    @available(macOS 15.0, *) public var stationary: Bool { update.stationary }
    @available(macOS 15.0, *) public var authorizationDenied: Bool { update.authorizationDenied }
    @available(macOS 15.0, *) public var authorizationDeniedGlobally: Bool { update.authorizationDeniedGlobally }
    @available(macOS 15.0, *) public var authorizationRestricted: Bool { update.authorizationRestricted }
    @available(macOS 15.0, *) public var insufficientlyInUse: Bool { update.insufficientlyInUse }
    @available(macOS 15.0, *) public var locationUnavailable: Bool { update.locationUnavailable }
    @available(macOS 15.0, *) public var accuracyLimited: Bool { update.accuracyLimited }
    @available(macOS 15.0, *) public var serviceSessionRequired: Bool { update.serviceSessionRequired }
    @available(macOS 15.0, *) public var authorizationRequestInProgress: Bool { update.authorizationRequestInProgress }

    public enum LiveConfiguration {
        case `default`
        case automotiveNavigation
        case otherNavigation
        case fitness
        case airborne

        fileprivate var configuration: __CLLiveUpdateConfiguration {
            switch self {
            case .default: .default
            case .automotiveNavigation: .automotiveNavigation
            case .otherNavigation: .otherNavigation
            case .fitness: .fitness
            case .airborne: .airborne
            }
        }
    }

    public static func liveUpdates(_ configuration: LiveConfiguration = .default) -> Updates { Updates(configuration: configuration) }

    /// Each iteration has an updater of its own, until it ends or its task is cancelled.
    public struct Updates: AsyncSequence, Sendable {
        public typealias Element = CLLocationUpdate
        fileprivate let configuration: LiveConfiguration

        public struct Iterator: AsyncIteratorProtocol {
            public typealias Element = Updates.Element
            fileprivate var updates: AsyncThrowingStream<CLLocationUpdate, any Error>.Iterator

            public mutating func next() async throws -> Element? { try await updates.next() }
        }

        public func makeAsyncIterator() -> Iterator {
            Iterator(
                updates: AsyncThrowingStream(CLLocationUpdate.self) { continuation in
                    let queue = DispatchQueue(label: "org.finch.CoreLocation.updates")
                    let updater = __CLLocationUpdater.__live(with: configuration.configuration, queue: queue) { update in
                        if let update { continuation.yield(CLLocationUpdate(update: update)) }
                    }
                    guard let updater else { return continuation.finish(throwing: CLError(.denied)) }
                    nonisolated(unsafe) let running = updater
                    continuation.onTermination = { _ in running.invalidate() }
                    running.resume()
                }.makeAsyncIterator())
        }
    }
}

@available(*, unavailable)
extension CLLocationUpdate.Updates.Iterator: Sendable {}
