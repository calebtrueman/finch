// SPDX-License-Identifier: MIT OR Apache-2.0
// Axes: what values they mark, and the grid lines, ticks and labels that mark them.
import SwiftUI

// MARK: - What an axis collects

struct AxisPartStyle {
    var foreground: AnyShapeStyle?
    var font: Font??
    var offset = CGSize.zero
}

struct AxisLabelSpec {
    var centered: Bool?
    var anchor: UnitPoint?
    var multiLabelAlignment: Alignment?
    var collision = AxisValueLabelCollisionResolution.automatic
    var offsetsMarks: Bool?
    var orientation = AxisValueLabelOrientation.automatic
    var horizontalSpacing: CGFloat?
    var verticalSpacing: CGFloat?
    var view: AnyView
    /// whether it is only the value's text
    var isText = false
}

enum AxisPart {
    case grid(centered: Bool?, stroke: StrokeStyle?, AxisPartStyle)
    case tick(centered: Bool?, length: AxisTick.Length, stroke: StrokeStyle?, AxisPartStyle)
    case label(AxisLabelSpec, AxisPartStyle)
}

/// One AxisMarks: its values and what marks each.
struct AxisGroup {
    var preset: AxisMarkPreset
    var position: AxisMarkPosition
    var values: [Datum]
    var parts: [[AxisPart]]
}

/// What an axis is along, for the marks to choose their values from.
struct AxisScaleInfo {
    var axis: Axis
    /// the values that the data has
    var low = 0.0, high = 0.0
    var names: [String]?
    var isDate = false
    var isInteger = false
    var spacing = Spacing.linear
    /// whether the domain may grow to the axis's round values
    var rounds = false
    var isEmpty = false
    /// how many times what is seen the domain is, in a chart that scrolls
    var screens = 1.0
}

final class AxisCollector {
    let scale: AxisScaleInfo
    var groups: [AxisGroup] = []
    /// how far the axis's values want the domain to go
    var low: Double, high: Double

    init(_ scale: AxisScaleInfo) {
        self.scale = scale
        low = scale.low
        high = scale.high
    }
}

final class AxisPartCollector { var parts: [AxisPart] = [] }

public struct _AxisContentInputs { let collector: AxisCollector }
public struct _AxisContentOutputs {}

public struct _AxisMarkCollectInputs {}
public struct _AxisMarkCollectOutputs {}
public struct _AxisMarkLayoutInputs {}

public struct _AxisMarkRenderInputs {
    let collector: AxisPartCollector
    let value: AxisValue
    /// the text of a label that has none of its own
    let defaultText: String
    var style = AxisPartStyle()
}

public struct _AxisMarkRenderOutputs {}

// MARK: - The protocols

@_typeEraser(AnyAxisContent) public protocol AxisContent {
    static func _makeAxisContent(_ content: Self, _ inputs: _AxisContentInputs) -> _AxisContentOutputs
}

extension Never: AxisContent {
    public static func _makeAxisContent(_ content: Never, _ inputs: _AxisContentInputs) -> _AxisContentOutputs {}
}

@frozen public struct AnyAxisContent: AxisContent {
    @usableFromInline internal let storage: any AxisContent
    @inlinable public init(_ content: any AxisContent) { storage = content }
    @inlinable public init(erasing content: some AxisContent) { self.init(content) }

    public static func _makeAxisContent(_ content: AnyAxisContent, _ inputs: _AxisContentInputs) -> _AxisContentOutputs {
        func open<C: AxisContent>(_ content: C) -> _AxisContentOutputs { C._makeAxisContent(content, inputs) }
        return open(content.storage)
    }
}

extension Optional: AxisContent where Wrapped: AxisContent {
    public static func _makeAxisContent(_ content: Wrapped?, _ inputs: _AxisContentInputs) -> _AxisContentOutputs {
        content.map { Wrapped._makeAxisContent($0, inputs) } ?? .init()
    }
}

extension AxisContent {
    /// Its marks don't overlap what is under them any differently in a layer of their own.
    public func compositingLayer() -> some AxisContent { self }
}

@_typeEraser(AnyAxisMark) public protocol AxisMark {
    static func _layoutAxisMark(_ content: Self, _ inputs: _AxisMarkLayoutInputs)
    static func _renderAxisMark(_ content: Self, _ inputs: _AxisMarkRenderInputs) -> _AxisMarkRenderOutputs
    static func _collectAxisMark(_ content: Self, _ inputs: _AxisMarkCollectInputs) -> _AxisMarkCollectOutputs
}

extension Never: AxisMark {
    public static func _layoutAxisMark(_ content: Never, _ inputs: _AxisMarkLayoutInputs) {}
    public static func _renderAxisMark(_ content: Never, _ inputs: _AxisMarkRenderInputs) -> _AxisMarkRenderOutputs {}
    public static func _collectAxisMark(_ content: Never, _ inputs: _AxisMarkCollectInputs) -> _AxisMarkCollectOutputs {}
}

