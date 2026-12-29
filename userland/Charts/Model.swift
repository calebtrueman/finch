// SPDX-License-Identifier: MIT OR Apache-2.0
// A chart's marks and settings turned into scales: what doesn't depend on how large it is.
import SwiftUI

/// What the views around a chart ask of it.
struct ChartSettings {
    var xScale: PositionScaleRequest?
    var yScale: PositionScaleRequest?
    var xAxis = AxisRequest.automatic
    var yAxis = AxisRequest.automatic
    var xTitles: [AxisTitle] = []
    var yTitles: [AxisTitle] = []
    var foregroundScale: StyleScaleRequest<AnyShapeStyle>?
    var symbolScale: StyleScaleRequest<AnyChartSymbolShape>?
    var lineScale: StyleScaleRequest<StrokeStyle>?
    var sizeScale: StyleScaleRequest<CGFloat>?
    var legend = LegendRequest()
    var plotStyles: [(ChartPlotContent) -> AnyView] = []
    var xAxisStyles: [(ChartAxisContent) -> AnyView] = []
    var yAxisStyles: [(ChartAxisContent) -> AnyView] = []
    var scroll = ScrollSettings()
    var selection = SelectionSettings()
}

private struct ChartSettingsKey: EnvironmentKey { static var defaultValue: ChartSettings { .init() } }

extension EnvironmentValues {
    var chartSettings: ChartSettings {
        get { self[ChartSettingsKey.self] }
        set { self[ChartSettingsKey.self] = newValue }
    }
}

/// A position scale: the values from one end of the plot to the other.
struct PositionScale {
    enum Values {
        case numbers(low: Double, high: Double)
        case names([String])
    }

    var values: Values
    var spacing = Spacing.linear
    var isDate = false
    var isInteger = false
    var isReversed = false
    /// where in the plot the values begin and end
    var startPadding: CGFloat = 0, endPadding: CGFloat = 0
    var interval: (CGFloat, CGFloat)?
    var isEmpty = false
    /// the names of another chart's scale, for finding where one of them that isn't here would be
    var elsewhere: [String] = []
    /// the values that marks have, before the axis's round ones
    var data: (low: Double, high: Double)?

    var names: [String]? { if case .names(let names) = values { names } else { nil } }

    /// The datum of this scale with a number in it.
    func datum(_ value: Double) -> Datum { isDate ? .date(value) : .number(value) }
}

/// A position scale along a length.
struct Ruler {
    var scale: PositionScale
    var length: CGFloat
    var isVertical: Bool
    /// what the labels inside the plot take of the beginning of each name's band
    var bandInset: CGFloat = 0

    /// Numbers grow upwards; names and dates are read from the top.
    private var isUpwards: Bool { isVertical && scale.names == nil && !scale.isDate }

    private var start: CGFloat {
        if let interval = scale.interval { return interval.0 }
        return isUpwards ? length - scale.startPadding : scale.startPadding
    }

    private var end: CGFloat {
        if let interval = scale.interval { return interval.1 }
        return isUpwards ? scale.endPadding : length - scale.endPadding
    }

    func position(_ value: Double) -> CGFloat {
        guard case .numbers(let low, let high) = scale.values else { return .nan }
        let from = scale.spacing.spaced(low), to = scale.spacing.spaced(high)
        guard to != from else { return (start + end) / 2 }
        var part = (scale.spacing.spaced(value) - from) / (to - from)
        if scale.isReversed { part = 1 - part }
        return start + (end - start) * part
    }

    func band(_ name: String) -> (CGFloat, CGFloat)? {
        guard case .names(let names) = scale.values else { return nil }
        if let index = names.firstIndex(of: name) { return band(at: index, of: names.count) }
        guard let place = scale.elsewhere.firstIndex(of: name), !names.isEmpty else { return nil }
        // no room, after the name that it comes after
        let before = scale.elsewhere[..<place].last { names.contains($0) }.flatMap { names.firstIndex(of: $0) }
        let first = band(at: before ?? 0, of: names.count), at = before == nil ? (first.0 + first.1) / 2 : scale.isReversed ? first.0 : first.1
        return (at, at + 1e-6)
    }

    func band(at index: Int, of count: Int) -> (CGFloat, CGFloat) {
        let width = (end - start) / CGFloat(max(count, 1)), place = CGFloat(scale.isReversed ? count - 1 - index : index)
        return (start + width * place, start + width * (place + 1))
    }

