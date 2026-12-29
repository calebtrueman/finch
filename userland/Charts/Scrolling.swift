// SPDX-License-Identifier: MIT OR Apache-2.0
// Plots longer than what is seen of them.
import SwiftUI

struct ScrollSettings {
    var axes: Axis.Set = []
    var xLength: Double?, yLength: Double?
    var behavior: AnyChartScrollBehavior?
    var x = Position(), y = Position()

    struct Position {
        var initial: Datum?
        var get: (() -> Datum)?
        var set: ((Datum) -> Void)?
    }
}

private func boundPosition<P: Plottable>(_ binding: Binding<P>) -> ScrollSettings.Position {
    .init(get: { binding.wrappedValue.datum }, set: { if let value = P.from($0) { binding.wrappedValue = value } })
}

extension View {
    nonisolated public func chartScrollableAxes(_ axes: Axis.Set) -> some View { chart { $0.scroll.axes = axes } }
    nonisolated public func chartXVisibleDomain<P>(length: P) -> some View where P: Plottable, P: Numeric { chart { $0.scroll.xLength = length.datum.scalar } }
    nonisolated public func chartYVisibleDomain<P>(length: P) -> some View where P: Plottable, P: Numeric { chart { $0.scroll.yLength = length.datum.scalar } }
    nonisolated public func chartScrollTargetBehavior(_ behavior: some ChartScrollTargetBehavior) -> some View { chart { $0.scroll.behavior = AnyChartScrollBehavior(behavior: behavior) } }
    nonisolated public func chartScrollPosition(initialX: some Plottable) -> some View { chart { $0.scroll.x = .init(initial: initialX.datum) } }
    nonisolated public func chartScrollPosition(x: Binding<some Plottable>) -> some View { chart { $0.scroll.x = boundPosition(x) } }
    nonisolated public func chartScrollPosition(initialY: some Plottable) -> some View { chart { $0.scroll.y = .init(initial: initialY.datum) } }
    nonisolated public func chartScrollPosition(y: Binding<some Plottable>) -> some View { chart { $0.scroll.y = boundPosition(y) } }
}

/// What a scrolled chart remembers without being drawn again for it.
private final class ScrollState {
    var isScrolling = false
    /// what the scrolling has set, which isn't scrolled to
    var x: Datum?, y: Datum?
}

struct ScrollingPlot<Content: View>: View {
    let model: ChartModel
    let outside: PlotSurroundings
    @ViewBuilder let content: Content
    @State private var place = ScrollPosition()
    @State private var state = ScrollState()
    @State private var scrolled = ScrolledChart()

    var body: some View {
        let settings = model.settings.scroll
        let x = settings.x.get?() ?? settings.x.initial, y = settings.y.get?() ?? settings.y.initial
        ScrollView(settings.axes) {
            ScrolledLayout(size: { size }, outside: outside) { content }
        }
        .scrollIndicators(.never)
        .scrollPosition($place)
        .modifier(ScrollBehavior(behavior: settings.behavior))
        .onScrollPhaseChange { _, phase, context in
            let begins = phase.isScrolling && !state.isScrolling
            state.isScrolling = phase.isScrolling
            // it has moved by now
            if begins { report(context.geometry.contentOffset) }
        }
        .onScrollGeometryChange(for: CGPoint.self) { $0.contentOffset } action: { _, offset in
            if state.isScrolling { report(offset) }
        }
        .onAppear { show(x: x, y: y) }
        .onChange(of: settings.x.get == nil ? nil : x) { if x != state.x { show(x: x, y: nil) } }
        .onChange(of: settings.y.get == nil ? nil : y) { if y != state.y { show(x: nil, y: y) } }
        .backgroundPreferenceValue(ChartProxyKey.self) { value in
            let _ = scrolled.proxy = value.plot
            Color.clear
        }
        .environment(\.scrolledChart, scrolled)
    }

    /// Only what the user scrolls changes the bindings.
    private func report(_ offset: CGPoint) {
        let geometry = PlotGeometry(model, size), settings = model.settings.scroll
        if let set = settings.x.set, let value = geometry.x.value(at: offset.x), value != state.x { state.x = value; set(value) }
        if let set = settings.y.set, let value = geometry.y.value(at: offset.y), value != state.y { state.y = value; set(value) }
    }

    /// The whole plot's size, once what is seen of it has its place.
    private var size: CGSize {
        let settings = model.settings.scroll, seen = outside.plotSize
        return CGSize(width: seen.width * (settings.axes.contains(.horizontal) ? factor(model.x, settings.xLength) : 1),
                      height: seen.height * (settings.axes.contains(.vertical) ? factor(model.y, settings.yLength) : 1))
    }

