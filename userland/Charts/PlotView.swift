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
    let phase: ChartPhase
    let surroundings: PlotSurroundings
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { proxy in
            let geometry = PlotGeometry(model, proxy.size, labelInset: surroundings.labelInset, displayScale: displayScale)
            let content = AnyView(PlotDrawing(geometry: geometry, phase: phase, origin: surroundings.plotOrigin, chartSize: surroundings.chartSize))
            model.settings.plotStyles.reversed().reduce(content) { view, style in AnyView(style(ChartPlotContent(view: view))) }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .transformAnchorPreference(key: ChartProxyKey.self, value: .bounds) { $0.plot = ChartProxy(geometry: geometry, frame: $1) }
                .modifier(PlotGestures(geometry: geometry))
                .modifier(PlotForeground(isPlot: true))
        }
    }
}

struct PlotDrawing: View {
    let geometry: PlotGeometry
    let phase: ChartPhase
    let origin: CGPoint
    let chartSize: CGSize

    var body: some View {
        var first = 0
        // (a chart on its way to another is that one already for who is told of its marks)
        let final = geometry.place(geometry.model.items, from: &first)
        let items = phase.from == nil ? final : geometry.items(phase)
        let views = (phase.from?.symbolViews ?? []) + geometry.model.symbolViews
        let whole = chartSize == .zero ? geometry.size : chartSize
        let parts = PlotPart.all(items)
        ZStack(alignment: .topLeading) {
            // marks reach over the plot's edges, as far as the chart's
            Canvas { context, _ in
                var context = context
                context.translateBy(x: origin.x, y: origin.y)
                for line in PlotPainter.grid(geometry, phase, top: origin.y) { line.draw(context) }
                if case .drawn(let items)? = parts.first { PlotPainter(geometry: geometry).draw(items, context) }
            } symbols: {
                ForEach(views.indices, id: \.self) { views[$0].view.tag(ObjectIdentifier(views[$0])) }
            }
            .frame(width: whole.width, height: whole.height)
            .offset(x: -origin.x, y: -origin.y)
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .accessibilityChildren { MarkElements(geometry: geometry, items: final) }
            // what comes after a layer that its style has made a view of is over that view
            ForEach(Array(parts.enumerated().dropFirst()), id: \.offset) { _, part in
                switch part {
                case .drawn(let items): PlotLayer(geometry: geometry, items: items, views: views, origin: origin, whole: whole, hasAnnotations: false)
                case .styled(let item, let style):
                    style.apply(AnyView(PlotLayer(geometry: geometry, items: [item], views: views, origin: origin, whole: whole, hasAnnotations: true)))
                        .frame(width: whole.width + 2 * PlotLayer.margin, height: whole.height + 2 * PlotLayer.margin, alignment: .topLeading)
                        .offset(x: -origin.x - PlotLayer.margin, y: -origin.y - PlotLayer.margin)
                        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                }
            }
            .transition(.identity)
            .accessibilityHidden(true)
            PlotAnnotations(geometry: geometry, items: items, chart: CGRect(x: -origin.x, y: -origin.y, width: whole.width, height: whole.height))
        }
        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
    }
}

/// What of the plot is drawn as one, and the layers between that are views of their own.
enum PlotPart {
    case drawn([PlacedItem])
    case styled(PlacedItem, LayerStyle)

    /// The first one is always drawn, with the grid.
    static func all(_ items: [PlacedItem]) -> [PlotPart] {
        var parts: [PlotPart] = [], drawn: [PlacedItem] = []
        for item in items {
            guard let style = item.layerStyle else { drawn.append(item); continue }
            if parts.isEmpty || !drawn.isEmpty { parts.append(.drawn(drawn)) }
            parts.append(.styled(item, style))
            drawn = []
        }
        if parts.isEmpty || !drawn.isEmpty { parts.append(.drawn(drawn)) }
        return parts
    }
}

/// Some of a plot's marks, in a view as large as the chart; as a layer it has a margin around it and
/// its own annotations.
private struct PlotLayer: View {
    static let margin: CGFloat = 10

    let geometry: PlotGeometry
    let items: [PlacedItem]
    let views: [SymbolView]
    let origin: CGPoint
    let whole: CGSize
    let hasAnnotations: Bool

    var body: some View {
        let origin = hasAnnotations ? CGPoint(x: origin.x + Self.margin, y: origin.y + Self.margin) : origin
        let size = hasAnnotations ? CGSize(width: whole.width + 2 * Self.margin, height: whole.height + 2 * Self.margin) : whole
        Canvas { context, _ in
            var context = context
            context.translateBy(x: origin.x, y: origin.y)
            PlotPainter(geometry: geometry).draw(items, context)
        } symbols: {
            ForEach(views.indices, id: \.self) { views[$0].view.tag(ObjectIdentifier(views[$0])) }
        }
        .frame(width: size.width, height: size.height)
        .overlay(alignment: .topLeading) {
            if hasAnnotations {
                PlotAnnotations(geometry: geometry, items: items.map { var item = $0; item.layerStyle = nil; return item },
                                chart: CGRect(x: -origin.x, y: -origin.y, width: size.width, height: size.height).insetBy(dx: Self.margin, dy: Self.margin))
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                    .offset(x: origin.x, y: origin.y)
            }
        }
        // (its style can offer it any room, and it draws where it always does)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        .offset(x: hasAnnotations ? 0 : -self.origin.x, y: hasAnnotations ? 0 : -self.origin.y)
    }
}

