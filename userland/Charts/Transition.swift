// SPDX-License-Identifier: MIT OR Apache-2.0
// What is seen of a chart while its data changes with an animation. Marks and axis values are
// known by where they are in the content and by their data's identity: what stays goes from its old
// shape to the new one, on a straight line in points; what comes or goes fades.
import SwiftUI

// MARK: - Between two charts

/// What a chart is on its way from.
indirect enum ChartState {
    case model(ChartModel)
    /// an animation that another one took over from
    case between(ChartState, ChartModel, Double)

    /// The model whose scales are nearest.
    var model: ChartModel {
        switch self {
        case .model(let model): model
        case .between(let from, let to, let part): part < 0.5 ? from.model : to
        }
    }

    var symbolViews: [SymbolView] {
        switch self {
        case .model(let model): model.symbolViews
        case .between(let from, let to, _): from.symbolViews + to.symbolViews
        }
    }

    fileprivate var depth: Int { if case .between(let from, _, _) = self { from.depth + 1 } else { 0 } }
}

/// A chart, or how far it has come from another one.
struct ChartPhase {
    var from: ChartState?
    var part = 1.0
    static var still: ChartPhase { ChartPhase() }
}

/// What the chart has been. Each change of its content is a step, and the animation goes from one
/// step to the next.
@MainActor final class ChartHistory {
    private(set) var step = 0.0
    private var model: ChartModel?
    private var from: (state: ChartState, step: Double)?
    private var shown = 0.0

    func change(to new: ChartModel) {
        if let model {
            var state = ChartState.model(model)
            if let from, shown < step, from.state.depth < 3 { state = .between(from.state, model, part(from.step, shown)) }
            from = (state, shown < step ? shown : step)
            step += 1
        }
        model = new
    }

    func phase(at progress: Double) -> ChartPhase {
        shown = progress
        guard let from else { return .still }
        guard progress != step else { self.from = nil; return .still }
        return ChartPhase(from: from.state, part: part(from.step, progress))
    }

    private func part(_ from: Double, _ progress: Double) -> Double { step == from ? 1 : (progress - from) / (step - from) }
}

/// A view made again for each picture of an animation.
struct InSteps<Content: View>: View, Animatable {
    var progress: Double
    @ViewBuilder let content: (Double) -> Content

    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View { content(progress) }
}

// MARK: - Numbers

func mixed(_ a: CGFloat, _ b: CGFloat, _ part: Double) -> CGFloat { a + (b - a) * part }
private func mixed(_ a: CGPoint, _ b: CGPoint, _ part: Double) -> CGPoint { CGPoint(x: mixed(a.x, b.x, part), y: mixed(a.y, b.y, part)) }

private func mixed(_ a: CGRect, _ b: CGRect, _ part: Double) -> CGRect {
    CGRect(x: mixed(a.minX, b.minX, part), y: mixed(a.minY, b.minY, part), width: max(mixed(a.width, b.width, part), 0), height: max(mixed(a.height, b.height, part), 0))
}

func mixed(_ a: StrokeStyle, _ b: StrokeStyle, _ part: Double) -> StrokeStyle {
    var style = part < 1 ? a : b
    style.lineWidth = max(mixed(a.lineWidth, b.lineWidth, part), 0)
    style.dashPhase = mixed(a.dashPhase, b.dashPhase, part)
    if a.dash.count == b.dash.count { style.dash = zip(a.dash, b.dash).map { max(mixed($0, $1, part), 0) } }
    return style
}

/// Between colours; another style stays until the end.
func mixed(_ a: AnyShapeStyle, _ b: AnyShapeStyle, _ part: Double) -> AnyShapeStyle {
    guard part < 1 else { return b }
    guard let one = StyleColors.color(a), let two = StyleColors.color(b) else { return a }
    return AnyShapeStyle(one.mix(with: two, by: max(part, 0), in: .device))
}

enum StyleColors {
    /// The colour that a style is, if it is one. (The style keeps it to itself.)
    static func color(_ style: AnyShapeStyle) -> Color? { search(style, 0) }

