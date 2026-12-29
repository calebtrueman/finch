/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Metric events as asynchronous sequences, over the framework's event streams (AVMetrics.m). */
import CoreMedia

/// Gathers what is published from now on, in the order it comes. The iterator it feeds keeps it.
private final class Gatherer: NSObject, __AVMetricEventStreamSubscriber, @unchecked Sendable {
    typealias Told = (AVMetricEvent, any AVMetricEventStreamPublisher)
    let told: AsyncStream<Told>
    private let continuation: AsyncStream<Told>.Continuation
    private let stream = __AVMetricEventStream()
    private let queue = DispatchQueue(label: "AVMetrics")

    init(_ sources: [(publisher: any AVMetricEventStreamPublisher, type: AVMetricEvent.Type)]) {
        (told, continuation) = AsyncStream.makeStream(of: Told.self)
        super.init()
        /* (one stream, as on macOS: each publisher tells of every class that any of them was asked for) */
        _ = stream.setSubscriber(self, queue: queue)
        for source in sources {
            if source.type == AVMetricEvent.self { stream.subscribeToAllMetricEvents() } else { stream.subscribe(toMetricEvent: source.type) }
        }
        for source in sources { _ = stream.add(source.publisher) }
    }
    func publisher(_ publisher: any AVMetricEventStreamPublisher, didReceive event: AVMetricEvent) {
        nonisolated(unsafe) let found = (event, publisher)
        continuation.yield(found)
    }
    deinit { continuation.finish() }
}

public extension AVMetricEventStreamPublisher {
    func metrics<MetricEvent: AVMetricEvent>(forType metricType: MetricEvent.Type) -> AVMetrics<MetricEvent> { AVMetrics(publisher: self) }
    func allMetrics() -> AVMetrics<AVMetricEvent> { AVMetrics(publisher: self) }
}

public struct AVMetrics<MetricEvent: AVMetricEvent>: AsyncSequence, @unchecked Sendable {
    public typealias Element = MetricEvent
    public typealias Failure = any Error
    fileprivate let publisher: any AVMetricEventStreamPublisher

    public struct AsyncIterator: AsyncIteratorProtocol {
        public typealias Element = MetricEvent
        public typealias Failure = any Error
        private let gatherer: Gatherer
        private var told: AsyncStream<Gatherer.Told>.Iterator

        fileprivate init(_ publisher: any AVMetricEventStreamPublisher) {
            gatherer = Gatherer([(publisher, MetricEvent.self)])
            told = gatherer.told.makeAsyncIterator()
        }
        public mutating func next() async throws -> MetricEvent? {
            while let (event, _) = await told.next() {
                if let event = event as? MetricEvent { return event }
            }
            return nil
        }
    }
    public func makeAsyncIterator() -> AsyncIterator { AsyncIterator(publisher) }

    public func chronologicalMerge<OtherSecondMetric: AVMetricEvent, each MetricEventPack: AVMetricEvent>(
        with secondMetric: AVMetrics<OtherSecondMetric>, _ metrics: repeat AVMetrics<each MetricEventPack>
    ) -> AVMergedMetrics<MetricEvent, OtherSecondMetric, repeat each MetricEventPack> {
        var sources: [(any AVMetricEventStreamPublisher, AVMetricEvent.Type)] = [(publisher, MetricEvent.self), (secondMetric.publisher, OtherSecondMetric.self)]
        func add<E>(_ metric: AVMetrics<E>) { sources.append((metric.publisher, E.self)) }
        repeat add(each metrics)
        return AVMergedMetrics(sources: sources)
    }
}

public struct AVMergedMetrics<MetricEvent1: AVMetricEvent, MetricEvent2: AVMetricEvent, each MetricEventPack: AVMetricEvent>: AsyncSequence {
    public typealias Element = (AVMetricEvent, any AVMetricEventStreamPublisher)
    public typealias Failure = any Error
    fileprivate let sources: [(any AVMetricEventStreamPublisher, AVMetricEvent.Type)]

    public struct AsyncIterator: AsyncIteratorProtocol {
        public typealias Element = (AVMetricEvent, any AVMetricEventStreamPublisher)
        public typealias Failure = any Error
        private let gatherer: Gatherer
        private var told: AsyncStream<Gatherer.Told>.Iterator

        fileprivate init(_ sources: [(any AVMetricEventStreamPublisher, AVMetricEvent.Type)]) {
            gatherer = Gatherer(sources)
            told = gatherer.told.makeAsyncIterator()
        }
        public mutating func next() async throws -> (AVMetricEvent, any AVMetricEventStreamPublisher)? {
            await told.next()
        }
    }
    public func makeAsyncIterator() -> AsyncIterator { AsyncIterator(sources) }
}

public extension AVMetricPlayerItemLikelyToKeepUpEvent {
    @nonobjc var loadedTimeRanges: [CMTimeRange] { __loadedTimeRanges.map(\.timeRangeValue) }
}
public extension AVMetricPlayerItemVariantSwitchEvent {
    @nonobjc var loadedTimeRanges: [CMTimeRange] { __loadedTimeRanges.map(\.timeRangeValue) }
}
public extension AVMetricPlayerItemVariantSwitchStartEvent {
    @nonobjc var loadedTimeRanges: [CMTimeRange] { __loadedTimeRanges.map(\.timeRangeValue) }
}