@frozen public struct AnyAxisMark: AxisMark {
    @usableFromInline internal let storage: any AxisMark
    @inlinable public init(_ content: any AxisMark) { storage = content }
    @inlinable public init(erasing content: some AxisMark) { self.init(content) }

    public static func _layoutAxisMark(_ content: AnyAxisMark, _ inputs: _AxisMarkLayoutInputs) {
        func open<M: AxisMark>(_ mark: M) { M._layoutAxisMark(mark, inputs) }
        open(content.storage)
    }

    public static func _renderAxisMark(_ content: AnyAxisMark, _ inputs: _AxisMarkRenderInputs) -> _AxisMarkRenderOutputs {
        func open<M: AxisMark>(_ mark: M) -> _AxisMarkRenderOutputs { M._renderAxisMark(mark, inputs) }
        return open(content.storage)
    }

    public static func _collectAxisMark(_ content: AnyAxisMark, _ inputs: _AxisMarkCollectInputs) -> _AxisMarkCollectOutputs {
        func open<M: AxisMark>(_ mark: M) -> _AxisMarkCollectOutputs { M._collectAxisMark(mark, inputs) }
        return open(content.storage)
    }
}

extension Optional: AxisMark where Wrapped: AxisMark {
    public static func _layoutAxisMark(_ content: Wrapped?, _ inputs: _AxisMarkLayoutInputs) {
        if let content { Wrapped._layoutAxisMark(content, inputs) }
    }

    public static func _renderAxisMark(_ content: Wrapped?, _ inputs: _AxisMarkRenderInputs) -> _AxisMarkRenderOutputs {
        content.map { Wrapped._renderAxisMark($0, inputs) } ?? .init()
    }

    public static func _collectAxisMark(_ content: Wrapped?, _ inputs: _AxisMarkCollectInputs) -> _AxisMarkCollectOutputs {
        content.map { Wrapped._collectAxisMark($0, inputs) } ?? .init()
    }
}

private struct StyledAxisMark<Content: AxisMark>: AxisMark {
    var content: Content
    var change: (inout AxisPartStyle) -> Void

    static func _layoutAxisMark(_ content: Self, _ inputs: _AxisMarkLayoutInputs) { Content._layoutAxisMark(content.content, inputs) }

    static func _renderAxisMark(_ content: Self, _ inputs: _AxisMarkRenderInputs) -> _AxisMarkRenderOutputs {
        var inputs = inputs
        content.change(&inputs.style)
        return Content._renderAxisMark(content.content, inputs)
    }

    static func _collectAxisMark(_ content: Self, _ inputs: _AxisMarkCollectInputs) -> _AxisMarkCollectOutputs { Content._collectAxisMark(content.content, inputs) }
}

extension AxisMark {
    public func foregroundStyle<S>(_ style: S) -> some AxisMark where S: ShapeStyle { StyledAxisMark(content: self) { $0.foreground = AnyShapeStyle(style) } }
    public func font(_ font: Font?) -> some AxisMark { StyledAxisMark(content: self) { $0.font = .some(font) } }
    public func offset(x: CGFloat = 0, y: CGFloat = 0) -> some AxisMark { offset(CGSize(width: x, height: y)) }

    public func offset(_ offset: CGSize) -> some AxisMark {
        StyledAxisMark(content: self) {
            $0.offset.width += offset.width
            $0.offset.height += offset.height
        }
    }
}

// MARK: - The marks

public struct AxisGridLine: AxisMark {
    let centered: Bool?, stroke: StrokeStyle?

    public init(centered: Bool? = nil, stroke: StrokeStyle? = nil) {
        self.centered = centered
        self.stroke = stroke
    }

    public static func _layoutAxisMark(_ content: AxisGridLine, _ inputs: _AxisMarkLayoutInputs) {}

    public static func _renderAxisMark(_ content: AxisGridLine, _ inputs: _AxisMarkRenderInputs) -> _AxisMarkRenderOutputs {
        inputs.collector.parts.append(.grid(centered: content.centered, stroke: content.stroke, inputs.style))
        return .init()
    }

    public static func _collectAxisMark(_ content: AxisGridLine, _ inputs: _AxisMarkCollectInputs) -> _AxisMarkCollectOutputs { .init() }
}

public struct AxisTick: AxisMark {
    let centered: Bool?, length: Length, stroke: StrokeStyle?

    public init(centered: Bool? = nil, length: Length = .automatic, stroke: StrokeStyle? = nil) {
        self.centered = centered
        self.length = length
        self.stroke = stroke
    }

    public init(centered: Bool? = nil, length: CGFloat, stroke: StrokeStyle? = nil) {
        self.init(centered: centered, length: Length(kind: .fixed(length)), stroke: stroke)
    }

    public struct Length: CustomStringConvertible {
        enum Kind: Equatable { case automatic, fixed(CGFloat), label(CGFloat), longestLabel(CGFloat) }
        let kind: Kind

