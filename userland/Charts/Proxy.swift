// SPDX-License-Identifier: MIT OR Apache-2.0
// What a chart's overlays, backgrounds and gestures know of it.
import SwiftUI

public struct ChartProxy {
    let geometry: PlotGeometry
    let frame: Anchor<CGRect>
    /// the part that is seen of a plot that scrolls
    var container: Anchor<CGRect>?

    private var model: ChartModel { geometry.model }
    private var x: Ruler { geometry.x }
    private var y: Ruler { geometry.y }

    init(geometry: PlotGeometry, frame: Anchor<CGRect>) {
        self.geometry = geometry
        self.frame = frame
    }

    public var plotAreaFrame: Anchor<CGRect> { frame }
    public var plotAreaSize: CGSize { plotSize }

    public func position<P>(forX value: P) -> CGFloat? where P: Plottable { position(value.datum, x) }
    public func position<P>(forY value: P) -> CGFloat? where P: Plottable { position(value.datum, y) }

    private func position(_ datum: Datum, _ ruler: Ruler) -> CGFloat? {
        if datum.name != nil, ruler.scale.names != nil { return ruler.center(datum) ?? .nan }
        return ruler.scale.isEmpty ? nil : ruler.center(datum)
    }

    public func position<X, Y>(for point: (x: X, y: Y)) -> CGPoint? where X: Plottable, Y: Plottable {
        guard let x = position(forX: point.x), let y = position(forY: point.y) else { return nil }
        return CGPoint(x: x, y: y)
    }

    public func positionRange<P>(forX value: P) -> ClosedRange<CGFloat>? where P: Plottable { range(value.datum, x) }
    public func positionRange<P>(forY value: P) -> ClosedRange<CGFloat>? where P: Plottable { range(value.datum, y) }

    private func range(_ datum: Datum, _ ruler: Ruler) -> ClosedRange<CGFloat>? {
        guard !ruler.scale.isEmpty, let (low, high) = ruler.extent(Plotted(label: Text(verbatim: ""), start: datum)), low <= high else { return nil }
        return low...high
    }

    public func positionRange<X, Y>(for point: (x: X, y: Y)) -> CGRect? where X: Plottable, Y: Plottable {
        guard let x = positionRange(forX: point.x), let y = positionRange(forY: point.y) else { return nil }
        return CGRect(x: x.lowerBound, y: y.lowerBound, width: x.upperBound - x.lowerBound, height: y.upperBound - y.lowerBound)
    }

    public func value<P>(atX position: CGFloat, as: P.Type = P.self) -> P? where P: Plottable { x.scale.isEmpty ? nil : x.value(at: position).flatMap { P.from($0) } }
    public func value<P>(atY position: CGFloat, as: P.Type = P.self) -> P? where P: Plottable { y.scale.isEmpty ? nil : y.value(at: position).flatMap { P.from($0) } }

    public func value<X, Y>(at position: CGPoint, as: (X, Y).Type = (X, Y).self) -> (X, Y)? where X: Plottable, Y: Plottable {
        guard let x = value(atX: position.x, as: X.self), let y = value(atY: position.y, as: Y.self) else { return nil }
        return (x, y)
    }
}

extension ChartProxy {
    public var plotFrame: Anchor<CGRect>? { frame }
    public var plotContainerFrame: Anchor<CGRect>? { container ?? frame }
    public var plotSize: CGSize { geometry.size }
}

extension ChartProxy {
    public func foregroundStyle<P>(for value: P) -> AnyShapeStyle? where P: Plottable { model.foreground?.style(value.datum) }
    public func lineStyle<P>(for value: P) -> StrokeStyle? where P: Plottable { model.lines?.style(value.datum) }
    public func symbol<P>(for value: P) -> AnyChartSymbolShape? where P: Plottable { model.symbols?.style(value.datum) }
    public func symbolSize<P>(for value: P) -> CGFloat? where P: Plottable { model.sizes?.style(value.datum) }
}