    /// The middle of what a value takes.
    func center(_ datum: Datum) -> CGFloat? {
        switch datum {
        case .name(let name): band(name).map { ($0.0 + bandInset + $0.1) / 2 }
        case .number(let value), .date(let value): scale.names == nil ? position(value) : nil
        }
    }

    /// Everything that a value takes: a name's band, or a range's length.
    func extent(_ plotted: Plotted) -> (CGFloat, CGFloat)? {
        if case .name(let name) = plotted.start { return band(name).map { ($0.0 + bandInset, $0.1) } }
        guard let start = plotted.start.scalar, scale.names == nil else { return nil }
        guard let end = plotted.end?.scalar else { let at = position(start); return (at, at) }
        let a = position(start), b = position(end)
        return (min(a, b), max(a, b))
    }

    func value(at position: CGFloat) -> Datum? {
        switch scale.values {
        case .names(let names):
            let width = (end - start) / CGFloat(max(names.count, 1))
            guard width > 0 else { return nil }
            let place = Int(((position - start) / width).rounded(.down))
            guard names.indices.contains(place) else { return nil }
            return .name(names[scale.isReversed ? names.count - 1 - place : place])
        case .numbers(let low, let high):
            guard end != start else { return nil }
            var part = Double((position - start) / (end - start))
            if scale.isReversed { part = 1 - part }
            let from = scale.spacing.spaced(low), to = scale.spacing.spaced(high)
            return scale.datum(scale.spacing.value(from + (to - from) * part))
        }
    }
}

/// A style's scale with its values found.
struct StyleScale<Style> {
    enum Values {
        case names([Datum])
        case numbers(low: Double, high: Double)
    }

    var label: Text?
    var values: Values
    var isDate = false
    var style: (Datum) -> Style?
}

final class ChartModel {
    let settings: ChartSettings
    let items: [ChartItem]
    let symbolViews: [SymbolView]
    /// with the room for its annotations, once that is known
    private var padded: ChartModel?
    var shown: ChartModel {
        get { padded ?? self }
        set { padded = newValue }
    }
    /// all the marks, layers' included
    private(set) var marks: [Mark] = []
    var x = PositionScale(values: .numbers(low: 0, high: 0))
    var y = PositionScale(values: .numbers(low: 0, high: 0))
    var xGroups: [AxisGroup] = [], yGroups: [AxisGroup] = []
    private(set) var foreground: StyleScale<AnyShapeStyle>?
    private(set) var symbols: StyleScale<AnyChartSymbolShape>?
    private(set) var lines: StyleScale<StrokeStyle>?
    private(set) var sizes: StyleScale<CGFloat>?
    /// where stacked marks begin and end, by their place among the marks
    private(set) var stacks: [Int: (Double, Double)] = [:]
    /// the bars at the ends of stacks, and which way they grow
    private(set) var outerEnds: [Int: (axis: Axis, isPositive: Bool)] = [:]
    /// where sectors begin and end, clockwise from the top
    private(set) var angles: [Int: (Double, Double)] = [:]
    /// the total that a whole turn stands for
    private(set) var angleTotal = 0.0
    /// what marks are side by side for, in order
    let positions: [Datum]
    let isEmpty: Bool
    var isSectors: Bool { marks.contains { $0.kind == .sector } }

    /// `padding` is how much further than the data the domains go, so that annotations fit.
    init(items: [ChartItem], symbolViews: [SymbolView], settings: ChartSettings, padding: Insets = Insets()) {
        self.settings = settings
        self.items = items
        self.symbolViews = symbolViews
        var marks: [Mark] = []
        func add(_ items: [ChartItem]) {
            for item in items {
                switch item {
                case .mark(let mark): marks.append(mark)
                case .layer(let items, _, _): add(items)
                }
            }
        }
        add(items)
        self.marks = marks
        isEmpty = marks.isEmpty
        positions = marks.compactMap(\.style.positionBy?.value.start).uniqued()
        (stacks, outerEnds) = Stacking.resolve(marks)
        let sectors = marks.indices.filter { marks[$0].kind == .sector }
        let sizes = sectors.map { index -> Double in
            guard let angle = marks[index].angle, let start = angle.start.scalar else { return 0 }
            return max(angle.end?.scalar.map { $0 - start } ?? start, 0)
        }
        angleTotal = sizes.reduce(0, +)
        var turned = 0.0
        for (index, size) in zip(sectors, sizes) where angleTotal > 0 {
            angles[index] = (turned / angleTotal * 2 * .pi, (turned + size) / angleTotal * 2 * .pi)
            turned += size
        }
        resolvePositions(padding)
        if isSectors, angleTotal > 0, x.isEmpty { x = PositionScale(values: .numbers(low: 0, high: angleTotal)) }
        resolveStyles()
    }

