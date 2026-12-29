// SPDX-License-Identifier: MIT OR Apache-2.0
// Legends: what the styles of a chart's marks stand for.
import SwiftUI

struct LegendRequest {
    var position = AnnotationPosition.automatic
    var alignment: Alignment?
    var spacing: CGFloat?
    var view: AnyView?
    var isHidden = false
}

extension View {
    nonisolated public func chartLegend<Content>(position: AnnotationPosition = .automatic, alignment: Alignment? = nil, spacing: CGFloat? = nil, @ViewBuilder content: () -> Content) -> some View where Content: View {
        let request = LegendRequest(position: position, alignment: alignment, spacing: spacing, view: AnyView(content()))
        return chart { $0.legend = request }
    }

    @MainActor @preconcurrency public func chartLegend(position: AnnotationPosition = .automatic, alignment: Alignment? = nil, spacing: CGFloat? = nil) -> some View {
        chart { $0.legend = LegendRequest(position: position, alignment: alignment, spacing: spacing) }
    }

    @MainActor @preconcurrency public func chartLegend(_ visibility: Visibility) -> some View {
        chart { $0.legend = LegendRequest(isHidden: visibility == .hidden) }
    }
}

struct ChartWithLegend<Content: View>: View {
    let model: ChartModel
    @ViewBuilder let content: Content

    private var hasLegend: Bool { !model.settings.legend.isHidden && !LegendSection.all(model).isEmpty }

    var body: some View {
        let request = model.settings.legend
        if !hasLegend {
            content.clipped()
        } else {
            switch request.position.place {
            case .automatic, .bottom: beside(.bottom, request)
            case .top: beside(.top, request)
            case .leading: beside(.leading, request)
            case .trailing: beside(.trailing, request)
            case .overlay: over(request.alignment ?? .topTrailing)
            default:
                let _ = print("Charts: Legend position can only be top, bottom, leading, trailing, or overlay.")
                over(.topLeading)
            }
        }
    }

    private func beside(_ edge: Edge, _ request: LegendRequest) -> some View {
        LegendLayout(edge: edge, alignment: request.alignment ?? .topLeading, spacing: request.spacing) {
            content
            legend(isColumn: edge.axis == .vertical).accessibilityHidden(model.settings.legend.view == nil)
        }
        .clipped()
    }

    /// In a corner of the plot.
    private func over(_ alignment: Alignment) -> some View {
        content.clipped().overlayPreferenceValue(ChartProxyKey.self) { value in
            GeometryReader { chart in
                if let frame = value.proxy?.plotContainerFrame {
                    let plot = chart[frame]
                    legend(isColumn: false).padding(model.settings.legend.spacing ?? 8)
                        .accessibilityHidden(model.settings.legend.view == nil)
                        .frame(width: plot.width, height: plot.height, alignment: alignment)
                        .offset(x: plot.minX, y: plot.minY)
                }
            }
        }
    }

    @ViewBuilder private func legend(isColumn: Bool) -> some View {
        if let view = model.settings.legend.view { view.foregroundStyle(.tint) } else { LegendView(sections: LegendSection.all(model), model: model, isColumn: isColumn) }
    }
}

/// The chart takes what the legend leaves.
private struct LegendLayout: Layout {
    let edge: Edge
    let alignment: Alignment
    let spacing: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions(by: ChartMetrics.size) }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        // (it may be wider than its room, and is told of the room, not of its size, so that its rows stay the same)
        let room = ProposedViewSize(bounds.size), legend = subviews[1].sizeThatFits(room), axis = edge.axis
        // as far apart as a chart and a legend under it are, on every side
        let gap = spacing ?? subviews[0].spacing.distance(to: subviews[1].spacing, along: axis == .horizontal ? .vertical : .horizontal)
        var chart = bounds, place = bounds.origin
        if axis == .horizontal {
            chart.size.height = max(bounds.height - gap - legend.height, 0)
            place.x = alignment.horizontal == .center ? bounds.midX - legend.width / 2 : alignment.horizontal == .trailing ? bounds.maxX - legend.width : bounds.minX
            if edge == .top { chart.origin.y = bounds.maxY - chart.height } else { place.y = bounds.maxY - legend.height }
        } else {
            chart.size.width = max(bounds.width - gap - legend.width, 0)
            place.y = alignment.vertical == .center ? bounds.midY - legend.height / 2 : alignment.vertical == .bottom ? bounds.maxY - legend.height : bounds.minY
            if edge == .leading { chart.origin.x = bounds.maxX - chart.width } else { place.x = bounds.maxX - legend.width }
        }
        subviews[0].place(at: chart.origin, proposal: ProposedViewSize(chart.size))
        subviews[1].place(at: place, proposal: room)
    }
}

