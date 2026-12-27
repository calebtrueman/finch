// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Keyframes (tracks of linear, cubic, spring and move keyframes, KeyframeTimeline and
// KeyframeAnimator) and PhaseAnimator. A track is resolved once into segments, each with the
// velocity it starts and ends at: cubics take the slope between their neighbours, or the
// velocity of a spring or straight line next to them.

public import Foundation
import OpenAttributeGraphShims

// MARK: - Resolved keyframes

@available(OpenSwiftUI_v5_0, *)
public struct _ResolvedKeyframeTrackContent<Value> where Value: Animatable {
    typealias Data = Value.AnimatableData

    enum Kind {
        case move
        case linear(UnitCurve)
        case cubic(start: Data?, end: Data?)
        case spring(Spring, start: Data?)
    }

    struct Keyframe {
        var target: Value
        var duration: TimeInterval?
        var kind: Kind
    }

    var keyframes: [Keyframe] = []
}

@available(*, unavailable) extension _ResolvedKeyframeTrackContent: Sendable {}

@available(OpenSwiftUI_v5_0, *)
public struct _ResolvedKeyframes<Value> {
    struct Track {
        var duration: TimeInterval
        var update: (inout Value, TimeInterval) -> Void
        var velocity: (inout Value, TimeInterval) -> Void
    }

    var tracks: [Track] = []
    var duration: TimeInterval { tracks.reduce(0) { max($0, $1.duration) } }
}

@available(*, unavailable) extension _ResolvedKeyframes: Sendable {}

/// A keyframe with everything known about it.
private struct Segment<Data: VectorArithmetic> {
    enum Curve {
        case hold
        case linear(UnitCurve)
        case cubic
        case spring(Spring)
    }

    var begin: TimeInterval
    var duration: TimeInterval
    var from: Data
    var to: Data
    var startVelocity: Data = .zero
    var endVelocity: Data = .zero
    var curve: Curve

    private func scaled(_ v: Data, _ s: Double) -> Data {
        var v = v
        v.scale(by: s)
        return v
    }

    func value(at time: TimeInterval) -> Data {
        guard duration > 0 else { return to }
        let t = min(max(time / duration, 0), 1)
        switch curve {
        case .hold:
            return to
        case let .linear(curve):
            return from + scaled(to - from, curve.value(at: t))
        case .cubic:
            let t2 = t * t, t3 = t2 * t
            let points = scaled(from, 2 * t3 - 3 * t2 + 1) + scaled(to, 3 * t2 - 2 * t3)
            let slopes = scaled(startVelocity, (t3 - 2 * t2 + t) * duration) + scaled(endVelocity, (t3 - t2) * duration)
            return points + slopes
        case let .spring(spring):
            return from + spring.value(target: to - from, initialVelocity: startVelocity, time: min(max(time, 0), duration))
        }
    }

    func velocity(at time: TimeInterval) -> Data {
        guard duration > 0 else { return .zero }
        let t = min(max(time / duration, 0), 1)
        switch curve {
        case .hold:
            return .zero
        case let .linear(curve):
            return scaled(to - from, curve.velocity(at: t) / duration)
        case .cubic:
            let t2 = t * t
            let points = scaled(to - from, (6 * t - 6 * t2) / duration)
            return points + scaled(startVelocity, 3 * t2 - 4 * t + 1) + scaled(endVelocity, 3 * t2 - 2 * t)
        case let .spring(spring):
            return spring.velocity(target: to - from, initialVelocity: startVelocity, time: min(max(time, 0), duration))
        }
    }

    /// Where the segment leaves off (a spring may not have reached its target).
    var last: Data { value(at: duration) }
}