extension ChartProxy {
    public func xDomain<P>(dataType: P.Type) -> [P] where P: Plottable { domain(x.scale) }
    public func yDomain<P>(dataType: P.Type) -> [P] where P: Plottable { domain(y.scale) }

    private func domain<P: Plottable>(_ scale: PositionScale) -> [P] {
        if scale.isEmpty { return [] }
        switch scale.values {
        case .names(let names): return names.compactMap { P.from(.name($0)) }
        case .numbers(let low, let high):
            let ends = [scale.datum(low), scale.datum(high)].compactMap { P.from($0) }
            return scale.isReversed ? ends.reversed() : ends
        }
    }

    private func domain<P: Plottable, Style>(_ scale: StyleScale<Style>?) -> [P] {
        switch scale?.values {
        case .names(let names): names.compactMap { P.from($0) }
        case .numbers(let low, let high): [low, high].compactMap { P.from(scale!.isDate ? .date($0) : .number($0)) }
        case nil: []
        }
    }

    public func foregroundStyleDomain<P>(dataType: P.Type) -> [P] where P: Plottable { domain(model.foreground) }
    public func symbolDomain<P>(dataType: P.Type) -> [P] where P: Plottable { domain(model.symbols) }
    public func symbolSizeDomain<P>(dataType: P.Type) -> [P] where P: Plottable { domain(model.sizes) }
    public func lineStyleDomain<P>(dataType: P.Type) -> [P] where P: Plottable { domain(model.lines) }
}

extension ChartProxy {
    private var selection: SelectionSettings { model.settings.selection }

    public func selectXValue(at xPosition: CGFloat) { selection.x?(x.value(at: xPosition)) }
    public func selectYValue(at yPosition: CGFloat) { selection.y?(y.value(at: yPosition)) }
    public func selectXRange(from: CGFloat, to: CGFloat) { selection.xRange?(x.value(at: min(from, to)), x.value(at: max(from, to))) }
    public func selectYRange(from: CGFloat, to: CGFloat) { selection.yRange?(y.value(at: min(from, to)), y.value(at: max(from, to))) }
    public func selectAngleValue(at angle: Angle) { selection.angle?(datum(angle)) }

    /// Clockwise from the top.
    public func angle(at position: CGPoint) -> Angle {
        let center = geometry.circle.center
        let angle = atan2(position.x - center.x, center.y - position.y)
        return .radians(angle < 0 ? angle + 2 * .pi : angle)
    }

    private func datum(_ angle: Angle) -> Datum? {
        let total = model.angleTotal
        return total > 0 ? .number(angle.radians / (2 * .pi) * total) : nil
    }

    public func value<P>(atAngle angle: Angle, as: P.Type = P.self) -> P? where P: Plottable { datum(angle).flatMap { P.from($0) } }
}

struct ChartProxyKey: PreferenceKey {
    /// The plot, and the part of the chart that it is seen in if it scrolls.
    struct Value {
        var plot: ChartProxy?
        var container: Anchor<CGRect>?

        var proxy: ChartProxy? {
            var proxy = plot
            proxy?.container = container
            return proxy
        }
    }

    static var defaultValue: Value { Value() }
    static func reduce(value: inout Value, nextValue: () -> Value) {
        let next = nextValue()
        value = Value(plot: value.plot ?? next.plot, container: value.container ?? next.container)
    }
}

extension View {
    nonisolated public func chartOverlay<V>(alignment: Alignment = .center, @ViewBuilder content: @escaping (ChartProxy) -> V) -> some View where V: View {
        overlayPreferenceValue(ChartProxyKey.self, alignment: alignment) { value in if let proxy = value.proxy { content(proxy) } }
    }

