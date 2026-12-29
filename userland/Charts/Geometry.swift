// SPDX-License-Identifier: MIT OR Apache-2.0
// Where a chart's marks are: their shapes in a plot of a given size.
import SwiftUI

/// A chart's scales along the sides of a plot.
struct PlotGeometry {
    let model: ChartModel
    let size: CGSize
    let x: Ruler, y: Ruler
    /// pixels in a point: bars begin and end on whole pixels
    var displayScale: CGFloat = 1

    /// `labelInset` is what the names inside the plot take of the top of their bands.
    init(_ model: ChartModel, _ size: CGSize, labelInset: CGFloat = 0, displayScale: CGFloat = 1) {
        self.displayScale = displayScale
        self.model = model
        self.size = size
        x = Ruler(scale: model.x, length: size.width, isVertical: false)
        y = Ruler(scale: model.y, length: size.height, isVertical: true, bandInset: labelInset)
    }

    /// Where the angles of a chart of sectors are.
    var circle: (center: CGPoint, radius: CGFloat) { (CGPoint(x: size.width / 2, y: size.height / 2), min(size.width, size.height) / 2) }
}

/// A point's symbol.
struct PlacedSymbol {
    enum Picture {
        case path(Path)
        case view(SymbolView)
    }

    var picture: Picture
    var rect: CGRect
}

/// A line's points, or an area's two sides.
struct PlacedCurve {
    /// the marks' identities
    var ids: [[AnyHashable]]
    var top: [CGPoint]
    /// (empty for a line)
    var base: [CGPoint] = []
    var method: InterpolationMethod
    var stroke: StrokeStyle?
    var symbols: [PlacedSymbol?]
}

/// A mark, or a line's or an area's marks together, ready to be drawn.
struct PlacedMark {
    struct Box {
        var rect: CGRect
        var radii = RectangleCornerRadii()
        var cornerStyle = RoundedCornerStyle.continuous
        var isBar = false
        /// whether it has corners at all, even if they are 0 for now
        var isRound = false
    }

    struct Sector {
        var center: CGPoint
        var inner: CGFloat, outer: CGFloat
        var from: Double, to: Double
        var inset: CGFloat, corner: CGFloat
        var offset: CGSize
    }

    enum Shape {
        case box(Box)
        case symbol(PlacedSymbol)
        case rule(CGPoint, CGPoint, StrokeStyle)
        case sector(Sector)
        case curve(PlacedCurve)
        case function(Drawing)
    }

    enum Drawing {
        case fill(Path)
        /// a rectangle cut to a rounded one
        case rounded(Path)
        /// a stroke within the path
        case outline(Path, CGFloat)
        case stroke(Path, StrokeStyle)
        case view(SymbolView, CGRect)
    }

    /// what it is known by from one state of the chart to the next
    var id: [AnyHashable]
    /// the marks that it is made of
    var indices: [Int]
    var shape: Shape
    /// what an annotation is placed by, for each of the marks
    var frames: [CGRect]
    var style: MarkStyle
    var foreground: AnyShapeStyle
    var annotations: [[MarkAnnotation]] = []
    var annotationPresence = 1.0