@available(OpenSwiftUI_v5_0, *)
extension _ResolvedKeyframeTrackContent {
    fileprivate func segments(from initial: Data, velocity: Data?) -> [Segment<Data>] {
        var result: [Segment<Data>] = []
        var begin = 0.0, value = initial
        for (i, keyframe) in keyframes.enumerated() {
            let target = keyframe.target.animatableData
            var segment = Segment(begin: begin, duration: max(keyframe.duration ?? 0, 0), from: value, to: target, curve: .hold)
            // the velocity carried over from the keyframe before
            let carried: Data? = switch result.last?.curve {
            case nil: velocity
            case .hold?: nil
            case .linear?, .spring?: result.last!.velocity(at: result.last!.duration)
            case .cubic?: nil
            }
            /// The slope at this keyframe's start between the points on either side of it.
            func slope(before: Segment<Data>, duration: TimeInterval) -> Data {
                var d = target - before.from
                d.scale(by: before.duration + duration > 0 ? 1 / (before.duration + duration) : 0)
                return d
            }
            func start(_ explicit: Data?, duration: TimeInterval) -> Data {
                if let explicit { return explicit }
                if let carried { return carried }
                if let before = result.last, case .cubic = before.curve { return slope(before: before, duration: duration) }
                return .zero
            }
            switch keyframe.kind {
            case .move:
                break
            case let .linear(curve):
                segment.curve = .linear(curve)
                segment.startVelocity = segment.velocity(at: 0)
            case let .cubic(explicitStart, explicitEnd):
                segment.curve = .cubic
                segment.startVelocity = start(explicitStart, duration: segment.duration)
                if let explicitEnd { segment.endVelocity = explicitEnd }
            case let .spring(spring, explicitStart):
                segment.curve = .spring(spring)
                segment.startVelocity = start(explicitStart, duration: keyframe.duration ?? spring.settlingDuration)
                if keyframe.duration == nil {
                    segment.duration = spring.settlingDuration(target: target - value, initialVelocity: segment.startVelocity, epsilon: 0.0001)
                }
            }
            // a cubic without an end velocity ends at the next keyframe's
            if case .cubic? = result.last?.curve, case .cubic(_, end: nil) = keyframes[i - 1].kind {
                if case .hold = segment.curve {} else { result[result.count - 1].endVelocity = segment.startVelocity }
            }
            result.append(segment)
            begin += segment.duration
            value = segment.last
        }
        return result
    }
}

// MARK: - Track contents

@available(OpenSwiftUI_v5_0, *)
public protocol KeyframeTrackContent<Value> {
    associatedtype Value: Animatable = Self.Body.Value
    associatedtype Body: KeyframeTrackContent
    @KeyframeTrackContentBuilder<Self.Value> var body: Self.Body { get }
    func _resolve(into resolved: inout _ResolvedKeyframeTrackContent<Self.Value>)
}

@available(OpenSwiftUI_v5_0, *)
extension KeyframeTrackContent where Self.Value == Self.Body.Value {
    public func _resolve(into resolved: inout _ResolvedKeyframeTrackContent<Self.Value>) {
        body._resolve(into: &resolved)
    }
}

@available(OpenSwiftUI_v5_0, *)
public struct CubicKeyframe<Value>: KeyframeTrackContent where Value: Animatable {
    var to: Value
    var duration: TimeInterval
    var startVelocity: Value?
    var endVelocity: Value?

    public init(_ to: Value, duration: TimeInterval, startVelocity: Value? = nil, endVelocity: Value? = nil) {
        self.to = to
        self.duration = duration
        self.startVelocity = startVelocity
        self.endVelocity = endVelocity
    }

    public func _resolve(into resolved: inout _ResolvedKeyframeTrackContent<Value>) {
        resolved.keyframes.append(.init(target: to, duration: duration,
                                        kind: .cubic(start: startVelocity?.animatableData, end: endVelocity?.animatableData)))
    }

    public var body: CubicKeyframe<Value> { self }
    public typealias Body = CubicKeyframe<Value>
}

@available(OpenSwiftUI_v5_0, *)
public struct SpringKeyframe<Value>: KeyframeTrackContent where Value: Animatable {
    var to: Value
    var duration: TimeInterval?
    var spring: Spring
    var startVelocity: Value?

