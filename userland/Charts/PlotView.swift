// SPDX-License-Identifier: MIT OR Apache-2.0
// The plot: grid lines, marks and annotations.
import SwiftUI

/// What the layout of a chart tells the plot in it. The plot reads it once it has its size, which
/// is after the layout has placed it.
final class PlotSurroundings {
    var plotOrigin = CGPoint.zero
    var plotSize = CGSize.zero
    var chartSize = CGSize.zero
    /// the axes that scroll with the plot
    var axesSize = CGSize.zero
    /// what the names inside the plot take of the top of their bands
    var labelInset: CGFloat {
        get { shared.labelInset }
        set { shared.labelInset = newValue }
    }

    private final class Shared { var labelInset: CGFloat = 0 }
    private let shared: Shared

    init(sharing other: PlotSurroundings? = nil) { shared = other?.shared ?? Shared() }
}

/// The plot by itself, for a chart's plot style to change.
@MainActor @preconcurrency public struct ChartPlotContent: View {
    let view: AnyView
    public var body: some View { view }
}

extension ChartPlotContent: Sendable {}

struct PlotView: View {
    let model: ChartModel
    let surroundings: PlotSurroundings
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { proxy in
            let geometry = PlotGeometry(model, proxy.size, labelInset: surroundings.labelInset, displayScale: displayScale)
            let content = AnyView(PlotDrawing(geometry: geometry, origin: surroundings.plotOrigin, chartSize: surroundings.chartSize))
            model.settings.plotStyles.reversed().reduce(content) { view, style in AnyView(style(ChartPlotContent(view: view))) }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .transformAnchorPreference(key: ChartProxyKey.self, value: .bounds) { $0.plot = ChartProxy(geometry: geometry, frame: $1) }
                .modifier(PlotGestures(geometry: geometry))
        }
    }
}

struct PlotDrawing: View {
    let geometry: PlotGeometry
    let origin: CGPoint
    let chartSize: CGSize

    var body: some View {
        var first = 0
        let items = geometry.place(geometry.model.items, from: &first)
        let views = geometry.model.symbolViews
        let whole = chartSize == .zero ? geometry.size : chartSize
        ZStack(alignment: .topLeading) {
            // marks reach over the plot's edges, as far as the chart's
            Canvas { context, _ in
                var context = context
                context.translateBy(x: origin.x, y: origin.y)
                PlotPainter(geometry: geometry).drawGrid(context, top: origin.y)
                PlotPainter(geometry: geometry).draw(items, context)
            } symbols: {
                ForEach(views.indices, id: \.self) { views[$0].tag($0) }
            }
            .frame(width: whole.width, height: whole.height)
            .offset(x: -origin.x, y: -origin.y)
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .accessibilityChildren { MarkElements(geometry: geometry, items: items) }
            let annotations = PlacedAnnotation.all(items, geometry)
            if !annotations.isEmpty {
                AnnotationLayout(geometry: geometry, chart: CGRect(x: -origin.x, y: -origin.y, width: whole.width, height: whole.height)) {
                    ForEach(annotations.indices, id: \.self) { index in annotations[index].view.layoutValue(key: AnnotationKey.self, value: annotations[index]) }
                }
                .accessibilityHidden(true)
            }
        }
        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
    }
}

struct PlotPainter {
    let geometry: PlotGeometry
    private var model: ChartModel { geometry.model }