    // MARK: Positions

    private func resolvePositions(_ padding: Insets) {
        (x, xGroups) = resolve(.horizontal, settings.xScale, settings.xAxis, padding.xStart, padding.xEnd)
        (y, yGroups) = resolve(.vertical, settings.yScale, settings.yAxis, padding.yStart, padding.yEnd)
    }

    private func plotted(_ axis: Axis) -> [Datum] {
        var data: [Datum] = []
        for (index, mark) in marks.enumerated() {
            let channel = axis == .horizontal ? mark.x : mark.y
            if let stack = stacks[index], Stacking.valueAxis(mark) == axis {
                let sample = channel.plotted.first?.start ?? .number(0)
                data += [sample.with(stack.0), sample.with(stack.1)]
                continue
            }
            for value in channel.plotted { data += [value.start] + (value.end.map { [$0] } ?? []) }
            if let (function, domain) = mark.function { data += Functions.extent(function, domain, axis, xDomain: axis == .vertical ? x : nil) }
        }
        return data
    }

    private func resolve(_ axis: Axis, _ request: PositionScaleRequest?, _ content: AxisRequest, _ startPadding: CGFloat, _ endPadding: CGFloat) -> (PositionScale, [AxisGroup]) {
        var scale = PositionScale(values: .numbers(low: 0, high: 0))
        switch request?.range {
        case .plot(let start, let end): (scale.startPadding, scale.endPadding) = (start, end)
        case .interval(let start, let end): scale.interval = (start, end)
        case .list(let values): if let first = values.first, let last = values.last { scale.interval = (first, last) }
        default: break
        }
        var data = plotted(axis)
        var includesZero = true, isExplicit = false
        switch request?.domain {
        case .values(let values, let isRange):
            data = values
            isExplicit = isRange || values.first?.name == nil
        case .automatic(let zero, let reversed, let modify):
            includesZero = zero ?? true
            scale.isReversed = reversed
            if let modify {
                // the inferred domain: the names, or the two ends
                let inferred: [Datum]
                if data.contains(where: { $0.name != nil }) {
                    inferred = data.uniqued()
                } else {
                    let numbers = data.compactMap(\.scalar)
                    inferred = numbers.isEmpty ? [] : [data[0].with(min(numbers.min()!, includesZero && !data[0].isDate ? 0 : .infinity)), data[0].with(max(numbers.max()!, includesZero && !data[0].isDate ? 0 : -.infinity))]
                }
                data = modify(inferred)
                isExplicit = !data.contains { $0.name != nil }
            }
        case nil: break
        }
        scale.spacing = request?.spacing ?? .linear
        if data.contains(where: { $0.name != nil }) || request?.spacing == .category {
            scale.values = .names(data.uniqued().map { $0.name ?? AxisText.numbers([$0.scalar ?? 0])($0) })
            let groups = groups(axis, &scale, content, rounds: false)
            return (scale, groups)
        }
        let numbers = data.compactMap(\.scalar).filter(\.isFinite)
        scale.isDate = data.contains(where: \.isDate)
        let plottedValues = marks.flatMap { (axis == .horizontal ? $0.x : $0.y).plotted }
        scale.isInteger = plottedValues.first?.isInteger == true && !marks.contains { $0.function != nil }
        guard var low = numbers.min(), var high = numbers.max() else {
            scale.isEmpty = true
            return (scale, [])
        }
        if isExplicit {
            if let first = numbers.first, let last = numbers.last, first > last { scale.isReversed.toggle() }
        } else {
            if includesZero, !scale.isDate, !scale.spacing.isLogarithmic {
                low = min(low, 0)
                high = max(high, 0)
            }
            low -= startPadding
            high += endPadding
        }
        scale.values = .numbers(low: low, high: high)
        scale.data = (low, high)
        let groups = groups(axis, &scale, content, rounds: !isExplicit && !scale.isDate)
        return (scale, groups)
    }