/// Styles that are for the same values share a part of the legend.
struct LegendSection {
    var label: Text?
    var values: [Datum] = []
    var range: (low: Double, high: Double)?
    var hasForeground = false, hasSymbol = false, hasLine = false, hasSize = false

    static func all(_ model: ChartModel) -> [LegendSection] {
        var sections: [LegendSection] = []
        func add<Style>(_ scale: StyleScale<Style>?, _ mark: WritableKeyPath<LegendSection, Bool>) {
            guard let scale else { return }
            switch scale.values {
            case .names(let names):
                guard !names.isEmpty else { return }
                let place = sections.firstIndex { $0.range == nil && $0.values == names && !$0.hasSize } ?? {
                    sections.append(LegendSection(label: scale.label, values: names))
                    return sections.count - 1
                }()
                sections[place][keyPath: mark] = true
            case .numbers(let low, let high):
                var section = LegendSection(label: scale.label, range: (low, high))
                section[keyPath: mark] = true
                sections.append(section)
            }
        }
        add(model.foreground, \.hasForeground)
        add(model.symbols, \.hasSymbol)
        add(model.lines, \.hasLine)
        add(model.sizes, \.hasSize)
        return sections
    }
}

private struct LegendView: View {
    let sections: [LegendSection]
    let model: ChartModel
    let isColumn: Bool

    var body: some View {
        LegendRows(isColumn: isColumn) {
            ForEach(sections.indices, id: \.self) { index in
                let section = sections[index]
                if section.range == nil {
                    ForEach(section.values, id: \.self) { value in
                        if section.hasSize { SizeItem(value: value, text: name(value, section), model: model) } else { LegendItem(section: section, value: value, text: name(value, section), model: model) }
                    }
                } else if section.hasSize {
                    ForEach(sizes(section), id: \.self) { SizeItem(value: .number($0), text: AxisText.numbers([$0])(.number($0)), model: model) }
                } else {
                    GradientBar(section: section, model: model)
                }
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }

    private func name(_ value: Datum, _ section: LegendSection) -> String { value.name ?? AxisText.text(for: section.values, AxisScaleInfo(axis: .horizontal))(value) }

    /// Round values of a size's scale, without the one that has no size.
    private func sizes(_ section: LegendSection) -> [Double] {
        guard let (low, high) = section.range, let step = RoundSteps.step(low, high, desiredCount: 3) else { return [] }
        return RoundSteps.values(low, high, step: step).filter { $0 != 0 }
    }
}

/// Items in columns, each as wide as its widest: as many as each row has room for by itself, so that the
/// columns together may go beyond the edge, as on macOS.
struct LegendRows: Layout {
    let isColumn: Bool
    static let columnSpacing: CGFloat = 8, rowSpacing: CGFloat = 8

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (size: CGSize, places: [CGPoint]) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        guard !sizes.isEmpty else { return (.zero, []) }
        func widths(_ columns: Int) -> [CGFloat] {
            (0..<columns).map { column in stride(from: column, to: sizes.count, by: columns).map { sizes[$0].width }.max() ?? 0 }
        }
        func total(_ widths: [CGFloat]) -> CGFloat { widths.reduce(0, +) + Self.columnSpacing * CGFloat(widths.count - 1) }
        func fits(_ columns: Int) -> Bool {
            stride(from: 0, to: sizes.count, by: columns).allSatisfy { total(sizes[$0..<min($0 + columns, sizes.count)].map(\.width)) <= width }
        }
        let columns = isColumn ? 1 : (1...sizes.count).reversed().first(where: fits) ?? 1, across = widths(columns)
        var places: [CGPoint] = [], y: CGFloat = 0
        for start in stride(from: 0, to: sizes.count, by: columns) {
            let row = sizes[start..<min(start + columns, sizes.count)], height = row.map(\.height).max()!
            var x: CGFloat = 0
            for (size, column) in zip(row, across) {
                places.append(CGPoint(x: x, y: y + (height - size.height) / 2))
                x += column + Self.columnSpacing
            }
            y += height + Self.rowSpacing
        }
        return (CGSize(width: total(across), height: y - Self.rowSpacing), places)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { arrange(proposal.width ?? .infinity, subviews).size }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, place) in zip(subviews, arrange(proposal.width ?? .infinity, subviews).places) {
            subview.place(at: CGPoint(x: bounds.minX + place.x, y: bounds.minY + place.y), proposal: .unspecified)
        }
    }
}

