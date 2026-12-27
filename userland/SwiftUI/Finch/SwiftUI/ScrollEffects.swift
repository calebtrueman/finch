// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Following a scroll view: transitions as views come and go at its edges, frames relative to
// its size, what of it shows, and the phases of its scrolling.

public import Foundation
public import SwiftUICore

// MARK: - Transitions

@available(OpenSwiftUI_v5_0, *)
@frozen
public enum ScrollTransitionPhase: Hashable, Sendable, BitwiseCopyable {
    case topLeading
    case identity
    case bottomTrailing

    public var isIdentity: Bool { self == .identity }

    public var value: Double {
        switch self {
        case .topLeading: -1
        case .identity: 0
        case .bottomTrailing: 1
        }
    }
}

@available(OpenSwiftUI_v5_0, *)
public struct ScrollTransitionConfiguration: Sendable {
    enum Kind: Sendable {
        case identity
        case animated(Animation)
        case interactive(UnitCurve)
    }

    var kind: Kind
    var threshold: Threshold

    public static func animated(_ animation: Animation = .default) -> ScrollTransitionConfiguration {
        ScrollTransitionConfiguration(kind: .animated(animation), threshold: .visible(0.5))
    }

    public static let animated: ScrollTransitionConfiguration = .animated()

    public static func interactive(timingCurve: UnitCurve = .easeInOut) -> ScrollTransitionConfiguration {
        ScrollTransitionConfiguration(kind: .interactive(timingCurve), threshold: .visible)
    }

    public static let interactive: ScrollTransitionConfiguration = .interactive()
    public static let identity = ScrollTransitionConfiguration(kind: .identity, threshold: .visible)

    public func animation(_ animation: Animation) -> ScrollTransitionConfiguration {
        guard case .animated = kind else { return self }
        return ScrollTransitionConfiguration(kind: .animated(animation), threshold: threshold)
    }

    public func threshold(_ threshold: Threshold) -> ScrollTransitionConfiguration {
        ScrollTransitionConfiguration(kind: kind, threshold: threshold)
    }

    /// How far past an edge a view starts and ends its transition: from where less than this much of
    /// it shows to where nothing does.
    public struct Threshold: Sendable {
        indirect enum Kind: Sendable {
            case visible(amount: Double, inset: Double)
            case centered
            case mixed(Kind, Kind, Double)

            func length(view: CGFloat, container: CGFloat) -> CGFloat {
                switch self {
                case let .visible(amount, inset): amount * view + inset
                case .centered: (container + view) / 2
                case let .mixed(a, b, amount):
                    a.length(view: view, container: container) * (1 - amount) + b.length(view: view, container: container) * amount
                }
            }

            func inset(by distance: Double) -> Kind {
                switch self {
                case let .visible(amount, inset): .visible(amount: amount, inset: inset + distance)
                case .centered: self  // (as Apple's: a view is in the middle or it isn't)
                case let .mixed(a, b, amount): .mixed(a.inset(by: distance), b.inset(by: distance), amount)
                }
            }
        }

        var kind: Kind

        public static let visible = Threshold(kind: .visible(amount: 1, inset: 0))
        public static let hidden = Threshold(kind: .visible(amount: 0, inset: 0))
        public static var centered: Threshold { Threshold(kind: .centered) }
        public static func visible(_ amount: Double) -> Threshold { Threshold(kind: .visible(amount: amount, inset: 0)) }

        public func interpolated(towards other: Threshold, amount: Double) -> Threshold {
            Threshold(kind: .mixed(kind, other.kind, amount))
        }

        public func inset(by distance: Double) -> Threshold { Threshold(kind: kind.inset(by: distance)) }

        /// How far a view is through its transition with this much of its way past the edge left: 0 before
        /// it starts, 1 with nothing of the view left.
        func progress(left: CGFloat, view: CGFloat, container: CGFloat) -> Double {
            let length = kind.length(view: view, container: container)
            return length > 0 ? min(max(1 - left / length, 0), 1) : left < 0 ? 1 : 0
        }
    }
}

@available(OpenSwiftUI_v5_0, *)
extension View {
    nonisolated public func scrollTransition(
        _ configuration: ScrollTransitionConfiguration = .interactive, axis: Axis? = nil,
        transition: @escaping @Sendable (EmptyVisualEffect, ScrollTransitionPhase) -> some VisualEffect
    ) -> some View {
        scrollTransition(topLeading: configuration, bottomTrailing: configuration, axis: axis, transition: transition)
    }

