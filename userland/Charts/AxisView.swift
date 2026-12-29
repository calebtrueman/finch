// SPDX-License-Identifier: MIT OR Apache-2.0
// An axis beside the plot: its ticks and labels. It is as thick as its labels need, and as long
// as the plot.
import SwiftUI

extension Edge {
    var axis: Axis { self == .top || self == .bottom ? .horizontal : .vertical }
}

extension AxisMarkPosition {
    func edge(_ axis: Axis) -> Edge {
        switch (kind, axis) {
        case (.top, .horizontal): .top
        case (_, .horizontal): .bottom
        case (.leading, .vertical): .leading
        case (_, .vertical): .trailing
        }
    }
}

/// Where the values of a group of an axis's marks are along the plot.
struct AxisPlaces {
    /// for a name the two ends of its band, for a number the same place twice
    var spans: [(CGFloat, CGFloat)?]
    var isNames: Bool
    var length: CGFloat

    init(_ group: AxisGroup, _ ruler: Ruler) {
        spans = group.values.map { ruler.extent(Plotted(label: Text(verbatim: ""), start: $0)).map { ($0.0 - (ruler.scale.names == nil ? 0 : ruler.bandInset), $0.1) } }
        isNames = ruler.scale.names != nil
        length = ruler.length
    }

    /// Where the value after this one begins, for what is centred between them.
    private func next(_ index: Int) -> CGFloat? { index + 1 < spans.count ? spans[index + 1]?.0 : nil }

    /// Where lines and ticks for a value are. Names' are around their bands.
    func lines(_ index: Int, centered: Bool?) -> [CGFloat] {
        guard let span = spans[index] else { return [] }
        if isNames {
            if centered == true { return [(span.0 + span.1) / 2] }
            return index == spans.count - 1 ? [span.0, span.1] : [span.0]
        }
        if centered == true { return next(index).map { [(span.0 + $0) / 2] } ?? [] }
        return [span.0]
    }

    /// What a label has to itself: where it is placed by and how much room there is.
    func label(_ index: Int, centered: Bool?) -> (at: CGFloat, room: CGFloat, before: CGFloat, isBetween: Bool)? {
        guard let span = spans[index] else { return nil }
        if isNames {
            if centered == false { return (span.0, span.1 - span.0, span.0, false) }
            return ((span.0 + span.1) / 2, span.1 - span.0, span.0, true)
        }
        if centered == true { return next(index).map { ((span.0 + $0) / 2, abs($0 - span.0), span.0, true) } }
        let others = spans.compactMap { $0?.0 }
        return (span.0, (others.filter { $0 > span.0 }.min() ?? length) - span.0, span.0 - (others.filter { $0 < span.0 }.max() ?? 0), false)
    }
}

/// What a label's layout is told.
private struct AxisLabelPlace {
    var group: Int, index: Int
    var spec: AxisLabelSpec
}

private struct AxisLabelKey: LayoutValueKey { static let defaultValue: AxisLabelPlace? = nil }

/// The sizes of the labels, for the ticks that are as long as them.
private final class LabelSizes {
    var sizes: [[Int]: CGFloat] = [:]
    var hidden: Set<[Int]> = []
}

/// A view turned a quarter, taking the space that it then has.
struct Turned: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.height, height: proposal.width))
        return CGSize(width: size.height, height: size.width)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: ProposedViewSize(width: bounds.height, height: bounds.width))
    }
}

/// Labels take whole points; text is at the beginning of them, a view at the end.
private struct WholePoints: ViewModifier {
    let isText: Bool
    func body(content: Content) -> some View { Rounded(isText: isText) { content } }

    private struct Rounded: Layout {
        let isText: Bool
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let size = subviews[0].sizeThatFits(proposal)
            return CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            let isCut = proposal.width.map { $0 < subviews[0].sizeThatFits(.unspecified).width } ?? false, isAtStart = isText || isCut
            subviews[0].place(at: isAtStart ? bounds.origin : CGPoint(x: bounds.maxX, y: bounds.maxY), anchor: isAtStart ? .topLeading : .bottomTrailing, proposal: proposal)
        }
    }
}

extension View {
    @ViewBuilder func turned(_ angle: Angle?) -> some View {
        if let angle { Turned { self.rotationEffect(angle) } } else { self }
    }
}

enum AxisMetrics {
    static let spacing: CGFloat = 4
    static let tick: CGFloat = 4
    static let line = StrokeStyle(lineWidth: 0.5)
    static let dashed = StrokeStyle(lineWidth: 0.5, dash: [3, 3])
    static let lineStyle = AnyShapeStyle(Color.primary.opacity(0.3))
    static func stroke(_ axis: Axis) -> StrokeStyle { axis == .horizontal ? dashed : line }