    private func groups(_ axis: Axis, _ scale: inout PositionScale, _ content: AxisRequest, rounds: Bool) -> [AxisGroup] {
        // a pie has no axes of its own
        if marks.allSatisfy({ $0.kind == .sector }) { return [] }
        var info = AxisScaleInfo(axis: axis, names: scale.names, isDate: scale.isDate, isInteger: scale.isInteger, spacing: scale.spacing, rounds: rounds)
        if case .numbers(let low, let high) = scale.values { (info.low, info.high) = (low, high) }
        let scroll = settings.scroll
        if scroll.axes.contains(axis == .horizontal ? .horizontal : .vertical), let length = axis == .horizontal ? scroll.xLength : scroll.yLength, length > 0, info.high > info.low {
            info.screens = (info.high - info.low) / length
        }
        let collector = AxisCollector(info)
        switch content {
        case .hidden: return []
        case .automatic: _ = AxisMarks<Never>._makeAxisContent(AxisMarks<Never>(), _AxisContentInputs(collector: collector))
        case .content(let content): _ = AnyAxisContent._makeAxisContent(content, _AxisContentInputs(collector: collector))
        }
        if case .numbers = scale.values, rounds || collector.low < info.low || collector.high > info.high, !info.isEmpty, scaleGrows(axis) {
            scale.values = .numbers(low: collector.low, high: collector.high)
        }
        return collector.groups
    }

    /// Whether an axis's values may widen its domain: not one that was given.
    private func scaleGrows(_ axis: Axis) -> Bool {
        if case .values = (axis == .horizontal ? settings.xScale : settings.yScale)?.domain { return false }
        return true
    }

    // MARK: Styles

    private func resolveStyles() {
        foreground = StyleScales.resolve(marks.compactMap(\.style.foregroundBy), settings.foregroundScale, StyleScales.colors, StyleScales.shade)
        symbols = StyleScales.resolve(marks.compactMap(\.style.symbolBy), settings.symbolScale, marks.contains { $0.kind == .line && $0.style.symbolBy != nil } ? StyleScales.lineSymbols : StyleScales.symbols, nil)
        lines = StyleScales.resolve(marks.compactMap(\.style.lineBy), settings.lineScale, StyleScales.lines, nil)
        sizes = StyleScales.resolve(marks.compactMap(\.style.symbolSizeBy), settings.sizeScale, StyleScales.sizes, StyleScales.area)
    }

    func foreground(_ style: MarkStyle) -> AnyShapeStyle {
        style.foreground ?? style.foregroundBy.flatMap { foreground?.style($0.start) } ?? PlotForeground.style
    }

    func line(_ style: MarkStyle) -> StrokeStyle? { style.line ?? style.lineBy.flatMap { lines?.style($0.start) } }

    func symbol(_ style: MarkStyle) -> SymbolChoice? { style.symbol ?? style.symbolBy.flatMap { symbols?.style($0.start) }.map { .shape($0) } }

    func symbolSize(_ style: MarkStyle) -> CGSize {
        if let size = style.symbolSize { return size }
        let side = (style.symbolArea ?? style.symbolSizeBy.flatMap { sizes?.style($0.start) } ?? StyleScales.symbolArea).squareRoot()
        return CGSize(width: side, height: side)
    }
}

extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}

// MARK: - Styles that a chart chooses itself

enum StyleScales {
    static let symbolArea: CGFloat = 49
    static let palette: [Color] = [.blue, .green, .orange, .purple, .red, .teal, .yellow]

    static func colors(_ index: Int, _ count: Int) -> AnyShapeStyle { AnyShapeStyle(palette[index % palette.count]) }

    /// Between a light blue and the palette's first colour, mixed as the eye sees them.
    static func shade(_ part: Double) -> AnyShapeStyle {
        let light = Color(.displayP3, red: 215 / 255, green: 231 / 255, blue: 253 / 255)
        return AnyShapeStyle(light.mix(with: Color(.sRGB, red: 0, green: 136 / 255, blue: 1), by: min(max(part, 0), 1), in: .perceptual))
    }

    static func symbols(_ index: Int, _ count: Int) -> AnyChartSymbolShape {
        let shapes: [BasicChartSymbolShape] = [.circle, .cross, .triangle, .plus, .square, .asterisk, .diamond]
        return AnyChartSymbolShape(shapes[index % shapes.count])
    }

    /// The outlines that are easy to tell apart.
    static func lineSymbols(_ index: Int, _ count: Int) -> AnyChartSymbolShape {
        let shapes: [BasicChartSymbolShape] = [.circle, .square, .triangle, .diamond, .pentagon]
        return AnyChartSymbolShape(shapes[index % shapes.count])
    }