    func drawGrid(_ context: GraphicsContext, top: CGFloat) {
        for (groups, ruler, axis) in [(model.yGroups, geometry.y, Axis.vertical), (model.xGroups, geometry.x, .horizontal)] {
            for group in groups {
                let places = AxisPlaces(group, ruler)
                for (index, parts) in group.parts.enumerated() {
                    for part in parts {
                        guard case .grid(let centered, let stroke, let style) = part else { continue }
                        var line = stroke ?? AxisMetrics.stroke(axis)
                        // the dashes begin with the ticks above the plot
                        if group.position.edge(axis) == .top, parts.contains(where: { if case .tick = $0 { true } else { false } }) { line.dashPhase += top }
                        for at in places.lines(index, centered: centered) {
                            let path = Path { path in
                                path.move(to: axis == .horizontal ? CGPoint(x: at, y: 0) : CGPoint(x: 0, y: at))
                                path.addLine(to: axis == .horizontal ? CGPoint(x: at, y: geometry.size.height) : CGPoint(x: geometry.size.width, y: at))
                            }
                            context.stroke(path.offsetBy(dx: style.offset.width, dy: style.offset.height), with: .style(style.foreground ?? AxisMetrics.lineStyle), style: line)
                        }
                    }
                }
            }
        }
    }

    func draw(_ items: [PlacedItem], _ context: GraphicsContext) {
        for item in items { draw(item, context) }
    }

    private func draw(_ item: PlacedItem, _ context: GraphicsContext) {
        var context = context
        let style = item.style
        context.opacity *= style.opacity
        for shadow in style.shadows { context.addFilter(.shadow(color: shadow.color, radius: shadow.radius, x: shadow.x, y: shadow.y)) }
        if style.blur > 0 { context.addFilter(.blur(radius: style.blur)) }
        // a clip is of the mark, whose shadow is of what is left
        if !style.shadows.isEmpty || style.blur > 0, !style.clips.isEmpty || !style.masks.isEmpty {
            context.drawLayer { drawClipped(item, $0) }
        } else {
            drawClipped(item, context)
        }
    }

    private func drawClipped(_ item: PlacedItem, _ context: GraphicsContext) {
        var context = context
        let style = item.style, plot = CGRect(origin: .zero, size: geometry.size)
        let around = if case .mark(let mark) = item.content { mark.frames.reduce(CGRect.null) { $0.union($1) } } else { plot }
        for clip in style.clips { context.clip(to: clip.path(around.isNull ? plot : around), style: clip.style) }
        for mask in style.masks {
            var first = Int.max / 2
            let items = geometry.placeMask(mask, from: &first)
            context.clipToLayer { layer in draw(items, layer) }
        }
        switch item.content {
        case .layer(let items): if !items.isEmpty { context.drawLayer { draw(items, $0) } }
        case .mark(let mark):
            if mark.holes.isEmpty, mark.drawings.count == 1, style.shadows.isEmpty { draw(mark, context) } else { context.drawLayer { draw(mark, $0) } }
        }
    }

    private func draw(_ mark: PlacedMark, _ context: GraphicsContext) {
        let foreground = GraphicsContext.Shading.style(model.foreground(mark.style))
        for (index, drawing) in mark.drawings.enumerated() {
            if index == 1 {
                // a line stops at its symbols
                var context = context
                context.blendMode = .destinationOut
                for hole in mark.holes { context.fill(hole, with: .color(.black)) }
            }
            switch drawing {
            case .view(let index, let rect):
                if let view = context.resolveSymbol(id: index) { context.draw(view, at: CGPoint(x: rect.midX, y: rect.midY)) }
            case .fill(let path):
                if mark.style.stylesWithPlot { fillPlot(path, foreground, context) } else { context.fill(path, with: foreground) }
            case .rounded(let path):
                var context = context
                context.clip(to: path)
                if mark.style.stylesWithPlot { fillPlot(path, foreground, context) } else { context.fill(Path(path.boundingRect), with: foreground) }
            case .outline(let path, let width):
                var context = context
                context.clip(to: path)
                context.stroke(path, with: foreground, style: StrokeStyle(lineWidth: 2 * width))
            case .stroke(let path, let stroke):
                if mark.style.stylesWithPlot { fillPlot(path.strokedPath(stroke), foreground, context) } else { context.stroke(path, with: foreground, style: stroke) }
            }
        }
    }

    /// Fills a path as a part of the whole plot, so that a gradient goes from edge to edge.
    private func fillPlot(_ path: Path, _ shading: GraphicsContext.Shading, _ context: GraphicsContext) {
        var context = context
        context.clip(to: path)
        context.fill(Path(CGRect(origin: .zero, size: geometry.size)), with: shading)
    }
}