        public static var automatic: Length { .init(kind: .automatic) }
        public static var label: Length { .init(kind: .label(0)) }
        public static func label(extendPastBy: CGFloat = 0) -> Length { .init(kind: .label(extendPastBy)) }
        public static var longestLabel: Length { .init(kind: .longestLabel(0)) }
        public static func longestLabel(extendPastBy: CGFloat = 0) -> Length { .init(kind: .longestLabel(extendPastBy)) }

        public var description: String {
            switch kind {
            case .automatic: "automatic"
            case .fixed(let length): "\(length)"
            case .label(let past): past == 0 ? "label" : "label(extendPastBy: \(past))"
            case .longestLabel(let past): past == 0 ? "longestLabel" : "longestLabel(extendPastBy: \(past))"
            }
        }
    }

    public static func _layoutAxisMark(_ content: AxisTick, _ inputs: _AxisMarkLayoutInputs) {}

    public static func _renderAxisMark(_ content: AxisTick, _ inputs: _AxisMarkRenderInputs) -> _AxisMarkRenderOutputs {
        inputs.collector.parts.append(.tick(centered: content.centered, length: content.length, stroke: content.stroke, inputs.style))
        return .init()
    }

    public static func _collectAxisMark(_ content: AxisTick, _ inputs: _AxisMarkCollectInputs) -> _AxisMarkCollectOutputs { .init() }
}

public struct AxisValue: Sendable {
    let datum: Datum
    public let index: Int
    public let count: Int

    /// A date is only a date here, though a number can be read as one.
    public func `as`<P>(_ type: P.Type) -> P? where P: Plottable { P.from(datum).flatMap { datum.isDate && !$0.datum.isDate ? nil : $0 } }
}

public struct AxisValueLabelOrientation: CustomStringConvertible {
    enum Kind { case automatic, horizontal, vertical, verticalReversed }
    let kind: Kind

    public static var automatic: AxisValueLabelOrientation { .init(kind: .automatic) }
    public static var horizontal: AxisValueLabelOrientation { .init(kind: .horizontal) }
    public static var vertical: AxisValueLabelOrientation { .init(kind: .vertical) }
    public static var verticalReversed: AxisValueLabelOrientation { .init(kind: .verticalReversed) }
    public var description: String { "\(kind)" }
}

public struct AxisValueLabelCollisionResolution: CustomStringConvertible {
    enum Kind { case automatic, greedy(priority: Double, minimumSpacing: CGFloat?), truncate, disabled }
    let kind: Kind

    public static var automatic: AxisValueLabelCollisionResolution { .init(kind: .automatic) }
    public static var greedy: AxisValueLabelCollisionResolution { .greedy() }

    public static func greedy(priority: Double = 0, minimumSpacing: CGFloat? = nil) -> AxisValueLabelCollisionResolution {
        .init(kind: .greedy(priority: priority, minimumSpacing: minimumSpacing))
    }

    public static var truncate: AxisValueLabelCollisionResolution { .init(kind: .truncate) }
    public static var disabled: AxisValueLabelCollisionResolution { .init(kind: .disabled) }

    public var description: String {
        switch kind {
        case .automatic: "automatic"
        case .greedy(let priority, let spacing):
            priority == 0 && spacing == nil ? "greedy" : spacing.map { "greedy(priority: \(priority), minimumSpacing: \($0))" } ?? "greedy(priority: \(priority))"
        case .truncate: "truncate"
        case .disabled: "disabled"
        }
    }
}

public struct AxisValueLabel<Content>: AxisMark where Content: View {
    let spec: AxisLabelSpec
    /// the text for a value, for labels without a view
    var format: ((Datum) -> String?)?
    var hasContent = true

    private init(_ centered: Bool?, _ anchor: UnitPoint?, _ alignment: Alignment?, _ collision: AxisValueLabelCollisionResolution, _ offsetsMarks: Bool?,
                 _ orientation: AxisValueLabelOrientation, _ horizontal: CGFloat?, _ vertical: CGFloat?, _ view: AnyView) {
        spec = AxisLabelSpec(centered: centered, anchor: anchor, multiLabelAlignment: alignment, collision: collision, offsetsMarks: offsetsMarks,
                             orientation: orientation, horizontalSpacing: horizontal, verticalSpacing: vertical, view: view)
    }

    nonisolated public init(centered: Bool? = nil, anchor: UnitPoint? = nil, multiLabelAlignment: Alignment? = nil, collisionResolution: AxisValueLabelCollisionResolution = .automatic, offsetsMarks: Bool? = nil, orientation: AxisValueLabelOrientation = .automatic, horizontalSpacing: CGFloat? = nil, verticalSpacing: CGFloat? = nil) where Content == Never {
        self.init(centered, anchor, multiLabelAlignment, collisionResolution, offsetsMarks, orientation, horizontalSpacing, verticalSpacing, AnyView(EmptyView()))
        hasContent = false
    }