    public init(_ to: Value, duration: TimeInterval? = nil, spring: Spring = Spring(), startVelocity: Value? = nil) {
        self.to = to
        self.duration = duration
        self.spring = spring
        self.startVelocity = startVelocity
    }

    public func _resolve(into resolved: inout _ResolvedKeyframeTrackContent<Value>) {
        resolved.keyframes.append(.init(target: to, duration: duration, kind: .spring(spring, start: startVelocity?.animatableData)))
    }

    public var body: SpringKeyframe<Value> { self }
    public typealias Body = SpringKeyframe<Value>
}

@available(OpenSwiftUI_v5_0, *)
public struct LinearKeyframe<Value>: KeyframeTrackContent where Value: Animatable {
    var to: Value
    var duration: TimeInterval
    var timingCurve: UnitCurve

    public init(_ to: Value, duration: TimeInterval, timingCurve: UnitCurve = .linear) {
        self.to = to
        self.duration = duration
        self.timingCurve = timingCurve
    }

    public func _resolve(into resolved: inout _ResolvedKeyframeTrackContent<Value>) {
        resolved.keyframes.append(.init(target: to, duration: duration, kind: .linear(timingCurve)))
    }

    public var body: LinearKeyframe<Value> { self }
    public typealias Body = LinearKeyframe<Value>
}

@available(OpenSwiftUI_v5_0, *)
public struct MoveKeyframe<Value>: KeyframeTrackContent where Value: Animatable {
    var to: Value

    public init(_ to: Value) {
        self.to = to
    }

    public func _resolve(into resolved: inout _ResolvedKeyframeTrackContent<Value>) {
        resolved.keyframes.append(.init(target: to, duration: 0, kind: .move))
    }

    public var body: MoveKeyframe<Value> { self }
    public typealias Body = MoveKeyframe<Value>
}

@available(*, unavailable) extension CubicKeyframe: Sendable {}
@available(*, unavailable) extension SpringKeyframe: Sendable {}
@available(*, unavailable) extension LinearKeyframe: Sendable {}
@available(*, unavailable) extension MoveKeyframe: Sendable {}

/// Several contents, one after the other.
struct _FinchKeyframeSequence<Value>: KeyframeTrackContent where Value: Animatable {
    var contents: [(inout _ResolvedKeyframeTrackContent<Value>) -> Void]
    func _resolve(into resolved: inout _ResolvedKeyframeTrackContent<Value>) {
        for content in contents { content(&resolved) }
    }
    var body: _FinchKeyframeSequence<Value> { self }
}

@available(OpenSwiftUI_v5_0, *)
@resultBuilder
public struct KeyframeTrackContentBuilder<Value> where Value: Animatable {
    public static func buildExpression<K>(_ expression: K) -> K where Value == K.Value, K: KeyframeTrackContent { expression }

    public static func buildArray(_ components: [some KeyframeTrackContent<Value>]) -> some KeyframeTrackContent<Value> {
        _FinchKeyframeSequence<Value>(contents: components.map { component in { component._resolve(into: &$0) } })
    }

    public static func buildEither<First, Second>(first component: First) -> Conditional<Value, First, Second>
        where Value == First.Value, First: KeyframeTrackContent, Second: KeyframeTrackContent, First.Value == Second.Value {
        Conditional(storage: .first(component))
    }

    public static func buildEither<First, Second>(second component: Second) -> Conditional<Value, First, Second>
        where Value == First.Value, First: KeyframeTrackContent, Second: KeyframeTrackContent, First.Value == Second.Value {
        Conditional(storage: .second(component))
    }

    public static func buildPartialBlock<K>(first: K) -> K where Value == K.Value, K: KeyframeTrackContent { first }