    nonisolated public func chartBackground<V>(alignment: Alignment = .center, @ViewBuilder content: @escaping (ChartProxy) -> V) -> some View where V: View {
        backgroundPreferenceValue(ChartProxyKey.self, alignment: alignment) { value in if let proxy = value.proxy { content(proxy) } }
    }
}

// MARK: - Selection

struct SelectionSettings {
    var x: ((Datum?) -> Void)?
    var y: ((Datum?) -> Void)?
    var xRange: ((Datum?, Datum?) -> Void)?
    var yRange: ((Datum?, Datum?) -> Void)?
    var angle: ((Datum?) -> Void)?
    var gesture: ((ChartProxy) -> AnyGesture<Void>)?

    var isEmpty: Bool { x == nil && y == nil && xRange == nil && yRange == nil && angle == nil }
}

private func select<P: Plottable>(_ value: Binding<P?>) -> (Datum?) -> Void { { value.wrappedValue = $0.flatMap { P.from($0) } } }

private func select<P: Plottable & Comparable>(_ range: Binding<ClosedRange<P>?>) -> (Datum?, Datum?) -> Void {
    { low, high in
        guard let a = low.flatMap({ P.from($0) }), let b = high.flatMap({ P.from($0) }) else { range.wrappedValue = nil; return }
        range.wrappedValue = min(a, b)...max(a, b)
    }
}

extension View {
    nonisolated public func chartXSelection<P>(value: Binding<P?>) -> some View where P: Plottable { chart { $0.selection.x = select(value) } }
    nonisolated public func chartXSelection<P>(range: Binding<ClosedRange<P>?>) -> some View where P: Plottable, P: Comparable { chart { $0.selection.xRange = select(range) } }
    nonisolated public func chartYSelection<P>(value: Binding<P?>) -> some View where P: Plottable { chart { $0.selection.y = select(value) } }
    nonisolated public func chartYSelection<P>(range: Binding<ClosedRange<P>?>) -> some View where P: Plottable, P: Comparable { chart { $0.selection.yRange = select(range) } }
    nonisolated public func chartAngleSelection<P>(value: Binding<P?>) -> some View where P: Plottable { chart { $0.selection.angle = select(value) } }

    nonisolated public func chartGesture(_ gesture: @escaping (ChartProxy) -> some Gesture) -> some View {
        chart { $0.selection.gesture = { AnyGesture(gesture($0).map { _ in }) } }
    }
}

/// What selects: the pointer over the plot selects values, and dragging selects ranges. A chart
/// can be given another gesture instead.
struct PlotGestures: ViewModifier {
    let geometry: PlotGeometry

    func body(content: Content) -> some View {
        let selection = geometry.model.settings.selection
        if let gesture = selection.gesture {
            content.overlayPreferenceValue(ChartProxyKey.self) { value in
                if let proxy = value.proxy { Color.clear.contentShape(Rectangle()).gesture(gesture(proxy)) }
            }
        } else if !selection.isEmpty {
            content.overlayPreferenceValue(ChartProxyKey.self) { value in
                if let proxy = value.proxy {
                    Color.clear.contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let place):
                                proxy.selectXValue(at: place.x)
                                proxy.selectYValue(at: place.y)
                                proxy.selectAngleValue(at: proxy.angle(at: place))
                            case .ended:
                                selection.x?(nil)
                                selection.y?(nil)
                                selection.angle?(nil)
                            }
                        }
                        .gesture(DragGesture().onChanged { drag in
                            // a range takes the values' place
                            selection.x?(nil)
                            selection.y?(nil)
                            let size = geometry.size
                            proxy.selectXRange(from: drag.startLocation.x, to: min(max(drag.location.x, 0), size.width))
                            proxy.selectYRange(from: drag.startLocation.y, to: min(max(drag.location.y, 0), size.height))
                        }.onEnded { _ in
                            selection.xRange?(nil, nil)
                            selection.yRange?(nil, nil)
                        })
                }
            }
        } else {
            content
        }
    }
}
