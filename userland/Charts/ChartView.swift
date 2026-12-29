// SPDX-License-Identifier: MIT OR Apache-2.0
// The chart: its marks collected, its scales found, and its plot, axes, titles and legend laid
// out around each other.
import SwiftUI

@MainActor @preconcurrency public struct Chart<Content>: View where Content: ChartContent {
    let content: Content

    nonisolated public init(@ChartContentBuilder content: () -> Content) { self.content = content() }

    nonisolated public init<Data, C>(_ data: Data, @ChartContentBuilder content: @escaping (Data.Element) -> C) where Content == ForEach<Data, Data.Element.ID, C>, Data: RandomAccessCollection, C: ChartContent, Data.Element: Identifiable {
        self.content = ForEach(data, content: content)
    }

    nonisolated public init<Data, ID, C>(_ data: Data, id: KeyPath<Data.Element, ID>, @ChartContentBuilder content: @escaping (Data.Element) -> C) where Content == ForEach<Data, ID, C>, Data: RandomAccessCollection, ID: Hashable, C: ChartContent {
        self.content = ForEach(data, id: id, content: content)
    }

    @usableFromInline var actualBody: some View {
        ChartView { inputs in _ = Content._renderChartContent(content, inputs) }
    }

    public var body: some View { actualBody }
}

extension Chart: Sendable {}

private struct ChartView: View {
    let render: @MainActor (_ChartContentRenderInputs) -> Void
    @Environment(\.chartSettings) private var settings
    @State private var history = ChartHistory()

    var body: some View {
        let collector = MarkCollector()
        render(_ChartContentRenderInputs(collector: collector))
        let model = ChartModel(items: collector.items, symbolViews: collector.symbolViews, settings: settings)
        history.change(to: model)
        return InSteps(progress: history.step) { [history] progress in
            let phase = history.phase(at: progress)
            ChartWithLegend(model: model) {
                if model.padsForAnnotations {
                    PaddedChart(model: model, phase: phase).transition(.identity)
                } else {
                    ChartBody(model: model, phase: phase).transition(.identity)
                }
            }
        }
        // what is inside a chart isn't the chart's own business
        .environment(\.chartSettings, ChartSettings())
    }
}

// MARK: - Annotations that the scales make room for

extension ChartModel {
    private func pads(_ strategy: AnnotationOverflowResolution.Strategy) -> Bool {
        switch strategy.kind {
        case .automatic, .padScale: true
        default: false
        }
    }

    var padsForAnnotations: Bool {
        marks.contains { mark in mark.kind != .sector && mark.style.annotations.contains { pads($0.overflow.x) || pads($0.overflow.y) } }
    }

    /// The same chart with scales that go far enough for annotations of these sizes, in order.
    func padded(_ size: CGSize, _ sizes: [CGSize]) -> ChartModel {
        // about what the axes leave
        let plot = CGSize(width: max(size.width - (groups(.trailing).isEmpty ? 0 : 24), 1), height: max(size.height - (groups(.bottom).isEmpty ? 0 : 18), 1))
        var first = 0
        // the round values come after the room for the annotations
        for scale in [\ChartModel.x, \.y] {
            if case .numbers = self[keyPath: scale].values, let data = self[keyPath: scale].data { self[keyPath: scale].values = .numbers(low: data.low, high: data.high) }
        }
        let geometry = PlotGeometry(self, plot)
        let placed = PlacedAnnotation.all(geometry.place(items, from: &first), geometry)
        var over = Insets()
        for (annotation, size) in zip(placed, sizes) {
            let rect = annotation.rect(size)
            if pads(annotation.annotation.overflow.x) {
                over.xStart = max(over.xStart, -rect.minX)
                over.xEnd = max(over.xEnd, rect.maxX - plot.width)
            }
            if pads(annotation.annotation.overflow.y) {
                over.yStart = max(over.yStart, rect.maxY - plot.height)
                over.yEnd = max(over.yEnd, -rect.minY)
            }
        }
        func values(_ scale: PositionScale, _ length: CGFloat, _ request: PositionScaleRequest?) -> CGFloat {
            if case .values = request?.domain { return 0 }
            guard case .numbers(let low, let high) = scale.values, scale.spacing == .linear else { return 0 }
            return CGFloat(high - low) / length
        }
        let across = values(x, plot.width, settings.xScale), up = values(y, plot.height, settings.yScale)
        let padding = Insets(xStart: over.xStart * across, xEnd: over.xEnd * across, yStart: over.yStart * up, yEnd: over.yEnd * up)
        return ChartModel(items: items, symbolViews: symbolViews, settings: settings, padding: padding)
    }
}

private final class AnnotationSizes { var sizes: [CGSize] = [] }

/// Measures the annotations before the chart is made.
private struct PaddedChart: View {
    let model: ChartModel
    let phase: ChartPhase