    /// The length that a group's ticks have before its labels, where they have one.
    static func reserved(_ group: AxisGroup, _ axis: Axis) -> CGFloat {
        var longest: CGFloat = 0
        for part in group.parts.joined() {
            guard case .tick(_, let length, _, _) = part else { continue }
            switch length.kind {
            case .fixed(let length): longest = max(longest, length)
            case .automatic where axis == .vertical && group.preset.kind != .extended || group.preset.kind == .aligned || group.preset.kind == .inset: longest = max(longest, tick)
            default: break
            }
        }
        return longest
    }
}

private struct AxisLabelLayout: Layout {
    let edge: Edge
    let groups: [AxisGroup]
    let ruler: Ruler
    let sizes: LabelSizes
    let surroundings: PlotSurroundings
    let displayScale: CGFloat

    private func isInset(_ group: AxisGroup) -> Bool { group.preset.kind == .inset || hasNames && group.preset.kind == .automatic }

    private func pixel(_ value: CGFloat) -> CGFloat { (value * displayScale - 1e-6).rounded(.up) / displayScale }
    private var hasNames: Bool { edge.axis == .vertical && ruler.scale.names != nil }

    private func thickness(_ size: CGSize) -> CGFloat { edge.axis == .horizontal ? size.height : size.width }

    /// Between a label and the axis.
    private func gap(_ spec: AxisLabelSpec) -> CGFloat { (edge.axis == .horizontal ? spec.verticalSpacing : spec.horizontalSpacing) ?? AxisMetrics.spacing }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        var thick: CGFloat = 0
        for group in groups { thick = max(thick, AxisMetrics.reserved(group, edge.axis)) }
        for subview in subviews {
            guard let place = subview[AxisLabelKey.self] else { continue }
            if isInset(groups[place.group]) {
                if hasNames, groups[place.group].preset.kind == .automatic {
                    surroundings.labelInset = max(surroundings.labelInset, subview.sizeThatFits(.unspecified).height + AxisMetrics.spacing)
                }
                continue
            }
            thick = max(thick, AxisMetrics.reserved(groups[place.group], edge.axis) + gap(place.spec) + thickness(subview.sizeThatFits(.unspecified)))
        }
        // whole points
        thick = thick.rounded(.up)
        return edge.axis == .horizontal ? CGSize(width: proposal.width ?? 0, height: thick) : CGSize(width: thick, height: proposal.height ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var ruler = ruler
        ruler.length = edge.axis == .horizontal ? bounds.width : bounds.height
        let places = groups.map { AxisPlaces($0, ruler) }
        sizes.sizes = [:]
        sizes.hidden = []
        var greedy: [(subview: LayoutSubview, place: AxisLabelPlace, rect: CGRect, priority: Double, spacing: CGFloat)] = []
        func hide(_ subview: LayoutSubview, _ place: AxisLabelPlace) {
            sizes.hidden.insert([place.group, place.index])
            subview.place(at: CGPoint(x: bounds.minX - 100_000, y: bounds.minY), proposal: .zero)
        }
        for subview in subviews {
            guard let place = subview[AxisLabelKey.self] else { continue }
            let group = groups[place.group], spec = place.spec
            guard let label = places[place.group].label(place.index, centered: spec.centered) else { hide(subview, place); continue }
            let ideal = subview.sizeThatFits(.unspecified)
            var size = ideal
            let anchor = spec.anchor ?? defaultAnchor(group, label.isBetween)
            let along = (edge.axis == .horizontal ? spec.horizontalSpacing : spec.verticalSpacing) ?? AxisMetrics.spacing
            var isGreedy = false, priority = 0.0, spacing: CGFloat = 0
            switch spec.collision.kind {
            case .automatic, .truncate:
                if edge.axis == .horizontal, group.preset.kind != .aligned || label.isBetween {
                    let all = anchor.x == 1 && !label.isBetween ? label.before : label.room
                    guard all > 0 else { hide(subview, place); continue }
                    // where there is no room at all for text, it is whole and over the next one
                    let room = all - (label.isBetween ? 2 : along + 2)
                    if room > 0, room < size.width { size.width = max(room, subview.sizeThatFits(ProposedViewSize(width: room, height: size.height)).width) }
                }
            case .greedy(let given, let minimum): (isGreedy, priority, spacing) = (true, given, minimum ?? 0)
            case .disabled: break
            }
            let shift = { (part: CGFloat) -> CGFloat in part == 0.5 ? 0 : part < 0.5 ? along : -along }
            var origin = CGPoint.zero
            let gap = gap(spec), reserved = AxisMetrics.reserved(group, edge.axis), isCentred = anchor.x == 0.5 && !label.isBetween
            if edge.axis == .horizontal {
                origin.x = bounds.minX + label.at + (label.isBetween ? 0 : shift(anchor.x)) - anchor.x * size.width
                let inset = isInset(group), away = gap + (isCentred || inset ? reserved : 0)
                origin.y = (edge == .bottom) != inset ? bounds.minY + away : bounds.maxY - away - size.height
            } else {
                origin.y = bounds.minY + label.at + (label.isBetween ? 0 : shift(anchor.y)) - anchor.y * size.height
                let away = gap + (anchor.y == 0.5 && !label.isBetween || edge.axis == .vertical && label.isBetween ? reserved : 0)
                switch (edge == .trailing, isInset(group), group.preset.kind == .extended) {
                case (true, false, false): origin.x = bounds.minX + away
                case (true, false, true): origin.x = bounds.maxX - size.width
                case (false, false, false): origin.x = bounds.maxX - away - size.width
                case (false, false, true): origin.x = bounds.minX
                // a name is at the beginning of its band's top; the others at the edge
                case (_, true, _) where ruler.scale.names != nil && group.preset.kind != .inset:
                    origin = CGPoint(x: (edge == .trailing ? bounds.minX - surroundings.plotSize.width : bounds.maxX) + gap, y: bounds.minY + (places[place.group].spans[place.index]?.0 ?? 0) + along)
                case (true, true, _): origin.x = bounds.minX - gap - size.width
                case (false, true, _): origin.x = bounds.maxX + gap
                }
                if group.preset.kind == .extended || group.preset.kind == .inset, origin.y < bounds.minY - size.height / 2 { hide(subview, place); continue }
            }
            // text is drawn on whole pixels, the next ones down
            if spec.isText { origin.y = pixel(origin.y) }
            if isGreedy { greedy.append((subview, place, CGRect(origin: origin, size: ideal), priority, spacing)); continue }
            sizes.sizes[[place.group, place.index]] = thickness(ideal)
            subview.place(at: origin, proposal: size == ideal ? .unspecified : ProposedViewSize(size))
        }
        // the first of the highest priority have their places; what would touch them isn't shown
        var taken: [CGRect] = []
        for item in greedy.enumerated().sorted(by: { ($0.element.priority, -$0.offset) > ($1.element.priority, -$1.offset) }).map(\.element) {
            if taken.contains(where: { $0.insetBy(dx: -item.spacing, dy: -item.spacing).intersects(item.rect) }) { hide(item.subview, item.place); continue }
            taken.append(item.rect)
            sizes.sizes[[item.place.group, item.place.index]] = thickness(item.rect.size)
            item.subview.place(at: item.rect.origin, proposal: .unspecified)
        }
    }