    nonisolated public func scrollTransition(
        topLeading: ScrollTransitionConfiguration, bottomTrailing: ScrollTransitionConfiguration, axis: Axis? = nil,
        transition: @escaping @Sendable (EmptyVisualEffect, ScrollTransitionPhase) -> some VisualEffect
    ) -> some View {
        modifier(_FinchScrollTransition(topLeading: topLeading, bottomTrailing: bottomTrailing, axis: axis, transition: transition))
    }
}

private struct _FinchScrollTransition<Effect: VisualEffect>: ViewModifier {
    var topLeading: ScrollTransitionConfiguration
    var bottomTrailing: ScrollTransitionConfiguration
    var axis: Axis?
    var transition: @Sendable (EmptyVisualEffect, ScrollTransitionPhase) -> Effect
    @Environment(\._finchScrollAxes) private var scrollAxes
    /// The phase of animated edges, and whether the first was seen (which isn't animated).
    @State private var phase: ScrollTransitionPhase = .identity
    @State private var isPlaced = false

    /// The edge the view is at, and how far through its transition.
    private static func place(_ proxy: GeometryProxy, axis: Axis?, scrollAxes: Axis.Set, topLeading: ScrollTransitionConfiguration,
                              bottomTrailing: ScrollTransitionConfiguration) -> (ScrollTransitionPhase, Double) {
        guard !scrollAxes.isEmpty else { return (.identity, 0) }
        guard let place = proxy._finchScrollPlace(axis ?? (scrollAxes.contains(.vertical) ? .vertical : .horizontal)) else {
            return (.bottomTrailing, 1)  // (as Apple's along an axis nothing scrolls on)
        }
        let view = place.end - place.start
        // Nothing to go through is all gone through, when interactive.
        for edge in [topLeading, bottomTrailing] {
            if case .interactive = edge.kind, edge.threshold.kind.length(view: view, container: place.length) <= 0 {
                return (.bottomTrailing, 1)
            }
        }
        let start = topLeading.threshold.progress(left: place.end, view: view, container: place.length)
        let end = bottomTrailing.threshold.progress(left: place.length - place.start, view: view, container: place.length)
        return start > end ? (.topLeading, start) : end > 0 ? (.bottomTrailing, end) : (.identity, 0)
    }

    private func configuration(_ phase: ScrollTransitionPhase) -> ScrollTransitionConfiguration.Kind {
        switch phase {
        case .topLeading: topLeading.kind
        case .bottomTrailing: bottomTrailing.kind
        case .identity: .identity
        }
    }

    private var isAnimated: Bool {
        if case .animated = topLeading.kind { return true }
        if case .animated = bottomTrailing.kind { return true }
        return false
    }

    func body(content: Content) -> some View {
        let axis = axis, scrollAxes = scrollAxes, topLeading = topLeading, bottomTrailing = bottomTrailing, transition = transition
        let phase = phase
        content
            .modifier(_FinchScrollEffect { proxy in
                let identity = transition(EmptyVisualEffect(), .identity)
                if phase != .identity { return (identity, transition(EmptyVisualEffect(), phase), 1) }
                let (place, amount) = Self.place(proxy, axis: axis, scrollAxes: scrollAxes, topLeading: topLeading, bottomTrailing: bottomTrailing)
                guard case let .interactive(curve) = configuration(place) else { return (identity, identity, 0) }
                return (identity, transition(EmptyVisualEffect(), place), curve.value(at: amount))
            })
            .modifier(_FinchPhaseReader(isEnabled: isAnimated, phase: { proxy in
                let (place, _) = Self.place(proxy, axis: axis, scrollAxes: scrollAxes, topLeading: topLeading, bottomTrailing: bottomTrailing)
                if case .animated = configuration(place) { return place }
                return .identity
            }, changed: { new in
                let edge = configuration(new == .identity ? self.phase : new)
                if isPlaced, case let .animated(animation) = edge {
                    withAnimation(animation) { self.phase = new }
                } else {
                    self.phase = new
                }
                isPlaced = true
            }))
    }
}

private struct _FinchPhaseReader: ViewModifier {
    var isEnabled: Bool
    var phase: (GeometryProxy) -> ScrollTransitionPhase
    var changed: (ScrollTransitionPhase) -> Void

    func body(content: Content) -> some View {
        if isEnabled {
            content.onGeometryChange(for: ScrollTransitionPhase.self, of: phase, action: changed)
        } else {
            content
        }
    }
}

// MARK: - Frames relative to the container

@available(OpenSwiftUI_v5_0, *)
extension View {
    nonisolated public func containerRelativeFrame(_ axes: Axis.Set, alignment: Alignment = .center) -> some View {
        modifier(_FinchContainerRelativeFrame(axes: axes, alignment: alignment) { length, _ in length })
    }

