// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Symbol effects drawn: the effects on a view (SwiftUI's symbolEffect modifiers) go down to
// its symbol images through the inputs; each image's look follows the time while one runs.
// Finch's symbols are drawn in one piece, so an effect moves, turns, scales or fades the
// whole symbol, as Apple's do for a symbol of one layer; draw on and off are appearing and
// disappearing, and a magic replacement is its fallback. Lengths, sizes and curves are
// AppKit's (NSImageViewSymbolEffects.m), which were matched to Apple's.

package import Foundation
import OpenAttributeGraphShims

package struct _FinchSymbolEffect: Equatable {
    package enum Kind: Equatable {
        case bounce(down: Bool)
        case pulse
        case variableColor(hides: Bool)
        case scale(Double)
        case appear(fromLarge: Bool)
        case disappear(toLarge: Bool)
        case wiggle(Wiggle)
        case rotate(clockwise: Bool)
        case breathe(fades: Bool)
        case replace(ReplaceStyle)
    }

    package enum Wiggle: Equatable { case turn(clockwise: Bool), angle(Double), forward, backward }
    package enum ReplaceStyle: Equatable { case downUp, upUp, offUp }

    package var kind: Kind
    package var speed: Double
    /// How many times it runs; nil is for ever.
    package var count: Int?
    package var delay: Double
    package var isContinuous: Bool

    /// `repeats`: nil is as the effect does by itself, 0 for ever.
    package init(kind: Kind, speed: Double = 1, repeats: Int? = nil, delay: Double? = nil, isContinuous: Bool = false) {
        self.kind = kind
        self.speed = min(max(speed, 0.5), 2)
        var ownDelay = 0.0, ownCount = 1
        switch kind {
        case .wiggle, .rotate: ownDelay = 1
        case .pulse: ownCount = 3
        default: break
        }
        count = repeats.map { $0 == 0 ? nil : $0 } ?? ownCount
        self.isContinuous = isContinuous && count == nil
        self.delay = self.isContinuous ? 0 : max(delay ?? ownDelay, 0)
    }

    var cycle: Double {
        switch kind {
        case .bounce: 0.7
        case .pulse, .rotate: 2
        case .variableColor: 4 / 3
        case .scale, .appear: 0.25
        case .disappear: 1 / 6
        case .wiggle: 0.9375
        case .breathe: 3
        case let .replace(style): style == .offUp ? 0.25 : 0.5
        }
    }

    /// How long it runs; nil is for ever.
    var duration: Double? {
        guard let count else { return nil }
        let tail = if case .variableColor = kind { 1.0 / 3 } else { 0.0 }
        return (Double(count) * cycle + Double(count - 1) * delay + tail) / speed
    }

    /// How a symbol looks some time after the effect began. A scale effect starts at `fromScale`.
    func look(after elapsed: Double, fromScale: Double, leftToRight: Bool) -> SymbolLook {
        var look = SymbolLook()
        let t = max(elapsed, 0) * speed, period = cycle + delay
        let done = min((t / period).rounded(.down), 1e9)
        let isOver = count.map { done >= Double($0) } ?? false
        let u = isOver ? cycle : min(t - done * period, cycle), x = u / cycle
        switch kind {
        case let .bounce(down):
            let by = isContinuous ? 0.05 * sin(2 * .pi * t / 0.4425) : swing(u, [(0, 0), (0.2167, 0.25), (0.4333, -0.09), (0.7, 0)])
            look.scale = down ? 1 - by : 1 + by
        case .pulse:
            look.opacity = 0.65 + 0.35 * cos(2 * .pi * x)
        case let .breathe(fades):
            look.scale = 1.1 - 0.1 * cos(2 * .pi * x)
            if fades { look.opacity = 0.65 + 0.35 * cos(2 * .pi * x) }
        case let .variableColor(hides):
            // dim, lighting, lit, dimming: a third of a second each
            let low = hides ? 0 : 0.3, v = (t - done * cycle) * 3
            guard t >= 1.0 / 3, !isOver else { break }
            look.opacity = v < 1 ? low : v < 2 ? between(low, 1, ease(v - 1)) : v < 3 ? 1 : between(1, low, ease(v - 3))
        case let .scale(scale):
            // (shrinking starts later than growing)
            look.scale = between(fromScale, scale, ease(x, scale < fromScale ? 1.55 : 1))
        case let .appear(fromLarge):
            look.opacity = ease(x)
            look.scale = between(fromLarge ? 1.25 : 0.75, 1, ease(x, 0.65))
        case let .disappear(toLarge):
            look.opacity = 1 - ease(x)
            look.scale = between(1, toLarge ? 1.25 : 0.75, ease(x, 1.4))
        case let .wiggle(style):
            let by = isContinuous ? 4.87 * sin(6 * .pi * t)
                : swing(u, [(0, 0), (0.17, 10), (0.335, -8), (0.5, 6), (0.67, -5), (0.9375, 0)])
            var degrees = 0.0
            switch style {
            case let .turn(clockwise):
                look.angle = clockwise ? by : -by
                return look
            case let .angle(angle): degrees = angle
            case .forward: degrees = leftToRight ? 0 : 180
            case .backward: degrees = leftToRight ? 180 : 0
            }
            let distance = by * 0.006, angle = degrees * .pi / 180
            look.offset = CGSize(width: distance * cos(angle), height: distance * sin(angle))
        case let .rotate(clockwise):
            let turn = isContinuous ? (t < 1 ? 90 * t * t : 180 * t - 90) : 360 * rotationCurve(x)
            look.angle = clockwise ? turn : -turn
        case .replace:
            break
        }
        return look
    }

    /// A replacement: the old image goes in the first half, then the new one comes.
    static func replacement(_ style: ReplaceStyle, after elapsed: Double) -> (look: SymbolLook, showsOld: Bool) {
        var look = SymbolLook()
        if style != .offUp, elapsed < 0.25 {
            look.scale = style == .upUp ? between(1, 1.25, ease(elapsed * 4)) : between(1, 0.5, ease(elapsed * 4, 1.55))
            if style == .upUp { look.opacity = 1 - ease(elapsed * 4) }
            return (look, true)
        }
        let x = (style == .offUp ? elapsed : elapsed - 0.25) * 4
        look.scale = between(0.5, 1, ease(x, 0.65))
        look.opacity = ease(x)
        return (look, false)
    }
}