    var drawings: [Drawing] {
        switch shape {
        case .box(let box):
            let r = box.radii, all = [r.topLeading, r.bottomLeading, r.bottomTrailing, r.topTrailing]
            if all.allSatisfy({ $0 <= 0 }) { return [.fill(Path(box.rect))] }
            if all.allSatisfy({ $0 == r.topLeading }) { return [.rounded(Path(roundedRect: box.rect, cornerRadius: min(r.topLeading, box.rect.width / 2, box.rect.height / 2), style: box.cornerStyle))] }
            func fit(_ radius: CGFloat) -> CGFloat { min(radius, box.rect.width / 2, box.rect.height / 2) }
            let radii = RectangleCornerRadii(topLeading: fit(r.topLeading), bottomLeading: fit(r.bottomLeading), bottomTrailing: fit(r.bottomTrailing), topTrailing: fit(r.topTrailing))
            return [.rounded(Path(roundedRect: box.rect, cornerRadii: radii, style: box.cornerStyle))]
        case .symbol(let symbol):
            switch symbol.picture {
            case .path(let path): return [.fill(path)]
            case .view(let view): return [.view(view, symbol.rect)]
            }
        case .rule(let from, let to, let stroke): return [.stroke(Path { $0.move(to: from); $0.addLine(to: to) }, stroke)]
        case .sector(let sector):
            let path = Sectors.path(sector.center, inner: sector.inner, outer: sector.outer, from: sector.from, to: sector.to, inset: sector.inset, corner: sector.corner)
            return [.fill(path.offsetBy(dx: sector.offset.width, dy: sector.offset.height))]
        case .curve(let curve):
            guard let stroke = curve.stroke else { return [.fill(Curves.area(curve.top, curve.base, curve.method))] }
            return [.stroke(Curves.path(curve.top, curve.method), stroke)] + curve.symbols.compactMap { symbol in
                symbol.map { switch $0.picture {
                case .path(let path): .outline(path, 2)
                case .view(let view): .view(view, $0.rect)
                } }
            }
        case .function(let drawing): return [drawing]
        }
    }

    /// Inside these, what is under the mark's symbols isn't drawn.
    var holes: [Path] {
        guard case .curve(let curve) = shape, curve.stroke != nil else { return [] }
        return curve.symbols.compactMap { if case .path(let path) = $0?.picture { path } else { nil } }
    }
}

extension PlotGeometry {
    static let continuousSize: CGFloat = 8
    static let bandPart: CGFloat = 0.7

    /// Said once, as on macOS.
    private static let fallback: Void = print("Charts: Falling back to a fixed dimension size for a mark. Consider adding unit to the data or specifying an exact dimension size.")

    /// A size of what a value takes, given the size that was asked for.
    static func sized(_ extent: (CGFloat, CGFloat), _ dimension: MarkDimension, automatic: MarkDimension = .ratio(bandPart)) -> (CGFloat, CGFloat) {
        // (less than nothing where a label is higher than its band)
        let width = abs(extent.1 - extent.0), middle = (extent.0 + extent.1) / 2
        let taken: CGFloat
        switch dimension.storage {
        case .automatic:
            if width == 0 { (taken, _) = (continuousSize, fallback) } else { return sized(extent, automatic, automatic: automatic) }
        case .fixed(let size): taken = size
        case .ratio(let part): taken = width == 0 ? continuousSize : width * part
        case .inset(let inset): taken = width == 0 ? continuousSize : max(width - 2 * inset, 0)
        }
        return (middle - taken / 2, middle + taken / 2)
    }

    private func ruler(_ axis: Axis) -> Ruler { axis == .horizontal ? x : y }

    /// The part of what a value takes that is a mark's own, when marks are side by side.
    private func slot(_ mark: Mark, _ axis: Axis, _ extent: (CGFloat, CGFloat)) -> (extent: (CGFloat, CGFloat), isDodged: Bool) {
        guard let by = mark.style.positionBy, (by.axis ?? Self.dodgedAxis(mark)) == axis, let index = model.positions.firstIndex(of: by.value.start) else { return (extent, false) }
        let whole = Self.sized(extent, by.span), width = (whole.1 - whole.0) / CGFloat(model.positions.count)
        return ((whole.0 + width * CGFloat(index), whole.0 + width * CGFloat(index + 1)), true)
    }

    /// Marks are side by side along names or dates, if they are of any.
    private static func dodgedAxis(_ mark: Mark) -> Axis {
        func isNumber(_ channel: Channel) -> Bool { if case .value(let value) = channel { value.end == nil && value.start.name == nil && !value.start.isDate } else { false } }
        return isNumber(mark.x) && !isNumber(mark.y) ? .vertical : .horizontal
    }

