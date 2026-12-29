// SPDX-License-Identifier: MIT OR Apache-2.0
// Scales: what values an axis or a style has, how they are spaced, and what they become.
import SwiftUI

enum Spacing: Equatable {
    case linear, category, log, date
    case power(exponent: Double)
    case symmetricLog(slopeAtZero: Double)

    var isLogarithmic: Bool {
        switch self {
        case .log, .symmetricLog: true
        default: false
        }
    }

    /// The number that is spaced evenly.
    func spaced(_ value: Double) -> Double {
        switch self {
        case .linear, .category, .date: value
        case .log: Foundation.log(value)
        case .power(let exponent): value < 0 ? -pow(-value, exponent) : pow(value, exponent)
        case .symmetricLog(let slope): value < 0 ? -log1p(-value * slope) : log1p(value * slope)
        }
    }

    func value(_ spaced: Double) -> Double {
        switch self {
        case .linear, .category, .date: spaced
        case .log: exp(spaced)
        case .power(let exponent): spaced < 0 ? -pow(-spaced, 1 / exponent) : pow(spaced, 1 / exponent)
        case .symmetricLog(let slope): spaced < 0 ? -expm1(-spaced) / slope : expm1(spaced) / slope
        }
    }
}

public struct ScaleType {
    let spacing: Spacing

    public static var linear: ScaleType { .init(spacing: .linear) }
    public static var log: ScaleType { .init(spacing: .log) }
    public static var date: ScaleType { .init(spacing: .date) }
    public static var category: ScaleType { .init(spacing: .category) }
}

extension ScaleType {
    public static func power(exponent: Double) -> ScaleType { .init(spacing: .power(exponent: exponent)) }
    public static var squareRoot: ScaleType { .power(exponent: 0.5) }
    public static func symmetricLog(slopeAtZero: Double) -> ScaleType { .init(spacing: .symmetricLog(slopeAtZero: slopeAtZero)) }
    public static var symmetricLog: ScaleType { .symmetricLog(slopeAtZero: 1) }
}

/// A scale's values as they were asked for.
enum DomainRequest {
    case automatic(includesZero: Bool?, reversed: Bool, modify: (([Datum]) -> [Datum])?)
    /// from the first to the last, through any between
    case values([Datum], isRange: Bool)
}

public struct _ScaleDomainOutputs {
    let request: DomainRequest
}

public protocol ScaleDomain {
    func _makeScaleDomain() -> _ScaleDomainOutputs
}

public struct _ScaleRangeOutputs<VisualValue> {
    enum Values {
        case list([VisualValue])
        case interval(VisualValue, VisualValue)
        case gradient(AnyGradient)
        case plot(startPadding: CGFloat, endPadding: CGFloat)
    }

    let values: Values
}

public protocol ScaleRange {
    associatedtype VisualValue
    func _makeScaleRange() -> _ScaleRangeOutputs<Self.VisualValue>
}

public protocol PositionScaleRange: ScaleRange where Self.VisualValue == CGFloat {}

extension ClosedRange: ScaleDomain where Bound: Plottable {
    public func _makeScaleDomain() -> _ScaleDomainOutputs { .init(request: .values([lowerBound.datum, upperBound.datum], isRange: true)) }
}

extension ClosedRange: ScaleRange where Bound: BinaryFloatingPoint {
    public typealias VisualValue = Bound
    public func _makeScaleRange() -> _ScaleRangeOutputs<ClosedRange<Bound>.VisualValue> { .init(values: .interval(lowerBound, upperBound)) }
}

extension ClosedRange: PositionScaleRange where Bound == CGFloat {}

extension Array: ScaleDomain where Element: Plottable {
    public func _makeScaleDomain() -> _ScaleDomainOutputs { .init(request: .values(map(\.datum), isRange: false)) }
}

extension Array: ScaleRange {
    public typealias VisualValue = Element
    public func _makeScaleRange() -> _ScaleRangeOutputs<Array<Element>.VisualValue> { .init(values: .list(self)) }
}

extension Array: PositionScaleRange where Element == CGFloat {}

extension ArraySlice: ScaleDomain where Element: Plottable {
    public func _makeScaleDomain() -> _ScaleDomainOutputs { .init(request: .values(map(\.datum), isRange: false)) }
}