    nonisolated public func containerRelativeFrame(_ axes: Axis.Set, count: Int, span: Int = 1, spacing: CGFloat,
                                                   alignment: Alignment = .center) -> some View {
        modifier(_FinchContainerRelativeFrame(axes: axes, alignment: alignment) { length, _ in
            let one = (length - spacing * CGFloat(count - 1)) / CGFloat(max(count, 1))
            return one * CGFloat(span) + spacing * CGFloat(span - 1)
        })
    }

    nonisolated public func containerRelativeFrame(_ axes: Axis.Set, alignment: Alignment = .center,
                                                   _ length: @escaping (CGFloat, Axis) -> CGFloat) -> some View {
        modifier(_FinchContainerRelativeFrame(axes: axes, alignment: alignment, length: length))
    }
}

// MARK: - What shows

@available(OpenSwiftUI_v6_0, *)
extension View {
    nonisolated public func onScrollVisibilityChange(threshold: Double = 0.5, _ action: @escaping (Bool) -> Void) -> some View {
        onGeometryChange(for: Bool.self, of: { $0._finchVisibleFraction >= threshold }, action: action)
    }

    nonisolated public func onScrollTargetVisibilityChange<ID>(idType: ID.Type, threshold: Double = 0.5,
                                                               _ action: @escaping ([ID]) -> Void) -> some View where ID: Hashable {
        modifier(_FinchTargetVisibilityModifier(threshold: threshold, action: action))
    }
}

/// Asks the scroll view inside which of its targets show.
struct _FinchScrollTargetObserver {
    var report: ([AnyHashable: CGRect], CGRect) -> Void
}

struct _FinchScrollPhaseObserver {
    var report: (ScrollPhase, ScrollPhase, ScrollPhaseChangeContext) -> Void
}

private struct _FinchScrollTargetObserversKey: EnvironmentKey {
    static var defaultValue: [_FinchScrollTargetObserver] { [] }
}

private struct _FinchScrollPhaseObserversKey: EnvironmentKey {
    static var defaultValue: [_FinchScrollPhaseObserver] { [] }
}

extension EnvironmentValues {
    var _finchScrollTargetObservers: [_FinchScrollTargetObserver] {
        get { self[_FinchScrollTargetObserversKey.self] }
        set { self[_FinchScrollTargetObserversKey.self] = newValue }
    }

    var _finchScrollPhaseObservers: [_FinchScrollPhaseObserver] {
        get { self[_FinchScrollPhaseObserversKey.self] }
        set { self[_FinchScrollPhaseObserversKey.self] = newValue }
    }
}

private struct _FinchTargetVisibilityModifier<ID: Hashable>: ViewModifier {
    final class Seen { var ids: [ID]? }

    var threshold: Double
    var action: ([ID]) -> Void
    @State private var seen = Seen()

    func body(content: Content) -> some View {
        let seen = seen, threshold = threshold, action = action
        content.transformEnvironment(\._finchScrollTargetObservers) {
            $0.append(_FinchScrollTargetObserver { targets, visible in
                let ids = targets.compactMap { target -> (ID, CGRect)? in
                    guard let id = target.key.base as? ID, target.value.width > 0, target.value.height > 0 else { return nil }
                    let shown = target.value.intersection(visible)
                    guard !shown.isNull, shown.width * shown.height >= threshold * target.value.width * target.value.height else { return nil }
                    return (id, target.value)
                }.sorted { ($0.1.minY, $0.1.minX) < ($1.1.minY, $1.1.minX) }.map(\.0)
                guard ids != seen.ids, !(seen.ids == nil && ids.isEmpty) else { return }
                seen.ids = ids
                action(ids)
            })
        }
    }
}

// MARK: - Phases

@available(OpenSwiftUI_v6_0, *)
public struct ScrollPhaseChangeContext: Sendable {
    public var geometry: ScrollGeometry { _geometry }
    public var velocity: CGVector? { _velocity }

    var _geometry: ScrollGeometry
    var _velocity: CGVector?
}

@available(OpenSwiftUI_v6_0, *)
extension View {
    nonisolated public func onScrollPhaseChange(_ action: @escaping (_ oldPhase: ScrollPhase, _ newPhase: ScrollPhase) -> Void) -> some View {
        onScrollPhaseChange { old, new, _ in action(old, new) }
    }

    nonisolated public func onScrollPhaseChange(
        _ action: @escaping (_ oldPhase: ScrollPhase, _ newPhase: ScrollPhase, _ context: ScrollPhaseChangeContext) -> Void
    ) -> some View {
        transformEnvironment(\._finchScrollPhaseObservers) { $0.append(_FinchScrollPhaseObserver(report: action)) }
    }
}