    /// Where a mark is along an axis: its two ends.
    func span(_ index: Int, _ axis: Axis, _ dimension: MarkDimension = .automatic, sizes: Bool = true) -> (CGFloat, CGFloat)? {
        let mark = model.marks[index], ruler = ruler(axis), length = ruler.length
        var ends: (CGFloat, CGFloat)
        switch axis == .horizontal ? mark.x : mark.y {
        case .value(let value):
            if let stack = model.stacks[index], Stacking.valueAxis(mark) == axis {
                let a = ruler.position(stack.0), b = ruler.position(stack.1)
                ends = (min(a, b), max(a, b))
            } else {
                guard let extent = ruler.extent(value) else { return nil }
                let slot = slot(mark, axis, extent)
                ends = sizes ? Self.sized(slot.extent, dimension) : slot.extent
            }
        case .range(let start, let end):
            guard let a = ruler.extent(start), let b = ruler.extent(end) else { return nil }
            ends = (min(a.0, b.0), max(a.1, b.1))
        case .point(let at):
            let at = at ?? length / 2
            ends = sizes ? Self.sized((at, at), dimension) : (at, at)
        case .points(let start, let end): ends = (min(start ?? 0, end ?? length), max(start ?? 0, end ?? length))
        }
        let offset = mark.style.offset
        ends.0 += axis == .horizontal ? offset.xStart : offset.yStart
        ends.1 += axis == .horizontal ? offset.xEnd : offset.yEnd
        return ends.0.isFinite && ends.1.isFinite ? ends : nil
    }

    /// The point that a mark is at.
    func point(_ index: Int) -> CGPoint? {
        guard let x = span(index, .horizontal, sizes: false), let y = span(index, .vertical, sizes: false) else { return nil }
        func at(_ span: (CGFloat, CGFloat), _ axis: Axis) -> CGFloat {
            // a stacked value is where it ends
            if let stack = model.stacks[index], Stacking.valueAxis(model.marks[index]) == axis { return ruler(axis).position(stack.1) + (axis == .horizontal ? model.marks[index].style.offset.xStart : model.marks[index].style.offset.yStart) }
            return (span.0 + span.1) / 2
        }
        return CGPoint(x: at(x, .horizontal), y: at(y, .vertical))
    }

    // MARK: Placing

    func place(_ items: [ChartItem], from first: inout Int) -> [PlacedItem] {
        var placed: [PlacedItem] = []
        var series: [SeriesKey: [Int]] = [:], places: [SeriesKey: Int] = [:]
        for item in items {
            switch item {
            case .layer(let items, let style, let layerStyle): placed.append(PlacedItem(content: .layer(place(items, from: &first)), style: style, layerStyle: layerStyle))
            case .mark(let mark):
                let index = first
                first += 1
                if mark.function == nil, mark.kind == .line || mark.kind == .area {
                    let key = SeriesKey(mark)
                    if series[key] == nil {
                        places[key] = placed.count
                        placed.append(PlacedItem(content: .layer([]), style: mark.style))
                    }
                    series[key, default: []].append(index)
                } else if let mark = place(mark, index) {
                    placed.append(PlacedItem(content: .mark(mark), style: mark.style))
                }
            }
        }
        for (key, indices) in series {
            let mark = key.kind == .line ? line(indices) : area(indices)
            if let mark { placed[places[key]!] = PlacedItem(content: .mark(mark), style: mark.style) }
        }
        // those with the same index stay in order
        return placed.enumerated().sorted { ($0.element.style.zIndex, $0.offset) < ($1.element.style.zIndex, $1.offset) }.map(\.element)
    }