    private func defaultAnchor(_ group: AxisGroup, _ isBetween: Bool) -> UnitPoint {
        if edge.axis == .horizontal { return isBetween || group.preset.kind == .aligned ? .top : .topLeading }
        switch group.preset.kind {
        case .extended, .inset: return .bottomTrailing
        default: return .leading
        }
    }
}

/// One edge's axis.
struct AxisRegion: View {
    let edge: Edge
    let groups: [AxisGroup]
    let ruler: Ruler
    let surroundings: PlotSurroundings
    let styles: [(ChartAxisContent) -> AnyView]
    @Environment(\.displayScale) private var displayScale

    init(_ edge: Edge, _ model: ChartModel, _ surroundings: PlotSurroundings) {
        self.edge = edge
        self.surroundings = surroundings
        groups = model.groups(edge)
        ruler = Ruler(scale: edge.axis == .horizontal ? model.x : model.y, length: 0, isVertical: edge.axis == .vertical)
        styles = edge.axis == .horizontal ? model.settings.xAxisStyles : model.settings.yAxisStyles
    }

    var body: some View {
        let sizes = LabelSizes()
        let labels = groups.enumerated().flatMap { group, content in
            content.parts.enumerated().flatMap { index, parts in parts.compactMap { part -> AxisLabel? in if case .label(let spec, let style) = part { AxisLabel(place: AxisLabelPlace(group: group, index: index, spec: spec), style: style) } else { nil } } }
        }
        let content = ChartAxisContent(view: AnyView(
            AxisLabelLayout(edge: edge, groups: groups, ruler: ruler, sizes: sizes, surroundings: surroundings, displayScale: displayScale) {
                ForEach(labels.indices, id: \.self) { labels[$0].layoutValue(key: AxisLabelKey.self, value: labels[$0].place) }
            }
            .background { Canvas { context, size in drawTicks(context, size, sizes) }.padding(-1).allowsHitTesting(false).accessibilityHidden(true) }
        ))
        styles.reversed().reduce(AnyView(content)) { view, style in AnyView(style(ChartAxisContent(view: view))) }
    }

