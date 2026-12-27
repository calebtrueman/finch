// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Sliders with ticks, a neutral value and bounds a value can be set in, from macOS 26.

import AppKit
public import Foundation
public import SwiftUICore

@available(macOS 26.0, *)
public protocol SliderTickContent<Value> {
    associatedtype Value: BinaryFloatingPoint
    associatedtype Body: RandomAccessCollection where Body.Element == SliderTick<Value>
    var body: Body { get }
}

/// A mark at a value of a slider.
@available(macOS 26.0, *)
public struct SliderTick<V>: SliderTickContent, Identifiable, Comparable where V: BinaryFloatingPoint {
    public typealias Value = V
    public typealias Body = [SliderTick<V>]

    public struct ID: Hashable {
        var value: V
    }

    let value: V
    let label: AnyView?

    public init(_ value: V) { (self.value, label) = (value, nil) }

    public init(_ value: V, @ViewBuilder label: () -> some View) { (self.value, self.label) = (value, AnyView(label())) }

    public var id: ID { ID(value: value) }

    public static func < (lhs: SliderTick<V>, rhs: SliderTick<V>) -> Bool { lhs.value < rhs.value }
    public static func == (lhs: SliderTick<V>, rhs: SliderTick<V>) -> Bool { lhs.value == rhs.value }

    public var body: Body { [self] }
}

@available(macOS 26.0, *)
extension SliderTick {
    public init(_ titleKey: LocalizedStringKey, _ value: V) { self.init(value) { Text(titleKey) } }

    @_disfavoredOverload
    public init(_ titleResource: LocalizedStringResource, _ value: V) { self.init(value) { Text(titleResource) } }

    @_disfavoredOverload
    public init<S>(_ title: S, _ value: V) where S: StringProtocol { self.init(value) { Text(title) } }
}

@available(*, unavailable) extension SliderTick.ID: Sendable {}
@available(*, unavailable) extension SliderTick: Sendable {}

@available(macOS 26.0, *)
@resultBuilder
public struct SliderTickBuilder<V> where V: BinaryFloatingPoint {
    public static func buildBlock() -> some SliderTickContent<V> { TupleSliderTickContent<V, ()>(()) }
    public static func buildBlock(_ content: some SliderTickContent<V>) -> some SliderTickContent<V> { content }
    public static func buildExpression(_ content: some SliderTickContent<V>) -> some SliderTickContent<V> { content }
    public static func buildIf(_ content: some SliderTickContent<V>) -> some SliderTickContent<V> { content }

    public static func buildEither<T, F>(first: T) -> _ConditionalContent<T, F>
        where V == T.Value, T: SliderTickContent, F: SliderTickContent, T.Body == F.Body {
        _ConditionalContent(__storage: .trueContent(first))
    }

    public static func buildEither<T, F>(second: F) -> _ConditionalContent<T, F>
        where V == T.Value, T: SliderTickContent, F: SliderTickContent, T.Body == F.Body {
        _ConditionalContent(__storage: .falseContent(second))
    }
}

@available(*, unavailable) extension SliderTickBuilder: Sendable {}

@available(macOS 26.0, *)
extension SliderTickBuilder {
    public static func buildBlock<C0, C1>(_ c0: C0, _ c1: C1) -> some SliderTickContent<V>
        where V == C0.Value, C0: SliderTickContent, C1: SliderTickContent,
        C0.Value == C1.Value {
        TupleSliderTickContent((c0, c1))
    }

    public static func buildBlock<C0, C1, C2>(_ c0: C0, _ c1: C1, _ c2: C2) -> some SliderTickContent<V>
        where V == C0.Value, C0: SliderTickContent, C1: SliderTickContent, C2: SliderTickContent,
        C0.Value == C1.Value, C1.Value == C2.Value {
        TupleSliderTickContent((c0, c1, c2))
    }