private struct PlotAnnotations: View {
    let geometry: PlotGeometry
    let items: [PlacedItem]
    let chart: CGRect

    var body: some View {
        let annotations = PlacedAnnotation.all(items, geometry)
        if !annotations.isEmpty {
                AnnotationLayout(geometry: geometry, chart: chart) {
                    ForEach(annotations.indices.map { (id: annotations[$0].id + [annotations[..<$0].count { [id = annotations[$0].id] in $0.id == id }], index: $0) }, id: \.id) { _, index in
                        annotations[index].view.modifier(PlotForeground(isPlot: false)).opacity(annotations[index].presence).transition(.identity).layoutValue(key: AnnotationKey.self, value: annotations[index])
                    }
                }
                .accessibilityHidden(true)
        }
    }
}

struct PlotPainter {
    let geometry: PlotGeometry

    static func grid(_ geometry: PlotGeometry, _ phase: ChartPhase, top: CGFloat) -> [PlacedLine] {
        guard let from = phase.from?.model.shown else { return grid(geometry, other: nil, top: top) }
        let old = geometry.with(from)
        return PlacedLine.mixed(grid(old, other: geometry, top: top), grid(geometry, other: old, top: top), phase.part)
    }

    /// The grid lines, with how far their values are from here on another chart's scales.
    private static func grid(_ geometry: PlotGeometry, other: PlotGeometry?, top: CGFloat) -> [PlacedLine] {
        let model = geometry.model
        var lines: [PlacedLine] = []
        for (groups, ruler, elsewhere, axis) in [(model.yGroups, geometry.y, other?.y, Axis.vertical), (model.xGroups, geometry.x, other?.x, .horizontal)] {
            for (number, group) in groups.enumerated() {
                let places = AxisPlaces(group, ruler), others = elsewhere.map { AxisPlaces(group, $0.known(ruler)) }
                for (index, parts) in group.parts.enumerated() {
                    for (place, part) in parts.enumerated() {
                        guard case .grid(let centered, let stroke, let style) = part else { continue }
                        var line = stroke ?? AxisMetrics.stroke(axis)
                        // the dashes begin with the ticks above the plot
                        if group.position.edge(axis) == .top, parts.contains(where: { if case .tick = $0 { true } else { false } }) { line.dashPhase += top }
                        let away = others?.lines(index, centered: centered) ?? []
                        for (end, at) in places.lines(index, centered: centered).enumerated() {
                            let (dx, dy) = (style.offset.width, style.offset.height), shift = PlacedLine.shift(at, end < away.count ? away[end] : nil)
                            lines.append(PlacedLine(id: [axis == .horizontal, number, group.values[index], place, end],
                                                    from: axis == .horizontal ? CGPoint(x: at + dx, y: dy) : CGPoint(x: dx, y: at + dy),
                                                    to: axis == .horizontal ? CGPoint(x: at + dx, y: geometry.size.height + dy) : CGPoint(x: geometry.size.width + dx, y: at + dy),
                                                    stroke: line, foreground: style.foreground ?? AxisMetrics.lineStyle,
                                                    shift: axis == .horizontal ? CGSize(width: shift, height: 0) : CGSize(width: 0, height: shift)))
                        }
                    }
                }
            }
        }
        return lines
    }

    func draw(_ items: [PlacedItem], _ context: GraphicsContext) {
        for item in items { draw(item, context) }
    }

    private func draw(_ item: PlacedItem, _ context: GraphicsContext) {
        var context = context
        let style = item.style
        context.opacity *= style.opacity * item.presence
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
        let foreground = GraphicsContext.Shading.style(mark.foreground), holes = mark.holes
        for (index, drawing) in mark.drawings.enumerated() {
            if index == 1 {
                // a line stops at its symbols
                var context = context
                context.blendMode = .destinationOut
                for hole in holes { context.fill(hole, with: .color(.black)) }
            }
            switch drawing {
            case .view(let view, let rect):
                if let view = context.resolveSymbol(id: ObjectIdentifier(view)) { context.draw(view, at: CGPoint(x: rect.midX, y: rect.midY)) }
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
    var id: [AnyHashable]
    var presence: Double
    var annotation: MarkAnnotation
    var target: CGRect
    /// the marks' value on each axis, where the axis can grow
    var view: AnyView

    static func all(_ items: [PlacedItem], _ geometry: PlotGeometry) -> [PlacedAnnotation] {
        items.flatMap { item -> [PlacedAnnotation] in
            // a layer that is a view has its own
            if item.layerStyle != nil { return [] }
            return switch item.content {
            case .layer(let items): all(items, geometry)
            case .mark(let mark):
                zip(mark.annotations.indices, zip(mark.annotations, mark.frames)).flatMap { place, both in
                    both.0.map { annotation in
                        let id: [AnyHashable] = if case .curve(let curve) = mark.shape, curve.ids.indices.contains(place) { curve.ids[place] } else { mark.id }
                        return PlacedAnnotation(id: id, presence: mark.annotationPresence, annotation: annotation, target: both.1, view: annotation.content(AnnotationContext(targetSize: both.1.size)))
                    }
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
