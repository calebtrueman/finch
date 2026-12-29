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

/// Which of an axis's labels one is.
private struct AxisLabelPlace {
    var group: Int, index: Int
    var spec: AxisLabelSpec
}

extension Ruler {
    /// With places for another scale's names.
    func known(_ other: Ruler) -> Ruler {
        var ruler = self
        ruler.scale.elsewhere = other.scale.names ?? []
        return ruler
    }
}

/// What a label's layout is told: which it is before and after a change of the chart.
private struct AxisLabelPlaces {
    var old: AxisLabelPlace?, new: AxisLabelPlace?
}

/// An axis's marks and the scale that they are along.
struct AxisState {
    var groups: [AxisGroup]
    var ruler: Ruler

    init(_ edge: Edge, _ model: ChartModel) {
        groups = model.groups(edge)
        ruler = Ruler(scale: edge.axis == .horizontal ? model.x : model.y, length: 0, isVertical: edge.axis == .vertical)
    }

    func ruler(_ length: CGFloat) -> Ruler {
        var ruler = ruler
        ruler.length = length
        return ruler
    }
}

private struct AxisLabelKey: LayoutValueKey { static let defaultValue = AxisLabelPlaces() }

/// The sizes of the labels, for the ticks that are as long as them.
private final class LabelSizes {
    var old: [[Int]: CGFloat] = [:], new: [[Int]: CGFloat] = [:]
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

private struct AxisLabels {
    let edge: Edge
    let groups: [AxisGroup]
    let ruler: Ruler
    let surroundings: PlotSurroundings
    let displayScale: CGFloat

    private func isInset(_ group: AxisGroup) -> Bool { group.preset.kind == .inset || hasNames && group.preset.kind == .automatic }

    private func pixel(_ value: CGFloat) -> CGFloat { (value * displayScale - 1e-6).rounded(.up) / displayScale }
    private var hasNames: Bool { edge.axis == .vertical && ruler.scale.names != nil }

    private func thickness(_ size: CGSize) -> CGFloat { edge.axis == .horizontal ? size.height : size.width }

    /// Between a label and the axis.
    private func gap(_ spec: AxisLabelSpec) -> CGFloat { (edge.axis == .horizontal ? spec.verticalSpacing : spec.horizontalSpacing) ?? AxisMetrics.spacing }

    /// How thick the axis is with these.
    func thickness(_ labels: [(subview: LayoutSubview, place: AxisLabelPlace)]) -> CGFloat {
        var thick: CGFloat = 0
        for group in groups { thick = max(thick, AxisMetrics.reserved(group, edge.axis)) }
        for (subview, place) in labels {
            if isInset(groups[place.group]) {
                if hasNames, groups[place.group].preset.kind == .automatic {
                    surroundings.labelInset = max(surroundings.labelInset, subview.sizeThatFits(.unspecified).height + AxisMetrics.spacing)
                }
                continue
            }
            thick = max(thick, AxisMetrics.reserved(groups[place.group], edge.axis) + gap(place.spec) + thickness(subview.sizeThatFits(.unspecified)))
        }
        // whole points
        return thick.rounded(.up)
    }

    struct Placed {
        var at: CGPoint
        var proposal: ProposedViewSize
    }