// MARK: - Indicators, keyboards and inputs

private struct _FinchFlashIndicatorsKey: EnvironmentKey {
    static var defaultValue: Int { 0 }
}

extension EnvironmentValues {
    /// Changes when the scroll indicators are to be shown for a moment.
    var _finchFlashIndicators: Int {
        get { self[_FinchFlashIndicatorsKey.self] }
        set { self[_FinchFlashIndicatorsKey.self] = newValue }
    }
}

private struct _FinchFlashModifier<Value: Equatable>: ViewModifier {
    var value: Value
    var onAppear: Bool
    @State private var count = 0

    func body(content: Content) -> some View {
        content
            .environment(\._finchFlashIndicators, count)
            .onChange(of: value) { count += 1 }
            .onAppear { if onAppear { count += 1 } }
    }
}

@available(OpenSwiftUI_v5_0, *)
extension View {
    nonisolated public func scrollIndicatorsFlash(trigger value: some Equatable) -> some View {
        modifier(_FinchFlashModifier(value: value, onAppear: false))
    }

    nonisolated public func scrollIndicatorsFlash(onAppear: Bool) -> some View {
        modifier(_FinchFlashModifier(value: 0, onAppear: onAppear))
    }
}

@available(OpenSwiftUI_v4_0, *)
public struct ScrollDismissesKeyboardMode: Hashable, Sendable {
    private enum Guts: Hashable, Sendable { case automatic, immediately, interactively, never }
    private var guts: Guts

    public static var automatic: ScrollDismissesKeyboardMode { .init(guts: .automatic) }
    public static var immediately: ScrollDismissesKeyboardMode { .init(guts: .immediately) }
    public static var interactively: ScrollDismissesKeyboardMode { .init(guts: .interactively) }
    public static var never: ScrollDismissesKeyboardMode { .init(guts: .never) }
}

private struct _FinchScrollDismissesKey: EnvironmentKey {
    static var defaultValue: ScrollDismissesKeyboardMode { .automatic }
}

@available(OpenSwiftUI_v4_0, *)
extension EnvironmentValues {
    /// (a Mac has no keyboard on its screen to dismiss: the mode is only carried)
    public var scrollDismissesKeyboardMode: ScrollDismissesKeyboardMode {
        get { self[_FinchScrollDismissesKey.self] }
        set { self[_FinchScrollDismissesKey.self] = newValue }
    }
}

@available(OpenSwiftUI_v4_0, *)
extension View {
    nonisolated public func scrollDismissesKeyboard(_ mode: ScrollDismissesKeyboardMode) -> some View {
        environment(\.scrollDismissesKeyboardMode, mode)
    }
}

@available(OpenSwiftUI_v6_0, *)
public struct ScrollInputBehavior: Sendable, Equatable {
    private enum Guts: Sendable { case automatic, enabled, disabled }
    private var guts: Guts

    public static let automatic = ScrollInputBehavior(guts: .automatic)
    public static let enabled = ScrollInputBehavior(guts: .enabled)
    public static let disabled = ScrollInputBehavior(guts: .disabled)
}

@available(OpenSwiftUI_v6_0, *)
public struct ScrollInputKind: Sendable, Equatable {
    private enum Guts: Sendable, Equatable { case handGestureShortcut, look(axes: Int8) }
    private var guts: Guts

    public static func == (a: ScrollInputKind, b: ScrollInputKind) -> Bool { a.guts == b.guts }
}

@available(OpenSwiftUI_v6_0, *)
extension View {
    /// (the kinds there are belong to other platforms' inputs)
    @MainActor
    @preconcurrency
    public func scrollInputBehavior(_ behavior: ScrollInputBehavior, for input: ScrollInputKind) -> some View { self }
}

@available(OpenSwiftUI_v6_0, *)
@frozen
public struct AnyScrollTargetBehavior: ScrollTargetBehavior, @unchecked Sendable {
    public var base: any ScrollTargetBehavior

    @inlinable
    public init(_ base: some ScrollTargetBehavior) { self.base = base }

    @inlinable
    public func updateTarget(_ target: inout ScrollTarget, context: AnyScrollTargetBehavior.TargetContext) {
        base.updateTarget(&target, context: context)
    }

    @inlinable
    public func _updateEnvironment(_ env: inout EnvironmentValues, context: _ScrollTargetBehaviorEnvironmentContext) {
        base._updateEnvironment(&env, context: context)
    }
}

@available(macOS 15.4, *)
extension AnyScrollTargetBehavior {
    @inlinable
    public func properties(context: AnyScrollTargetBehavior.PropertiesContext) -> AnyScrollTargetBehavior.Properties {
        base.properties(context: context)
    }
}