    nonisolated public init(centered: Bool? = nil, anchor: UnitPoint? = nil, multiLabelAlignment: Alignment? = nil, collisionResolution: AxisValueLabelCollisionResolution = .automatic, offsetsMarks: Bool? = nil, orientation: AxisValueLabelOrientation = .automatic, horizontalSpacing: CGFloat? = nil, verticalSpacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.init(centered, anchor, multiLabelAlignment, collisionResolution, offsetsMarks, orientation, horizontalSpacing, verticalSpacing, AnyView(content()))
    }

    nonisolated public init(_ titleKey: LocalizedStringKey, centered: Bool? = nil, anchor: UnitPoint? = nil, multiLabelAlignment: Alignment? = nil, collisionResolution: AxisValueLabelCollisionResolution = .automatic, offsetsMarks: Bool? = nil, orientation: AxisValueLabelOrientation = .automatic, horizontalSpacing: CGFloat? = nil, verticalSpacing: CGFloat? = nil) where Content == Text {
        self.init(centered, anchor, multiLabelAlignment, collisionResolution, offsetsMarks, orientation, horizontalSpacing, verticalSpacing, AnyView(Text(titleKey)))
    }

    @_disfavoredOverload @_alwaysEmitIntoClient nonisolated public init(_ titleResource: LocalizedStringResource, centered: Bool? = nil, anchor: UnitPoint? = nil, multiLabelAlignment: Alignment? = nil, collisionResolution: AxisValueLabelCollisionResolution = .automatic, offsetsMarks: Bool? = nil, orientation: AxisValueLabelOrientation = .automatic, horizontalSpacing: CGFloat? = nil, verticalSpacing: CGFloat? = nil) where Content == Text {
        self.init(centered: centered, anchor: anchor, multiLabelAlignment: multiLabelAlignment, collisionResolution: collisionResolution, offsetsMarks: offsetsMarks,
                  orientation: orientation, horizontalSpacing: horizontalSpacing, verticalSpacing: verticalSpacing, content: { Text(titleResource) })
    }

    @_disfavoredOverload nonisolated public init<S>(_ title: S, centered: Bool? = nil, anchor: UnitPoint? = nil, multiLabelAlignment: Alignment? = nil, collisionResolution: AxisValueLabelCollisionResolution = .automatic, offsetsMarks: Bool? = nil, orientation: AxisValueLabelOrientation = .automatic, horizontalSpacing: CGFloat? = nil, verticalSpacing: CGFloat? = nil) where Content == Text, S: StringProtocol {
        self.init(centered, anchor, multiLabelAlignment, collisionResolution, offsetsMarks, orientation, horizontalSpacing, verticalSpacing, AnyView(Text(title)))
    }

    nonisolated public init<Format>(format: Format, centered: Bool? = nil, anchor: UnitPoint? = nil, multiLabelAlignment: Alignment? = nil, collisionResolution: AxisValueLabelCollisionResolution = .automatic, offsetsMarks: Bool? = nil, orientation: AxisValueLabelOrientation = .automatic, horizontalSpacing: CGFloat? = nil, verticalSpacing: CGFloat? = nil) where Content == Never, Format: FormatStyle, Format.FormatInput: Plottable, Format.FormatOutput == String {
        self.init(centered, anchor, multiLabelAlignment, collisionResolution, offsetsMarks, orientation, horizontalSpacing, verticalSpacing, AnyView(EmptyView()))
        hasContent = false
        self.format = { Format.FormatInput.from($0).map { format.format($0) } }
    }

    public static func _layoutAxisMark(_ content: AxisValueLabel<Content>, _ inputs: _AxisMarkLayoutInputs) {}

    public static func _renderAxisMark(_ content: AxisValueLabel<Content>, _ inputs: _AxisMarkRenderInputs) -> _AxisMarkRenderOutputs {
        var spec = content.spec
        if !content.hasContent {
            spec.isText = true
            spec.view = AnyView(Text(content.format?(inputs.value.datum) ?? inputs.defaultText))
        }
        inputs.collector.parts.append(.label(spec, inputs.style))
        return .init()
    }

    public static func _collectAxisMark(_ content: AxisValueLabel<Content>, _ inputs: _AxisMarkCollectInputs) -> _AxisMarkCollectOutputs { .init() }
}

// MARK: - Which values

public struct AxisMarkPreset: CustomStringConvertible {
    enum Kind { case automatic, extended, aligned, inset }
    let kind: Kind

    public static var automatic: AxisMarkPreset { .init(kind: .automatic) }
    public static var extended: AxisMarkPreset { .init(kind: .extended) }
    public static var aligned: AxisMarkPreset { .init(kind: .aligned) }
    public static var inset: AxisMarkPreset { .init(kind: .inset) }
    public var description: String { "\(kind)" }
}

public struct AxisMarkPosition: CustomStringConvertible {
    enum Kind { case automatic, leading, trailing, top, bottom }
    let kind: Kind

