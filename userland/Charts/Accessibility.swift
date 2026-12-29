// SPDX-License-Identifier: MIT OR Apache-2.0
// What assistive technologies find in a plot: an element for each name or round step along the
// chart's axis, with the marks that are in it (docs/design/CHARTS.md has the measurements).
import SwiftUI

struct MarkElements: View {
    let geometry: PlotGeometry
    let items: [PlacedItem]

    var body: some View {
        let elements = MarkElement.all(items, geometry)
        ZStack(alignment: .topLeading) {
            ForEach(elements.indices, id: \.self) { index in
                let element = elements[index]
                element.content.reduce(AnyView(
                    Rectangle()
                        .accessibilityElement()
                        .accessibilityLabel(element.label)
                        .accessibilityIdentifier(element.identifier ?? "")
                )) { view, item in
                    AnyView(view.accessibilityCustomContent(AccessibilityCustomContentKey(item.label, id: item.id), item.value))
                }
                .frame(width: max(element.frame.width, 1), height: max(element.frame.height, 1))
                .offset(x: element.frame.minX, y: element.frame.minY)
            }
        }
        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
    }
}

struct MarkElement {
    struct Content { var id: String; var label: Text; var value: Text }

    /// from this many marks on they aren't told one by one
    static let manyMarks = 10

    var label: Text
    var identifier: String?
    var content: [Content] = []
    var frame: CGRect

    @MainActor static func all(_ items: [PlacedItem], _ geometry: PlotGeometry) -> [MarkElement] {
        var frames: [Int: CGRect] = [:]
        func add(_ items: [PlacedItem]) {
            for item in items {
                switch item.content {
                case .layer(let items): add(items)
                case .mark(let mark):
                    for (index, frame) in zip(mark.indices, mark.frames) {
                        // a sector's place for annotations is a point
                        frames[index] = if geometry.model.marks[index].kind == .sector, case .fill(let path)? = mark.drawings.first { path.boundingRect } else { frame }
                    }
                }
            }
        }
        add(items)
        // a line of one point isn't drawn, and is still told
        let marks = geometry.model.marks.enumerated().compactMap { index, mark -> (index: Int, frame: CGRect)? in
            guard !mark.style.accessibilityHidden else { return nil }
            return (frames[index] ?? (mark.kind == .line || mark.kind == .area ? .zero : nil)).map { (index, $0) }
        }
        let writer = MarkWriter(geometry)
        var alone: [MarkElement] = [], groups: [MarkWriter.Group: [(index: Int, frame: CGRect)]] = [:], order: [MarkWriter.Group] = []
        for mark in marks {
            let found = writer.groups(geometry.model.marks[mark.index])
            if found.isEmpty { alone.append(writer.element([mark], in: nil)) }
            for group in found {
                if groups[group] == nil { order.append(group) }
                groups[group, default: []].append(mark)
            }
        }
        return alone + order.map { writer.element(groups[$0]!, in: $0) }
    }
}

/// Puts marks into groups, and marks and groups into words.
@MainActor private struct MarkWriter {
    enum Group: Hashable {
        case name(Axis, String)
        case numbers(Axis, Int)
        case dates(Axis, Int)
    }

    /// The round steps along an axis.
    private struct Bins {
        var step = 0.0
        var dates: [Date] = []
        var write: (Double) -> String = { $0.formatted() }

        func range(_ index: Int) -> (Double, Double) {
            dates.isEmpty ? (Double(index) * step, Double(index + 1) * step) : (dates[index].timeIntervalSinceReferenceDate, dates[index + 1].timeIntervalSinceReferenceDate)
        }
    }

    private let geometry: PlotGeometry
    private let x: Bins, y: Bins
    private var model: ChartModel { geometry.model }

    init(_ geometry: PlotGeometry) {
        self.geometry = geometry
        x = Self.bins(geometry.model.x)
        y = Self.bins(geometry.model.y)
    }