    private func drawTicks(_ context: GraphicsContext, _ size: CGSize, _ sizes: LabelSizes) {
        var context = context
        context.translateBy(x: 1, y: 1)
        let size = CGSize(width: size.width - 2, height: size.height - 2)
        var ruler = ruler
        ruler.length = edge.axis == .horizontal ? size.width : size.height
        for (number, group) in groups.enumerated() {
            let places = AxisPlaces(group, ruler)
            for (index, parts) in group.parts.enumerated() {
                let hasGrid = parts.contains { if case .grid = $0 { true } else { false } }
                for part in parts {
                    let length: CGFloat, stroke: StrokeStyle?, centered: Bool?, style: AxisPartStyle
                    switch part {
                    case .label: continue
                    case .grid(let isCentered, let line, let partStyle):
                        // these lines go on under the labels
                        guard group.preset.kind == .extended, edge.axis == .vertical else { continue }
                        (length, stroke, centered, style) = (size.width, line, isCentered, partStyle)
                    case .tick(let isCentered, let wanted, let line, let partStyle):
                        if hasGrid, group.preset.kind == .extended, edge.axis == .vertical { continue }
                        (stroke, centered, style) = (line, isCentered, partStyle)
                        let longest = edge.axis == .horizontal ? size.height : size.width
                        switch wanted.kind {
                        case .automatic: length = edge.axis == .vertical || group.preset.kind == .aligned || group.preset.kind == .inset ? AxisMetrics.tick : longest
                        case .fixed(let fixed): length = fixed
                        case .label(let past): length = (sizes.sizes[[number, index]] ?? 0) + AxisMetrics.spacing + past
                        case .longestLabel(let past): length = (sizes.sizes.filter { $0.key[0] == number }.values.max() ?? 0) + AxisMetrics.spacing + past
                        }
                    }
                    for at in places.lines(index, centered: centered) {
                        let path = Path { path in
                            switch edge {
                            case .bottom: path.move(to: CGPoint(x: at, y: 0)); path.addLine(to: CGPoint(x: at, y: length))
                            case .top: path.move(to: CGPoint(x: at, y: size.height - length)); path.addLine(to: CGPoint(x: at, y: size.height))
                            case .trailing: path.move(to: CGPoint(x: 0, y: at)); path.addLine(to: CGPoint(x: length, y: at))
                            case .leading: path.move(to: CGPoint(x: size.width, y: at)); path.addLine(to: CGPoint(x: size.width - length, y: at))
                            }
                        }
                        var line = stroke ?? AxisMetrics.stroke(edge.axis)
                        // a tick goes on with the dashes of its grid line
                        if hasGrid, edge == .bottom || edge == .trailing { line.dashPhase += edge == .bottom ? surroundings.plotSize.height : surroundings.plotSize.width }
                        context.stroke(path.offsetBy(dx: style.offset.width, dy: style.offset.height), with: .style(style.foreground ?? AxisMetrics.lineStyle), style: line)
                    }
                }
            }
        }
    }
}

private struct AxisLabel: View {
    let place: AxisLabelPlace
    let style: AxisPartStyle

    var body: some View {
        let angle: Angle? = switch place.spec.orientation.kind {
        case .automatic, .horizontal: nil
        case .vertical: .degrees(90)
        case .verticalReversed: .degrees(-90)
        }
        place.spec.view
            .multilineTextAlignment(place.spec.multiLabelAlignment.map { $0.horizontal == .center ? .center : $0.horizontal == .trailing ? .trailing : .leading } ?? .leading)
            .font(style.font ?? .subheadline)
            .foregroundStyle(style.foreground ?? AnyShapeStyle(.secondary))
            .turned(angle)
            .modifier(WholePoints(isText: place.spec.isText))
            .offset(style.offset)
    }
}

/// What an axis is by itself, for a chart's axis style to change.
@MainActor @preconcurrency public struct ChartAxisContent: View {
    let view: AnyView
    public var body: some View { view }
}

extension ChartAxisContent: Sendable {}

extension View {
    nonisolated public func chartXAxisStyle<Content>(@ViewBuilder content: @escaping (ChartAxisContent) -> Content) -> some View where Content: View {
        chart { $0.xAxisStyles.append { AnyView(content($0)) } }
    }

    nonisolated public func chartYAxisStyle<Content>(@ViewBuilder content: @escaping (ChartAxisContent) -> Content) -> some View where Content: View {
        chart { $0.yAxisStyles.append { AnyView(content($0)) } }
    }

    nonisolated public func chartPlotStyle<Content>(@ViewBuilder content: @escaping (ChartPlotContent) -> Content) -> some View where Content: View {
        chart { $0.plotStyles.append { AnyView(content($0)) } }
    }
}

extension ChartModel {
    func groups(_ edge: Edge) -> [AxisGroup] {
        let groups = edge.axis == .horizontal ? xGroups : yGroups
        return groups.filter { $0.position.edge(edge.axis) == edge }
    }
}