    /// How many times what is seen the plot is: three, if nobody says.
    private func factor(_ scale: PositionScale, _ length: Double?) -> CGFloat {
        guard let length, length > 0 else { return 3 }
        switch scale.values {
        case .names(let names): return CGFloat(names.count) / CGFloat(length)
        case .numbers(let low, let high): return CGFloat((high - low) / length)
        }
    }

    /// As large as the plot is with the axes that scroll with it.
    private struct ScrolledLayout: Layout {
        let size: () -> CGSize
        let outside: PlotSurroundings

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let size = size()
            return CGSize(width: size.width + outside.axesSize.width, height: size.height + outside.axesSize.height)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            for subview in subviews { subview.place(at: bounds.origin, proposal: ProposedViewSize(sizeThatFits(proposal: proposal, subviews: subviews, cache: &cache))) }
        }
    }

    private func show(x: Datum?, y: Datum?) {
        let geometry = PlotGeometry(model, size)
        func start(_ datum: Datum?, _ ruler: Ruler) -> CGFloat? { datum.flatMap { ruler.extent(Plotted(label: Text(verbatim: ""), start: $0))?.0 } }
        let left = start(x, geometry.x), top = start(y, geometry.y)
        switch (left, top) {
        case (let left?, let top?): place.scrollTo(point: CGPoint(x: left, y: top))
        case (let left?, nil): place.scrollTo(x: left)
        case (nil, let top?): place.scrollTo(y: top)
        case (nil, nil): break
        }
    }

    private struct ScrollBehavior: ViewModifier {
        let behavior: AnyChartScrollBehavior?
        func body(content: Self.Content) -> some View { if let behavior { content.scrollTargetBehavior(behavior) } else { content } }
    }
}

/// The chart in a scroll view, for what aligns the scroll view to its values.
final class ScrolledChart { var proxy: ChartProxy? }

private struct ScrolledChartKey: EnvironmentKey { static var defaultValue: ScrolledChart? { nil } }

extension EnvironmentValues {
    var scrolledChart: ScrolledChart? {
        get { self[ScrolledChartKey.self] }
        set { self[ScrolledChartKey.self] = newValue }
    }
}

@dynamicMemberLookup public struct ChartScrollTargetBehaviorContext {
    public let chartProxy: ChartProxy
    let context: ScrollTargetBehaviorContext
    public subscript<T>(dynamicMember keyPath: KeyPath<ScrollTargetBehaviorContext, T>) -> T { context[keyPath: keyPath] }
}

public protocol ChartScrollTargetBehavior: ScrollTargetBehavior {
    func updateTarget(_ target: inout ScrollTarget, context: ChartScrollTargetBehaviorContext)
}

extension ChartScrollTargetBehavior {
    /// Nothing changes outside a chart.
    public func updateTarget(_ target: inout ScrollTarget, context: ScrollTargetBehaviorContext) {
        guard let proxy = context.scrolledChart?.proxy else { return }
        updateTarget(&target, context: ChartScrollTargetBehaviorContext(chartProxy: proxy, context: context))
    }
}

struct AnyChartScrollBehavior: ScrollTargetBehavior {
    let behavior: any ChartScrollTargetBehavior

    func updateTarget(_ target: inout ScrollTarget, context: ScrollTargetBehaviorContext) { behavior.updateTarget(&target, context: context) }
}

extension PagingScrollTargetBehavior: ChartScrollTargetBehavior {
    public func updateTarget(_ target: inout ScrollTarget, context: ChartScrollTargetBehaviorContext) { updateTarget(&target, context: context.context) }
}

// MARK: - Alignment to values

public struct ValueAlignedLimitBehavior {
    enum Kind { case automatic, always, never }
    let kind: Kind

    public static var automatic: ValueAlignedLimitBehavior { .init(kind: .automatic) }
    public static var always: ValueAlignedLimitBehavior { .init(kind: .always) }
    public static var never: ValueAlignedLimitBehavior { .init(kind: .never) }
}

/// Values that a scroll can end at.
enum AlignedValues {
    case unit(Double)
    case matching(DateComponents)
    case page

    private func size(_ page: Double) -> Double? {
        switch self {
        case .unit(let unit): unit
        case .page: page
        case .matching: nil
        }
    }

    func nearest(_ value: Double, page: Double) -> Double {
        if let size = size(page) { return size > 0 ? (value / size).rounded() * size : value }
        let found = [next(value + 0.001, up: false, page: page), next(value - 0.001, up: true, page: page)]
        return found.min { abs($0 - value) < abs($1 - value) } ?? value
    }