    public static func buildPartialBlock(accumulated: some KeyframeTrackContent<Value>,
                                         next: some KeyframeTrackContent<Value>) -> some KeyframeTrackContent<Value> {
        _FinchKeyframeSequence<Value>(contents: [{ accumulated._resolve(into: &$0) }, { next._resolve(into: &$0) }])
    }

    public static func buildBlock() -> some KeyframeTrackContent<Value> { _FinchKeyframeSequence<Value>(contents: []) }
}

@available(*, unavailable) extension KeyframeTrackContentBuilder: Sendable {}

@available(OpenSwiftUI_v5_0, *)
extension KeyframeTrackContentBuilder {
    public struct Conditional<ConditionalValue, First, Second>: KeyframeTrackContent
        where ConditionalValue == First.Value, First: KeyframeTrackContent, Second: KeyframeTrackContent, First.Value == Second.Value {
        enum Storage {
            case first(First)
            case second(Second)
        }
        var storage: Storage

        public func _resolve(into resolved: inout _ResolvedKeyframeTrackContent<ConditionalValue>) {
            switch storage {
            case let .first(content): content._resolve(into: &resolved)
            case let .second(content): content._resolve(into: &resolved)
            }
        }

        public var body: Self { self }
        public typealias Value = ConditionalValue
    }
}

@available(*, unavailable) extension KeyframeTrackContentBuilder.Conditional: Sendable {}

// MARK: - Tracks

@available(OpenSwiftUI_v5_0, *)
public protocol Keyframes<Value> {
    associatedtype Value = Self.Body.Value
    associatedtype Body: Keyframes
    @KeyframesBuilder<Self.Value> var body: Self.Body { get }
    func _resolve(into resolved: inout _ResolvedKeyframes<Self.Value>, initialValue: Self.Value, initialVelocity: Self.Value?)
}

@available(OpenSwiftUI_v5_0, *)
extension Keyframes where Self.Value == Self.Body.Value {
    public func _resolve(into resolved: inout _ResolvedKeyframes<Self.Value>, initialValue: Self.Value, initialVelocity: Self.Value?) {
        body._resolve(into: &resolved, initialValue: initialValue, initialVelocity: initialVelocity)
    }
}

extension Never: Keyframes {}

@available(OpenSwiftUI_v5_0, *)
public struct KeyframeTrack<Root, Value, Content>: Keyframes where Value == Content.Value, Content: KeyframeTrackContent {
    var keyPath: WritableKeyPath<Root, Value>
    var content: Content

    public init(@KeyframeTrackContentBuilder<Root> content: () -> Content) where Root == Value {
        keyPath = \Root.self
        self.content = content()
    }

    public init(_ keyPath: WritableKeyPath<Root, Value>, @KeyframeTrackContentBuilder<Value> content: () -> Content) {
        self.keyPath = keyPath
        self.content = content()
    }

    public func _resolve(into resolved: inout _ResolvedKeyframes<Root>, initialValue: Root, initialVelocity: Root?) {
        var track = _ResolvedKeyframeTrackContent<Value>()
        content._resolve(into: &track)
        let segments = track.segments(from: initialValue[keyPath: keyPath].animatableData,
                                      velocity: initialVelocity?[keyPath: keyPath].animatableData)
        guard let last = segments.last else { return }
        let keyPath = keyPath
        func segment(at time: TimeInterval) -> Segment<Value.AnimatableData> {
            // (at a boundary, the keyframe that ends there; past the end, the last)
            segments.first { time <= $0.begin + $0.duration } ?? last
        }
        resolved.tracks.append(.init(
            duration: last.begin + last.duration,
            update: { value, time in
                let segment = segment(at: time)
                value[keyPath: keyPath].animatableData = segment.value(at: time - segment.begin)
            },
            velocity: { value, time in
                let segment = segment(at: time)
                value[keyPath: keyPath].animatableData = segment.velocity(at: time - segment.begin)
            }))
    }

    public var body: Never { return fatalError("a keyframe track has no body") }
    public typealias Body = Never
}

