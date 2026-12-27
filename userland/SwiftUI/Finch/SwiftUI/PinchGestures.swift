// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Two fingers' gestures on a trackpad, to Apple's interface: magnifying and rotating, active
// once they have changed by the minimum, with a value since they began.

public import Foundation
import OpenAttributeGraphShims
@_spi(ForOpenSwiftUIOnly)
public import SwiftUICore

/// How far a value has gone since the gesture began, and how fast it goes.
private struct _FinchPinchState: GestureStateProtocol {
    var start: (location: CGPoint, anchor: UnitPoint)?
    var last: (value: Double, time: Double)?
    var velocity = 0.0
    var isActive = false

    init() {}

    mutating func update(_ value: Double, at time: Double, location: CGPoint, size: CGSize) {
        if start == nil {
            start = (location, size.width > 0 && size.height > 0
                ? UnitPoint(x: location.x / size.width, y: location.y / size.height) : .center)
        }
        if let last, time > last.time { velocity = (value - last.value) / (time - last.time) }
        last = (value, time)
    }

    /// The phase of a gesture whose value has changed, active from the minimum on.
    mutating func phase<Event, Value>(_ phase: GesturePhase<Event>, minimum: Double, change: (Event) -> Double,
                                      value: (Event, inout _FinchPinchState) -> Value) -> GesturePhase<Value> {
        switch phase {
        case let .possible(event):
            guard let event else { return .possible(nil) }
            let result = value(event, &self)
            isActive = isActive || abs(change(event)) >= minimum
            return isActive ? .active(result) : .possible(result)
        case let .active(event):
            let result = value(event, &self)
            isActive = isActive || abs(change(event)) >= minimum
            return isActive ? .active(result) : .possible(result)
        case let .ended(event):
            let result = value(event, &self)
            return isActive ? .ended(result) : .failed
        case .failed:
            return .failed
        }
    }
}

// MARK: - Magnifying

@available(macOS 14.0, *)
public struct MagnifyGesture: Gesture, PrimitiveGesture {
    public struct Value: Equatable, Sendable {
        public var time: Date
        public var magnification: CGFloat
        public var velocity: CGFloat
        public var startAnchor: UnitPoint
        public var startLocation: CGPoint
    }

    public var minimumScaleDelta: CGFloat

    public init(minimumScaleDelta: CGFloat = 0.01) { self.minimumScaleDelta = minimumScaleDelta }

    private struct Child: Rule {
        @Attribute var gesture: MagnifyGesture
        @OptionalAttribute var size: ViewSize?

        var value: some Gesture<MagnifyGesture.Value> {
            let minimum = gesture.minimumScaleDelta, size = size?.value ?? .zero
            return _FinchPinchState.gesture(content: EventListener<MagnifyEvent>().coordinateSpace(.local)) { state, phase in
                state.phase(phase, minimum: minimum) { $0.initialScale + $0.scaleDelta - 1 } value: { event, state in
                    let scale = event.initialScale + event.scaleDelta
                    state.update(scale, at: event.timestamp.seconds, location: event.location, size: size)
                    return MagnifyGesture.Value(time: Date(), magnification: scale, velocity: state.velocity,
                                 startAnchor: state.start!.anchor, startLocation: state.start!.location)
                }
            }
        }
    }

    nonisolated public static func _makeGesture(gesture: _GraphValue<MagnifyGesture>, inputs: _GestureInputs) -> _GestureOutputs<Value> {
        let child = Attribute(Child(gesture: gesture.value, size: OptionalAttribute(inputs.size)))
        return Child.Value.makeDebuggableGesture(gesture: _GraphValue(child), inputs: inputs)
    }

    public typealias Body = Never
}

@available(*, unavailable) extension MagnifyGesture: Sendable {}

@available(macOS 10.15, *)
public struct MagnificationGesture: Gesture, PrimitiveGesture {
    public var minimumScaleDelta: CGFloat

    public init(minimumScaleDelta: CGFloat = 0.01) { self.minimumScaleDelta = minimumScaleDelta }

    private struct Child: Rule {
        @Attribute var gesture: MagnificationGesture
        var value: some Gesture<CGFloat> { MagnifyGesture(minimumScaleDelta: gesture.minimumScaleDelta).map(\.magnification) }
    }

    nonisolated public static func _makeGesture(gesture: _GraphValue<MagnificationGesture>, inputs: _GestureInputs) -> _GestureOutputs<CGFloat> {
        let child = Attribute(Child(gesture: gesture.value))
        return Child.Value.makeDebuggableGesture(gesture: _GraphValue(child), inputs: inputs)
    }

    public typealias Value = CGFloat
    public typealias Body = Never
}

@available(*, unavailable) extension MagnificationGesture: Sendable {}

// MARK: - Rotating

@available(macOS 14.0, *)
public struct RotateGesture: Gesture, PrimitiveGesture {
    public struct Value: Equatable, Sendable {
        public var time: Date
        public var rotation: Angle
        public var velocity: Angle
        public var startAnchor: UnitPoint
        public var startLocation: CGPoint
    }

    public var minimumAngleDelta: Angle

    public init(minimumAngleDelta: Angle = .degrees(1)) { self.minimumAngleDelta = minimumAngleDelta }

    private struct Child: Rule {
        @Attribute var gesture: RotateGesture
        @OptionalAttribute var size: ViewSize?

        var value: some Gesture<RotateGesture.Value> {
            let minimum = gesture.minimumAngleDelta.radians, size = size?.value ?? .zero
            return _FinchPinchState.gesture(content: EventListener<RotateEvent>().coordinateSpace(.local)) { state, phase in
                state.phase(phase, minimum: minimum) { $0.initialAngle.radians + $0.angleDelta.radians } value: { event, state in
                    let angle = event.initialAngle.radians + event.angleDelta.radians
                    state.update(angle, at: event.timestamp.seconds, location: event.location, size: size)
                    return RotateGesture.Value(time: Date(), rotation: .radians(angle), velocity: .radians(state.velocity),
                                 startAnchor: state.start!.anchor, startLocation: state.start!.location)
                }
            }
        }
    }

    nonisolated public static func _makeGesture(gesture: _GraphValue<RotateGesture>, inputs: _GestureInputs) -> _GestureOutputs<Value> {
        let child = Attribute(Child(gesture: gesture.value, size: OptionalAttribute(inputs.size)))
        return Child.Value.makeDebuggableGesture(gesture: _GraphValue(child), inputs: inputs)
    }

    public typealias Body = Never
}

@available(*, unavailable) extension RotateGesture: Sendable {}

@available(macOS 10.15, *)
public struct RotationGesture: Gesture, PrimitiveGesture {
    public var minimumAngleDelta: Angle

    public init(minimumAngleDelta: Angle = .degrees(1)) { self.minimumAngleDelta = minimumAngleDelta }

    private struct Child: Rule {
        @Attribute var gesture: RotationGesture
        var value: some Gesture<Angle> { RotateGesture(minimumAngleDelta: gesture.minimumAngleDelta).map(\.rotation) }
    }

    nonisolated public static func _makeGesture(gesture: _GraphValue<RotationGesture>, inputs: _GestureInputs) -> _GestureOutputs<Angle> {
        let child = Attribute(Child(gesture: gesture.value))
        return Child.Value.makeDebuggableGesture(gesture: _GraphValue(child), inputs: inputs)
    }

    public typealias Value = Angle
    public typealias Body = Never
}

@available(*, unavailable) extension RotationGesture: Sendable {}