    public static func buildBlock<C0, C1, C2, C3>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3) -> some SliderTickContent<V>
        where V == C0.Value, C0: SliderTickContent, C1: SliderTickContent, C2: SliderTickContent, C3: SliderTickContent,
        C0.Value == C1.Value, C1.Value == C2.Value, C2.Value == C3.Value {
        TupleSliderTickContent((c0, c1, c2, c3))
    }

    public static func buildBlock<C0, C1, C2, C3, C4>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4) -> some SliderTickContent<V>
        where V == C0.Value, C0: SliderTickContent, C1: SliderTickContent, C2: SliderTickContent, C3: SliderTickContent, C4: SliderTickContent,
        C0.Value == C1.Value, C1.Value == C2.Value, C2.Value == C3.Value, C3.Value == C4.Value {
        TupleSliderTickContent((c0, c1, c2, c3, c4))
    }

    public static func buildBlock<C0, C1, C2, C3, C4, C5>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5) -> some SliderTickContent<V>
        where V == C0.Value, C0: SliderTickContent, C1: SliderTickContent, C2: SliderTickContent, C3: SliderTickContent, C4: SliderTickContent, C5: SliderTickContent,
        C0.Value == C1.Value, C1.Value == C2.Value, C2.Value == C3.Value, C3.Value == C4.Value, C4.Value == C5.Value {
        TupleSliderTickContent((c0, c1, c2, c3, c4, c5))
    }

    public static func buildBlock<C0, C1, C2, C3, C4, C5, C6>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5, _ c6: C6) -> some SliderTickContent<V>
        where V == C0.Value, C0: SliderTickContent, C1: SliderTickContent, C2: SliderTickContent, C3: SliderTickContent, C4: SliderTickContent, C5: SliderTickContent, C6: SliderTickContent,
        C0.Value == C1.Value, C1.Value == C2.Value, C2.Value == C3.Value, C3.Value == C4.Value, C4.Value == C5.Value, C5.Value == C6.Value {
        TupleSliderTickContent((c0, c1, c2, c3, c4, c5, c6))
    }

    public static func buildBlock<C0, C1, C2, C3, C4, C5, C6, C7>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5, _ c6: C6, _ c7: C7) -> some SliderTickContent<V>
        where V == C0.Value, C0: SliderTickContent, C1: SliderTickContent, C2: SliderTickContent, C3: SliderTickContent, C4: SliderTickContent, C5: SliderTickContent, C6: SliderTickContent, C7: SliderTickContent,
        C0.Value == C1.Value, C1.Value == C2.Value, C2.Value == C3.Value, C3.Value == C4.Value, C4.Value == C5.Value, C5.Value == C6.Value, C6.Value == C7.Value {
        TupleSliderTickContent((c0, c1, c2, c3, c4, c5, c6, c7))
    }

    public static func buildBlock<C0, C1, C2, C3, C4, C5, C6, C7, C8>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5, _ c6: C6, _ c7: C7, _ c8: C8) -> some SliderTickContent<V>
        where V == C0.Value, C0: SliderTickContent, C1: SliderTickContent, C2: SliderTickContent, C3: SliderTickContent, C4: SliderTickContent, C5: SliderTickContent, C6: SliderTickContent, C7: SliderTickContent, C8: SliderTickContent,
        C0.Value == C1.Value, C1.Value == C2.Value, C2.Value == C3.Value, C3.Value == C4.Value, C4.Value == C5.Value, C5.Value == C6.Value, C6.Value == C7.Value, C7.Value == C8.Value {
        TupleSliderTickContent((c0, c1, c2, c3, c4, c5, c6, c7, c8))
    }

    public static func buildBlock<C0, C1, C2, C3, C4, C5, C6, C7, C8, C9>(_ c0: C0, _ c1: C1, _ c2: C2, _ c3: C3, _ c4: C4, _ c5: C5, _ c6: C6, _ c7: C7, _ c8: C8, _ c9: C9) -> some SliderTickContent<V>
        where V == C0.Value, C0: SliderTickContent, C1: SliderTickContent, C2: SliderTickContent, C3: SliderTickContent, C4: SliderTickContent, C5: SliderTickContent, C6: SliderTickContent, C7: SliderTickContent, C8: SliderTickContent, C9: SliderTickContent,
        C0.Value == C1.Value, C1.Value == C2.Value, C2.Value == C3.Value, C3.Value == C4.Value, C4.Value == C5.Value, C5.Value == C6.Value, C6.Value == C7.Value, C7.Value == C8.Value, C8.Value == C9.Value {
        TupleSliderTickContent((c0, c1, c2, c3, c4, c5, c6, c7, c8, c9))
    }
}

@available(macOS 26.0, *)
@frozen
public struct TupleSliderTickContent<V, T>: SliderTickContent where V: BinaryFloatingPoint {
    public typealias Value = V
    public typealias TicksCollection = [SliderTick<V>]
    public var value: T

    @usableFromInline
    init(_ value: T) { self.value = value }

    public var body: [SliderTick<V>] {
        Mirror(reflecting: value).children.flatMap { child -> [SliderTick<V>] in
            (child.value as? any SliderTickContent<V>).map { _finchTicks($0) } ?? []
        }
    }
}

@available(*, unavailable) extension TupleSliderTickContent: Sendable {}

@available(macOS 26.0, *)
private func _finchTicks<V, C: SliderTickContent<V>>(_ content: C) -> [SliderTick<V>] { Array(content.body) }