@available(*, unavailable) extension KeyframeTrack: Sendable {}

/// Several tracks together.
struct _FinchKeyframesGroup<Value>: Keyframes {
    var contents: [(inout _ResolvedKeyframes<Value>, Value, Value?) -> Void]
    func _resolve(into resolved: inout _ResolvedKeyframes<Value>, initialValue: Value, initialVelocity: Value?) {
        for content in contents { content(&resolved, initialValue, initialVelocity) }
    }
    var body: _FinchKeyframesGroup<Value> { self }
}

@available(OpenSwiftUI_v5_0, *)
@resultBuilder
public struct KeyframesBuilder<Value> {
    public static func buildExpression<K>(_ expression: K) -> K where Value == K.Value, K: KeyframeTrackContent { expression }

    public static func buildArray(_ components: [some KeyframeTrackContent<Value>]) -> some KeyframeTrackContent<Value> {
        _FinchKeyframeSequence<Value>(contents: components.map { component in { component._resolve(into: &$0) } })
    }

    public static func buildEither<First, Second>(first component: First) -> KeyframeTrackContentBuilder<Value>.Conditional<Value, First, Second>
        where Value == First.Value, First: KeyframeTrackContent, Second: KeyframeTrackContent, First.Value == Second.Value {
        .init(storage: .first(component))
    }

    public static func buildEither<First, Second>(second component: Second) -> KeyframeTrackContentBuilder<Value>.Conditional<Value, First, Second>
        where Value == First.Value, First: KeyframeTrackContent, Second: KeyframeTrackContent, First.Value == Second.Value {
        .init(storage: .second(component))
    }

    public static func buildPartialBlock<K>(first: K) -> K where Value == K.Value, K: KeyframeTrackContent { first }

    public static func buildPartialBlock(accumulated: some KeyframeTrackContent<Value>,
                                         next: some KeyframeTrackContent<Value>) -> some KeyframeTrackContent<Value> {
        _FinchKeyframeSequence<Value>(contents: [{ accumulated._resolve(into: &$0) }, { next._resolve(into: &$0) }])
    }

    public static func buildBlock() -> some KeyframeTrackContent<Value> where Value: Animatable {
        _FinchKeyframeSequence<Value>(contents: [])
    }

    public static func buildFinalResult<Content>(_ component: Content) -> KeyframeTrack<Value, Value, Content>
        where Value == Content.Value, Content: KeyframeTrackContent {
        KeyframeTrack { component }
    }

    public static func buildExpression<Content>(_ expression: Content) -> Content where Value == Content.Value, Content: Keyframes { expression }

    public static func buildPartialBlock<Content>(first: Content) -> Content where Value == Content.Value, Content: Keyframes { first }

    public static func buildPartialBlock(accumulated: some Keyframes<Value>, next: some Keyframes<Value>) -> some Keyframes<Value> {
        _FinchKeyframesGroup<Value>(contents: [
            { accumulated._resolve(into: &$0, initialValue: $1, initialVelocity: $2) },
            { next._resolve(into: &$0, initialValue: $1, initialVelocity: $2) },
        ])
    }

    public static func buildBlock() -> some Keyframes<Value> { _FinchKeyframesGroup<Value>(contents: []) }

    public static func buildFinalResult<Content>(_ component: Content) -> Content where Value == Content.Value, Content: Keyframes { component }
}

@available(*, unavailable) extension KeyframesBuilder: Sendable {}

@available(OpenSwiftUI_v5_0, *)
public struct KeyframeTimeline<Value> {
    var initialValue: Value
    var resolved = _ResolvedKeyframes<Value>()

    public init(initialValue: Value, @KeyframesBuilder<Value> content: () -> some Keyframes<Value>) {
        self.init(initialValue: initialValue, velocity: nil, keyframes: content())
    }