    private func place(_ mark: Mark, _ index: Int) -> PlacedMark? {
        if let (function, domain) = mark.function { return self.function(function, domain, mark, index) }
        switch mark.kind {
        case .bar, .rectangle:
            guard let x = span(index, .horizontal, mark.width), let y = span(index, .vertical, mark.height) else { return nil }
            func pixel(_ value: CGFloat) -> CGFloat { (value * displayScale).rounded() / displayScale }
            var ends = (x: x, y: y)
            if mark.kind == .bar { if Stacking.valueAxis(mark) == .horizontal { ends.x = (pixel(x.0), pixel(x.1)) } else { ends.y = (pixel(y.0), pixel(y.1)) } }
            let rect = CGRect(x: ends.x.0, y: ends.y.0, width: max(ends.x.1 - ends.x.0, 0), height: max(ends.y.1 - ends.y.0, 0))
            return placed([index], .box(box(rect, mark, index)), [rect])
        case .point:
            guard let at = point(index) else { return nil }
            let symbol = symbol(at, mark.style)
            return placed([index], .symbol(symbol), [symbol.rect])
        case .rule:
            guard let x = span(index, .horizontal, sizes: false), let y = span(index, .vertical, sizes: false) else { return nil }
            func isWide(_ channel: Channel) -> Bool { switch channel { case .value, .point: false; default: true } }
            let across = isWide(mark.x), down = isWide(mark.y)
            let from = CGPoint(x: across ? x.0 : (x.0 + x.1) / 2, y: down ? y.0 : (y.0 + y.1) / 2), to = CGPoint(x: across ? x.1 : (x.0 + x.1) / 2, y: down ? y.1 : (y.0 + y.1) / 2)
            let line = model.line(mark.style) ?? StrokeStyle(lineWidth: mark.isThin ? 1 : 2)
            let rect = CGRect(x: min(from.x, to.x), y: min(from.y, to.y), width: abs(to.x - from.x), height: abs(to.y - from.y))
            return placed([index], .rule(from, to, line), [rect])
        case .sector: return sector(mark, index)
        case .line, .area: return nil
        }
    }

    /// The marks as one, known by the first of them or by the series that they are of.
    private func placed(_ indices: [Int], id: [AnyHashable]? = nil, _ shape: PlacedMark.Shape, _ frames: [CGRect]) -> PlacedMark {
        let style = model.marks[indices[0]].style
        return PlacedMark(id: id ?? style.id, indices: indices, shape: shape, frames: frames, style: style, foreground: model.foreground(style), annotations: indices.map { model.marks[$0].style.annotations })
    }

    /// A bar's or a rectangle's outline.
    private func box(_ rect: CGRect, _ mark: Mark, _ index: Int) -> PlacedMark.Box {
        let corner = mark.style.cornerRadius
        var box = PlacedMark.Box(rect: rect, isBar: mark.kind == .bar)
        guard mark.kind == .bar, model.stacks[index] != nil else {
            let corner = corner ?? (mark.kind == .bar ? (2, .continuous) : nil)
            guard let corner, corner.radius > 0 else { return box }
            let radius = min(corner.radius, rect.width / 2, rect.height / 2)
            box.radii = RectangleCornerRadii(topLeading: radius, bottomLeading: radius, bottomTrailing: radius, topTrailing: radius)
            (box.cornerStyle, box.isRound) = (corner.style, true)
            return box
        }
        guard corner?.radius != 0 else { return box }
        (box.cornerStyle, box.isRound) = (corner?.style ?? .continuous, true)
        guard let end = model.outerEnds[index] else { return box }
        // only the end that the bars grow towards is round
        let radius = min(corner?.radius ?? 2, rect.width / 2, rect.height / 2)
        let upwards = (ruler(end.axis).position(1) > ruler(end.axis).position(0)) == end.isPositive
        box.radii = switch (end.axis, upwards) {
        case (.vertical, true): RectangleCornerRadii(bottomLeading: radius, bottomTrailing: radius)
        case (.vertical, false): RectangleCornerRadii(topLeading: radius, topTrailing: radius)
        case (.horizontal, true): RectangleCornerRadii(bottomTrailing: radius, topTrailing: radius)
        case (.horizontal, false): RectangleCornerRadii(topLeading: radius, bottomLeading: radius)
        }
        return box
    }