    static func lines(_ index: Int, _ count: Int) -> StrokeStyle {
        let dashes: [[CGFloat]] = [[], [4, 4], [8, 4], [2, 4, 8, 4], [0, 3]]
        return StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: dashes[index % dashes.count])
    }

    static func sizes(_ index: Int, _ count: Int) -> CGFloat { area(count > 1 ? Double(index) / Double(count - 1) : 1) }
    static func area(_ part: Double) -> CGFloat { 1200 * CGFloat(part) }

    static func resolve<Style>(_ plotted: [Plotted], _ request: StyleScaleRequest<Style>?, _ choose: @escaping (Int, Int) -> Style, _ interpolate: ((Double) -> Style)?) -> StyleScale<Style>? {
        guard let first = plotted.first else { return nil }
        var data = plotted.map(\.start), isGiven = false, reversed = false
        switch request?.domain {
        case .values(let values, _): (data, isGiven) = (values, true)
        case .automatic(let zero, let isReversed, let modify):
            reversed = isReversed
            if let modify { (data, isGiven) = (modify(data.uniqued()), true) }
            _ = zero
        case nil: break
        }
        let isNumber = first.start.name == nil && request?.spacing != .category && (request?.styles == nil || request?.interval != nil) && (interpolate != nil || request?.interval != nil || request?.gradient != nil)
        if isNumber, request?.mapping == nil || data.isEmpty {
            let numbers = data.compactMap(\.scalar)
            guard var low = numbers.min(), var high = numbers.max() else { return nil }
            let spacing = request?.spacing ?? .linear
            // only sizes and the like are measured from zero
            if !isGiven, !first.start.isDate, Style.self != AnyShapeStyle.self {
                low = min(low, 0)
                high = max(high, 0)
            }
            let from = spacing.spaced(low), to = spacing.spaced(high)
            return StyleScale(label: first.label, values: .numbers(low: low, high: high), isDate: first.start.isDate) { datum in
                if let style = request?.mapping?(datum) { return style }
                guard let value = datum.scalar else { return nil }
                var part = to == from ? 1 : (spacing.spaced(value) - from) / (to - from)
                if reversed { part = 1 - part }
                if let (a, b) = request?.interval, let low = a as? CGFloat, let high = b as? CGFloat { return (low + (high - low) * CGFloat(min(max(part, 0), 1))) as? Style }
                if let gradient = request?.gradient { return AnyShapeStyle(GradientColors.color(gradient, part)) as? Style }
                return interpolate?(max(part, 0))
            }
        }
        var names = data.uniqued()
        if first.start.name == nil, !isGiven { names.sort { ($0.scalar ?? 0) < ($1.scalar ?? 0) } }
        if reversed { names.reverse() }
        let places = Dictionary(names.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return StyleScale(label: first.label, values: .names(names)) { datum in
            if let mapping = request?.mapping { return mapping(datum) }
            guard let index = places[datum] else { return nil }
            if let styles = request?.styles { return styles.isEmpty ? nil : styles[index % styles.count] }
            return choose(index, names.count)
        }
    }
}

/// The colour part of the way through a gradient.
enum GradientColors {
    @available(macOS 26.0, *)
    static func stops(_ gradient: AnyGradient) -> [Gradient.Stop] {
        // the gradient is kept inside; only a plain one's stops can be had
        for child in Mirror(reflecting: gradient).children { if let found = search(child.value, 0) { return found } }
        return []
    }

    private static func search(_ value: Any, _ depth: Int) -> [Gradient.Stop]? {
        if let gradient = value as? Gradient { return gradient.stops }
        guard depth < 4 else { return nil }
        for child in Mirror(reflecting: value).children { if let found = search(child.value, depth + 1) { return found } }
        return nil
    }

    static func color(_ gradient: AnyGradient, _ part: Double) -> Color {
        let stops = stops(gradient)
        guard let first = stops.first, let last = stops.last else { return .accentColor }
        if part <= first.location { return first.color }
        if part >= last.location { return last.color }
        for (a, b) in zip(stops, stops.dropFirst()) where part <= b.location {
            return a.color.mix(with: b.color, by: b.location == a.location ? 1 : (part - a.location) / (b.location - a.location))
        }
        return last.color
    }
}

// MARK: - Stacking