    init(initialValue: Value, velocity: Value?, keyframes: some Keyframes<Value>) {
        self.initialValue = initialValue
        keyframes._resolve(into: &resolved, initialValue: initialValue, initialVelocity: velocity)
    }

    public var duration: TimeInterval { resolved.duration }

    public func value(time: Double) -> Value {
        var value = initialValue
        for track in resolved.tracks { track.update(&value, max(time, 0)) }
        return value
    }

    public func value(progress: Double) -> Value { value(time: progress * duration) }

    func velocity(time: Double) -> Value {
        var value = initialValue
        for track in resolved.tracks { track.velocity(&value, max(time, 0)) }
        return value
    }
}

@available(*, unavailable) extension KeyframeTimeline: Sendable {}

// MARK: - KeyframeAnimator

/// A value of any equatable type, compared with another of the same.
struct _FinchTrigger {
    var value: Any
    var matches: (Any) -> Bool

    init<T: Equatable>(_ value: T) {
        self.value = value
        matches = { ($0 as? T) == value }
    }
}

@available(OpenSwiftUI_v5_0, *)
public struct KeyframeAnimator<Value, KeyframePath, Content>: View, UnaryView, PrimitiveView
    where Value == KeyframePath.Value, KeyframePath: Keyframes, Content: View {
    var initialValue: Value
    var trigger: _FinchTrigger?
    var repeating: Bool
    var content: (Value) -> Content
    var keyframes: (Value) -> KeyframePath

    public init(initialValue: Value, trigger: some Equatable, @ViewBuilder content: @escaping (Value) -> Content,
                @KeyframesBuilder<Value> keyframes: @escaping (Value) -> KeyframePath) {
        self.initialValue = initialValue
        self.trigger = _FinchTrigger(trigger)
        repeating = false
        self.content = content
        self.keyframes = keyframes
    }

    public init(initialValue: Value, repeating: Bool = true, @ViewBuilder content: @escaping (Value) -> Content,
                @KeyframesBuilder<Value> keyframes: @escaping (Value) -> KeyframePath) {
        self.initialValue = initialValue
        trigger = nil
        self.repeating = repeating
        self.content = content
        self.keyframes = keyframes
    }

    nonisolated public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        let content = Attribute(KeyframeAnimatorContent(view: view.value, time: inputs.time, phase: inputs.viewPhase))
        return Content.makeDebuggableView(view: _GraphValue(content), inputs: inputs)
    }

    public typealias Body = Never
}

@available(*, unavailable) extension KeyframeAnimator: Sendable {}

/// The content for the time: a run of the keyframes begins when the view appears (or the
/// trigger changes, from where the value is then), and again at its end if they repeat.
private struct KeyframeAnimatorContent<Subject, KeyframePath, Shown>: StatefulRule
    where Subject == KeyframePath.Value, KeyframePath: Keyframes, Shown: View {
    typealias Animator = KeyframeAnimator<Subject, KeyframePath, Shown>
    typealias Value = Shown

    @Attribute var view: Animator
    @Attribute var time: Time
    @Attribute var phase: _GraphInputs.Phase
    var timeline: KeyframeTimeline<Subject>?
    var begin = Time.zero
    var current: Subject?
    var trigger: _FinchTrigger?
    var started = false
    var resetSeed: UInt32 = 0

    init(view: Attribute<Animator>, time: Attribute<Time>, phase: Attribute<_GraphInputs.Phase>) {
        _view = view
        _time = time
        _phase = phase
    }

    private mutating func start(_ view: Animator, from value: Subject, velocity: Subject?, at time: Time) {
        timeline = KeyframeTimeline(initialValue: value, velocity: velocity, keyframes: view.keyframes(value))
        begin = time
        if timeline!.duration <= 0 {
            current = timeline!.value(time: 0)
            timeline = nil
        }
    }

    mutating func updateValue() {
        if phase.resetSeed != resetSeed {
            resetSeed = phase.resetSeed
            timeline = nil
            current = nil
            trigger = nil
            started = false
        }
        let view = view
        let first = !started
        started = true
        if let wanted = view.trigger {
            if let trigger, !trigger.matches(wanted.value) {
                let now = time
                if let timeline {
                    let elapsed = now.seconds - begin.seconds
                    start(view, from: timeline.value(time: elapsed), velocity: timeline.velocity(time: elapsed), at: now)
                } else {
                    start(view, from: current ?? view.initialValue, velocity: nil, at: now)
                }
            }
            trigger = wanted
        } else if first {
            start(view, from: view.initialValue, velocity: nil, at: time)
        }
        if let running = timeline {
            var elapsed = time.seconds - begin.seconds
            if elapsed >= running.duration, view.repeating {
                // from the beginning again, however many runs have gone by
                start(view, from: view.initialValue, velocity: nil, at: time)
                elapsed = elapsed.truncatingRemainder(dividingBy: running.duration)
                begin = Time(seconds: time.seconds - elapsed)
            }
            current = (timeline ?? running).value(time: elapsed)
            if elapsed >= running.duration, !view.repeating {
                timeline = nil
            } else {
                CoreGlue.shared.nextUpdate(nextTime: time, interval: 0, reason: nil)
            }
        }
        value = view.content(current ?? view.initialValue)
    }
}