extension PlotGeometry {
    /// A mask's marks have scales of the chart's, but no stacks or places in its series.
    func placeMask(_ items: [ChartItem], from first: inout Int) -> [PlacedItem] {
        let own = ChartModel(items: items, symbolViews: model.symbolViews, settings: model.settings)
        own.x = model.x
        own.y = model.y
        first = 0
        return PlotGeometry(own, size, labelInset: y.bandInset).place(items, from: &first)
    }
}

// MARK: - Annotations

struct PlacedAnnotation {
    var annotation: MarkAnnotation
    var target: CGRect
    /// the marks' value on each axis, where the axis can grow
    var view: AnyView

    static func all(_ items: [PlacedItem], _ geometry: PlotGeometry) -> [PlacedAnnotation] {
        items.flatMap { item -> [PlacedAnnotation] in
            switch item.content {
            case .layer(let items): all(items, geometry)
            case .mark(let mark):
                zip(mark.indices, mark.frames).flatMap { index, frame in
                    geometry.model.marks[index].style.annotations.map { PlacedAnnotation(annotation: $0, target: frame, view: $0.content(AnnotationContext(targetSize: frame.size))) }
                }
            }
        }
    }

    /// Where the annotation goes, before it is kept inside anything.
    func rect(_ size: CGSize) -> CGRect {
        let gap = annotation.spacing ?? 4, align = annotation.alignment
        func across() -> CGFloat { align.horizontal == .leading ? target.minX : align.horizontal == .trailing ? target.maxX - size.width : target.midX - size.width / 2 }
        func down() -> CGFloat { align.vertical == .top ? target.minY : align.vertical == .bottom ? target.maxY - size.height : target.midY - size.height / 2 }
        let left = target.minX - gap - size.width, right = target.maxX + gap, above = target.minY - gap - size.height, below = target.maxY + gap
        let origin = switch annotation.position.place {
        case .automatic, .top: CGPoint(x: across(), y: above)
        case .overlay:
            // away from the edges that it is aligned to
            CGPoint(x: across() + (align.horizontal == .leading ? gap : align.horizontal == .trailing ? -gap : 0),
                    y: down() + (align.vertical == .top ? gap : align.vertical == .bottom ? -gap : 0))
        case .bottom: CGPoint(x: across(), y: below)
        case .leading: CGPoint(x: left, y: down())
        case .trailing: CGPoint(x: right, y: down())
        case .topLeading: CGPoint(x: left, y: above)
        case .topTrailing: CGPoint(x: right, y: above)
        case .bottomLeading: CGPoint(x: left, y: below)
        case .bottomTrailing: CGPoint(x: right, y: below)
        }
        return CGRect(origin: origin, size: size)
    }
}

struct AnnotationKey: LayoutValueKey { static let defaultValue: PlacedAnnotation? = nil }

struct AnnotationLayout: Layout {
    let geometry: PlotGeometry
    let chart: CGRect

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            guard let placed = subview[AnnotationKey.self] else { continue }
            let offer = placed.annotation.position.place == .overlay && placed.target.width > 0 ? ProposedViewSize(placed.target.size) : .unspecified
            var rect = placed.rect(subview.sizeThatFits(offer))
            func boundary(_ strategy: AnnotationOverflowResolution.Strategy) -> CGRect? {
                guard case .fit(let boundary) = strategy.kind else { return nil }
                return boundary == .chart ? chart : CGRect(origin: .zero, size: bounds.size)
            }
            if let within = boundary(placed.annotation.overflow.x) { rect.origin.x = max(min(rect.minX, within.maxX - rect.width), within.minX) }
            if let within = boundary(placed.annotation.overflow.y) { rect.origin.y = max(min(rect.minY, within.maxY - rect.height), within.minY) }
            subview.place(at: CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY), proposal: offer)
        }
    }
}