    public static var automatic: AxisMarkPosition { .init(kind: .automatic) }
    public static var leading: AxisMarkPosition { .init(kind: .leading) }
    public static var trailing: AxisMarkPosition { .init(kind: .trailing) }
    public static var top: AxisMarkPosition { .init(kind: .top) }
    public static var bottom: AxisMarkPosition { .init(kind: .bottom) }
    public var description: String { "\(kind)" }
}

public struct AxisMarkValues: CustomStringConvertible {
    enum Kind {
        case automatic(minimumStride: Double, desiredCount: Int?)
        case dates(DateUnit, count: Int)
        case numbers(Double)
        case list([Datum])
    }

    let kind: Kind
    var roundsLow: Bool?, roundsHigh: Bool?
    public let description: String

    public static var automatic: AxisMarkValues { .init(kind: .automatic(minimumStride: 0, desiredCount: nil), description: "automatic") }

    public static func automatic(desiredCount: Int? = nil, roundLowerBound: Bool? = nil, roundUpperBound: Bool? = nil) -> AxisMarkValues {
        .init(kind: .automatic(minimumStride: 0, desiredCount: desiredCount), roundsLow: roundLowerBound, roundsHigh: roundUpperBound,
              description: describe("automatic", [("desiredCount", desiredCount), ("roundLowerBound", roundLowerBound), ("roundUpperBound", roundUpperBound)]))
    }

    public static func automatic<P>(minimumStride: P, desiredCount: Int? = nil, roundLowerBound: Bool? = nil, roundUpperBound: Bool? = nil) -> AxisMarkValues where P: BinaryFloatingPoint {
        .init(kind: .automatic(minimumStride: Double(minimumStride), desiredCount: desiredCount), roundsLow: roundLowerBound, roundsHigh: roundUpperBound,
              description: describe("automatic", [("minimumStride", minimumStride), ("desiredCount", desiredCount), ("roundLowerBound", roundLowerBound), ("roundUpperBound", roundUpperBound)]))
    }

    public static func stride(by component: Calendar.Component, count: Int = 1, roundLowerBound: Bool? = nil, roundUpperBound: Bool? = nil, calendar: Calendar? = nil) -> AxisMarkValues {
        .init(kind: .dates(DateUnit(component, calendar), count: count), roundsLow: roundLowerBound, roundsHigh: roundUpperBound,
              description: describe("stride", [("by", component), ("count", count == 1 ? nil : count), ("roundLowerBound", roundLowerBound), ("roundUpperBound", roundUpperBound)]))
    }

    public static func stride<P>(by stepSize: P, roundLowerBound: Bool? = nil, roundUpperBound: Bool? = nil) -> AxisMarkValues where P: BinaryFloatingPoint {
        .init(kind: .numbers(Double(stepSize)), roundsLow: roundLowerBound, roundsHigh: roundUpperBound,
              description: describe("stride", [("by", stepSize), ("roundLowerBound", roundLowerBound), ("roundUpperBound", roundUpperBound)]))
    }

    /// The powers of ten from the one at or before the low end to the one at or after the high end.
    /// Around zero they begin at ten.
    private static func powers(_ low: Double, _ high: Double) -> [Double] {
        func power(_ value: Double, up: Bool) -> Int {
            let power = log10(value), whole = power.rounded()
            return Int(abs(power - whole) < 1e-9 ? whole : power.rounded(up ? .up : .down))
        }
        func all(_ first: Int, _ last: Int) -> [Double] { first <= last ? (first...last).map { pow(10, Double($0)) } : [] }
        if low > 0 { return all(power(low, up: false), power(high, up: true)) }
        if high < 0 { return all(power(-high, up: false), power(-low, up: true)).reversed().map { -$0 } }
        let above = high > 0 ? all(1, power(high, up: true)) : [], below = low < 0 ? all(1, power(-low, up: true)) : []
        guard !above.isEmpty || !below.isEmpty else { return [] }
        return below.reversed().map { -$0 } + (low < 0 && high > 0 ? [0] : []) + above
    }

    static func list(_ values: [Datum]) -> AxisMarkValues { .init(kind: .list(values), description: "\(values)") }

    private static func describe(_ name: String, _ arguments: [(String, Any?)]) -> String {
        let given = arguments.compactMap { name, value in value.map { "\(name): \($0)" } }
        return given.isEmpty ? name : "\(name)(\(given.joined(separator: ", ")))"
    }

