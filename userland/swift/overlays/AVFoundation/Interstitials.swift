/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Interstitial events and integrated timelines, over AVPlayerInterstitials.m and AVPlayerItemIntegratedTimeline.m. */
import CoreMedia
import Foundation

public extension AVPlayerInterstitialEvent {
    convenience init(primaryItem: AVPlayerItem, identifier: String?, time: CMTime, templateItems: [AVPlayerItem], restrictions: Restrictions = [],
                     resumptionOffset: CMTime = .indefinite, playoutLimit: CMTime = .invalid, userDefinedAttributes: [String: Any] = [:]) {
        self.init(primaryItem: primaryItem, time: time)
        set(identifier, templateItems, restrictions, resumptionOffset, playoutLimit, userDefinedAttributes)
    }
    convenience init(primaryItem: AVPlayerItem, identifier: String?, date: Date, templateItems: [AVPlayerItem], restrictions: Restrictions = [],
                     resumptionOffset: CMTime = .indefinite, playoutLimit: CMTime = .invalid, userDefinedAttributes: [String: Any] = [:]) {
        self.init(primaryItem: primaryItem, date: date)
        set(identifier, templateItems, restrictions, resumptionOffset, playoutLimit, userDefinedAttributes)
    }
    private func set(_ identifier: String?, _ items: [AVPlayerItem], _ restrictions: Restrictions, _ offset: CMTime, _ limit: CMTime, _ attributes: [String: Any]) {
        if let identifier { self.identifier = identifier }
        templateItems = items
        self.restrictions = restrictions
        resumptionOffset = offset
        playoutLimit = limit
        userDefinedAttributes = attributes
    }
}

@available(macOS 26.4, *)
public extension AVPlayerInterstitialEventMonitor {
    struct ScheduleRequestCompleted: NotificationCenter.AsyncMessage {
        public typealias Subject = AVPlayerInterstitialEventMonitor
        public static var name: Notification.Name { .AVPlayerInterstitialEventMonitorScheduleRequestCompleted }
        public let scheduleIdentifier: String
        public let result: Result<Data, any Error>

        public static func makeMessage(_ notification: Notification) -> ScheduleRequestCompleted? {
            guard let info = notification.userInfo, let identifier = info[AVPlayerInterstitialEventMonitorScheduleRequestIdentifierKey] as? String else { return nil }
            if let error = info[AVPlayerInterstitialEventMonitorScheduleRequestErrorKey] as? any Error { return .init(scheduleIdentifier: identifier, result: .failure(error)) }
            guard let data = info[AVPlayerInterstitialEventMonitorScheduleRequestResponseKey] as? Data else { return nil }
            return .init(scheduleIdentifier: identifier, result: .success(data))
        }
        public static func makeNotification(_ message: ScheduleRequestCompleted) -> Notification {
            var info: [AnyHashable: Any] = [AVPlayerInterstitialEventMonitorScheduleRequestIdentifierKey: message.scheduleIdentifier]
            switch message.result {
            case .success(let data): info[AVPlayerInterstitialEventMonitorScheduleRequestResponseKey] = data
            case .failure(let error): info[AVPlayerInterstitialEventMonitorScheduleRequestErrorKey] = error
            }
            return Notification(name: name, object: nil, userInfo: info)
        }
    }
}

public extension AVPlayerItemSegment {
    @nonobjc var loadedTimeRanges: [CMTimeRange] { __loadedTimeRanges.map(\.timeRangeValue) }
}

public extension AVPlayerItemIntegratedTimelineSnapshot {
    func segmentAndOffsetIntoSegment(forTimelineTime: CMTime) -> (AVPlayerItemSegment, CMTime) {
        guard let segment = segments.first(where: { $0.timeMapping.target.containsTime(forTimelineTime) }) else {
            preconditionFailure("the time is outside of the timeline")
        }
        return (segment, forTimelineTime - segment.timeMapping.target.start)
    }
}

/// An observer of a timeline and what it told, for as long as somebody iterates.
private final class Observation: @unchecked Sendable {
    let times: AsyncStream<CMTime>
    private let timeline: AVPlayerItemIntegratedTimeline
    private var observer: (any AVPlayerItemIntegratedTimelineObserver)?

    init(_ timeline: AVPlayerItemIntegratedTimeline, _ observe: (AsyncStream<CMTime>.Continuation) -> any AVPlayerItemIntegratedTimelineObserver) {
        self.timeline = timeline
        let (times, continuation) = AsyncStream.makeStream(of: CMTime.self)
        self.times = times
        observer = observe(continuation)
    }
    deinit { if let observer { timeline.__removeTime(observer) } }
}

public extension AVPlayerItemIntegratedTimeline {
    struct PeriodicTimes: AsyncSequence, Sendable {
        public typealias Element = CMTime
        public typealias Failure = Never
        public typealias AsyncIterator = Iterator
        fileprivate nonisolated(unsafe) let timeline: AVPlayerItemIntegratedTimeline
        fileprivate let interval: CMTime

        public struct Iterator: AsyncIteratorProtocol {
            public typealias Element = CMTime
            public typealias Failure = Never
            private let observation: Observation
            private var times: AsyncStream<CMTime>.Iterator
            fileprivate init(_ observation: Observation) {
                self.observation = observation
                times = observation.times.makeAsyncIterator()
            }
            public mutating func next() async -> Element? { await times.next() }
        }
        public func makeAsyncIterator() -> Iterator {
            Iterator(Observation(timeline) { told in timeline.__addPeriodicTimeObserver(forInterval: interval, queue: nil) { told.yield($0) } })
        }
    }

    struct BoundaryTimes: AsyncSequence, Sendable {
        public typealias Element = CMTime
        public typealias Failure = Never
        public typealias AsyncIterator = Iterator
        fileprivate nonisolated(unsafe) let timeline: AVPlayerItemIntegratedTimeline
        fileprivate nonisolated(unsafe) let segment: AVPlayerItemSegment
        fileprivate let offsets: [CMTime]

        public struct Iterator: AsyncIteratorProtocol {
            public typealias Element = CMTime
            public typealias Failure = Never
            private let observation: Observation
            private var times: AsyncStream<CMTime>.Iterator
            fileprivate init(_ observation: Observation) {
                self.observation = observation
                times = observation.times.makeAsyncIterator()
            }
            public mutating func next() async -> Element? { await times.next() }
        }
        public func makeAsyncIterator() -> Iterator {
            Iterator(Observation(timeline) { told in
                nonisolated(unsafe) weak let timeline = timeline
                return self.timeline.__addBoundaryTimeObserver(for: segment, offsetsIntoSegment: offsets.map { NSValue(time: $0) }, queue: nil) { there in
                    if there, let now = timeline?.currentTime { told.yield(now) } else { told.finish() } /* (the segment is gone) */
                }
            })
        }
    }

    func periodicTimes(forInterval interval: CMTime) -> PeriodicTimes { PeriodicTimes(timeline: self, interval: interval) }
    func boundaryTimes(for segment: AVPlayerItemSegment, offsetsIntoSegment: [CMTime]) -> BoundaryTimes {
        BoundaryTimes(timeline: self, segment: segment, offsets: offsetsIntoSegment)
    }
}