    private static func search(_ value: Any, _ depth: Int) -> Color? {
        if let color = value as? Color { return color }
        guard depth < 4 else { return nil }
        // the box of a colour, which is all that a Color has
        if String(describing: type(of: value)).hasPrefix("ColorBox<"), MemoryLayout<Color>.size == MemoryLayout<AnyObject>.size { return unsafeBitCast(value as AnyObject, to: Color.self) }
        let mirror = Mirror(reflecting: value), children = Array(mirror.children) + Array(mirror.superclassMirror?.children ?? .init([]))
        // a colour with something else beside it is another style
        return children.count == 1 ? search(children[0].value, depth + 1) : nil
    }
}

extension Array {
    /// The old elements in their order with the new ones among them, each before the one that it
    /// comes before: the order changes when the animation is over.
    static func merging<ID: Hashable>(_ old: [Element], _ new: [Element], id: (Element) -> ID) -> [(old: Element?, new: Element?)] {
        func known(_ elements: [Element]) -> [[AnyHashable]: Element] {
            var counts: [ID: Int] = [:], result: [[AnyHashable]: Element] = [:]
            for element in elements { let id = id(element); result[[id, counts[id, default: 0]]] = element; counts[id, default: 0] += 1 }
            return result
        }
        func keys(_ elements: [Element]) -> [[AnyHashable]] {
            var counts: [ID: Int] = [:]
            return elements.map { let id = id($0); defer { counts[id, default: 0] += 1 }; return [id, counts[id, default: 0]] }
        }
        let before = known(old), after = known(new)
        var leaders: [[AnyHashable]: [[AnyHashable]]] = [:], waiting: [[AnyHashable]] = []
        for key in keys(new) { if before[key] == nil { waiting.append(key) } else { (leaders[key], waiting) = (waiting, []) } }
        var result: [(old: Element?, new: Element?)] = []
        for key in keys(old) {
            result += (leaders[key] ?? []).map { (nil, after[$0]) }
            result.append((before[key], after[key]))
        }
        return result + waiting.map { (nil, after[$0]) }
    }
}

// MARK: - Marks

extension PlotGeometry {
    /// The chart's marks as they are at a point of an animation.
    func items(_ phase: ChartPhase) -> [PlacedItem] {
        var first = 0
        let items = place(model.items, from: &first)
        guard let from = phase.from else { return items }
        return mixed(from, self, items, phase.part)
    }

    private func mixed(_ from: ChartState, _ to: PlotGeometry, _ items: [PlacedItem], _ part: Double) -> [PlacedItem] {
        let old = with(from.model.shown)
        return PlacedItem.mixed(self.items(from), items, part, .init(old: { old.places(on: to) }, new: { to.places(on: old) }))
    }

    /// The marks as they would be on another chart's scales.
    private func places(on other: PlotGeometry) -> [[AnyHashable]: PlacedMark] {
        let own = ChartModel(items: model.items, symbolViews: model.symbolViews, settings: model.settings)
        (own.x, own.y) = (other.model.x, other.model.y)
        own.x.elsewhere = model.x.names ?? []
        own.y.elsewhere = model.y.names ?? []
        var first = 0, result: [[AnyHashable]: PlacedMark] = [:]
        func add(_ items: [PlacedItem]) {
            for item in items {
                switch item.content {
                case .mark(let mark): result[mark.id] = mark
                case .layer(let items): add(items)
                }
            }
        }
        add(with(own).place(model.items, from: &first))
        return result
    }

    private func items(_ state: ChartState) -> [PlacedItem] {
        switch state {
        case .model(let model): with(model.shown).items(.still)
        case .between(let from, let model, let part):
            { to in mixed(from, to, to.items(.still), part) }(with(model.shown))
        }
    }

    func with(_ model: ChartModel) -> PlotGeometry { PlotGeometry(model, size, labelInset: y.bandInset, displayScale: displayScale) }
}