    /// The values on an axis, and how to write each when the marks don't say.
    func resolve(_ scale: AxisScaleInfo) -> (values: [Datum], text: (Datum) -> String) {
        if case .list(let values) = kind { return (values, AxisText.text(for: values, scale)) }
        if let names = scale.names { return (names.map { .name($0) }, { $0.name ?? "" }) }
        guard !scale.isEmpty, scale.high > scale.low else { return ([], { _ in "" }) }
        if scale.isDate {
            let low = Date(timeIntervalSinceReferenceDate: scale.low), high = Date(timeIntervalSinceReferenceDate: scale.high)
            var calendar = Calendar.autoupdatingCurrent
            let step: DateStep
            switch kind {
            case .automatic(_, let count):
                step = DateStep.bestInside(low, high, wanted: count, screens: scale.screens, calendar: calendar)
            case .dates(let unit, let count):
                calendar = unit.calendar
                step = DateStep(component: unit.component, count: count, seconds: 0)
            case .numbers(let seconds):
                step = DateStep(component: .second, count: max(Int(seconds), 1), seconds: seconds)
            case .list: return ([], { _ in "" })
            }
            let all = step.values(low, high, calendar: calendar, inYear: false)
            let dates = all.filter { ($0 >= low || roundsLow == true) && ($0 <= high || roundsHigh == true) }
            return (dates.map { .date($0.timeIntervalSinceReferenceDate) }, AxisText.dates(step, dates, calendar))
        }
        let step: Double
        if scale.spacing.isLogarithmic, case .automatic = kind {
            let all = Self.powers(scale.low, scale.high)
            let values = all.filter { ($0 >= scale.low || (roundsLow ?? scale.rounds)) && ($0 <= scale.high || (roundsHigh ?? scale.rounds)) }
            return (values.map { .number($0) }, AxisText.numbers(values))
        }
        let rounds = scale.rounds && !scale.spacing.isLogarithmic
        switch kind {
        case .automatic(let minimum, let count):
            step = RoundSteps.axisStep(scale.low, scale.high, wanted: Double(max(count ?? 4, 1) - 1) * scale.screens, minimum: scale.isInteger ? max(minimum, 1) : minimum, rounds: scale.rounds) ?? 1
        case .numbers(let size): step = size
        default: return ([], { _ in "" })
        }
        guard step > 0 else { return ([], { _ in "" }) }
        let rounded = RoundSteps.values(scale.low, scale.high, step: step), slack = step * 1e-9
        let values = rounded.filter { ($0 >= scale.low - slack || (roundsLow ?? rounds)) && ($0 <= scale.high + slack || (roundsHigh ?? rounds)) }
        return (values.map { .number($0) }, AxisText.numbers(values))
    }
}

extension RoundSteps {
    /// The step for an axis: by the parts that its marks divide it into, which are fewer when its
    /// domain can't grow to a round value.
    static func axisStep(_ low: Double, _ high: Double, wanted: Double, minimum: Double, rounds: Bool) -> Double? {
        if rounds { return step(low, high, wanted: wanted, minimum: minimum) }
        return step(low, high, wanted: wanted, minimum: minimum) { max(down(high / $0) - up(low / $0), 0) }
    }
}

extension DateStep {
    /// The step with about as many dates in the range as are wanted, four if nobody says. Of two
    /// that are as near, the one with more dates, and the longer one
    /// if they have as many. Months are counted as the year's quarters and halves, though the axis
    /// has them from the domain's first month.
    static func bestInside(_ low: Date, _ high: Date, wanted: Int?, screens: Double, calendar: Calendar) -> DateStep {
        let length = high.timeIntervalSince(low), count = Double(max(wanted ?? 4, 1)) * screens
        var best: (step: DateStep, distance: Double, inside: Int)?
        for step in all where length / step.seconds < 20 * max(count, 3) && length / step.seconds > 0.1 {
            let inside = step.values(low, high, calendar: calendar).filter { $0 >= low && $0 <= high }.count
            guard inside > 0 else { continue }
            let distance = abs(Double(inside) - count)
            let drawn = { (step: DateStep) in step.values(low, high, calendar: calendar, inYear: false).filter { $0 >= low && $0 <= high }.count }
            let isPreferred = best.map { distance == $0.distance && inside == $0.inside && drawn(step) >= min(drawn($0.step), inside) } ?? true
            if isPreferred || distance < best!.distance { best = (step, distance, inside) }
        }
        return best?.step ?? self.best(low, high, desiredCount: wanted ?? 4, calendar: calendar)
    }
}

// MARK: - How values are written

enum AxisText {
    static func numbers(_ values: [Double]) -> (Datum) -> String {
        // as many digits after the point as the finest of them needs
        let digits = values.map { value in (0...9).first { let scaled = value * pow(10, Double($0)); return abs(scaled - scaled.rounded()) < 1e-6 * max(1, abs(scaled)) } ?? 9 }.max() ?? 0
        return { datum in
            guard let value = datum.scalar else { return datum.name ?? "" }
            if value == 0 { return 0.formatted(.number) }
            return value.formatted(.number.precision(.fractionLength(digits)))
        }
    }