    var body: some View {
        let sizes = AnnotationSizes()
        var first = 0
        let geometry = PlotGeometry(model, CGSize(width: 100, height: 100))
        let annotations = PlacedAnnotation.all(geometry.place(model.items, from: &first), geometry)
        return Measured(sizes: sizes) {
            GeometryReader { proxy in
                let padded = model.padded(proxy.size, sizes.sizes)
                let _ = model.shown = padded
                ChartBody(model: padded, phase: phase, measured: model)
            }
            ForEach(annotations.indices, id: \.self) { annotations[$0].view.hidden() }
        }
    }

    private struct Measured: Layout {
        let sizes: AnnotationSizes
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions(by: ChartMetrics.size) }
        func spacing(subviews: Subviews, cache: inout ()) -> ViewSpacing { subviews.first?.spacing ?? ViewSpacing() }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            sizes.sizes = subviews.dropFirst().map { $0.sizeThatFits(.unspecified) }
            for subview in subviews.dropFirst() { subview.place(at: bounds.origin, proposal: .unspecified) }
            subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }
}

// MARK: - The chart without its legend

enum ChartMetrics {
    static let size = CGSize(width: 100, height: 100)
    static let titleSpacing: CGFloat = 8
}

enum ChartSlot {
    case plot
    /// what is seen of a plot that scrolls
    case container
    /// (measured, if it is what its room is for)
    case axis(Edge, isMeasured: Bool)
    /// takes an axis's room and is somewhere else
    case axisRoom(Edge)
    case title(Edge, isX: Bool, alignment: Alignment, spacing: CGFloat)
}

private struct ChartSlotKey: LayoutValueKey { static let defaultValue = ChartSlot.plot }

private struct ChartLayout: Layout {
    let model: ChartModel
    let surroundings: PlotSurroundings
    /// the size of what is outside, for a part that scrolls inside
    var scrolls: Axis.Set = []

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions(by: ChartMetrics.size) }
    func spacing(subviews: Subviews, cache: inout ()) -> ViewSpacing { subviews.first?.spacing ?? ViewSpacing() }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var plot = bounds
        func take(_ edge: Edge, _ length: CGFloat) {
            switch edge {
            case .top: plot.origin.y += length; plot.size.height -= length
            case .bottom: plot.size.height -= length
            case .leading: plot.origin.x += length; plot.size.width -= length
            case .trailing: plot.size.width -= length
            }
        }
        var titles: [Edge: CGFloat] = [:], axes: [Edge: CGFloat] = [:], taken: [Edge: CGFloat] = [:]
        for subview in subviews {
            switch subview[ChartSlotKey.self] {
            case .plot, .container: break
            case .axis(_, false): break
            case .axis(let edge, _), .axisRoom(let edge):
                let size = subview.sizeThatFits(ProposedViewSize(bounds.size))
                axes[edge] = max(axes[edge] ?? 0, edge.axis == .horizontal ? size.height : size.width)
            case .title(let edge, _, _, let spacing):
                let size = subview.sizeThatFits(.unspecified)
                titles[edge, default: 0] += (edge.axis == .horizontal ? size.height : size.width) + spacing
            }
        }
        for (edge, length) in titles { take(edge, length) }
        for (edge, length) in axes { take(edge, length) }
        plot.size.width = max(plot.width, 0)
        plot.size.height = max(plot.height, 0)
        surroundings.plotSize = plot.size
        surroundings.plotOrigin = CGPoint(x: plot.minX - bounds.minX, y: plot.minY - bounds.minY)
        surroundings.chartSize = bounds.size
        for subview in subviews {
            switch subview[ChartSlotKey.self] {
            case .plot:
                var whole = plot
                // what scrolls has its axes with it
                if scrolls.contains(.horizontal) { whole.origin.y -= axes[.top] ?? 0; whole.size.height += (axes[.top] ?? 0) + (axes[.bottom] ?? 0) }
                if scrolls.contains(.vertical) { whole.origin.x -= axes[.leading] ?? 0; whole.size.width += (axes[.leading] ?? 0) + (axes[.trailing] ?? 0) }
                surroundings.axesSize = CGSize(width: whole.width - plot.width, height: whole.height - plot.height)
                subview.place(at: whole.origin, proposal: ProposedViewSize(whole.size))
            case .container: subview.place(at: plot.origin, proposal: ProposedViewSize(plot.size))
            case .axisRoom: subview.place(at: bounds.origin, proposal: .zero)
            case .axis(let edge, _):
                let thick = axes[edge] ?? 0
                let rect = switch edge {
                case .bottom: CGRect(x: plot.minX, y: plot.maxY, width: plot.width, height: thick)
                case .top: CGRect(x: plot.minX, y: plot.minY - thick, width: plot.width, height: thick)
                case .leading: CGRect(x: plot.minX - thick, y: plot.minY, width: thick, height: plot.height)
                case .trailing: CGRect(x: plot.maxX, y: plot.minY, width: thick, height: plot.height)
                }
                subview.place(at: rect.origin, proposal: ProposedViewSize(rect.size))
            case .title(let edge, let isX, let alignment, let spacing):
                let size = subview.sizeThatFits(.unspecified), thick = axes[edge] ?? 0, used = taken[edge] ?? 0
                taken[edge] = used + (edge.axis == .horizontal ? size.height : size.width) + spacing
                // a title above or below is over its own axis: x's over the plot, y's over the chart
                let along = isX ? plot : bounds
                func across() -> CGFloat { alignment.horizontal == .leading ? along.minX : alignment.horizontal == .trailing ? along.maxX - size.width : along.midX - size.width / 2 }
                func down() -> CGFloat { alignment.vertical == .top ? plot.minY : alignment.vertical == .bottom ? plot.maxY - size.height : plot.midY - size.height / 2 }
                let origin = switch edge {
                case .bottom: CGPoint(x: across(), y: plot.maxY + thick + spacing + used)
                case .top: CGPoint(x: across(), y: plot.minY - thick - spacing - used - size.height)
                case .leading: CGPoint(x: plot.minX - thick - spacing - used - size.width, y: down())
                case .trailing: CGPoint(x: plot.maxX + thick + spacing + used, y: down())
                }
                subview.place(at: origin, proposal: .unspecified)
            }
        }
    }
}

