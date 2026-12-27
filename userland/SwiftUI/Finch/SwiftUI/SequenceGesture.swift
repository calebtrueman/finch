// SPDX-License-Identifier: MIT OR Apache-2.0
//
// SequenceGesture, to Apple's interface: a gesture, then another once the first has ended.
// Until then the second sees no events; what it sees first may be the middle of a press (a
// drag after a long press), or the event that ended the first gesture.

import OpenAttributeGraphShims
@_spi(ForOpenSwiftUIOnly)
import SwiftUICore

@available(OpenSwiftUI_v1_0, *)
extension Gesture {
    @MainActor
    @preconcurrency
    @inlinable
    public func sequenced<Other>(before other: Other) -> SequenceGesture<Self, Other> where Other: Gesture {
        SequenceGesture(self, other)
    }
}

@available(OpenSwiftUI_v1_0, *)
@frozen
public struct SequenceGesture<First, Second>: PrimitiveGesture, Gesture where First: Gesture, Second: Gesture {
    @frozen
    public enum Value {
        case first(First.Value)
        case second(First.Value, Second.Value?)
    }

    public var first: First
    public var second: Second

    @inlinable
    public init(_ first: First, _ second: Second) {
        (self.first, self.second) = (first, second)
    }

    nonisolated public static func _makeGesture(gesture: _GraphValue<SequenceGesture<First, Second>>, inputs: _GestureInputs)
        -> _GestureOutputs<SequenceGesture<First, Second>.Value> {
        let outputs1 = First.makeDebuggableGesture(gesture: gesture[offset: { .of(&$0.first) }], inputs: inputs)
        var inputs2 = inputs
        inputs2.events = Attribute(SequenceEvents(events: inputs.events, phase: outputs1.phase))
        inputs2.options.insert(.allowsIncompleteEventSequences)
        let outputs2 = Second.makeDebuggableGesture(gesture: gesture[offset: { .of(&$0.second) }], inputs: inputs2)
        var outputs = _GestureOutputs(phase: Attribute(SequencePhase<First, Second>(phase1: outputs1.phase, phase2: outputs2.phase)))
        outputs.wrapDebugOutputs(Self.self, kind: .combiner, inputs: inputs, combiningOutputs: (outputs1, outputs2))
        for key in inputs.preferences.keys {
            func project<K>(_ key: K.Type) where K: PreferenceKey {
                outputs[anyKey: key] = Attribute(SequencePreference<First.Value, K>(
                    value1: .init(base: AnyOptionalAttribute(outputs1[anyKey: key])),
                    value2: .init(base: AnyOptionalAttribute(outputs2[anyKey: key])),
                    phase1: outputs1.phase
                )).identifier
            }
            project(key)
        }
        return outputs
    }

    public typealias Body = Never
}

@available(OpenSwiftUI_v1_0, *)
extension SequenceGesture.Value: Sendable where First.Value: Sendable, Second.Value: Sendable {}

@available(*, unavailable) extension SequenceGesture: Sendable {}

@available(OpenSwiftUI_v1_0, *)
extension SequenceGesture: PrimitiveDebuggableGesture {}

@available(OpenSwiftUI_v1_0, *)
extension SequenceGesture.Value: Equatable where First.Value: Equatable, Second.Value: Equatable {}

/// The second gesture's events: none before the first ends.
private struct SequenceEvents<V>: Rule {
    @Attribute var events: [EventID: any EventType]
    @Attribute var phase: GesturePhase<V>

    var value: [EventID: any EventType] {
        if case .ended = phase { events } else { [:] }
    }
}

private struct SequencePhase<First, Second>: Rule where First: Gesture, Second: Gesture {
    @Attribute var phase1: GesturePhase<First.Value>
    @Attribute var phase2: GesturePhase<Second.Value>

    var value: GesturePhase<SequenceGesture<First, Second>.Value> {
        switch phase1 {
        case let .possible(first): .possible(first.map { .first($0) })
        case let .active(first): .active(.first(first))
        case .failed: .failed
        case let .ended(first):
            switch phase2 {
            case .possible: .active(.second(first, nil))
            case let .active(second): .active(.second(first, second))
            case let .ended(second): .ended(.second(first, second))
            case .failed: .failed
            }
        }
    }
}

private struct SequencePreference<V, Key>: Rule where Key: PreferenceKey {
    @OptionalAttribute var value1: Key.Value?
    @OptionalAttribute var value2: Key.Value?
    @Attribute var phase1: GesturePhase<V>

    var value: Key.Value {
        if case .ended = phase1 { value2 ?? Key.defaultValue } else { value1 ?? Key.defaultValue }
    }
}