    /// The one after or before a value.
    func next(_ value: Double, up: Bool, page: Double) -> Double {
        if let size = size(page) { return up ? value + size : value - size }
        guard case .matching(let components) = self else { return value }
        let date = Calendar.autoupdatingCurrent.nextDate(after: Date(timeIntervalSinceReferenceDate: value), matching: components, matchingPolicy: .nextTime, direction: up ? .forward : .backward)
        return date?.timeIntervalSinceReferenceDate ?? value
    }
}

public struct MajorValueAlignment<Value> where Value: Plottable {
    let values: AlignedValues

    public static func unit(_ unit: Value) -> MajorValueAlignment<Value> where Value: Numeric { .init(values: .unit(unit.datum.scalar ?? 0)) }
    public static func matching(_ components: DateComponents) -> MajorValueAlignment<Value> where Value == Date { .init(values: .matching(components)) }
    public static var page: MajorValueAlignment<Value> { .init(values: .page) }
}

public struct ValueAlignedChartScrollTargetBehavior: ChartScrollTargetBehavior {
    typealias Alignment = (minor: AlignedValues, major: AlignedValues?)
    let x: Alignment?, y: Alignment?, limit: ValueAlignedLimitBehavior

    private static func unit<T: Plottable>(_ unit: T, _ major: MajorValueAlignment<T>?) -> Alignment { (.unit(unit.datum.scalar ?? 0), major?.values) }

    nonisolated public init<T>(unit: T, majorAlignment: MajorValueAlignment<T>? = nil, limitBehavior: ValueAlignedLimitBehavior = .automatic) where T: Plottable, T: Numeric {
        (x, y, limit) = (Self.unit(unit, majorAlignment), Self.unit(unit, majorAlignment), limitBehavior)
    }

    nonisolated public init(matching components: DateComponents, majorAlignment: MajorValueAlignment<Date>? = nil, limitBehavior: ValueAlignedLimitBehavior = .automatic) {
        let alignment: Alignment = (.matching(components), majorAlignment?.values)
        (x, y, limit) = (alignment, alignment, limitBehavior)
    }

    nonisolated public init<X, Y>(xUnit: X, yUnit: Y, xMajorAlignment: MajorValueAlignment<X>? = nil, yMajorAlignment: MajorValueAlignment<Y>? = nil, limitBehavior: ValueAlignedLimitBehavior = .automatic) where X: Plottable, X: Numeric, Y: Plottable, Y: Numeric {
        (x, y, limit) = (Self.unit(xUnit, xMajorAlignment), Self.unit(yUnit, yMajorAlignment), limitBehavior)
    }

    nonisolated public init(xMatching xComponents: DateComponents, yMatching yComponents: DateComponents, xMajorAlignment: MajorValueAlignment<Date>? = nil, yMajorAlignment: MajorValueAlignment<Date>? = nil, limitBehavior: ValueAlignedLimitBehavior = .automatic) {
        (x, y, limit) = ((.matching(xComponents), xMajorAlignment?.values), (.matching(yComponents), yMajorAlignment?.values), limitBehavior)
    }

    nonisolated public init<Y>(xMatching xComponents: DateComponents, yUnit: Y, xMajorAlignment: MajorValueAlignment<Date>? = nil, yMajorAlignment: MajorValueAlignment<Y>? = nil, limitBehavior: ValueAlignedLimitBehavior = .automatic) where Y: Plottable, Y: Numeric {
        (x, y, limit) = ((.matching(xComponents), xMajorAlignment?.values), Self.unit(yUnit, yMajorAlignment), limitBehavior)
    }

    nonisolated public init<X>(xUnit: X, yMatching yComponents: DateComponents, xMajorAlignment: MajorValueAlignment<X>? = nil, yMajorAlignment: MajorValueAlignment<Date>? = nil, limitBehavior: ValueAlignedLimitBehavior = .automatic) where X: Plottable, X: Numeric {
        (x, y, limit) = (Self.unit(xUnit, xMajorAlignment), (.matching(yComponents), yMajorAlignment?.values), limitBehavior)
    }

    public func updateTarget(_ target: inout ScrollTarget, context: ChartScrollTargetBehaviorContext) {
        let geometry = context.chartProxy.geometry
        MainActor.assumeIsolated {
            let start = context.originalTarget.rect, seen = context.containerSize, whole = context.contentSize, scroll = geometry.model.settings.scroll
            if context.axes.contains(.horizontal), let x {
                target.rect.origin.x = align(x, target.rect.minX, from: start.minX, seen: seen.width, whole: whole.width, geometry.x, page: page(geometry.x.scale, scroll.xLength), velocity: context.velocity.dx)
            }
            if context.axes.contains(.vertical), let y {
                target.rect.origin.y = align(y, target.rect.minY, from: start.minY, seen: seen.height, whole: whole.height, geometry.y, page: page(geometry.y.scale, scroll.yLength), velocity: context.velocity.dy)
            }
        }
    }