@available(OpenSwiftUI_v5_0, *)
extension View {
    nonisolated public func keyframeAnimator<Value>(
        initialValue: Value, trigger: some Equatable,
        @ViewBuilder content: @escaping @Sendable (PlaceholderContentView<Self>, Value) -> some View,
        @KeyframesBuilder<Value> keyframes: @escaping (Value) -> some Keyframes<Value>
    ) -> some View {
        modifier(_FinchPlaceholderModifier<Self, _>(result: KeyframeAnimator(
            initialValue: initialValue, trigger: trigger, content: { content(PlaceholderContentView<Self>(), $0) }, keyframes: keyframes)))
    }

    nonisolated public func keyframeAnimator<Value>(
        initialValue: Value, repeating: Bool = true,
        @ViewBuilder content: @escaping @Sendable (PlaceholderContentView<Self>, Value) -> some View,
        @KeyframesBuilder<Value> keyframes: @escaping (Value) -> some Keyframes<Value>
    ) -> some View {
        modifier(_FinchPlaceholderModifier<Self, _>(result: KeyframeAnimator(
            initialValue: initialValue, repeating: repeating, content: { content(PlaceholderContentView<Self>(), $0) }, keyframes: keyframes)))
    }
}

/// A view made around the modified view, which it shows through a placeholder.
struct _FinchPlaceholderModifier<Source, Result>: MultiViewModifier, PrimitiveViewModifier where Result: View {
    var result: Result

    nonisolated static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs,
                                      body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        var inputs = inputs
        inputs.pushModifierBody(PlaceholderContentView<Source>.self, body: body)
        return Result.makeDebuggableView(view: modifier[offset: { .of(&$0.result) }], inputs: inputs)
    }
}

// MARK: - PhaseAnimator

@available(OpenSwiftUI_v5_0, *)
public struct PhaseAnimator<Phase, Content>: View where Phase: Equatable, Content: View {
    var phases: [Phase]
    var trigger: _FinchTrigger?
    var content: (Phase) -> Content
    var animation: (Phase) -> Animation?
    @State private var run = _FinchPhaseRun()

    public init(_ phases: some Sequence<Phase>, trigger: some Equatable, @ViewBuilder content: @escaping (Phase) -> Content,
                animation: @escaping (Phase) -> Animation? = { _ in .default }) {
        self.phases = Array(phases)
        self.trigger = _FinchTrigger(trigger)
        self.content = content
        self.animation = animation
    }

    public init(_ phases: some Sequence<Phase>, @ViewBuilder content: @escaping (Phase) -> Content,
                animation: @escaping (Phase) -> Animation? = { _ in .default }) {
        self.phases = Array(phases)
        self.content = content
        self.animation = animation
    }