/// 0 to 1 with a slow start and end. An exponent above 1 starts later, below 1 sooner.
private func ease(_ x: Double, _ exponent: Double = 1) -> Double {
    let s = sin(.pi / 2 * pow(min(max(x, 0), 1), exponent))
    return s * s
}

private func between(_ a: Double, _ b: Double, _ p: Double) -> Double { a + (b - a) * p }

/// A swing through values at given times, eased between them.
private func swing(_ t: Double, _ keys: [(time: Double, value: Double)]) -> Double {
    for (a, b) in zip(keys, keys.dropFirst()) where t < b.time {
        return between(a.value, b.value, ease((t - a.time) / (b.time - a.time)))
    }
    return keys.last!.value
}

/// A quarter in at 0.25 on both, out flat: the timing curve rotation follows.
private func rotationCurve(_ x: Double) -> Double {
    var low = 0.0, high = 1.0, u = x
    for _ in 0 ..< 24 {
        let v = 1 - u
        if 3 * v * v * u * 0.25 + 3 * v * u * u * 0.25 + u * u * u < x { low = u } else { high = u }
        u = (low + high) / 2
    }
    let v = 1 - u
    return 3 * v * v * u * 0.25 + 3 * v * u * u + u * u * u
}

/// How a symbol looks: about its centre, angles clockwise in degrees, the offset in heights of it
/// (so that an effect doesn't depend on the layout, which depends on the image it shows).
struct SymbolLook: Equatable, GeometryEffect {
    var opacity = 1.0
    var scale = 1.0
    var angle = 0.0
    var offset = CGSize.zero

    static var _affectsLayout: Bool { false }
    typealias AnimatableData = EmptyAnimatableData

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: size.width / 2 + offset.width * size.height,
                                                y: size.height / 2 + offset.height * size.height)
            .rotated(by: angle * .pi / 180)
            .scaledBy(x: max(scale, 0.0001), y: max(scale, 0.0001))
            .translatedBy(x: -size.width / 2, y: -size.height / 2))
    }
}

/// A symbolEffect modifier's effect, and what turns it on.
package struct _FinchSymbolEffectRequest {
    enum Trigger {
        /// On while true.
        case active(Bool)
        /// Runs once each time the value changes.
        case value(_FinchTrigger)
        /// Runs once each time it becomes true.
        case condition(Bool)
    }

    var effect: _FinchSymbolEffect
    var trigger: Trigger

    package init(_ effect: _FinchSymbolEffect, isActive: Bool) { (self.effect, trigger) = (effect, .active(isActive)) }
    package init(_ effect: _FinchSymbolEffect, value: some Equatable) { (self.effect, trigger) = (effect, .value(_FinchTrigger(value))) }
    package init(_ effect: _FinchSymbolEffect, condition: Bool) { (self.effect, trigger) = (effect, .condition(condition)) }
}