    private static let wanted = 10

    private static func bins(_ scale: PositionScale) -> Bins {
        guard case .numbers(let low, let high) = scale.values else { return Bins() }
        if scale.isDate {
            let calendar = Calendar.autoupdatingCurrent, from = Date(timeIntervalSinceReferenceDate: low), to = Date(timeIntervalSinceReferenceDate: high)
            let step = low < high ? DateStep.best(from, to, desiredCount: wanted, calendar: calendar) : DateStep(component: .minute, count: 1, seconds: 60)
            var dates = step.values(from, to, calendar: calendar)
            // one more, for a mark at the end
            if let last = dates.last, last <= to, let next = calendar.date(byAdding: step.component, value: step.count, to: last) { dates.append(next) }
            let style = style(step)
            return Bins(dates: dates) { Date(timeIntervalSinceReferenceDate: $0).formatted(style) }
        }
        let step = RoundSteps.step(low, high, desiredCount: wanted) ?? 1
        let digits = max(0, 1 - Int(log10(step).rounded(.down)))
        return Bins(step: step) { ($0 == 0 ? 0 : $0).formatted(.number.precision(.fractionLength(0...digits))) }
    }

    /// Dates are told by the unit of which a step has a dozen or so.
    private static func style(_ step: DateStep) -> Date.FormatStyle {
        let month = Date.FormatStyle.dateTime.year().month(.abbreviated), day = month.day()
        return switch (step.component, step.count) {
        case (.second, ..<15): day.hour().minute().second().secondFraction(.fractional(3))
        case (.second, _), (.minute, ..<15): day.hour().minute().second()
        case (.minute, _), (.hour, ..<12): day.hour().minute()
        case (.hour, _), (.day, _), (.weekOfYear, 1): day.hour()
        case (.weekOfYear, _), (.month, _): day
        default: month
        }
    }

    private func bins(_ axis: Axis) -> Bins { axis == .horizontal ? x : y }
    private func ruler(_ axis: Axis) -> Ruler { axis == .horizontal ? geometry.x : geometry.y }
    private func channel(_ mark: Mark, _ axis: Axis) -> Channel { axis == .horizontal ? mark.x : mark.y }
    private func value(_ mark: Mark, _ axis: Axis) -> Plotted? { if case .value(let value) = channel(mark, axis) { value } else { nil } }
    private func range(_ mark: Mark, _ axis: Axis) -> (Plotted, Plotted)? { if case .range(let start, let end) = channel(mark, axis) { (start, end) } else { nil } }

    /// The axis that a mark is found by: the names', the dates', or else the horizontal one.
    private func axis(_ mark: Mark) -> Axis? {
        guard mark.kind != .rule, mark.kind != .sector else { return nil }
        guard let x = value(mark, .horizontal) else { return value(mark, .vertical).map { $0.start.name != nil || $0.start.isDate } == true ? .vertical : nil }
        guard let y = value(mark, .vertical) else { return range(mark, .vertical) == nil ? nil : .horizontal }
        if x.start.name != nil { return .horizontal }
        return y.start.name != nil || (y.start.isDate && !x.start.isDate) ? .vertical : .horizontal
    }

    /// The groups that a mark is in: a function is in all of those that it is drawn over.
    func groups(_ mark: Mark) -> [Group] {
        if let (_, domain) = mark.function, case .numbers(let low, let high) = model.x.values, !model.x.isDate {
            guard let from = bin(.horizontal, domain?.lowerBound ?? low), let to = bin(.horizontal, domain?.upperBound ?? high), from <= to else { return [] }
            return (from...to).map { .numbers(.horizontal, $0) }
        }
        guard let axis = axis(mark), let value = value(mark, axis) else { return [] }
        if let name = value.start.name { return [.name(axis, name)] }
        guard let scalar = value.middle.scalar, let index = bin(axis, scalar) else { return [] }
        return [value.start.isDate ? .dates(axis, index) : .numbers(axis, index)]
    }