extension ArraySlice: ScaleRange {
    public typealias VisualValue = Element
    public func _makeScaleRange() -> _ScaleRangeOutputs<ArraySlice<Element>.VisualValue> { .init(values: .list(Array(self))) }
}

extension ArraySlice: PositionScaleRange where Element == CGFloat {}

extension Gradient: ScaleRange {
    public typealias VisualValue = Color
    public func _makeScaleRange() -> _ScaleRangeOutputs<Gradient.VisualValue> { .init(values: .gradient(AnyGradient(self))) }
}

extension AnyGradient: ScaleRange {
    public typealias VisualValue = Color
    public func _makeScaleRange() -> _ScaleRangeOutputs<AnyGradient.VisualValue> { .init(values: .gradient(self)) }
}

public struct AutomaticScaleDomain: ScaleDomain {
    let request: DomainRequest

    public func _makeScaleDomain() -> _ScaleDomainOutputs { .init(request: request) }
}

extension ScaleDomain where Self == AutomaticScaleDomain {
    public static var automatic: AutomaticScaleDomain { .automatic() }

    public static func automatic(includesZero: Bool? = nil, reversed: Bool? = nil) -> AutomaticScaleDomain {
        .init(request: .automatic(includesZero: includesZero, reversed: reversed ?? false, modify: nil))
    }

    public static func automatic<DataValue>(includesZero: Bool? = nil, reversed: Bool? = nil, dataType: DataValue.Type, modifyInferredDomain: @escaping (inout [DataValue]) -> Void) -> AutomaticScaleDomain where DataValue: Plottable {
        .init(request: .automatic(includesZero: includesZero, reversed: reversed ?? false) { inferred in
            var values = inferred.compactMap { DataValue.from($0) }
            modifyInferredDomain(&values)
            return values.map(\.datum)
        })
    }
}

public struct PlotDimensionScaleRange: PositionScaleRange {
    public typealias VisualValue = CGFloat
    let startPadding: CGFloat, endPadding: CGFloat

    public func _makeScaleRange() -> _ScaleRangeOutputs<CGFloat> { .init(values: .plot(startPadding: startPadding, endPadding: endPadding)) }
}

extension PositionScaleRange where Self == PlotDimensionScaleRange {
    public static var plotDimension: PlotDimensionScaleRange { .init(startPadding: 0, endPadding: 0) }
    public static func plotDimension(padding: CGFloat) -> PlotDimensionScaleRange { .init(startPadding: padding, endPadding: padding) }
    public static func plotDimension(startPadding: CGFloat = 0, endPadding: CGFloat = 0) -> PlotDimensionScaleRange { .init(startPadding: startPadding, endPadding: endPadding) }
}

// MARK: - What a view asks of its charts' scales

struct PositionScaleRequest {
    var domain: DomainRequest?
    var range: _ScaleRangeOutputs<CGFloat>.Values?
    var spacing: Spacing?
}

/// A style's scale: values for the names or numbers that marks are styled by.
struct StyleScaleRequest<Style> {
    var domain: DomainRequest?
    var styles: [Style]?
    var interval: (Style, Style)?
    var gradient: AnyGradient?
    var mapping: ((Datum) -> Style?)?
    var spacing: Spacing?

    init() {}

    init(domain: DomainRequest? = nil, spacing: Spacing? = nil) {
        self.domain = domain
        self.spacing = spacing
    }

    init<Visual>(domain: DomainRequest? = nil, range: _ScaleRangeOutputs<Visual>.Values, spacing: Spacing? = nil, _ style: (Visual) -> Style) {
        self.domain = domain
        self.spacing = spacing
        switch range {
        case .list(let values): styles = values.map(style)
        case .interval(let low, let high): interval = (style(low), style(high))
        case .gradient(let gradient): self.gradient = gradient
        case .plot: break
        }
    }

    init(pairs: [(Datum, Style)]) {
        domain = .values(pairs.map(\.0), isRange: false)
        styles = pairs.map(\.1)
    }

    init(domain: DomainRequest? = nil, mapping: @escaping (Datum) -> Style?) {
        self.domain = domain
        self.mapping = mapping
    }
}

extension View {
    nonisolated func chart(_ change: @escaping (inout ChartSettings) -> Void) -> some View {
        transformEnvironment(\.chartSettings) { change(&$0) }
    }