    /// Where each label goes, or nil for one that isn't shown, and how long they are.
    func places(_ labels: [(subview: LayoutSubview, place: AxisLabelPlace)], in bounds: CGRect) -> ([[Int]: Placed], sizes: [[Int]: CGFloat]) {
        var result: [[Int]: Placed] = [:], sizes: [[Int]: CGFloat] = [:]
        var ruler = self.ruler
        ruler.length = edge.axis == .horizontal ? bounds.width : bounds.height
        let places = groups.map { AxisPlaces($0, ruler) }
        var greedy: [(subview: LayoutSubview, place: AxisLabelPlace, rect: CGRect, priority: Double, spacing: CGFloat)] = []
        for (subview, place) in labels {
            let group = groups[place.group], spec = place.spec
            guard let label = places[place.group].label(place.index, centered: spec.centered) else { continue }
            let ideal = subview.sizeThatFits(.unspecified)
            var size = ideal
            let anchor = spec.anchor ?? defaultAnchor(group, label.isBetween)
            let along = (edge.axis == .horizontal ? spec.horizontalSpacing : spec.verticalSpacing) ?? AxisMetrics.spacing
            var isGreedy = false, priority = 0.0, spacing: CGFloat = 0
            switch spec.collision.kind {
            case .automatic, .truncate:
                if edge.axis == .horizontal, group.preset.kind != .aligned || label.isBetween {
                    let all = anchor.x == 1 && !label.isBetween ? label.before : label.room
                    guard all > 0 else { continue }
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
                if group.preset.kind == .extended || group.preset.kind == .inset, origin.y < bounds.minY - size.height / 2 { continue }
            }
            // text is drawn on whole pixels, the next ones down
            if spec.isText { origin.y = pixel(origin.y) }
            if isGreedy { greedy.append((subview, place, CGRect(origin: origin, size: ideal), priority, spacing)); continue }
            sizes[[place.group, place.index]] = thickness(ideal)
            result[[place.group, place.index]] = Placed(at: origin, proposal: size == ideal ? .unspecified : ProposedViewSize(size))
        }
        // the first of the highest priority have their places; what would touch them isn't shown
        var taken: [CGRect] = []
        for item in greedy.enumerated().sorted(by: { ($0.element.priority, -$0.offset) > ($1.element.priority, -$1.offset) }).map(\.element) {
            if taken.contains(where: { $0.insetBy(dx: -item.spacing, dy: -item.spacing).intersects(item.rect) }) { continue }
            taken.append(item.rect)
            sizes[[item.place.group, item.place.index]] = thickness(item.rect.size)
            result[[item.place.group, item.place.index]] = Placed(at: item.rect.origin, proposal: .unspecified)
        }
        return (result, sizes)
    }

    private func defaultAnchor(_ group: AxisGroup, _ isBetween: Bool) -> UnitPoint {
        if edge.axis == .horizontal { return isBetween || group.preset.kind == .aligned ? .top : .topLeading }
        switch group.preset.kind {
        case .extended, .inset: return .bottomTrailing
        default: return .leading
        }
    }
}

private struct AxisLabelLayout: Layout {
    let edge: Edge
    let old: AxisState?, new: AxisState
    let part: Double
    let sizes: LabelSizes
    let surroundings: PlotSurroundings
    let displayScale: CGFloat