    /// A symbol around a point.
    private func symbol(_ at: CGPoint, _ style: MarkStyle) -> PlacedSymbol {
        let size = model.symbolSize(style), rect = CGRect(x: at.x - size.width / 2, y: at.y - size.height / 2, width: size.width, height: size.height)
        switch model.symbol(style) ?? .shape(AnyChartSymbolShape(.circle)) {
        case .view(let index): return PlacedSymbol(picture: .view(model.symbolViews[index]), rect: rect)
        case .shape(let shape):
            // the size is the square's that has the symbol's area
            let unit = shape.perceptualUnitRect
            let around = CGRect(x: rect.minX + unit.minX * size.width, y: rect.minY + unit.minY * size.height, width: unit.width * size.width, height: unit.height * size.height)
            return PlacedSymbol(picture: .path(shape.path(in: around)), rect: around)
        }
    }

    private func line(_ indices: [Int]) -> PlacedMark? {
        let places = indices.map { (index: $0, at: point($0)) }
        guard let first = indices.first else { return nil }
        let style = model.marks[first].style
        let known = places.filter { $0.at != nil }
        if known.count < 2, model.symbol(style) == nil { return nil }
        let curve = PlacedCurve(ids: known.map { model.marks[$0.index].style.id }, top: known.map { $0.at! }, method: style.interpolation,
                                stroke: model.line(style) ?? StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round),
                                symbols: known.map { index, at in
                                    let style = model.marks[index].style
                                    return model.symbol(style) == nil ? nil : symbol(at!, style)
                                })
        guard !known.isEmpty else { return nil }
        return placed(known.map(\.index), id: SeriesKey(model.marks[first]).id, .curve(curve), known.map { CGRect(origin: $0.at!, size: .zero) })
    }

    private func area(_ indices: [Int]) -> PlacedMark? {
        guard let first = indices.first else { return nil }
        let mark = model.marks[first]
        var valueAxis = Stacking.valueAxis(mark)
        if case .range = mark.x { valueAxis = .horizontal }
        if case .range = mark.y { valueAxis = .vertical }
        var top: [CGPoint] = [], base: [CGPoint] = [], known: [Int] = [], frames: [CGRect] = []
        for index in indices {
            let across: Axis = valueAxis == .vertical ? .horizontal : .vertical
            guard let at = span(index, across, sizes: false) else { continue }
            let ends: (CGFloat, CGFloat)
            let ruler = ruler(valueAxis), mark = model.marks[index]
            if let stack = model.stacks[index] {
                ends = (ruler.position(stack.0), ruler.position(stack.1))
            } else if case .range(let start, let end) = valueAxis == .horizontal ? mark.x : mark.y, let a = ruler.center(start.start), let b = ruler.center(end.start) {
                ends = (a, b)
            } else { continue }
            let middle = (at.0 + at.1) / 2, offset = mark.style.offset
            func point(_ value: CGFloat, _ x: CGFloat, _ y: CGFloat) -> CGPoint { valueAxis == .vertical ? CGPoint(x: middle, y: value + y) : CGPoint(x: value + x, y: middle) }
            base.append(point(ends.0, offset.xStart, offset.yStart))
            top.append(point(ends.1, offset.xEnd, offset.yEnd))
            known.append(index)
            frames.append(CGRect(x: min(base.last!.x, top.last!.x), y: min(base.last!.y, top.last!.y), width: abs(base.last!.x - top.last!.x), height: abs(base.last!.y - top.last!.y)))
        }
        guard !top.isEmpty else { return nil }
        let curve = PlacedCurve(ids: known.map { model.marks[$0].style.id }, top: top, base: base, method: mark.style.interpolation, symbols: known.map { _ in nil })
        return placed(known, id: SeriesKey(mark).id, .curve(curve), frames)
    }

    private func sector(_ mark: Mark, _ index: Int) -> PlacedMark? {
        guard let (from, to) = model.angles[index] else { return nil }
        let (center, whole) = circle
        func radius(_ dimension: MarkDimension, _ automatic: CGFloat) -> CGFloat {
            switch dimension.storage {
            case .automatic: automatic
            case .fixed(let size): size
            case .ratio(let part): whole * part
            case .inset(let inset): max(whole - inset, 0)
            }
        }
        let outer = radius(mark.outerRadius, whole), inner = min(radius(mark.innerRadius, 0), outer)
        let shape = PlacedMark.Sector(center: center, inner: inner, outer: outer, from: from, to: to, inset: mark.angularInset ?? 0, corner: mark.style.cornerRadius?.radius ?? 0,
                                      offset: CGSize(width: mark.style.offset.xStart, height: mark.style.offset.yStart))
        // an annotation goes around the middle of it
        let angle = (from + to) / 2, reach = (inner + outer) / 2
        let middle = CGPoint(x: center.x + reach * sin(angle), y: center.y - reach * cos(angle))
        return placed([index], .sector(shape), [CGRect(origin: middle, size: .zero)])
    }

    private func function(_ function: Mark.Function, _ domain: ClosedRange<Double>?, _ mark: Mark, _ index: Int) -> PlacedMark? {
        let count = max(Functions.samples, Int(size.width))
        func points(_ range: ClosedRange<Double>, _ value: (Double) -> CGPoint) -> [[CGPoint]] {
            // a line for each stretch that has values
            var runs: [[CGPoint]] = [[]]
            for step in 0...count {
                let at = value(range.lowerBound + (range.upperBound - range.lowerBound) * Double(step) / Double(count))
                if at.x.isFinite, at.y.isFinite { runs[runs.count - 1].append(at) } else if !runs[runs.count - 1].isEmpty { runs.append([]) }
            }
            return runs.filter { !$0.isEmpty }
        }
        func lines(_ runs: [[CGPoint]]) -> Path { Path { path in for run in runs { path.addLines(run) } } }
        let stroke = model.line(mark.style) ?? StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
        let drawing: PlacedMark.Drawing
        switch function {
        case .line(let value):
            guard let range = Functions.domain(domain, model.x) else { return nil }
            drawing = .stroke(lines(points(range) { CGPoint(x: x.position($0), y: y.position(value($0))) }), stroke)
        case .parametric(let point, let range):
            drawing = .stroke(lines(points(range) { let at = point($0); return CGPoint(x: x.position(at.x), y: y.position(at.y)) }), stroke)
        case .area(let values):
            guard let range = Functions.domain(domain, model.x) else { return nil }
            let base = points(range) { CGPoint(x: x.position($0), y: y.position(values($0).yStart)) }, top = points(range) { CGPoint(x: x.position($0), y: y.position(values($0).yEnd)) }
            drawing = .fill(Path { path in for (base, top) in zip(base, top) { path.addLines(top + base.reversed()); path.closeSubpath() } })
        }
        return placed([index], .function(drawing), [CGRect(origin: .zero, size: size)])
    }
}