/// Where the marks of a chart are on the scales of the other one, if they are asked for.
final class Elsewhere {
    typealias Places = [[AnyHashable]: PlacedMark]
    private let makeOld: () -> Places, makeNew: () -> Places
    init(old: @escaping () -> Places, new: @escaping () -> Places) { (makeOld, makeNew) = (old, new) }
    lazy var old = makeOld()
    lazy var new = makeNew()
}

extension PlacedItem {
    var id: [AnyHashable] { if case .mark(let mark) = content { mark.id } else { style.id } }

    static func mixed(_ old: [PlacedItem], _ new: [PlacedItem], _ part: Double, _ elsewhere: Elsewhere) -> [PlacedItem] {
        [PlacedItem].merging(old, new, id: \.id).flatMap { old, new -> [PlacedItem] in
            switch (old, new) {
            case (let old?, let new?): mixed(old, new, part, elsewhere)
            case (let old?, nil): [old.faded(1 - part, from: { elsewhere.old })]
            case (nil, let new?): [new.faded(part, from: { elsewhere.new })]
            case (nil, nil): []
            }
        }
    }

    private static func mixed(_ old: PlacedItem, _ new: PlacedItem, _ part: Double, _ elsewhere: Elsewhere) -> [PlacedItem] {
        var item = PlacedItem(content: new.content, style: new.style, layerStyle: new.layerStyle)
        item.presence = Charts.mixed(CGFloat(old.presence), CGFloat(new.presence), part)
        item.style.opacity = min(max(Charts.mixed(old.style.opacity, new.style.opacity, part), 0), 1)
        item.style.blur = max(Charts.mixed(old.style.blur, new.style.blur, part), 0)
        switch (old.content, new.content) {
        case (.layer(let old), .layer(let new)): item.content = .layer(mixed(old, new, part, elsewhere))
        case (.mark(let one), .mark(let two)):
            guard let mark = one.mixed(with: two, part) else { return [old.faded(1 - part, evenly: true), new.faded(part)] }
            item.content = .mark(mark)
        default: return [old.faded(1 - part), new.faded(part)]
        }
        return [item]
    }

    /// The item as it comes: `part` is how much of it is there.
    func faded(_ whole: Double, evenly: Bool = false, from places: () -> Elsewhere.Places = { [:] }) -> PlacedItem {
        let part = min(max(whole, 0), 1)
        var item = self
        switch content {
        case .layer(let items): item.content = .layer(items.map { $0.faded(whole, from: places) })
        case .mark(var mark):
            var power = evenly ? 1.0 : mark.shape.fading
            if mark.annotations.contains(where: { !$0.isEmpty }) { power += 1 }
            item.presence *= pow(part, power)
            mark.annotationPresence *= part
            if mark.shape.isMovedByScales, let start = places()[mark.id] {
                mark.shape = start.shape.mixed(with: mark.shape, whole) ?? mark.shape
                if start.frames.count == mark.frames.count { mark.frames = zip(start.frames, mark.frames).map { Charts.mixed($0, $1, whole) } }
            }
            if !evenly { mark.shape = mark.shape.grown(part) }
            item.content = .mark(mark)
        }
        return item
    }
}

extension PlacedMark {
    /// On the way to another shape, or nil if there is none between them.
    func mixed(with new: PlacedMark, _ part: Double) -> PlacedMark? {
        guard let shape = shape.mixed(with: new.shape, part) else { return nil }
        var mark = new
        mark.shape = shape
        mark.foreground = Charts.mixed(foreground, new.foreground, part)
        mark.annotationPresence = Charts.mixed(annotationPresence, new.annotationPresence, part)
        if frames.count == new.frames.count {
            mark.frames = zip(frames, new.frames).map { Charts.mixed($0, $1, part) }
        } else if case .curve(let old) = self.shape, case .curve(let now) = new.shape {
            let places = Dictionary(zip(old.ids, frames), uniquingKeysWith: { a, _ in a })
            mark.frames = zip(now.ids, new.frames).map { id, frame in places[id].map { Charts.mixed($0, frame, part) } ?? frame }
        }
        return mark
    }
}