    nonisolated private func xScale(_ domain: DomainRequest?, _ range: _ScaleRangeOutputs<CGFloat>.Values?, _ type: ScaleType?) -> some View {
        chart { $0.xScale = .init(domain: domain, range: range, spacing: type?.spacing) }
    }

    nonisolated private func yScale(_ domain: DomainRequest?, _ range: _ScaleRangeOutputs<CGFloat>.Values?, _ type: ScaleType?) -> some View {
        chart { $0.yScale = .init(domain: domain, range: range, spacing: type?.spacing) }
    }

    nonisolated public func chartXScale<Domain, Range>(domain: Domain, range: Range, type: ScaleType? = nil) -> some View where Domain: ScaleDomain, Range: PositionScaleRange {
        xScale(domain._makeScaleDomain().request, range._makeScaleRange().values, type)
    }

    nonisolated public func chartXScale<Domain>(domain: Domain, type: ScaleType? = nil) -> some View where Domain: ScaleDomain {
        xScale(domain._makeScaleDomain().request, nil, type)
    }

    nonisolated public func chartXScale<Range>(range: Range, type: ScaleType? = nil) -> some View where Range: PositionScaleRange {
        xScale(nil, range._makeScaleRange().values, type)
    }

    nonisolated public func chartXScale(type: ScaleType? = nil) -> some View { xScale(nil, nil, type) }

    nonisolated public func chartYScale<Domain, Range>(domain: Domain, range: Range, type: ScaleType? = nil) -> some View where Domain: ScaleDomain, Range: PositionScaleRange {
        yScale(domain._makeScaleDomain().request, range._makeScaleRange().values, type)
    }

    nonisolated public func chartYScale<Domain>(domain: Domain, type: ScaleType? = nil) -> some View where Domain: ScaleDomain {
        yScale(domain._makeScaleDomain().request, nil, type)
    }

    nonisolated public func chartYScale<Range>(range: Range, type: ScaleType? = nil) -> some View where Range: PositionScaleRange {
        yScale(nil, range._makeScaleRange().values, type)
    }

    nonisolated public func chartYScale(type: ScaleType? = nil) -> some View { yScale(nil, nil, type) }
}

extension View {
    nonisolated public func chartForegroundStyleScale<Domain, Range>(domain: Domain, range: Range, type: ScaleType? = nil) -> some View where Domain: ScaleDomain, Range: ScaleRange, Range.VisualValue: ShapeStyle {
        let scale = StyleScaleRequest(domain: domain._makeScaleDomain().request, range: range._makeScaleRange().values, spacing: type?.spacing) { AnyShapeStyle($0) }
        return chart { $0.foregroundScale = scale }
    }

    nonisolated public func chartForegroundStyleScale<Domain>(domain: Domain, type: ScaleType? = nil) -> some View where Domain: ScaleDomain {
        let scale = StyleScaleRequest<AnyShapeStyle>(domain: domain._makeScaleDomain().request, spacing: type?.spacing)
        return chart { $0.foregroundScale = scale }
    }

    nonisolated public func chartForegroundStyleScale<Range>(range: Range, type: ScaleType? = nil) -> some View where Range: ScaleRange, Range.VisualValue: ShapeStyle {
        let scale = StyleScaleRequest(range: range._makeScaleRange().values, spacing: type?.spacing) { AnyShapeStyle($0) }
        return chart { $0.foregroundScale = scale }
    }

    nonisolated public func chartForegroundStyleScale(type: ScaleType? = nil) -> some View {
        let scale = StyleScaleRequest<AnyShapeStyle>(spacing: type?.spacing)
        return chart { $0.foregroundScale = scale }
    }

    nonisolated public func chartForegroundStyleScale<DataValue, S>(_ mapping: KeyValuePairs<DataValue, S>) -> some View where DataValue: Plottable, S: ShapeStyle {
        let scale = StyleScaleRequest(pairs: mapping.map { ($0.key.datum, AnyShapeStyle($0.value)) })
        return chart { $0.foregroundScale = scale }
    }