/// The requests on the views around, the nearest last.
struct SymbolEffectsInput: ViewInput {
    static let defaultValue: [Attribute<_FinchSymbolEffectRequest>] = []
    static func valuesEqual(_ a: [Attribute<_FinchSymbolEffectRequest>], _ b: [Attribute<_FinchSymbolEffectRequest>]) -> Bool { a == b }

    /// Whether the app has made a symbol replacement: only then can an image need to watch for one.
    nonisolated(unsafe) static var hasReplacements = false
}

extension _GraphInputs {
    /// Adds an effect a modifier asks for.
    package mutating func _finchAddSymbolEffect<Modifier>(_ modifier: _GraphValue<Modifier>,
                                                          _ request: @escaping (Modifier) -> _FinchSymbolEffectRequest) {
        self[SymbolEffectsInput.self].append(Attribute(RequestRule(modifier: modifier.value, make: request)))
    }

    /// Takes the effects around away while a modifier says so.
    package mutating func _finchRemoveSymbolEffects<Modifier>(_ modifier: _GraphValue<Modifier>, _ isEnabled: @escaping (Modifier) -> Bool) {
        self[SymbolEffectsInput.self] = self[SymbolEffectsInput.self].map {
            Attribute(RemovalRule(request: $0, modifier: modifier.value, isEnabled: isEnabled))
        }
    }
}

/// The request a modifier makes, read again only as the modifier changes.
private struct RequestRule<Modifier>: Rule {
    @Attribute var modifier: Modifier
    var make: (Modifier) -> _FinchSymbolEffectRequest
    var value: _FinchSymbolEffectRequest { make(modifier) }
}

private struct RemovalRule<Modifier>: Rule {
    @Attribute var request: _FinchSymbolEffectRequest
    @Attribute var modifier: Modifier
    var isEnabled: (Modifier) -> Bool

    var value: _FinchSymbolEffectRequest {
        var request = request
        if isEnabled(modifier) { request.trigger = .active(false) }
        return request
    }
}

extension ContentTransition {
    package static func _finchSymbolReplace(_ style: _FinchSymbolEffect.ReplaceStyle, speed: Double) -> ContentTransition {
        SymbolEffectsInput.hasReplacements = true
        return ContentTransition(storage: .symbolReplace(.init(style: style, speed: speed)))
    }
}

extension Image {
    /// Whether it is a system symbol, resized, coloured or as it is.
    var isSymbol: Bool {
        var provider = Mirror(reflecting: provider).descendant("base")
        while let current = provider {
            if let named = current as? NamedImageProvider {
                if case .system = named.location { return true }
                return false
            }
            guard let base = Mirror(reflecting: current).descendant("base") as? Image else { return false }
            provider = Mirror(reflecting: base.provider).descendant("base")
        }
        return false
    }

    /// The image under the effects around it, or nil when there are none.
    nonisolated static func _finchMakeEffects(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs? {
        let requests = inputs[SymbolEffectsInput.self]
        guard !requests.isEmpty || SymbolEffectsInput.hasReplacements else { return nil }
        let state = Attribute(SymbolEffectsRule(image: view.value, environment: inputs.environment, time: inputs.time,
                                                phase: inputs.viewPhase, requests: requests))
        let look = state[offset: { .of(&$0.look) }]
        let opacity = state[offset: { .of(&$0.opacity) }]
        let image = _GraphValue(state[offset: { .of(&$0.image) }])
        return _OpacityEffect.makeDebuggableView(modifier: _GraphValue(opacity), inputs: inputs) { _, inputs in
            SymbolLook._makeView(modifier: _GraphValue(look), inputs: inputs) { _, inputs in
                Image._finchMakeImage(view: image, inputs: inputs)
            }
        }
    }
}

private struct SymbolEffectsState {
    var image: Image
    var look = SymbolLook()
    var opacity = _OpacityEffect(opacity: 1)
}

private struct SymbolEffectsRule: StatefulRule {
    typealias Value = SymbolEffectsState

    @Attribute var image: Image
    @Attribute var environment: EnvironmentValues
    @Attribute var time: Time
    @Attribute var phase: _GraphInputs.Phase
    var requests: [Attribute<_FinchSymbolEffectRequest>]

    /// One request's place: whether it is on, and its effect's run.
    struct Run {
        var trigger: _FinchSymbolEffectRequest.Trigger
        var effect: _FinchSymbolEffect
        var start: Time?
        var fromScale = 1.0
        /// What a scale or a disappearance leaves.
        var scale = 1.0
        var isHidden = false
    }