extension PlacedMark.Shape {
    /// How fast it is seen: the power of its opacity.
    var fading: Double {
        switch self {
        case .box(let box): box.isBar ? 2 : 1
        case .curve(let curve): curve.base.isEmpty ? 1 : 2
        case .rule, .symbol, .sector, .function: 1
        }
    }

    /// Whether one that comes or goes is on its way with the scales; the others stay in place.
    var isMovedByScales: Bool {
        switch self {
        case .box(let box): box.isBar
        case .curve: true
        case .rule, .symbol, .sector, .function: false
        }
    }

    /// Lines are thinner and symbols smaller as they come.
    func grown(_ part: Double) -> Self {
        switch self {
        case .rule(let from, let to, var stroke):
            stroke.lineWidth *= part
            return .rule(from, to, stroke)
        case .symbol(let symbol): return .symbol(symbol.scaled(part))
        case .curve(var curve):
            curve.stroke?.lineWidth *= part
            curve.symbols = curve.symbols.map { $0?.scaled(part) }
            return .curve(curve)
        case .box, .sector, .function: return self
        }
    }

    func mixed(with new: Self, _ part: Double) -> Self? {
        switch (self, new) {
        case (.box(let a), .box(let b)):
            guard a.isRound == b.isRound else { return nil }
            var box = b
            box.rect = Charts.mixed(a.rect, b.rect, part)
            box.radii = RectangleCornerRadii(topLeading: Charts.mixed(a.radii.topLeading, b.radii.topLeading, part), bottomLeading: Charts.mixed(a.radii.bottomLeading, b.radii.bottomLeading, part),
                                             bottomTrailing: Charts.mixed(a.radii.bottomTrailing, b.radii.bottomTrailing, part), topTrailing: Charts.mixed(a.radii.topTrailing, b.radii.topTrailing, part))
            return .box(box)
        case (.rule(let a, let b, let old), .rule(let c, let d, let new)):
            return .rule(Charts.mixed(a, c, part), Charts.mixed(b, d, part), Charts.mixed(old, new, part))
        case (.symbol(let a), .symbol(let b)): return .symbol(a.mixed(with: b, part))
        case (.sector(let a), .sector(let b)):
            var sector = b
            sector.center = Charts.mixed(a.center, b.center, part)
            sector.inner = max(Charts.mixed(a.inner, b.inner, part), 0)
            sector.outer = max(Charts.mixed(a.outer, b.outer, part), 0)
            sector.from = Charts.mixed(a.from, b.from, part)
            sector.to = Charts.mixed(a.to, b.to, part)
            sector.inset = max(Charts.mixed(a.inset, b.inset, part), 0)
            sector.corner = max(Charts.mixed(a.corner, b.corner, part), 0)
            return .sector(sector)
        case (.curve(let a), .curve(let b)): return .curve(a.mixed(with: b, part))
        case (.function, .function): return new
        default: return nil
        }
    }
}

extension PlacedSymbol {
    /// The new shape at once, on its way in place and area.
    func mixed(with new: PlacedSymbol, _ part: Double) -> PlacedSymbol {
        func side(_ a: CGFloat, _ b: CGFloat) -> CGFloat { max(Charts.mixed(a * a, b * b, part), 0).squareRoot() }
        let size = CGSize(width: side(rect.width, new.rect.width), height: side(rect.height, new.rect.height))
        let middle = Charts.mixed(CGPoint(x: rect.midX, y: rect.midY), CGPoint(x: new.rect.midX, y: new.rect.midY), part)
        return new.moved(to: CGRect(x: middle.x - size.width / 2, y: middle.y - size.height / 2, width: size.width, height: size.height))
    }

    /// With a part of its area.
    func scaled(_ part: Double) -> PlacedSymbol {
        let side = max(part, 0).squareRoot()
        return moved(to: rect.insetBy(dx: rect.width * (1 - side) / 2, dy: rect.height * (1 - side) / 2))
    }