    private func bin(_ axis: Axis, _ value: Double) -> Int? {
        let bins = bins(axis)
        guard bins.dates.isEmpty else { return bins.dates.lastIndex { $0.timeIntervalSinceReferenceDate <= value }.flatMap { $0 + 1 < bins.dates.count ? $0 : nil } }
        let place = (value / bins.step).rounded(.down)
        return abs(place) < 1e15 ? Int(place) : nil
    }

    // MARK: Elements

    func element(_ marks: [(index: Int, frame: CGRect)], in group: Group?) -> MarkElement {
        let first = model.marks[marks[0].index]
        let frame = marks.dropFirst().reduce(self.frame(marks[0], group)) { $0.union(self.frame($1, group)) }
        let plotted = marks.map { model.marks[$0.index] }.filter { $0.function == nil }
        var element = MarkElement(label: Text(verbatim: name(group) ?? ""), identifier: first.style.accessibilityIdentifier, frame: frame)
        if marks.count == 1 {
            let more = [Axis.horizontal, .vertical].compactMap { axis in range(first, axis).map { text($0, axis) } } + names(first, in: group)
            let words = [name(group), more.isEmpty ? nil : more.joined(separator: ", ")].compactMap { $0 }
            element.label = first.style.accessibilityLabel ?? Text(verbatim: words.joined(separator: " "))
        } else if marks.count < MarkElement.manyMarks {
            element.content = contents(plotted, group)
        }
        return element
    }

    private func name(_ group: Group?) -> String? {
        switch group {
        case .name(_, let name): return name
        case .numbers(let axis, let index), .dates(let axis, let index):
            let bins = bins(axis), range = bins.range(index)
            return "\(bins.write(range.0)) to \(bins.write(range.1))"
        case nil: return nil
        }
    }

    /// What a mark is found in: all of the plot beside its name or step, except for a mark that has
    /// a place of its own in both directions.
    private func frame(_ mark: (index: Int, frame: CGRect), _ group: Group?) -> CGRect {
        guard let group else { return mark.frame }
        let (axis, along) = extent(group), plotted = model.marks[mark.index]
        if plotted.kind == .rectangle { return mark.frame }
        var part = along, across: (CGFloat, CGFloat) = (0, axis == .horizontal ? geometry.size.height : geometry.size.width)
        if plotted.kind == .bar {
            let own = axis == .horizontal ? (mark.frame.minX, mark.frame.maxX) : (mark.frame.minY, mark.frame.maxY)
            if let span = geometry.span(mark.index, axis, sizes: false), span.1 > span.0 { part = span } else { part = own }
            if range(plotted, axis == .horizontal ? .vertical : .horizontal) != nil { across = axis == .horizontal ? (mark.frame.minY, mark.frame.maxY) : (mark.frame.minX, mark.frame.maxX) }
        }
        return axis == .horizontal ? CGRect(x: part.0, y: across.0, width: part.1 - part.0, height: across.1 - across.0) : CGRect(x: across.0, y: part.0, width: across.1 - across.0, height: part.1 - part.0)
    }

    private func extent(_ group: Group) -> (Axis, (CGFloat, CGFloat)) {
        switch group {
        case .name(let axis, let name): return (axis, ruler(axis).band(name) ?? (0, 0))
        case .numbers(let axis, let index), .dates(let axis, let index):
            var range = bins(axis).range(index)
            // a logarithmic scale has no place for the zero that its first step begins with
            let scale = ruler(axis).scale
            if scale.spacing.isLogarithmic, case .numbers(let low, let high) = scale.values { range.0 = max(range.0, min(low, high)) }
            let a = ruler(axis).position(range.0), b = ruler(axis).position(range.1)
            return (axis, a.isFinite && b.isFinite ? (min(a, b), max(a, b)) : (0, 0))
        }
    }

    // MARK: Words