    private func align(_ alignment: Alignment, _ offset: CGFloat, from start: CGFloat, seen: CGFloat, whole: CGFloat, _ ruler: Ruler, page: Double, velocity: CGFloat) -> CGFloat {
        guard let value = ruler.value(at: offset)?.scalar else { return offset }
        // the limits change nothing on macOS
        guard let major = alignment.major, abs(velocity) > Self.fast else { return ruler.position(alignment.minor.nearest(value, page: 0)) }
        guard offset != start, let from = ruler.value(at: start)?.scalar else { return offset }
        // a flick goes to the next major value at least
        let first = major.nearest(from, page: page), isUp = value > from
        let next = major.next(first, up: isUp, page: page), nearest = major.nearest(value, page: page)
        return min(max(ruler.position(isUp ? max(next, nearest) : min(next, nearest)), 0), max(whole - seen, 0))
    }

    private func page(_ scale: PositionScale, _ length: Double?) -> Double {
        guard case .numbers(let low, let high) = scale.values else { return length ?? 0 }
        return length ?? (high - low) / 3
    }

    private static let fast: CGFloat = 500
}

extension ChartScrollTargetBehavior {
    public static func valueAligned<P>(unit: P, majorAlignment: MajorValueAlignment<P>? = nil, limitBehavior: ValueAlignedLimitBehavior = .automatic) -> ValueAlignedChartScrollTargetBehavior where Self == ValueAlignedChartScrollTargetBehavior, P: Plottable, P: Numeric {
        .init(unit: unit, majorAlignment: majorAlignment, limitBehavior: limitBehavior)
    }

    public static func valueAligned(matching components: DateComponents, majorAlignment: MajorValueAlignment<Date>? = nil, limitBehavior: ValueAlignedLimitBehavior = .automatic) -> ValueAlignedChartScrollTargetBehavior where Self == ValueAlignedChartScrollTargetBehavior {
        .init(matching: components, majorAlignment: majorAlignment, limitBehavior: limitBehavior)
    }

    public static func valueAligned<X, Y>(xUnit: X, yUnit: Y, xMajorAlignment: MajorValueAlignment<X>? = nil, yMajorAlignment: MajorValueAlignment<Y>? = nil, limitBehavior: ValueAlignedLimitBehavior = .automatic) -> ValueAlignedChartScrollTargetBehavior where Self == ValueAlignedChartScrollTargetBehavior, X: Plottable, X: Numeric, Y: Plottable, Y: Numeric {
        .init(xUnit: xUnit, yUnit: yUnit, xMajorAlignment: xMajorAlignment, yMajorAlignment: yMajorAlignment, limitBehavior: limitBehavior)
    }

    public static func valueAligned(xMatching xComponents: DateComponents, yMatching yComponents: DateComponents, xMajorAlignment: MajorValueAlignment<Date>? = nil, yMajorAlignment: MajorValueAlignment<Date>? = nil, limitBehavior: ValueAlignedLimitBehavior = .automatic) -> ValueAlignedChartScrollTargetBehavior where Self == ValueAlignedChartScrollTargetBehavior {
        .init(xMatching: xComponents, yMatching: yComponents, xMajorAlignment: xMajorAlignment, yMajorAlignment: yMajorAlignment, limitBehavior: limitBehavior)
    }

    public static func valueAligned<Y>(xMatching xComponents: DateComponents, yUnit: Y, xMajorAlignment: MajorValueAlignment<Date>? = nil, yMajorAlignment: MajorValueAlignment<Y>? = nil, limitBehavior: ValueAlignedLimitBehavior = .automatic) -> ValueAlignedChartScrollTargetBehavior where Self == ValueAlignedChartScrollTargetBehavior, Y: Plottable, Y: Numeric {
        .init(xMatching: xComponents, yUnit: yUnit, xMajorAlignment: xMajorAlignment, yMajorAlignment: yMajorAlignment, limitBehavior: limitBehavior)
    }

    public static func valueAligned<X>(xUnit: X, yMatching yComponents: DateComponents, xMajorAlignment: MajorValueAlignment<X>? = nil, yMajorAlignment: MajorValueAlignment<Date>? = nil, limitBehavior: ValueAlignedLimitBehavior = .automatic) -> ValueAlignedChartScrollTargetBehavior where Self == ValueAlignedChartScrollTargetBehavior, X: Plottable, X: Numeric {
        .init(xUnit: xUnit, yMatching: yComponents, xMajorAlignment: xMajorAlignment, yMajorAlignment: yMajorAlignment, limitBehavior: limitBehavior)
    }
}