    nonisolated public func chartForegroundStyleScale<Domain, S>(domain: Domain, mapping: @escaping (Domain.Element) -> S) -> some View where Domain: Collection, S: ShapeStyle, Domain.Element: Plottable {
        let scale = StyleScaleRequest(domain: .values(domain.map(\.datum), isRange: false)) { Domain.Element.from($0).map { AnyShapeStyle(mapping($0)) } }
        return chart { $0.foregroundScale = scale }
    }

    nonisolated public func chartForegroundStyleScale<DataValue, S>(mapping: @escaping (DataValue) -> S) -> some View where DataValue: Plottable, S: ShapeStyle {
        let scale = StyleScaleRequest { DataValue.from($0).map { AnyShapeStyle(mapping($0)) } }
        return chart { $0.foregroundScale = scale }
    }
}

extension View {
    nonisolated public func chartSymbolScale<Domain, Range>(domain: Domain, range: Range) -> some View where Domain: ScaleDomain, Range: ScaleRange, Range.VisualValue: ChartSymbolShape {
        let scale = StyleScaleRequest(domain: domain._makeScaleDomain().request, range: range._makeScaleRange().values) { AnyChartSymbolShape($0) }
        return chart { $0.symbolScale = scale }
    }

    @_disfavoredOverload nonisolated public func chartSymbolScale<Domain>(domain: Domain, range: [any ChartSymbolShape]) -> some View where Domain: ScaleDomain {
        let scale = StyleScaleRequest(domain: domain._makeScaleDomain().request, range: _ScaleRangeOutputs<any ChartSymbolShape>.Values.list(range)) { AnyChartSymbolShape($0) }
        return chart { $0.symbolScale = scale }
    }

    nonisolated public func chartSymbolScale<Domain>(domain: Domain) -> some View where Domain: ScaleDomain {
        let scale = StyleScaleRequest<AnyChartSymbolShape>(domain: domain._makeScaleDomain().request)
        return chart { $0.symbolScale = scale }
    }

    nonisolated public func chartSymbolScale<Range>(range: Range) -> some View where Range: ScaleRange, Range.VisualValue: ChartSymbolShape {
        let scale = StyleScaleRequest(range: range._makeScaleRange().values) { AnyChartSymbolShape($0) }
        return chart { $0.symbolScale = scale }
    }

    @_disfavoredOverload nonisolated public func chartSymbolScale(range: [any ChartSymbolShape]) -> some View {
        let scale = StyleScaleRequest(range: _ScaleRangeOutputs<any ChartSymbolShape>.Values.list(range)) { AnyChartSymbolShape($0) }
        return chart { $0.symbolScale = scale }
    }

    nonisolated public func chartSymbolScale<DataValue, S>(_ mapping: KeyValuePairs<DataValue, S>) -> some View where DataValue: Plottable, S: ChartSymbolShape {
        let scale = StyleScaleRequest(pairs: mapping.map { ($0.key.datum, AnyChartSymbolShape($0.value)) })
        return chart { $0.symbolScale = scale }
    }

    @_disfavoredOverload nonisolated public func chartSymbolScale<DataValue>(_ mapping: KeyValuePairs<DataValue, any ChartSymbolShape>) -> some View where DataValue: Plottable {
        let scale = StyleScaleRequest(pairs: mapping.map { ($0.key.datum, AnyChartSymbolShape($0.value)) })
        return chart { $0.symbolScale = scale }
    }

    nonisolated public func chartSymbolScale<Domain, S>(domain: Domain, mapping: @escaping (Domain.Element) -> S) -> some View where Domain: Collection, S: ChartSymbolShape, Domain.Element: Plottable {
        let scale = StyleScaleRequest(domain: .values(domain.map(\.datum), isRange: false)) { Domain.Element.from($0).map { AnyChartSymbolShape(mapping($0)) } }
        return chart { $0.symbolScale = scale }
    }

    nonisolated public func chartSymbolScale<DataValue, S>(mapping: @escaping (DataValue) -> S) -> some View where DataValue: Plottable, S: ChartSymbolShape {
        let scale = StyleScaleRequest { DataValue.from($0).map { AnyChartSymbolShape(mapping($0)) } }
        return chart { $0.symbolScale = scale }
    }
}