    /// Each mark is told by what sets it apart from the others here, and then by what comes next.
    private func contents(_ marks: [Mark], _ group: Group?) -> [MarkElement.Content] {
        let fields = marks.map { self.fields($0, group) }
        let most = fields.map(\.count).max() ?? 0
        let telling = (1..<max(most, 1)).first { count in Set(fields.map { $0.prefix(count).joined(separator: ", ") }).count == fields.count } ?? most
        var contents: [MarkElement.Content] = []
        for (mark, fields) in zip(marks, fields) {
            let label = fields.prefix(telling).joined(separator: ", ")
            let value = fields.dropFirst(telling).joined(separator: ", ")
            let content = MarkElement.Content(id: mark.style.accessibilityLabel.map { "\($0)" } ?? label, label: mark.style.accessibilityLabel ?? Text(verbatim: label), value: mark.style.accessibilityValue ?? Text(verbatim: value))
            if let index = contents.firstIndex(where: { $0.id == content.id }) { contents[index] = content } else { contents.append(content) }
        }
        return contents
    }

    /// The names of a mark, where it is in its group, and its other numbers.
    private func fields(_ mark: Mark, _ group: Group?) -> [String] {
        let axis: Axis? = switch group {
        case .name(let axis, _), .numbers(let axis, _), .dates(let axis, _): axis
        case nil: nil
        }
        let names = self.names(mark, in: group)
        // what it is found by, and then the rest
        var key: [String] = [], rest: [String] = []
        for along in [Axis.horizontal, .vertical] {
            if let range = range(mark, along) { key.append(text(range, along)) }
            guard let value = self.value(mark, along), value.start.name == nil else { continue }
            if along == axis {
                // a unit's place is the group's
                if value.end == nil { key.append(text(value.start, along)) }
            } else { rest.append(text(value.start, along)) }
        }
        rest += numbers(mark)
        return [names + key, rest].filter { !$0.isEmpty }.map { $0.joined(separator: ", ") }
    }

    /// The numbers that a mark is styled by.
    private func numbers(_ mark: Mark) -> [String] {
        let styles: [KeyPath<MarkStyle, Plotted?>] = [\.foregroundBy, \.symbolBy, \.symbolSizeBy]
        return styles.compactMap { by -> String? in
            guard case .number(let number) = mark.style[keyPath: by]?.start else { return nil }
            let all = model.marks.compactMap { (mark: Mark) -> Double? in mark.style[keyPath: by]?.start.scalar }
            return Self.text(number, (all.min() ?? number, all.max() ?? number))
        }
    }

    /// The names of a mark, without the one that its group is for.
    private func names(_ mark: Mark, in group: Group?) -> [String] {
        let own = [Axis.horizontal, .vertical].filter { if case .name($0, _) = group { false } else { true } }
        let styles = [mark.style.foregroundBy, mark.style.symbolBy, mark.style.symbolSizeBy, mark.style.positionBy?.value]
        return (own.compactMap { value(mark, $0) } + styles.compactMap { $0 }).compactMap(\.start.name).uniqued()
    }

    private func text(_ range: (Plotted, Plotted), _ axis: Axis) -> String { "\(text(range.0.start, axis)) to \(text(range.1.start, axis))" }

    private func text(_ datum: Datum, _ axis: Axis) -> String {
        switch datum {
        case .name(let name): name
        case .date(let seconds): bins(axis).write(seconds)
        case .number(let number): Self.text(number, ruler(axis).scale.data ?? (number, number))
        }
    }

    /// A number with the digits that tell a hundredth of what the numbers reach over.
    private static func text(_ number: Double, _ data: (low: Double, high: Double)) -> String {
        let length = max(data.high, 0) - min(data.low, 0), digits = length > 0 ? min(max(0, 2 - Int(log10(length).rounded(.down))), 15) : 0
        let text = number.formatted(.number.precision(.fractionLength(0...digits)))
        return text == "-0" ? "0" : text
    }
}