struct ChartBody: View {
    let model: ChartModel
    let phase: ChartPhase
    /// the chart that the axes' room is for, where it isn't the same one
    var measured: ChartModel?

    var body: some View {
        let scrolls = model.settings.scroll.axes
        if scrolls.isEmpty {
            let surroundings = PlotSurroundings()
            ChartLayout(model: model, surroundings: surroundings) {
                PlotView(model: model, phase: phase, surroundings: surroundings).layoutValue(key: ChartSlotKey.self, value: .plot)
                axes([.top, .bottom, .leading, .trailing], room: false, surroundings)
                titles
            }
        } else {
            let outside = PlotSurroundings()
            let along: [Edge] = (scrolls.contains(.horizontal) ? [.top, .bottom] : []) + (scrolls.contains(.vertical) ? [.leading, .trailing] : [])
            ChartLayout(model: model, surroundings: outside, scrolls: scrolls) {
                ScrollingPlot(model: model, outside: outside) {
                    let surroundings = PlotSurroundings(sharing: outside)
                    ChartLayout(model: model, surroundings: surroundings) {
                        PlotView(model: model, phase: phase, surroundings: surroundings).layoutValue(key: ChartSlotKey.self, value: .plot)
                        axes(along, room: false, surroundings)
                    }
                }
                .layoutValue(key: ChartSlotKey.self, value: .plot)
                Color.clear.allowsHitTesting(false).accessibilityHidden(true)
                    .transformAnchorPreference(key: ChartProxyKey.self, value: .bounds) { $0.container = $1 }
                    .layoutValue(key: ChartSlotKey.self, value: .container)
                axes([.top, .bottom, .leading, .trailing].filter { !along.contains($0) }, room: false, outside)
                axes(along, room: true, outside)
                titles
            }
        }
    }

    @ViewBuilder private func axes(_ edges: [Edge], room: Bool, _ surroundings: PlotSurroundings) -> some View {
        if let measured, !room {
            regions(edges, model, .shown, surroundings)
            regions(edges, measured, .room, PlotSurroundings())
        } else {
            regions(edges, room ? measured ?? model : model, room ? .room : .both, surroundings)
        }
    }

    private enum Use { case shown, room, both }

    private func regions(_ edges: [Edge], _ model: ChartModel, _ use: Use, _ surroundings: PlotSurroundings) -> some View {
        let shown = edges.filter { !model.groups($0).isEmpty || !(phase.from?.model.shown.groups($0).isEmpty ?? true) }, room = use == .room
        return ForEach(shown, id: \.self) { edge in
            AxisRegion(edge, model, phase, surroundings)
                .opacity(room ? 0 : 1).accessibilityHidden(true)
                .layoutValue(key: ChartSlotKey.self, value: room ? .axisRoom(edge) : .axis(edge, isMeasured: use == .both))
        }
    }

    @ViewBuilder private var titles: some View {
        let x = model.settings.xTitles.map { ($0, true) }, y = model.settings.yTitles.map { ($0, false) }
        let all = x + y
        ForEach(all.indices, id: \.self) { index in
            let (title, isX) = all[index], edge = title.edge(isX: isX)
            title.view.font(.subheadline).foregroundStyle(.secondary)
                .turned(edge.axis == .horizontal ? nil : .degrees(-90))
                .accessibilityHidden(true)
                .layoutValue(key: ChartSlotKey.self, value: .title(edge, isX: isX, alignment: title.alignment(isX: isX), spacing: title.spacing ?? ChartMetrics.titleSpacing))
        }
    }
}

extension AxisTitle {
    func edge(isX: Bool) -> Edge {
        switch position.place {
        case .top, .topLeading, .topTrailing: .top
        case .bottom, .bottomLeading, .bottomTrailing: .bottom
        case .leading: .leading
        case .trailing: .trailing
        case .automatic, .overlay: isX ? .bottom : .top
        }
    }

    func alignment(isX: Bool) -> Alignment {
        if let alignment { return alignment }
        switch position.place {
        case .leading, .trailing: return .center
        default: return isX ? .leading : .trailing
        }
    }
}