private struct LegendItem: View {
    let section: LegendSection
    let value: Datum
    let text: String
    let model: ChartModel

    var body: some View {
        let style = section.hasForeground ? model.foreground?.style(value) : nil, line = section.hasLine ? model.lines?.style(value) : nil
        HStack(spacing: 5) {
            Canvas { context, size in
                let shading = GraphicsContext.Shading.style(style ?? AnyShapeStyle(.blue))
                if section.hasLine {
                    context.stroke(Path { $0.move(to: CGPoint(x: 0, y: size.height / 2)); $0.addLine(to: CGPoint(x: size.width, y: size.height / 2)) }, with: shading, style: line ?? StrokeStyle(lineWidth: 2))
                }
                if section.hasSymbol || !section.hasLine {
                    let shape = (section.hasSymbol ? model.symbols?.style(value) : nil) ?? AnyChartSymbolShape(.circle), unit = shape.perceptualUnitRect, side: CGFloat = 7
                    let corner = CGPoint(x: (size.width - side) / 2, y: (size.height - side) / 2)
                    context.fill(shape.path(in: CGRect(x: corner.x + unit.minX * side, y: corner.y + unit.minY * side, width: unit.width * side, height: unit.height * side)), with: shading)
                }
            }
            .frame(width: section.hasLine ? 16 : 8, height: 8)
            Text(verbatim: text)
        }
    }
}

private struct SizeItem: View {
    let value: Datum
    let text: String
    let model: ChartModel

    var body: some View {
        let area = model.sizes?.style(value) ?? 0, side = area.squareRoot() * AnyChartSymbolShape(.circle).perceptualUnitRect.width
        HStack(spacing: 5) {
            Circle().fill(.blue).frame(width: side, height: side)
            Text(verbatim: text)
        }
    }
}

/// The colours of a scale of numbers, with its round values under them.
private struct GradientBar: View {
    let section: LegendSection
    let model: ChartModel
    static let width: CGFloat = 120

    var body: some View {
        if let range = section.range, range.high > range.low {
            let step = RoundSteps.step(range.low, range.high, desiredCount: 3) ?? (range.high - range.low)
            let values = RoundSteps.values(range.low, range.high, step: step)
            let low = values.first ?? range.low, high = values.last ?? range.high
            let isDate = model.foreground?.isDate == true, text = AxisText.numbers(values)
            Canvas { context, size in
                // a column of colour for each half point
                for index in 0..<Int(Self.width * 2) {
                    let part = (Double(index) + 0.5) / Double(Self.width * 2), value = low + (high - low) * part
                    guard let style = model.foreground?.style(isDate ? .date(value) : .number(value)) else { continue }
                    context.fill(Path(CGRect(x: 4 + CGFloat(index) / 2, y: 0, width: 0.5, height: 12)), with: .style(style))
                }
                for value in values {
                    let x = 4 + Self.width * CGFloat((value - low) / (high - low))
                    context.stroke(Path { $0.move(to: CGPoint(x: x, y: 12)); $0.addLine(to: CGPoint(x: x, y: 16)) }, with: .style(AxisMetrics.lineStyle), style: AxisMetrics.line)
                    context.draw(Text(verbatim: text(.number(value))), at: CGPoint(x: x, y: 18), anchor: .top)
                }
            }
            .frame(width: Self.width + 20, height: 32)
        }
    }
}