extension View {
    nonisolated public func chartLineStyleScale<Domain, Range>(domain: Domain, range: Range) -> some View where Domain: ScaleDomain, Range: ScaleRange, Range.VisualValue == StrokeStyle {
        let scale = StyleScaleRequest(domain: domain._makeScaleDomain().request, range: range._makeScaleRange().values) { $0 }
        return chart { $0.lineScale = scale }
    }

    nonisolated public func chartLineStyleScale<Domain>(domain: Domain) -> some View where Domain: ScaleDomain {
        let scale = StyleScaleRequest<StrokeStyle>(domain: domain._makeScaleDomain().request)
        return chart { $0.lineScale = scale }
    }

    nonisolated public func chartLineStyleScale<Range>(range: Range) -> some View where Range: ScaleRange, Range.VisualValue == StrokeStyle {
        let scale = StyleScaleRequest(range: range._makeScaleRange().values) { $0 }
        return chart { $0.lineScale = scale }
    }

    nonisolated public func chartLineStyleScale<DataValue>(_ mapping: KeyValuePairs<DataValue, StrokeStyle>) -> some View where DataValue: Plottable {
        let scale = StyleScaleRequest(pairs: mapping.map { ($0.key.datum, $0.value) })
        return chart { $0.lineScale = scale }
    }

    nonisolated public func chartLineStyleScale<Domain>(domain: Domain, mapping: @escaping (Domain.Element) -> StrokeStyle) -> some View where Domain: Collection, Domain.Element: Plottable {
        let scale = StyleScaleRequest(domain: .values(domain.map(\.datum), isRange: false)) { Domain.Element.from($0).map(mapping) }
        return chart { $0.lineScale = scale }
    }

    nonisolated public func chartLineStyleScale<DataValue>(mapping: @escaping (DataValue) -> StrokeStyle) -> some View where DataValue: Plottable {
        let scale = StyleScaleRequest { DataValue.from($0).map(mapping) }
        return chart { $0.lineScale = scale }
    }
}

extension View {
    nonisolated public func chartSymbolSizeScale<Domain, Range>(domain: Domain, range: Range, type: ScaleType? = nil) -> some View where Domain: ScaleDomain, Range: ScaleRange, Range.VisualValue == CGFloat {
        let scale = StyleScaleRequest(domain: domain._makeScaleDomain().request, range: range._makeScaleRange().values, spacing: type?.spacing) { $0 }
        return chart { $0.sizeScale = scale }
    }

    nonisolated public func chartSymbolSizeScale<Domain>(domain: Domain, type: ScaleType? = nil) -> some View where Domain: ScaleDomain {
        let scale = StyleScaleRequest<CGFloat>(domain: domain._makeScaleDomain().request, spacing: type?.spacing)
        return chart { $0.sizeScale = scale }
    }

    nonisolated public func chartSymbolSizeScale<Range>(range: Range, type: ScaleType? = nil) -> some View where Range: ScaleRange, Range.VisualValue == CGFloat {
        let scale = StyleScaleRequest(range: range._makeScaleRange().values, spacing: type?.spacing) { $0 }
        return chart { $0.sizeScale = scale }
    }

    nonisolated public func chartSymbolSizeScale(type: ScaleType? = nil) -> some View {
        let scale = StyleScaleRequest<CGFloat>(spacing: type?.spacing)
        return chart { $0.sizeScale = scale }
    }

    nonisolated public func chartSymbolSizeScale<DataValue>(_ mapping: KeyValuePairs<DataValue, CGFloat>) -> some View where DataValue: Plottable {
        let scale = StyleScaleRequest(pairs: mapping.map { ($0.key.datum, $0.value) })
        return chart { $0.sizeScale = scale }
    }

    nonisolated public func chartSymbolSizeScale<Domain>(domain: Domain, mapping: @escaping (Domain.Element) -> CGFloat) -> some View where Domain: Collection, Domain.Element: Plottable {
        let scale = StyleScaleRequest(domain: .values(domain.map(\.datum), isRange: false)) { Domain.Element.from($0).map(mapping) }
        return chart { $0.sizeScale = scale }
    }

    nonisolated public func chartSymbolSizeScale<DataValue>(mapping: @escaping (DataValue) -> CGFloat) -> some View where DataValue: Plottable {
        let scale = StyleScaleRequest { DataValue.from($0).map(mapping) }
        return chart { $0.sizeScale = scale }
    }
}