    private func moved(to place: CGRect) -> PlacedSymbol {
        var symbol = self
        symbol.rect = place
        if case .path(let path) = symbol.picture, rect.width > 0, rect.height > 0 {
            let across = place.width / rect.width, down = place.height / rect.height
            symbol.picture = .path(path.applying(CGAffineTransform(a: across, b: 0, c: 0, d: down, tx: place.minX - rect.minX * across, ty: place.minY - rect.minY * down)))
        }
        return symbol
    }
}

extension PlacedCurve {
    /// Through the points of both: new ones are there at once, and old ones until the end.
    func mixed(with new: PlacedCurve, _ part: Double) -> PlacedCurve {
        guard part < 1 else { return new }
        var curve = self
        (curve.ids, curve.top, curve.base, curve.symbols) = ([], [], [], [])
        for (old, now) in [Int].merging(Array(ids.indices), Array(new.ids.indices).map { ~$0 }, id: { $0 < 0 ? new.ids[~$0] : ids[$0] }) {
            let index = now.map { ~$0 }
            func between(_ a: [CGPoint], _ b: [CGPoint]) -> CGPoint? {
                switch (old.flatMap { a.indices.contains($0) ? a[$0] : nil }, index.flatMap { b.indices.contains($0) ? b[$0] : nil }) {
                case (let a?, let b?): Charts.mixed(a, b, part)
                case (let a, let b): a ?? b
                }
            }
            curve.ids.append(old.map { ids[$0] } ?? new.ids[index!])
            if let point = between(top, new.top) { curve.top.append(point) }
            if let point = between(base, new.base) { curve.base.append(point) }
            let symbol: PlacedSymbol? = switch (old.flatMap { symbols[$0] }, index.flatMap { new.symbols[$0] }) {
            case (let a?, let b?): a.mixed(with: b, part)
            case (let a?, nil): a.scaled(1 - part)
            case (nil, let b?): b.scaled(part)
            case (nil, nil): nil
            }
            curve.symbols.append(symbol)
        }
        if let one = stroke, let two = new.stroke { curve.stroke = Charts.mixed(one, two, part) }
        return curve
    }
}

// MARK: - Axis lines

/// A grid line or a tick.
struct PlacedLine {
    var id: [AnyHashable]
    var from: CGPoint, to: CGPoint
    var stroke: StrokeStyle
    var foreground: AnyShapeStyle
    var opacity = 1.0
    /// how far the line's value is from here on the other chart's scale
    var shift = CGSize.zero

    /// Values that come or go don't fly across the whole chart.
    static func shift(_ from: CGFloat?, _ to: CGFloat?) -> CGFloat { if let from, let to { min(max(to - from, -100), 100) } else { 0 } }

    private func moved(_ part: Double) -> PlacedLine {
        var line = self
        line.from = CGPoint(x: from.x + shift.width * part, y: from.y + shift.height * part)
        line.to = CGPoint(x: to.x + shift.width * part, y: to.y + shift.height * part)
        return line
    }

    private func faded(_ part: Double) -> PlacedLine {
        let part = min(max(part, 0), 1)
        var line = moved(1 - part)
        line.opacity *= part * part
        line.stroke.lineWidth *= part
        return line
    }

    static func mixed(_ old: [PlacedLine], _ new: [PlacedLine], _ part: Double) -> [PlacedLine] {
        [PlacedLine].merging(old, new, id: \.id).compactMap { old, new in
            guard let old else { return new?.faded(part) }
            guard let new else { return old.faded(1 - part) }
            var line = new
            line.from = Charts.mixed(old.from, new.from, part)
            line.to = Charts.mixed(old.to, new.to, part)
            line.stroke = Charts.mixed(old.stroke, new.stroke, part)
            line.foreground = Charts.mixed(old.foreground, new.foreground, part)
            return line
        }
    }

    func draw(_ context: GraphicsContext) {
        var context = context
        context.opacity *= opacity
        context.stroke(Path { $0.move(to: from); $0.addLine(to: to) }, with: .style(foreground), style: stroke)
    }
}
