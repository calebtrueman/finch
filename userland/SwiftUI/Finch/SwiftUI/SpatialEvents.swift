// SPDX-License-Identifier: MIT OR Apache-2.0
//
// SpatialEventGesture: a pointer's events as they come, from the press to the release. (The
// parts of an event that are Spatial's types, a ray and a pose in space, aren't here.)

import AppKit
public import Foundation
import OpenAttributeGraphShims
@_spi(ForOpenSwiftUIOnly)
public import SwiftUICore

@available(macOS 15.0, *)
public struct SpatialEventCollection: Collection {
    public struct Event: Identifiable, Hashable {
        public struct ID: Hashable {
            var number: Int
        }

        public enum Kind: Hashable {
            case touch
            @available(macOS 26.0, *)
            case indirectPinch
            case pointer
        }

        public enum Phase: Hashable {
            case active, ended, cancelled
        }

        public struct InputDevicePose: Hashable {
            public var altitude: Angle
            public var azimuth: Angle
        }

        public var id: ID
        public var timestamp: TimeInterval
        public var kind: Kind
        public var location: CGPoint
        public var phase: Phase
        public var modifierKeys: EventModifiers
        private var pose: InputDevicePose?

        @available(macOS 26.0, *)
        public var inputDevicePose: InputDevicePose? {
            get { pose }
            set { pose = newValue }
        }

        @available(macOS 26.0, *)
        public var chirality: Chirality? {
            get { hand }
            set { hand = newValue }
        }

        private var hand: Chirality?

        init(id: Int, timestamp: TimeInterval, location: CGPoint, phase: Phase, modifierKeys: EventModifiers) {
            (self.id, self.timestamp, kind, self.location) = (ID(number: id), timestamp, .pointer, location)
            (self.phase, self.modifierKeys) = (phase, modifierKeys)
        }

        public static func == (a: Event, b: Event) -> Bool {
            a.id == b.id && a.timestamp == b.timestamp && a.kind == b.kind && a.location == b.location && a.phase == b.phase &&
                a.modifierKeys == b.modifierKeys && a.pose == b.pose && a.hand == b.hand
        }

        public func hash(into hasher: inout Hasher) {
            hasher.combine(id)
            hasher.combine(timestamp)
            hasher.combine(kind)
            hasher.combine(location.x)
            hasher.combine(location.y)
            hasher.combine(phase)
            hasher.combine(modifierKeys.rawValue)
        }
    }

    var events: [Event]

    public subscript(index: Event.ID) -> Event? { events.first { $0.id == index } }

    public struct Iterator: IteratorProtocol {
        var base: IndexingIterator<[Event]>
        public mutating func next() -> Event? { base.next() }
    }

    public func makeIterator() -> Iterator { Iterator(base: events.makeIterator()) }

    public struct Index: Comparable {
        var base: Int
        public static func < (lhs: Index, rhs: Index) -> Bool { lhs.base < rhs.base }
    }

    public var startIndex: Index { Index(base: events.startIndex) }
    public var endIndex: Index { Index(base: events.endIndex) }
    public subscript(position: Index) -> Event { events[position.base] }
    public func index(after i: Index) -> Index { Index(base: i.base + 1) }
}

@available(macOS 15.0, *) extension SpatialEventCollection: Sendable {}
@available(macOS 15.0, *) extension SpatialEventCollection.Event: Sendable {}
@available(macOS 15.0, *) extension SpatialEventCollection.Iterator: Sendable {}

@available(macOS 15.0, *)
public struct SpatialEventGesture: PrimitiveGesture, Gesture {
    public typealias Value = SpatialEventCollection
    public typealias Body = Never
    public let coordinateSpace: CoordinateSpace

    public init(coordinateSpace: any CoordinateSpaceProtocol = .local) { self.coordinateSpace = coordinateSpace.coordinateSpace }

    /// A drag from its first point is every event of a press.
    nonisolated public static func _makeGesture(gesture: _GraphValue<SpatialEventGesture>, inputs: _GestureInputs) -> _GestureOutputs<Value> {
        let drag = Attribute(Drag(gesture: gesture.value))
        let outputs = DragGesture.makeDebuggableGesture(gesture: _GraphValue(drag), inputs: inputs)
        return outputs.withPhase(Attribute(Phase(phase: outputs.phase, press: 0)))
    }

    private struct Drag: Rule {
        @Attribute var gesture: SpatialEventGesture
        var value: DragGesture { DragGesture(minimumDistance: 0, coordinateSpace: gesture.coordinateSpace) }
    }

    private struct Phase: StatefulRule {
        typealias Value = GesturePhase<SpatialEventCollection>
        @Attribute var phase: GesturePhase<DragGesture.Value>
        /// Which press it is: its events have its number.
        var press: Int
        var isPressed = false

        init(phase: Attribute<GesturePhase<DragGesture.Value>>, press: Int) { (_phase, self.press) = (phase, press) }

        private func events(_ drag: DragGesture.Value, _ phase: SpatialEventCollection.Event.Phase) -> SpatialEventCollection {
            var keys: EventModifiers = []
            let flags = NSEvent.modifierFlags
            for (flag, key) in [(NSEvent.ModifierFlags.shift, EventModifiers.shift), (.control, .control), (.option, .option),
                                (.command, .command), (.capsLock, .capsLock)] where flags.contains(flag) { keys.insert(key) }
            return SpatialEventCollection(events: [.init(id: press, timestamp: drag.time.timeIntervalSinceReferenceDate,
                                                         location: drag.location, phase: phase, modifierKeys: keys)])
        }

        mutating func updateValue() {
            let phase = phase
            if case .active = phase, !isPressed {
                isPressed = true
                press += 1
            }
            switch phase {
            case let .possible(drag): value = .possible(drag.map { events($0, .active) })
            case let .active(drag): value = .active(events(drag, .active))
            case let .ended(drag): value = .ended(events(drag, .ended))
            case .failed: value = .failed
            }
            if case .active = phase { return }
            isPressed = false
        }
    }
}

@available(*, unavailable) extension SpatialEventGesture: Sendable {}
@available(macOS 15.0, *) extension SpatialEventGesture: PrimitiveDebuggableGesture {}

@available(macOS 15.0, *)
extension SpatialEventCollection: Equatable {
    public static func == (lhs: SpatialEventCollection, rhs: SpatialEventCollection) -> Bool { lhs.elementsEqual(rhs) }
}