struct PlacedItem {
    enum Content {
        case mark(PlacedMark)
        case layer([PlacedItem])
    }

    var content: Content
    var style: MarkStyle
    /// how much of it is there, of a mark that comes or goes
    var presence = 1.0
    /// of a layer that is a view of its own
    var layerStyle: LayerStyle?
}

/// Marks with the same styles and series belong to one line.
private struct SeriesKey: Hashable {
    var kind: Mark.Kind
    var data: [Datum?]
    var id: [AnyHashable] { [self] }

    init(_ mark: Mark) {
        kind = mark.kind
        data = [mark.series?.start, mark.style.foregroundBy?.start, mark.style.lineBy?.start, mark.style.symbolBy?.start, mark.style.positionBy?.value.start]
        // a series that was given is the only thing that divides them
        if mark.series != nil { data = [mark.series?.start] }
    }
}

// MARK: - Curves

enum Curves {
    static func path(_ points: [CGPoint], _ method: InterpolationMethod) -> Path {
        Path { path in
            guard let first = points.first else { return }
            path.move(to: first)
            add(&path, points, method)
        }
    }

    /// What is between two curves.
    static func area(_ top: [CGPoint], _ base: [CGPoint], _ method: InterpolationMethod) -> Path {
        Path { path in
            path.move(to: top[0])
            add(&path, top, method)
            let back = Array(base.reversed())
            path.addLine(to: back[0])
            var method = method
            // the way back steps where the way there did
            if case .step(let transition) = method.storage { method = InterpolationMethod(.step(transition: 1 - transition)) }
            add(&path, back, method)
            path.closeSubpath()
        }
    }