    /// The next phase, with its animation, and the one after it when that has logically
    /// completed; a triggered run ends back at the first phase.
    private func advance(_ generation: Int) {
        guard run.generation == generation, phases.count > 1 else { return }
        let next = (run.index + 1) % phases.count
        var transaction = Transaction()
        transaction.animation = animation(phases[next])
        let start = DispatchTime.now()
        let ends = trigger != nil && next == 0
        transaction.addAnimationLogicalListener {
            // (the state of a view that is gone doesn't change any more)
            guard !ends, run.index == next else { return }
            let goOn = { () -> Void in Update.enqueueAction(reason: nil) { advance(generation) } }
            // (a phase shows for a frame at least, though nothing in it animates)
            let frame = start + 1.0 / 60
            if DispatchTime.now() >= frame { goOn() } else { DispatchQueue.main.asyncAfter(deadline: frame, execute: goOn) }
        }
        withTransaction(transaction) { run.index = next }
    }

    @MainActor
    @preconcurrency
    public var body: some View {
        if !phases.isEmpty {
            content(phases[min(run.index, phases.count - 1)])
                .onAppear {
                    guard trigger == nil else { return }
                    run.generation += 1
                    advance(run.generation)
                }
                .onDisappear { run.generation += 1 }
                .modifier(_FinchTriggerModifier(trigger: trigger) {
                    // a run begins at the first phase, whatever was showing
                    run.generation += 1
                    if run.index != 0 {
                        var transaction = Transaction()
                        transaction.animation = phases.first.flatMap(animation)
                        withTransaction(transaction) { run.index = 0 }
                    }
                    advance(run.generation)
                })
        }
    }
}

@available(*, unavailable) extension PhaseAnimator: Sendable {}

private struct _FinchPhaseRun {
    var index = 0
    var generation = 0
}

/// Calls the action when the trigger changes (not for the first one).
private struct _FinchTriggerModifier: MultiViewModifier, PrimitiveViewModifier {
    var trigger: _FinchTrigger?
    var action: () -> Void

    nonisolated static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs,
                                      body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        let watcher = Attribute(Watcher(modifier: modifier.value, last: nil))
        watcher.flags = .transactional
        return body(_Graph(), inputs)
    }

    struct Watcher: StatefulRule {
        @Attribute var modifier: _FinchTriggerModifier
        var last: _FinchTrigger?
        typealias Value = Void

        mutating func updateValue() {
            let modifier = modifier
            defer { last = modifier.trigger }
            guard let last, let trigger = modifier.trigger, !last.matches(trigger.value) else { return }
            Update.enqueueAction(reason: nil, modifier.action)
        }
    }
}

@available(OpenSwiftUI_v5_0, *)
extension View {
    nonisolated public func phaseAnimator<Phase>(
        _ phases: some Sequence<Phase>, trigger: some Equatable,
        @ViewBuilder content: @escaping (PlaceholderContentView<Self>, Phase) -> some View,
        animation: @escaping (Phase) -> Animation? = { _ in .default }
    ) -> some View where Phase: Equatable {
        modifier(_FinchPlaceholderModifier<Self, _>(result: PhaseAnimator(
            phases, trigger: trigger, content: { content(PlaceholderContentView<Self>(), $0) }, animation: animation)))
    }

    nonisolated public func phaseAnimator<Phase>(
        _ phases: some Sequence<Phase>,
        @ViewBuilder content: @escaping (PlaceholderContentView<Self>, Phase) -> some View,
        animation: @escaping (Phase) -> Animation? = { _ in .default }
    ) -> some View where Phase: Equatable {
        modifier(_FinchPlaceholderModifier<Self, _>(result: PhaseAnimator(
            phases, content: { content(PlaceholderContentView<Self>(), $0) }, animation: animation)))
    }
}