enum Stacking {
    /// The direction that a mark's value goes in.
    static func valueAxis(_ mark: Mark) -> Axis {
        func isNumber(_ channel: Channel) -> Bool {
            if case .value(let value) = channel { value.end == nil && value.start.name == nil && !value.start.isDate } else { false }
        }
        switch (mark.x, mark.y) {
        case (.value, .points) where mark.kind == .bar && isNumber(mark.x): return .horizontal
        case (.points, .value) where mark.kind == .bar && isNumber(mark.y): return .vertical
        case (_, .range), (_, .points): if case .range = mark.x { break } else { return .vertical }
        case (.range, _), (.points, _): return .horizontal
        default: break
        }
        if isNumber(mark.x), !isNumber(mark.y) { return .horizontal }
        return .vertical
    }

    static func resolve(_ marks: [Mark]) -> ([Int: (Double, Double)], [Int: (axis: Axis, isPositive: Bool)]) {
        struct Place: Hashable { let axis: Axis, at: Datum, group: Datum?, kind: Mark.Kind }
        var places: [Place: [Int]] = [:], order: [Place] = [], result: [Int: (Double, Double)] = [:]
        var ends: [Int: (axis: Axis, isPositive: Bool)] = [:]
        for (index, mark) in marks.enumerated() where mark.kind == .bar || mark.kind == .area {
            let axis = valueAxis(mark)
            guard case .value(let value) = axis == .horizontal ? mark.x : mark.y, let amount = value.start.scalar, value.end == nil, !value.start.isDate else { continue }
            guard mark.stacking != .unstacked else {
                result[index] = (0, amount)
                ends[index] = (axis, amount >= 0)
                continue
            }
            let across = axis == .horizontal ? mark.y : mark.x
            let place = Place(axis: axis, at: across.plotted.first?.start ?? .number(0), group: mark.style.positionBy?.value.start, kind: mark.kind)
            if places[place] == nil { order.append(place) }
            places[place, default: []].append(index)
        }
        for place in order {
            let indices = places[place]!
            func amount(_ index: Int) -> Double { ((place.axis == .horizontal ? marks[index].x : marks[index].y).plotted.first?.start.scalar) ?? 0 }
            let method = marks[indices[0]].stacking
            var up = 0.0, down = 0.0
            var top: Int?, bottom: Int?
            let total = indices.reduce(0) { $0 + abs(amount($1)) }
            for index in indices {
                var value = amount(index)
                if method == .normalized { value = total == 0 ? 0 : value / total * 100 }
                if value >= 0 {
                    result[index] = (up, up + value)
                    up += value
                    if value > 0 { top = index }
                } else {
                    result[index] = (down, down + value)
                    down += value
                    bottom = index
                }
            }
            if let top { ends[top] = (place.axis, true) }
            if let bottom { ends[bottom] = (place.axis, false) }
            if method == .center { for index in indices { result[index]!.0 -= (up + down) / 2; result[index]!.1 -= (up + down) / 2 } }
        }
        return (result, ends)
    }
}

// MARK: - Functions

enum Functions {
    static let samples = 200

    static func domain(_ domain: ClosedRange<Double>?, _ x: PositionScale) -> ClosedRange<Double>? {
        var shown: ClosedRange<Double>?
        if case .numbers(let low, let high) = x.values, high > low { shown = low...high }
        guard let domain else { return shown }
        guard let shown, shown.overlaps(domain) else { return domain }
        return domain.clamped(to: shown)
    }

    /// How far a function goes along an axis.
    static func extent(_ function: Mark.Function, _ domain: ClosedRange<Double>?, _ axis: Axis, xDomain: PositionScale?) -> [Datum] {
        func spread(_ range: ClosedRange<Double>, _ values: (Double) -> [Double]) -> [Datum] {
            let all = (0...samples).flatMap { values(range.lowerBound + (range.upperBound - range.lowerBound) * Double($0) / Double(samples)) }.filter(\.isFinite)
            guard let low = all.min(), let high = all.max() else { return [] }
            return [.number(low), .number(high)]
        }
        if case .parametric(let point, let range) = function { return spread(range) { axis == .horizontal ? [point($0).x] : [point($0).y] } }
        if axis == .horizontal { return domain.map { [.number($0.lowerBound), .number($0.upperBound)] } ?? [] }
        guard let range = xDomain.flatMap({ self.domain(domain, $0) }) else { return [] }
        switch function {
        case .line(let value): return spread(range) { [value($0)] }
        case .area(let values): return spread(range) { let (a, b) = values($0); return [a, b] }
        case .parametric: return []
        }
    }
}