    /// The step's own unit, with the day or the year where the values are of several.
    static func dates(_ step: DateStep, _ values: [Date], _ calendar: Calendar) -> (Datum) -> String {
        let base = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
        // the last value doesn't count, as on macOS
        func differ(_ unit: Calendar.Component) -> Bool { Set(values.dropLast().map { calendar.dateInterval(of: unit, for: $0)?.start }).count > 1 }
        let style: Date.FormatStyle
        let day = differ(.year) ? base.year().month(.abbreviated).day() : base.month(.abbreviated).day(), time = differ(.day) ? day : base
        switch step.component {
        case .second: style = time.hour().minute().second()
        case .minute: style = time.hour().minute()
        case .hour: style = time.hour()
        case .day, .weekOfYear: style = day
        case .month: style = differ(.year) ? base.year().month(.abbreviated) : base.month(.abbreviated)
        default: style = base.year()
        }
        return { datum in datum.scalar.map { Date(timeIntervalSinceReferenceDate: $0).formatted(style) } ?? "" }
    }

    static func text(for values: [Datum], _ scale: AxisScaleInfo) -> (Datum) -> String {
        if case .name? = values.first { return { $0.name ?? "" } }
        let numbers = values.compactMap(\.scalar)
        guard case .date? = values.first else { return self.numbers(numbers) }
        // the coarsest unit that tells them all apart from its beginning
        let calendar = Calendar.autoupdatingCurrent
        let dates = numbers.map { Date(timeIntervalSinceReferenceDate: $0) }
        let units: [Calendar.Component] = [.year, .month, .day, .hour, .minute]
        let unit = units.first { unit in dates.allSatisfy { calendar.dateInterval(of: unit, for: $0)?.start == $0 } } ?? .second
        return self.dates(DateStep(component: unit, count: 1, seconds: 0), dates, calendar)
    }
}

public struct AxisMarks<Content>: AxisContent where Content: AxisMark {
    let preset: AxisMarkPreset, position: AxisMarkPosition, values: AxisMarkValues
    /// nothing for the marks that an axis has by itself
    let content: ((AxisValue) -> Content)?
    var format: ((Datum) -> String?)?
    var stroke: StrokeStyle?

    public init(preset: AxisMarkPreset = .automatic, position: AxisMarkPosition = .automatic, values: AxisMarkValues = .automatic, @AxisMarkBuilder content: @escaping (AxisValue) -> Content) {
        (self.preset, self.position, self.values, self.content) = (preset, position, values, content)
    }

    public init<Value>(preset: AxisMarkPreset = .automatic, position: AxisMarkPosition = .automatic, values: [Value], @AxisMarkBuilder content: @escaping (AxisValue) -> Content) where Value: Plottable {
        self.init(preset: preset, position: position, values: .list(values.map(\.datum)), content: content)
    }

    public init(preset: AxisMarkPreset = .automatic, position: AxisMarkPosition = .automatic, values: AxisMarkValues = .automatic, @AxisMarkBuilder content: @escaping () -> Content) {
        self.init(preset: preset, position: position, values: values, content: { _ in content() })
    }

    public init<Value>(preset: AxisMarkPreset = .automatic, position: AxisMarkPosition = .automatic, values: [Value], @AxisMarkBuilder content: @escaping () -> Content) where Value: Plottable {
        self.init(preset: preset, position: position, values: .list(values.map(\.datum)), content: { _ in content() })
    }

    public init<Format>(format: Format, preset: AxisMarkPreset = .automatic, position: AxisMarkPosition = .automatic, values: AxisMarkValues = .automatic, stroke: StrokeStyle? = nil) where Content == Never, Format: FormatStyle, Format.FormatInput: Plottable, Format.FormatOutput == String {
        (self.preset, self.position, self.values, self.content, self.stroke) = (preset, position, values, nil, stroke)
        self.format = { Format.FormatInput.from($0).map { format.format($0) } }
    }

    public init<Value, Format>(format: Format, preset: AxisMarkPreset = .automatic, position: AxisMarkPosition = .automatic, values: [Value], stroke: StrokeStyle? = nil) where Content == Never, Value: Plottable, Value == Format.FormatInput, Format: FormatStyle, Format.FormatOutput == String {
        self.init(format: format, preset: preset, position: position, values: .list(values.map(\.datum)), stroke: stroke)
    }

    public init(preset: AxisMarkPreset = .automatic, position: AxisMarkPosition = .automatic, values: AxisMarkValues = .automatic, stroke: StrokeStyle? = nil) where Content == Never {
        (self.preset, self.position, self.values, self.content, self.stroke) = (preset, position, values, nil, stroke)
    }

    public init<Value>(preset: AxisMarkPreset = .automatic, position: AxisMarkPosition = .automatic, values: [Value], stroke: StrokeStyle? = nil) where Content == Never, Value: Plottable {
        self.init(preset: preset, position: position, values: .list(values.map(\.datum)), stroke: stroke)
    }