    /// Goes on from the first point to the others.
    private static func add(_ path: inout Path, _ points: [CGPoint], _ method: InterpolationMethod) {
        guard points.count > 1 else { path.addLine(to: points[0]); return }
        switch method.storage {
        case .linear: for point in points.dropFirst() { path.addLine(to: point) }
        case .step(let transition):
            for (from, to) in zip(points, points.dropFirst()) {
                let x = from.x + (to.x - from.x) * transition
                path.addLine(to: CGPoint(x: x, y: from.y))
                path.addLine(to: CGPoint(x: x, y: to.y))
                path.addLine(to: to)
            }
        case .cardinal(let tension):
            let k = (1 - tension) / 6
            for index in 0..<points.count - 1 {
                let before = points[max(index - 1, 0)], from = points[index], to = points[index + 1], after = points[min(index + 2, points.count - 1)]
                path.addCurve(to: to, control1: CGPoint(x: from.x + (to.x - before.x) * k, y: from.y + (to.y - before.y) * k),
                              control2: CGPoint(x: to.x - (after.x - from.x) * k, y: to.y - (after.y - from.y) * k))
            }
        case .catmullRom(let alpha):
            for index in 0..<points.count - 1 {
                let before = points[max(index - 1, 0)], from = points[index], to = points[index + 1], after = points[min(index + 2, points.count - 1)]
                func length(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(b.x - a.x, b.y - a.y) }
                let a = pow(length(before, from), alpha), b = pow(length(from, to), alpha), c = pow(length(to, after), alpha)
                var one = from, two = to
                if a > 1e-6 {
                    let p = 2 * a * a + 3 * a * b + b * b, n = 3 * a * (a + b)
                    one = CGPoint(x: (from.x * p - before.x * b * b + to.x * a * a) / n, y: (from.y * p - before.y * b * b + to.y * a * a) / n)
                }
                if c > 1e-6 {
                    let p = 2 * c * c + 3 * c * b + b * b, n = 3 * c * (c + b)
                    two = CGPoint(x: (to.x * p + from.x * c * c - after.x * b * b) / n, y: (to.y * p + from.y * c * c - after.y * b * b) / n)
                }
                path.addCurve(to: to, control1: one, control2: two)
            }
        case .monotone:
            // slopes that never overshoot (Steffen, 1990)
            func slope(_ a: CGPoint, _ b: CGPoint) -> CGFloat { b.x == a.x ? 0 : (b.y - a.y) / (b.x - a.x) }
            var slopes = [CGFloat](repeating: 0, count: points.count)
            for index in points.indices.dropFirst().dropLast() {
                let h0 = points[index].x - points[index - 1].x, h1 = points[index + 1].x - points[index].x
                let s0 = slope(points[index - 1], points[index]), s1 = slope(points[index], points[index + 1])
                let p = h0 + h1 == 0 ? 0 : (s0 * h1 + s1 * h0) / (h0 + h1)
                let sign: CGFloat = (s0 < 0 ? -1 : 1) + (s1 < 0 ? -1 : 1)
                slopes[index] = sign * min(abs(s0), abs(s1), abs(p) / 2)
            }
            let last = points.count - 1
            slopes[0] = points.count == 2 ? slope(points[0], points[1]) : (3 * slope(points[0], points[1]) - slopes[1]) / 2
            slopes[last] = points.count == 2 ? slopes[0] : (3 * slope(points[last - 1], points[last]) - slopes[last - 1]) / 2
            for index in 0..<last {
                let from = points[index], to = points[index + 1], third = (to.x - from.x) / 3
                path.addCurve(to: to, control1: CGPoint(x: from.x + third, y: from.y + third * slopes[index]), control2: CGPoint(x: to.x - third, y: to.y - third * slopes[index + 1]))
            }
        }
    }
}