    private func labels(_ state: AxisState) -> AxisLabels { AxisLabels(edge: edge, groups: state.groups, ruler: state.ruler, surroundings: surroundings, displayScale: displayScale) }
    private func of(_ subviews: Subviews, _ which: KeyPath<AxisLabelPlaces, AxisLabelPlace?>) -> [(subview: LayoutSubview, place: AxisLabelPlace)] {
        subviews.compactMap { subview in subview[AxisLabelKey.self][keyPath: which].map { (subview, $0) } }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        var thick = labels(new).thickness(of(subviews, \.new))
        if let old { thick = max(mixed(labels(old).thickness(of(subviews, \.old)), thick, part), 0) }
        return edge.axis == .horizontal ? CGSize(width: proposal.width ?? 0, height: thick) : CGSize(width: thick, height: proposal.height ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let after = labels(new).places(of(subviews, \.new), in: bounds), before = old.map { labels($0).places(of(subviews, \.old), in: bounds) }
        (sizes.old, sizes.new) = (before?.sizes ?? [:], after.sizes)
        let length = edge.axis == .horizontal ? bounds.width : bounds.height
        /// how far a label's value is from here on the other scale
        func shift(_ place: AxisLabelPlace, _ from: AxisState, _ to: AxisState) -> CGPoint {
            func at(_ state: AxisState) -> CGFloat? { AxisPlaces(from.groups[place.group], state.ruler(length).known(from.ruler)).label(place.index, centered: place.spec.centered)?.at }
            let away = PlacedLine.shift(at(from), at(to))
            return edge.axis == .horizontal ? CGPoint(x: away, y: 0) : CGPoint(x: 0, y: away)
        }
        for subview in subviews {
            let places = subview[AxisLabelKey.self]
            let one = places.old.flatMap { before?.0[[$0.group, $0.index]] }, two = places.new.flatMap { after.0[[$0.group, $0.index]] }
            switch (one, two) {
            case (let one?, let two?):
                subview.place(at: CGPoint(x: mixed(one.at.x, two.at.x, part), y: mixed(one.at.y, two.at.y, part)), proposal: two.proposal)
            case (let one?, nil):
                let away = places.new == nil ? shift(places.old!, old!, new) : .zero
                subview.place(at: CGPoint(x: one.at.x + away.x * part, y: one.at.y + away.y * part), proposal: one.proposal)
            case (nil, let two?):
                let away = places.old == nil && old != nil ? shift(places.new!, new, old!) : .zero
                subview.place(at: CGPoint(x: two.at.x + away.x * (1 - part), y: two.at.y + away.y * (1 - part)), proposal: two.proposal)
            case (nil, nil): subview.place(at: CGPoint(x: bounds.minX - 100_000, y: bounds.minY), proposal: .zero)
            }
        }
    }
}

/// One edge's axis.
struct AxisRegion: View {
    let edge: Edge
    let old: AxisState?, new: AxisState
    let part: Double
    let surroundings: PlotSurroundings
    let styles: [(ChartAxisContent) -> AnyView]
    @Environment(\.displayScale) private var displayScale

    init(_ edge: Edge, _ model: ChartModel, _ phase: ChartPhase, _ surroundings: PlotSurroundings) {
        self.edge = edge
        self.surroundings = surroundings
        new = AxisState(edge, model)
        old = phase.from.map { AxisState(edge, $0.model.shown) }
        part = phase.part
        styles = edge.axis == .horizontal ? model.settings.xAxisStyles : model.settings.yAxisStyles
    }

    private typealias Label = (id: [AnyHashable], place: AxisLabelPlace, style: AxisPartStyle)

    private func labels(_ state: AxisState) -> [Label] {
        state.groups.enumerated().flatMap { number, group in
            group.parts.enumerated().flatMap { index, parts in
                parts.enumerated().compactMap { place, part -> Label? in
                    guard case .label(let spec, let style) = part else { return nil }
                    return ([number, group.values[index], place], AxisLabelPlace(group: number, index: index, spec: spec), style)
                }
            }
        }
    }

    /// (values may be there twice)
    private var allLabels: [(id: [AnyHashable], old: Label?, new: Label?)] {
        var counts: [[AnyHashable]: Int] = [:]
        return [Label].merging(old.map(labels) ?? [], labels(new), id: \.id).map { old, new in
            let id = (new ?? old)!.id
            defer { counts[id, default: 0] += 1 }
            return (id + [counts[id, default: 0]], old, new)
        }
    }

    var body: some View {
        let sizes = LabelSizes(), labels = allLabels
        let content = ChartAxisContent(view: AnyView(
            AxisLabelLayout(edge: edge, old: old, new: new, part: part, sizes: sizes, surroundings: surroundings, displayScale: displayScale) {
                ForEach(labels, id: \.id) { label in
                    let shown = (label.new ?? label.old)!
                    AxisLabel(spec: shown.place.spec, style: shown.style)
                        .opacity(old == nil || label.old != nil && label.new != nil ? 1 : min(max(label.new == nil ? 1 - part : part, 0), 1))
                        .transition(.identity)
                        .layoutValue(key: AxisLabelKey.self, value: AxisLabelPlaces(old: label.old?.place, new: label.new?.place))
                }
            }
            .background { Canvas { context, size in drawTicks(context, size, sizes) }.padding(-1).allowsHitTesting(false).accessibilityHidden(true) }
        ))
        styles.reversed().reduce(AnyView(content)) { view, style in AnyView(style(ChartAxisContent(view: view))) }
    }