/// A tick, or several, for each element.
@available(macOS 26.0, *)
public struct SliderTickContentForEach<Data, ID, Content>: SliderTickContent
    where Data: RandomAccessCollection, ID: Hashable, Content: SliderTickContent {
    public typealias Value = Content.Value
    public typealias Body = [SliderTick<Value>]
    var data: Data
    var content: (Data.Element) -> Content

    nonisolated public init<V>(_ data: Data, id: KeyPath<Data.Element, ID>, @SliderTickBuilder<V> content: @escaping (Data.Element) -> Content)
        where V == Data.Element, Data.Element == Content.Value {
        (self.data, self.content) = (data, content)
    }

    nonisolated public init<V>(_ data: Data, @SliderTickBuilder<V> content: @escaping (Data.Element) -> Content)
        where ID == V.ID, V: Identifiable, V == Data.Element, Data.Element == Content.Value {
        (self.data, self.content) = (data, content)
    }

    nonisolated public init<V>(_ data: Range<Int>, @SliderTickBuilder<V> content: @escaping (Range<Int>.Element) -> Content)
        where Data == Range<Int>, V == Content.Value {
        (self.data, self.content) = (data, content)
    }

    public var body: [SliderTick<Value>] { data.flatMap { Array(content($0).body) } }
}

@available(*, unavailable) extension SliderTickContentForEach: Sendable {}

@available(macOS 26.0, *)
extension _ConditionalContent: SliderTickContent
    where TrueContent: SliderTickContent, FalseContent: SliderTickContent, TrueContent.Body == FalseContent.Body {
    public typealias Value = TrueContent.Value
    public typealias Body = TrueContent.Body

    public var body: TrueContent.Body {
        switch storage {
        case let .trueContent(content): content.body
        case let .falseContent(content): content.body
        }
    }
}

@available(macOS 26.0, *)
extension Optional: SliderTickContent where Wrapped: SliderTickContent {
    public typealias Value = Wrapped.Value
    public typealias TicksCollection = [SliderTick<Wrapped.Value>]
    public typealias Body = TicksCollection

    public var body: TicksCollection { map { Array($0.body) } ?? [] }
}

// MARK: - The slider

/// What these sliders have besides a value and labels, in fractions of the track.
struct _FinchSliderExtras {
    var ticks: [(place: Double, label: AnyView?)] = []
    /// Room for ticks, which a slider with steps has without any.
    var hasTicks: Bool
    var neutral: Double?
}

@available(macOS 26.0, *)
extension Slider {
    /// Another slider's, with a value kept in its enabled bounds.
    private init<V>(value: Binding<V>, in bounds: ClosedRange<V>, step: V.Stride?, neutral: V?, enabled: ClosedRange<V>?, ticks: [SliderTick<V>],
                    label: Label, minimum: ValueLabel, maximum: ValueLabel, onEditingChanged: @escaping (Bool) -> Void)
        where V: BinaryFloatingPoint, V.Stride: BinaryFloatingPoint {
        let length = Double(bounds.upperBound - bounds.lowerBound)
        func place(_ value: V) -> Double { length > 0 ? min(max(Double(value - bounds.lowerBound) / length, 0), 1) : 0 }
        let kept = enabled.map { enabled in
            Binding(get: { value.wrappedValue }, set: { new, transaction in
                value.transaction(transaction).wrappedValue = min(max(new, enabled.lowerBound), enabled.upperBound)
            })
        } ?? value
        self.init(value: kept, in: bounds, step: step, onEditingChanged: onEditingChanged, minimumValueLabel: minimum,
                  maximumValueLabel: maximum, customMinMaxValueLabels: ValueLabel.self != EmptyView.self, label: label)
        _finchExtras = _FinchSliderExtras(ticks: ticks.map { (place($0.value), $0.label) }, hasTicks: !ticks.isEmpty || step != nil,
                                          neutral: neutral.map(place))
    }

    nonisolated public init<V>(value: Binding<V>, in bounds: ClosedRange<V> = 0...1, neutralValue: V? = nil, enabledBounds: ClosedRange<V>? = nil,
                               @ViewBuilder label: () -> Label, @ViewBuilder currentValueLabel: () -> some View = { EmptyView() },
                               @ViewBuilder minimumValueLabel: () -> ValueLabel = { EmptyView() },
                               @ViewBuilder maximumValueLabel: () -> ValueLabel = { EmptyView() },
                               onEditingChanged: @escaping (Bool) -> Void = { _ in })
        where V: BinaryFloatingPoint, V.Stride: BinaryFloatingPoint {
        self.init(value: value, in: bounds, step: nil, neutral: neutralValue, enabled: enabledBounds, ticks: [], label: label(),
                  minimum: minimumValueLabel(), maximum: maximumValueLabel(), onEditingChanged: onEditingChanged)
    }