// MARK: - Sectors

enum Sectors {
    /// A part of a ring. The angles go clockwise from the top; the inset is what its straight
    /// sides are moved in by.
    static func path(_ center: CGPoint, inner: CGFloat, outer: CGFloat, from: Double, to: Double, inset: CGFloat, corner: CGFloat) -> Path {
        guard to > from, outer > 0 else { return Path() }
        func at(_ radius: CGFloat, _ angle: Double) -> CGPoint { CGPoint(x: center.x + radius * sin(angle), y: center.y - radius * cos(angle)) }
        func turned(_ angle: Double) -> Angle { .radians(angle - .pi / 2) }
        if to - from >= 2 * .pi - 1e-9 {
            var path = Path(ellipseIn: CGRect(x: center.x - outer, y: center.y - outer, width: 2 * outer, height: 2 * outer))
            if inner > 0 { path.addArc(center: center, radius: inner, startAngle: turned(0) + .degrees(360), endAngle: turned(0), clockwise: true) }
            return path
        }
        // a side moved in by a length meets each arc at an angle of its own
        func side(_ radius: CGFloat) -> Double { radius > inset ? asin(Double(inset / radius)) : .infinity }
        let half = (to - from) / 2, outerSide = side(outer)
        guard outerSide < half else { return Path() }
        return Path { path in
            let round = min(corner, (outer - inner) / 2)
            if round > 0 {
                // corners that touch the arc and the side
                func corners(_ radius: CGFloat, _ round: CGFloat, outside: Bool) -> (turn: Double, reach: CGFloat)? {
                    let ring = outside ? radius - round : radius + round
                    let turn = asin(min(Double((round + inset) / ring), 1))
                    return turn < half ? (turn, ring) : nil
                }
                let round = min(round, (outer * sin(min(half, .pi / 2)) - inset) / (1 + sin(min(half, .pi / 2))))
                if round > 0, let out = corners(outer, round, outside: true) {
                    path.addArc(center: center, radius: outer, startAngle: turned(from + out.turn), endAngle: turned(to - out.turn), clockwise: false)
                    path.addArc(center: at(out.reach, to - out.turn), radius: round, startAngle: turned(to - out.turn), endAngle: turned(to + .pi / 2), clockwise: false)
                    if inner > 0, let within = corners(inner, round, outside: false) {
                        path.addArc(center: at(within.reach, to - within.turn), radius: round, startAngle: turned(to + .pi / 2), endAngle: turned(to - within.turn + .pi), clockwise: false)
                        path.addArc(center: center, radius: inner, startAngle: turned(to - within.turn), endAngle: turned(from + within.turn), clockwise: true)
                        path.addArc(center: at(within.reach, from + within.turn), radius: round, startAngle: turned(from + within.turn + .pi), endAngle: turned(from + 1.5 * .pi), clockwise: false)
                    } else {
                        path.addLine(to: at(inset / sin(half), from + half))
                    }
                    path.addArc(center: at(out.reach, from + out.turn), radius: round, startAngle: turned(from + 1.5 * .pi), endAngle: turned(from + out.turn + 2 * .pi), clockwise: false)
                    path.closeSubpath()
                    return
                }
            }
            path.addArc(center: center, radius: outer, startAngle: turned(from + outerSide), endAngle: turned(to - outerSide), clockwise: false)
            let innerSide = side(inner)
            if inner > 0, innerSide < half {
                path.addArc(center: center, radius: inner, startAngle: turned(to - innerSide), endAngle: turned(from + innerSide), clockwise: true)
            } else {
                // the two sides meet before the middle
                path.addLine(to: at(inset / sin(min(half, .pi / 2)), from + half))
            }
            path.closeSubpath()
        }
    }
}