    private func drawTicks(_ context: GraphicsContext, _ size: CGSize, _ sizes: LabelSizes) {
        var context = context
        context.translateBy(x: 1, y: 1)
        let size = CGSize(width: size.width - 2, height: size.height - 2)
        let after = ticks(new, old, size, sizes.new)
        for line in old.map({ PlacedLine.mixed(ticks($0, new, size, sizes.old), after, part) }) ?? after { line.draw(context) }
    }

    /// The ticks, with how far their values are from here on another chart's scale.
    private func ticks(_ state: AxisState, _ other: AxisState?, _ size: CGSize, _ sizes: [[Int]: CGFloat]) -> [PlacedLine] {
        let along = edge.axis == .horizontal ? size.width : size.height
        var lines: [PlacedLine] = []
        for (number, group) in state.groups.enumerated() {
            let places = AxisPlaces(group, state.ruler(along)), others = other.map { AxisPlaces(group, $0.ruler(along).known(state.ruler)) }
            for (index, parts) in group.parts.enumerated() {
                let hasGrid = parts.contains { if case .grid = $0 { true } else { false } }
                for (place, part) in parts.enumerated() {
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
                        case .label(let past): length = (sizes[[number, index]] ?? 0) + AxisMetrics.spacing + past
                        case .longestLabel(let past): length = (sizes.filter { $0.key[0] == number }.values.max() ?? 0) + AxisMetrics.spacing + past
                        }
                    }
                    let away = others?.lines(index, centered: centered) ?? []
                    for (end, at) in places.lines(index, centered: centered).enumerated() {
                        let (from, to) = switch edge {
                        case .bottom: (CGPoint(x: at, y: 0), CGPoint(x: at, y: length))
                        case .top: (CGPoint(x: at, y: size.height - length), CGPoint(x: at, y: size.height))
                        case .trailing: (CGPoint(x: 0, y: at), CGPoint(x: length, y: at))
                        case .leading: (CGPoint(x: size.width, y: at), CGPoint(x: size.width - length, y: at))
                        }
                        var line = stroke ?? AxisMetrics.stroke(edge.axis)
                        // a tick goes on with the dashes of its grid line
                        if hasGrid, edge == .bottom || edge == .trailing { line.dashPhase += edge == .bottom ? surroundings.plotSize.height : surroundings.plotSize.width }
                        let (dx, dy) = (style.offset.width, style.offset.height), shift = PlacedLine.shift(at, end < away.count ? away[end] : nil)
                        lines.append(PlacedLine(id: [number, group.values[index], place, end], from: CGPoint(x: from.x + dx, y: from.y + dy), to: CGPoint(x: to.x + dx, y: to.y + dy), stroke: line,
                                                foreground: style.foreground ?? AxisMetrics.lineStyle, shift: edge.axis == .horizontal ? CGSize(width: shift, height: 0) : CGSize(width: 0, height: shift)))
                    }
                }
            }
        }
        return lines
    }
}

private struct AxisLabel: View {
    let spec: AxisLabelSpec
    let style: AxisPartStyle

    var body: some View {
        let angle: Angle? = switch spec.orientation.kind {
        case .automatic, .horizontal: nil
        case .vertical: .degrees(90)
        case .verticalReversed: .degrees(-90)
        }
        spec.view
            .multilineTextAlignment(spec.multiLabelAlignment.map { $0.horizontal == .center ? .center : $0.horizontal == .trailing ? .trailing : .leading } ?? .leading)
            .font(style.font ?? .subheadline)
            .foregroundStyle(style.foreground ?? AnyShapeStyle(.secondary))
            .turned(angle)
            .modifier(WholePoints(isText: spec.isText))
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