    nonisolated public init<V>(value: Binding<V>, in bounds: ClosedRange<V> = 0...1, neutralValue: V? = nil, enabledBounds: ClosedRange<V>? = nil,
                               @ViewBuilder label: () -> Label, @ViewBuilder currentValueLabel: () -> some View = { EmptyView() },
                               @ViewBuilder minimumValueLabel: () -> ValueLabel = { EmptyView() },
                               @ViewBuilder maximumValueLabel: () -> ValueLabel = { EmptyView() },
                               @SliderTickBuilder<V> ticks: () -> some SliderTickContent<V>,
                               onEditingChanged: @escaping (Bool) -> Void = { _ in }) where V.Stride: BinaryFloatingPoint {
        self.init(value: value, in: bounds, step: nil, neutral: neutralValue, enabled: enabledBounds, ticks: Array(ticks().body), label: label(),
                  minimum: minimumValueLabel(), maximum: maximumValueLabel(), onEditingChanged: onEditingChanged)
    }

    nonisolated public init<V>(value: Binding<V>, in bounds: ClosedRange<V>, step: V.Stride = 1, neutralValue: V? = nil,
                               enabledBounds: ClosedRange<V>? = nil,
                               @ViewBuilder label: () -> Label, @ViewBuilder currentValueLabel: () -> some View = { EmptyView() },
                               @ViewBuilder minimumValueLabel: () -> ValueLabel = { EmptyView() },
                               @ViewBuilder maximumValueLabel: () -> ValueLabel = { EmptyView() },
                               tick: (V) -> SliderTick<V>? = { _ in nil },
                               onEditingChanged: @escaping (Bool) -> Void = { _ in })
        where V: BinaryFloatingPoint, V.Stride: BinaryFloatingPoint {
        var ticks: [SliderTick<V>] = []
        var value_ = bounds.lowerBound, index: V.Stride = 0
        while value_ <= bounds.upperBound, step > 0 {
            if let tick = tick(value_) { ticks.append(tick) }
            index += 1
            value_ = bounds.lowerBound.advanced(by: step * index)
        }
        self.init(value: value, in: bounds, step: step, neutral: neutralValue, enabled: enabledBounds, ticks: ticks, label: label(),
                  minimum: minimumValueLabel(), maximum: maximumValueLabel(), onEditingChanged: onEditingChanged)
    }
}

/// The marks and their labels, under a slider's track.
struct _FinchSliderTicks: View {
    var ticks: [(place: Double, label: AnyView?)]
    /// The track ends half a knob from the slider's ends.
    private let end: CGFloat = 8

    var body: some View {
        ZStack(alignment: .top) {
            GeometryReader { proxy in
                ForEach(Array(ticks.enumerated()), id: \.offset) { _, tick in
                    Capsule().fill(Color.secondary).frame(width: 1, height: 4)
                        .position(x: end + tick.place * (proxy.size.width - 2 * end), y: 2)
                    if let label = tick.label {
                        label.font(.caption).fixedSize().position(x: end + tick.place * (proxy.size.width - 2 * end), y: 11)
                    }
                }
            }
        }
        .frame(height: ticks.contains { $0.label != nil } ? 17 : 4)
    }
}

private struct SliderThumbKey: EnvironmentKey {
    static let defaultValue = Visibility.automatic
}

extension EnvironmentValues {
    var _finchSliderThumb: Visibility {
        get { self[SliderThumbKey.self] }
        set { self[SliderThumbKey.self] = newValue }
    }
}

extension View {
    @available(macOS 26.0, *)
    nonisolated public func sliderThumbVisibility(_ visibility: Visibility) -> some View {
        environment(\._finchSliderThumb, visibility)
    }
}

/// A slider as only its track, filled to the value, which is dragged itself.
struct _FinchThumblessSlider: View {
    @Binding var value: Double
    var neutral: Double
    var onEditingChanged: (Bool) -> Void
    @State private var isEditing = false

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width, low = min(value, neutral), high = max(value, neutral)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.1))
                Capsule().fill(Color.accentColor).frame(width: (high - low) * width).offset(x: low * width)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                if !isEditing {
                    isEditing = true
                    onEditingChanged(true)
                }
                value = min(max(drag.location.x / max(width, 1), 0), 1)
            }.onEnded { _ in
                isEditing = false
                onEditingChanged(false)
            })
        }
        .frame(height: 6)
    }
}