    public static func _makeAxisContent(_ content: AxisMarks<Content>, _ inputs: _AxisContentInputs) -> _AxisContentOutputs {
        let collector = inputs.collector, scale = collector.scale
        let (values, text) = content.values.resolve(scale)
        for scalar in values.compactMap(\.scalar) {
            collector.low = min(collector.low, scalar)
            collector.high = max(collector.high, scalar)
        }
        let parts = values.enumerated().map { index, datum in
            let parts = AxisPartCollector(), value = AxisValue(datum: datum, index: index, count: values.count)
            let inputs = _AxisMarkRenderInputs(collector: parts, value: value, defaultText: content.format?(datum) ?? text(datum))
            if let marks = content.content {
                _ = Content._renderAxisMark(marks(value), inputs)
            } else {
                _ = AxisGridLine._renderAxisMark(AxisGridLine(stroke: content.stroke), inputs)
                if scale.axis == .horizontal, content.preset.kind != .aligned, content.preset.kind != .inset { _ = AxisTick._renderAxisMark(AxisTick(stroke: content.stroke), inputs) }
                _ = AxisValueLabel<Never>._renderAxisMark(AxisValueLabel<Never>(), inputs)
            }
            return parts.parts
        }
        collector.groups.append(AxisGroup(preset: content.preset, position: content.position, values: values, parts: parts))
        return .init()
    }
}

// MARK: - The view modifiers

enum AxisRequest {
    case automatic, hidden
    case content(AnyAxisContent)

    init(_ visibility: Visibility) { self = visibility == .hidden ? .hidden : .automatic }
}

struct AxisTitle {
    var position: AnnotationPosition
    var alignment: Alignment?
    var spacing: CGFloat?
    var view: AnyView
}

extension View {
    nonisolated public func chartXAxis(_ visibility: Visibility) -> some View { chart { $0.xAxis = AxisRequest(visibility) } }
    nonisolated public func chartYAxis(_ visibility: Visibility) -> some View { chart { $0.yAxis = AxisRequest(visibility) } }

    nonisolated public func chartXAxis<Content>(@AxisContentBuilder content: () -> Content) -> some View where Content: AxisContent {
        let content = AnyAxisContent(content())
        return chart { $0.xAxis = .content(content) }
    }

    nonisolated public func chartYAxis<Content>(@AxisContentBuilder content: () -> Content) -> some View where Content: AxisContent {
        let content = AnyAxisContent(content())
        return chart { $0.yAxis = .content(content) }
    }

    nonisolated public func chartXAxisLabel<C>(position: AnnotationPosition = .automatic, alignment: Alignment? = nil, spacing: CGFloat? = nil, @ViewBuilder content: () -> C) -> some View where C: View {
        let title = AxisTitle(position: position, alignment: alignment, spacing: spacing, view: AnyView(content()))
        return chart { $0.xTitles.append(title) }
    }

    nonisolated public func chartXAxisLabel(_ labelKey: LocalizedStringKey, position: AnnotationPosition = .automatic, alignment: Alignment? = nil, spacing: CGFloat? = nil) -> some View {
        chartXAxisLabel(position: position, alignment: alignment, spacing: spacing) { Text(labelKey) }
    }

    @_disfavoredOverload @_alwaysEmitIntoClient nonisolated public func chartXAxisLabel(_ labelResource: LocalizedStringResource, position: AnnotationPosition = .automatic, alignment: Alignment? = nil, spacing: CGFloat? = nil) -> some View {
        chartXAxisLabel(position: position, alignment: alignment, spacing: spacing) { Text(labelResource) }
    }

    @_disfavoredOverload nonisolated public func chartXAxisLabel<S>(_ label: S, position: AnnotationPosition = .automatic, alignment: Alignment? = nil, spacing: CGFloat? = nil) -> some View where S: StringProtocol {
        chartXAxisLabel(position: position, alignment: alignment, spacing: spacing) { Text(label) }
    }

    nonisolated public func chartYAxisLabel<C>(position: AnnotationPosition = .automatic, alignment: Alignment? = nil, spacing: CGFloat? = nil, @ViewBuilder content: () -> C) -> some View where C: View {
        let title = AxisTitle(position: position, alignment: alignment, spacing: spacing, view: AnyView(content()))
        return chart { $0.yTitles.append(title) }
    }

    nonisolated public func chartYAxisLabel(_ labelKey: LocalizedStringKey, position: AnnotationPosition = .automatic, alignment: Alignment? = nil, spacing: CGFloat? = nil) -> some View {
        chartYAxisLabel(position: position, alignment: alignment, spacing: spacing) { Text(labelKey) }
    }

    @_disfavoredOverload @_alwaysEmitIntoClient nonisolated public func chartYAxisLabel(_ labelResource: LocalizedStringResource, position: AnnotationPosition = .automatic, alignment: Alignment? = nil, spacing: CGFloat? = nil) -> some View {
        chartYAxisLabel(position: position, alignment: alignment, spacing: spacing) { Text(labelResource) }
    }

    @_disfavoredOverload nonisolated public func chartYAxisLabel<S>(_ label: S, position: AnnotationPosition = .automatic, alignment: Alignment? = nil, spacing: CGFloat? = nil) -> some View where S: StringProtocol {
        chartYAxisLabel(position: position, alignment: alignment, spacing: spacing) { Text(label) }
    }
}