    var runs: [Run] = []
    var shown: Image?
    var old: (image: Image, effect: _SymbolEffect.ReplaceConfiguration, start: Time)?
    var resetSeed: UInt32 = 0

    init(image: Attribute<Image>, environment: Attribute<EnvironmentValues>, time: Attribute<Time>,
         phase: Attribute<_GraphInputs.Phase>, requests: [Attribute<_FinchSymbolEffectRequest>]) {
        _image = image
        _environment = environment
        _time = time
        _phase = phase
        self.requests = requests
    }

    /// Starts, keeps or stops a request's effect as its trigger says now.
    private mutating func update(_ index: Int, _ request: _FinchSymbolEffectRequest, isFirst: Bool) {
        var run = runs[index]
        run.trigger = request.trigger
        switch (isFirst ? nil : runs[index].trigger, request.trigger) {
        case let (.value(was), .value(now)) where !was.matches(now.value):
            run.start = time
        case (.condition(false), .condition(true)):
            run.start = time
        case let (was, .active(isOn)):
            let wasOn = if case .active(true) = was { true } else { false }
            // (a changed effect starts anew)
            guard isOn != wasOn || isOn && run.effect != request.effect || isFirst else { break }
            let isStateful: Bool
            run.fromScale = run.scale
            switch request.effect.kind {
            case let .scale(scale):
                run.scale = isOn ? scale : 1
                isStateful = true
            case .disappear:
                run.isHidden = isOn
                isStateful = true
            case .appear:
                run.isHidden = !isOn
                isStateful = true
            default: isStateful = false
            }
            run.effect = request.effect
            if isStateful {
                // off, it goes back; as the view appears, its state is there already
                if case .scale = request.effect.kind { run.effect.kind = .scale(run.scale) }
                else if case let .appear(large) = request.effect.kind, !isOn { run.effect.kind = .disappear(toLarge: large) }
                else if case let .disappear(large) = request.effect.kind, !isOn { run.effect.kind = .appear(fromLarge: large) }
                run.start = isFirst ? nil : time
            } else {
                run.start = isOn ? time : nil
            }
            runs[index] = run
            return
        default:
            break
        }
        run.effect = request.effect
        runs[index] = run
    }

    mutating func updateValue() {
        if phase.resetSeed != resetSeed {
            resetSeed = phase.resetSeed
            runs = []
            shown = nil
            old = nil
        }
        let image = image
        var state = SymbolEffectsState(image: image)
        defer { value = state }
        guard image.isSymbol else {
            shown = nil
            return
        }
        var isRunning = false
        let isFirst = runs.isEmpty
        for (index, request) in requests.enumerated() {
            let request = request.value
            if isFirst { runs.append(Run(trigger: request.trigger, effect: request.effect)) }
            update(index, request, isFirst: isFirst)
            var run = runs[index]
            var look = SymbolLook()
            if let start = run.start {
                let elapsed = time.seconds - start.seconds
                if let duration = run.effect.duration, elapsed >= duration {
                    run.start = nil
                    runs[index] = run
                } else {
                    isRunning = true
                    look = run.effect.look(after: elapsed, fromScale: run.fromScale,
                                           leftToRight: environment.layoutDirection == .leftToRight)
                }
            }
            if run.start == nil {
                look.scale = run.scale
                look.opacity = run.isHidden ? 0 : 1
            }
            state.look.scale *= look.scale
            state.look.opacity *= look.opacity
            state.look.angle += look.angle
            state.look.offset.width += look.offset.width
            state.look.offset.height += look.offset.height
        }
        if SymbolEffectsInput.hasReplacements {
            if let shown, shown != image, case let .symbolReplace(replacement) = environment.contentTransition.storage {
                old = (shown, replacement, time)
            }
            shown = image
            if let old {
                let elapsed = (time.seconds - old.start.seconds) * min(max(old.effect.speed, 0.5), 2)
                if elapsed < (old.effect.style == .offUp ? 0.25 : 0.5) {
                    isRunning = true
                    let (look, showsOld) = _FinchSymbolEffect.replacement(old.effect.style, after: elapsed)
                    state.look.scale *= look.scale
                    state.look.opacity *= look.opacity
                    if showsOld { state.image = old.image }
                } else {
                    self.old = nil
                }
            }
        }
        state.opacity = _OpacityEffect(opacity: state.look.opacity)
        if isRunning { CoreGlue.shared.nextUpdate(nextTime: time, interval: 0, reason: nil) }
    }
}
