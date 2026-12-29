// SPDX-License-Identifier: MIT OR Apache-2.0
// The marks, and what says how wide, how stacked and how curved they are.
import SwiftUI

/// Where a mark is along one direction.
enum Channel {
    case value(Plotted)
    case range(Plotted, Plotted)
    /// points from the plot's start; the middle without one
    case point(CGFloat?)
    /// points from the plot's start; the plot's edges without them
    case points(CGFloat?, CGFloat?)

    var plotted: [Plotted] {
        switch self {
        case .value(let value): [value]
        case .range(let start, let end): [start, end]
        case .point, .points: []
        }
    }
}

struct Mark: @unchecked Sendable {
    enum Kind { case bar, area, line, point, rectangle, rule, sector }

    /// A function drawn over the plot's own domain.
    enum Function {
        case line((Double) -> Double)
        case parametric((Double) -> (x: Double, y: Double), ClosedRange<Double>)
        case area((Double) -> (yStart: Double, yEnd: Double))
    }

    var kind: Kind
    var x: Channel
    var y: Channel
    var width = MarkDimension.automatic
    var height = MarkDimension.automatic
    var series: Plotted?
    var stacking = MarkStackingMethod.unstacked
    var angle: Plotted?
    var innerRadius = MarkDimension.automatic
    var outerRadius = MarkDimension.automatic
    var angularInset: CGFloat?
    var function: (Function, domain: ClosedRange<Double>?)?
    /// a plot's rules are half as thick as rule marks
    var isThin = false
    var style = MarkStyle()

    init(_ kind: Kind, isThin: Bool = false, x: Channel, y: Channel, width: MarkDimension = .automatic, height: MarkDimension = .automatic, series: Plotted? = nil, stacking: MarkStackingMethod = .unstacked) {
        self.kind = kind
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.series = series
        self.stacking = stacking
        self.isThin = isThin
    }

    init(_ kind: Kind, angle: Plotted, innerRadius: MarkDimension, outerRadius: MarkDimension, angularInset: CGFloat?) {
        self.init(kind, x: .points(nil, nil), y: .points(nil, nil))
        self.angle = angle
        self.innerRadius = innerRadius
        self.outerRadius = outerRadius
        self.angularInset = angularInset
    }

    @MainActor func render(_ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs {
        var copy = self
        copy.style = inputs.style
        inputs.collector.items.append(.mark(copy))
        return .init()
    }
}


/// The area between a line and its base.
@MainActor @preconcurrency public struct AreaMark {
    let mark: Mark

    nonisolated public init<X, Y>(x: PlottableValue<X>, y: PlottableValue<Y>, stacking: MarkStackingMethod = .standard) where X: Plottable, Y: Plottable {
        mark = Mark(.area, x: .value(x.plotted), y: .value(y.plotted), stacking: stacking)
    }

    nonisolated public init<X, Y>(xStart: PlottableValue<X>, xEnd: PlottableValue<X>, y: PlottableValue<Y>) where X: Plottable, Y: Plottable {
        mark = Mark(.area, x: .range(xStart.plotted, xEnd.plotted), y: .value(y.plotted))
    }

    nonisolated public init<X, Y>(x: PlottableValue<X>, yStart: PlottableValue<Y>, yEnd: PlottableValue<Y>) where X: Plottable, Y: Plottable {
        mark = Mark(.area, x: .value(x.plotted), y: .range(yStart.plotted, yEnd.plotted))
    }

    nonisolated public init<X, Y, S>(x: PlottableValue<X>, y: PlottableValue<Y>, series: PlottableValue<S>, stacking: MarkStackingMethod = .standard) where X: Plottable, Y: Plottable, S: Plottable {
        mark = Mark(.area, x: .value(x.plotted), y: .value(y.plotted), series: series.plotted, stacking: stacking)
    }

    nonisolated public init<X, Y, S>(xStart: PlottableValue<X>, xEnd: PlottableValue<X>, y: PlottableValue<Y>, series: PlottableValue<S>) where X: Plottable, Y: Plottable, S: Plottable {
        mark = Mark(.area, x: .range(xStart.plotted, xEnd.plotted), y: .value(y.plotted), series: series.plotted)
    }

    nonisolated public init<X, Y, S>(x: PlottableValue<X>, yStart: PlottableValue<Y>, yEnd: PlottableValue<Y>, series: PlottableValue<S>) where X: Plottable, Y: Plottable, S: Plottable {
        mark = Mark(.area, x: .value(x.plotted), y: .range(yStart.plotted, yEnd.plotted), series: series.plotted)
    }
}

extension AreaMark: ChartContent {
    public typealias Body = Never
    public var body: Never { fatalError() }
    public static func _layoutChartContent(_ content: AreaMark, _ inputs: _ChartContentLayoutInputs) {}
    public static func _renderChartContent(_ content: AreaMark, _ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs { content.mark.render(inputs) }
}

extension AreaMark: Sendable {}

/// A bar.
@MainActor @preconcurrency public struct BarMark {
    let mark: Mark

    nonisolated public init<X, Y>(x: PlottableValue<X>, y: PlottableValue<Y>, width: MarkDimension = .automatic, height: MarkDimension = .automatic, stacking: MarkStackingMethod = .standard) where X: Plottable, Y: Plottable {
        mark = Mark(.bar, x: .value(x.plotted), y: .value(y.plotted), width: width, height: height, stacking: stacking)
    }

    nonisolated public init<X>(x: PlottableValue<X>, yStart: CGFloat? = nil, yEnd: CGFloat? = nil, width: MarkDimension = .automatic, stacking: MarkStackingMethod = .standard) where X: Plottable {
        mark = Mark(.bar, x: .value(x.plotted), y: .points(yStart, yEnd), width: width, stacking: stacking)
    }

    nonisolated public init<Y>(xStart: CGFloat? = nil, xEnd: CGFloat? = nil, y: PlottableValue<Y>, height: MarkDimension = .automatic, stacking: MarkStackingMethod = .standard) where Y: Plottable {
        mark = Mark(.bar, x: .points(xStart, xEnd), y: .value(y.plotted), height: height, stacking: stacking)
    }

    nonisolated public init<X, Y>(xStart: PlottableValue<X>, xEnd: PlottableValue<X>, y: PlottableValue<Y>, height: MarkDimension = .automatic) where X: Plottable, Y: Plottable {
        mark = Mark(.bar, x: .range(xStart.plotted, xEnd.plotted), y: .value(y.plotted), height: height)
    }

    nonisolated public init<X>(xStart: PlottableValue<X>, xEnd: PlottableValue<X>, yStart: CGFloat? = nil, yEnd: CGFloat? = nil) where X: Plottable {
        mark = Mark(.bar, x: .range(xStart.plotted, xEnd.plotted), y: .points(yStart, yEnd))
    }

    nonisolated public init<X, Y>(x: PlottableValue<X>, yStart: PlottableValue<Y>, yEnd: PlottableValue<Y>, width: MarkDimension = .automatic) where X: Plottable, Y: Plottable {
        mark = Mark(.bar, x: .value(x.plotted), y: .range(yStart.plotted, yEnd.plotted), width: width)
    }

    nonisolated public init<Y>(xStart: CGFloat? = nil, xEnd: CGFloat? = nil, yStart: PlottableValue<Y>, yEnd: PlottableValue<Y>) where Y: Plottable {
        mark = Mark(.bar, x: .points(xStart, xEnd), y: .range(yStart.plotted, yEnd.plotted))
    }
}

extension BarMark: ChartContent {
    public typealias Body = Never
    public var body: Never { fatalError() }
    public static func _layoutChartContent(_ content: BarMark, _ inputs: _ChartContentLayoutInputs) {}
    public static func _renderChartContent(_ content: BarMark, _ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs { content.mark.render(inputs) }
}

extension BarMark: Sendable {}

/// A point of a line.
@MainActor @preconcurrency public struct LineMark {
    let mark: Mark

    nonisolated public init<X, Y>(x: PlottableValue<X>, y: PlottableValue<Y>) where X: Plottable, Y: Plottable {
        mark = Mark(.line, x: .value(x.plotted), y: .value(y.plotted))
    }

    nonisolated public init<X, Y, S>(x: PlottableValue<X>, y: PlottableValue<Y>, series: PlottableValue<S>) where X: Plottable, Y: Plottable, S: Plottable {
        mark = Mark(.line, x: .value(x.plotted), y: .value(y.plotted), series: series.plotted)
    }
}

extension LineMark: ChartContent {
    public typealias Body = Never
    public var body: Never { fatalError() }
    public static func _layoutChartContent(_ content: LineMark, _ inputs: _ChartContentLayoutInputs) {}
    public static func _renderChartContent(_ content: LineMark, _ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs { content.mark.render(inputs) }
}

extension LineMark: Sendable {}

/// A symbol.
@MainActor @preconcurrency public struct PointMark {
    let mark: Mark

    nonisolated public init<X, Y>(x: PlottableValue<X>, y: PlottableValue<Y>) where X: Plottable, Y: Plottable {
        mark = Mark(.point, x: .value(x.plotted), y: .value(y.plotted))
    }

    nonisolated public init<X>(x: PlottableValue<X>, y: CGFloat? = nil) where X: Plottable {
        mark = Mark(.point, x: .value(x.plotted), y: .point(y))
    }

    nonisolated public init<Y>(x: CGFloat? = nil, y: PlottableValue<Y>) where Y: Plottable {
        mark = Mark(.point, x: .point(x), y: .value(y.plotted))
    }
}

extension PointMark: ChartContent {
    public typealias Body = Never
    public var body: Never { fatalError() }
    public static func _layoutChartContent(_ content: PointMark, _ inputs: _ChartContentLayoutInputs) {}
    public static func _renderChartContent(_ content: PointMark, _ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs { content.mark.render(inputs) }
}

extension PointMark: Sendable {}

/// A rectangle.
@MainActor @preconcurrency public struct RectangleMark {
    let mark: Mark

    nonisolated public init<X, Y>(x: PlottableValue<X>, y: PlottableValue<Y>, width: MarkDimension = .automatic, height: MarkDimension = .automatic) where X: Plottable, Y: Plottable {
        mark = Mark(.rectangle, x: .value(x.plotted), y: .value(y.plotted), width: width, height: height)
    }

    nonisolated public init<X>(x: PlottableValue<X>, yStart: CGFloat? = nil, yEnd: CGFloat? = nil, width: MarkDimension = .automatic) where X: Plottable {
        mark = Mark(.rectangle, x: .value(x.plotted), y: .points(yStart, yEnd), width: width)
    }

    nonisolated public init<Y>(xStart: CGFloat? = nil, xEnd: CGFloat? = nil, y: PlottableValue<Y>, height: MarkDimension = .automatic) where Y: Plottable {
        mark = Mark(.rectangle, x: .points(xStart, xEnd), y: .value(y.plotted), height: height)
    }

    nonisolated public init<X, Y>(xStart: PlottableValue<X>, xEnd: PlottableValue<X>, y: PlottableValue<Y>, height: MarkDimension = .automatic) where X: Plottable, Y: Plottable {
        mark = Mark(.rectangle, x: .range(xStart.plotted, xEnd.plotted), y: .value(y.plotted), height: height)
    }

    nonisolated public init<X>(xStart: PlottableValue<X>, xEnd: PlottableValue<X>, yStart: CGFloat? = nil, yEnd: CGFloat? = nil) where X: Plottable {
        mark = Mark(.rectangle, x: .range(xStart.plotted, xEnd.plotted), y: .points(yStart, yEnd))
    }

    nonisolated public init<X, Y>(x: PlottableValue<X>, yStart: PlottableValue<Y>, yEnd: PlottableValue<Y>, width: MarkDimension = .automatic) where X: Plottable, Y: Plottable {
        mark = Mark(.rectangle, x: .value(x.plotted), y: .range(yStart.plotted, yEnd.plotted), width: width)
    }

    nonisolated public init<Y>(xStart: CGFloat? = nil, xEnd: CGFloat? = nil, yStart: PlottableValue<Y>, yEnd: PlottableValue<Y>) where Y: Plottable {
        mark = Mark(.rectangle, x: .points(xStart, xEnd), y: .range(yStart.plotted, yEnd.plotted))
    }

    nonisolated public init<X, Y>(xStart: PlottableValue<X>, xEnd: PlottableValue<X>, yStart: PlottableValue<Y>, yEnd: PlottableValue<Y>) where X: Plottable, Y: Plottable {
        mark = Mark(.rectangle, x: .range(xStart.plotted, xEnd.plotted), y: .range(yStart.plotted, yEnd.plotted))
    }

    nonisolated public init(xStart: CGFloat? = nil, xEnd: CGFloat? = nil, yStart: CGFloat? = nil, yEnd: CGFloat? = nil) {
        mark = Mark(.rectangle, x: .points(xStart, xEnd), y: .points(yStart, yEnd))
    }
}

extension RectangleMark: ChartContent {
    public typealias Body = Never
    public var body: Never { fatalError() }
    public static func _layoutChartContent(_ content: RectangleMark, _ inputs: _ChartContentLayoutInputs) {}
    public static func _renderChartContent(_ content: RectangleMark, _ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs { content.mark.render(inputs) }
}

extension RectangleMark: Sendable {}

/// A line from edge to edge, or between two values.
@MainActor @preconcurrency public struct RuleMark {
    let mark: Mark

    nonisolated public init<Y>(xStart: CGFloat? = nil, xEnd: CGFloat? = nil, y: PlottableValue<Y>) where Y: Plottable {
        mark = Mark(.rule, x: .points(xStart, xEnd), y: .value(y.plotted))
    }

    nonisolated public init<X, Y>(xStart: PlottableValue<X>, xEnd: PlottableValue<X>, y: PlottableValue<Y>) where X: Plottable, Y: Plottable {
        mark = Mark(.rule, x: .range(xStart.plotted, xEnd.plotted), y: .value(y.plotted))
    }

    nonisolated public init<X>(xStart: PlottableValue<X>, xEnd: PlottableValue<X>, y: CGFloat? = nil) where X: Plottable {
        mark = Mark(.rule, x: .range(xStart.plotted, xEnd.plotted), y: .point(y))
    }

    nonisolated public init<X>(x: PlottableValue<X>, yStart: CGFloat? = nil, yEnd: CGFloat? = nil) where X: Plottable {
        mark = Mark(.rule, x: .value(x.plotted), y: .points(yStart, yEnd))
    }

    nonisolated public init<X, Y>(x: PlottableValue<X>, yStart: PlottableValue<Y>, yEnd: PlottableValue<Y>) where X: Plottable, Y: Plottable {
        mark = Mark(.rule, x: .value(x.plotted), y: .range(yStart.plotted, yEnd.plotted))
    }

    nonisolated public init<Y>(x: CGFloat? = nil, yStart: PlottableValue<Y>, yEnd: PlottableValue<Y>) where Y: Plottable {
        mark = Mark(.rule, x: .point(x), y: .range(yStart.plotted, yEnd.plotted))
    }
}

extension RuleMark: ChartContent {
    public typealias Body = Never
    public var body: Never { fatalError() }
    public static func _layoutChartContent(_ content: RuleMark, _ inputs: _ChartContentLayoutInputs) {}
    public static func _renderChartContent(_ content: RuleMark, _ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs { content.mark.render(inputs) }
}

extension RuleMark: Sendable {}

/// A sector of a pie or a ring.
@MainActor @preconcurrency public struct SectorMark {
    let mark: Mark

    nonisolated public init(angle: PlottableValue<some Plottable>, innerRadius: MarkDimension = .automatic, outerRadius: MarkDimension = .automatic, angularInset: CGFloat? = nil) {
        mark = Mark(.sector, angle: angle.plotted, innerRadius: innerRadius, outerRadius: outerRadius, angularInset: angularInset)
    }
}

extension SectorMark: ChartContent {
    public typealias Body = Never
    public var body: Never { fatalError() }
    public static func _layoutChartContent(_ content: SectorMark, _ inputs: _ChartContentLayoutInputs) {}
    public static func _renderChartContent(_ content: SectorMark, _ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs { content.mark.render(inputs) }
}

extension SectorMark: Sendable {}

// MARK: - Stacking, sizes and curves

@frozen public struct MarkStackingMethod: Equatable {
    @usableFromInline
    @frozen internal enum Storage: Hashable {
        case standard
        case normalized
        case center
        case unstacked
    }

    @usableFromInline internal let storage: MarkStackingMethod.Storage
    @inlinable internal init(_ storage: MarkStackingMethod.Storage) { self.storage = storage }

    @inlinable public static var standard: MarkStackingMethod { get { .init(.standard) } }
    @inlinable public static var normalized: MarkStackingMethod { get { .init(.normalized) } }
    @inlinable public static var center: MarkStackingMethod { get { .init(.center) } }
    @inlinable public static var unstacked: MarkStackingMethod { get { .init(.unstacked) } }

    public static func == (a: MarkStackingMethod, b: MarkStackingMethod) -> Bool { a.storage == b.storage }
}

extension MarkStackingMethod: CustomStringConvertible { public var description: String { "\(storage)" } }
extension MarkStackingMethod: Sendable, BitwiseCopyable {}
extension MarkStackingMethod.Storage: Sendable, BitwiseCopyable {}

@frozen public struct MarkDimension: ExpressibleByFloatLiteral, ExpressibleByIntegerLiteral {
    @usableFromInline
    @frozen internal enum Storage {
        case automatic
        case fixed(CGFloat)
        case ratio(CGFloat)
        case inset(CGFloat)
    }

    @usableFromInline internal let storage: MarkDimension.Storage
    @inlinable internal init(_ storage: MarkDimension.Storage) { self.storage = storage }

    @inlinable public static var automatic: MarkDimension { get { .init(.automatic) } }
    @inlinable public static func ratio(_ value: CGFloat) -> MarkDimension { .init(.ratio(value)) }
    @inlinable public static func inset(_ value: CGFloat) -> MarkDimension { .init(.inset(value)) }
    @inlinable public static func fixed(_ value: CGFloat) -> MarkDimension { .init(.fixed(value)) }
    @inlinable public init(floatLiteral value: Double) { self = .fixed(CGFloat(value)) }
    @inlinable public init(integerLiteral value: Int) { self = .fixed(CGFloat(value)) }

    /// How much of a length it takes, or nothing when it is left to the chart.
    func resolved(_ length: CGFloat) -> CGFloat? {
        switch storage {
        case .automatic: nil
        case .fixed(let value): value
        case .ratio(let ratio): length * ratio
        case .inset(let inset): max(length - 2 * inset, 0)
        }
    }
}

extension MarkDimension: CustomStringConvertible {
    public var description: String {
        switch storage {
        case .automatic: "automatic"
        case .fixed(let value): "fixed(\(value))"
        case .ratio(let value): "ratio(\(value))"
        case .inset(let value): "inset(\(value))"
        }
    }
}

extension MarkDimension: Sendable, BitwiseCopyable {}
extension MarkDimension.Storage: Sendable, BitwiseCopyable {}

/// A dimension that each element of a plot's data can say.
public struct MarkDimensions<DataElement>: ExpressibleByFloatLiteral, ExpressibleByIntegerLiteral {
    let value: (DataElement) -> MarkDimension

    public static var automatic: MarkDimensions<DataElement> { .init { _ in .automatic } }
    public static func ratio(_ value: CGFloat) -> MarkDimensions<DataElement> { .init { _ in .ratio(value) } }
    public static func inset(_ value: CGFloat) -> MarkDimensions<DataElement> { .init { _ in .inset(value) } }
    public static func fixed(_ value: CGFloat) -> MarkDimensions<DataElement> { .init { _ in .fixed(value) } }
    public static func ratio(_ keyPath: KeyPath<DataElement, CGFloat>) -> MarkDimensions<DataElement> { .init { .ratio($0[keyPath: keyPath]) } }
    public static func inset(_ keyPath: KeyPath<DataElement, CGFloat>) -> MarkDimensions<DataElement> { .init { .inset($0[keyPath: keyPath]) } }
    public static func fixed(_ keyPath: KeyPath<DataElement, CGFloat>) -> MarkDimensions<DataElement> { .init { .fixed($0[keyPath: keyPath]) } }

    init(value: @escaping (DataElement) -> MarkDimension) { self.value = value }
    @inlinable public init(floatLiteral value: Double) { self = .fixed(CGFloat(value)) }
    @inlinable public init(integerLiteral value: Int) { self = .fixed(CGFloat(value)) }
}

@frozen public struct InterpolationMethod {
    @usableFromInline
    @frozen internal enum Storage {
        case linear
        case cardinal(tension: CGFloat)
        case catmullRom(alpha: CGFloat)
        case step(transition: CGFloat)
        case monotone
    }

    @usableFromInline internal let storage: InterpolationMethod.Storage
    @inlinable internal init(_ storage: InterpolationMethod.Storage) { self.storage = storage }

    @inlinable public static var linear: InterpolationMethod { get { .init(.linear) } }
    @inlinable public static var cardinal: InterpolationMethod { get { .init(.cardinal(tension: 0)) } }
    @inlinable public static func cardinal(tension: CGFloat) -> InterpolationMethod { .init(.cardinal(tension: tension)) }
    @inlinable public static var catmullRom: InterpolationMethod { get { .init(.catmullRom(alpha: 0.5)) } }
    @inlinable public static func catmullRom(alpha: CGFloat) -> InterpolationMethod { .init(.catmullRom(alpha: alpha)) }
    @inlinable public static var monotone: InterpolationMethod { get { .init(.monotone) } }
    @inlinable public static var stepStart: InterpolationMethod { get { .init(.step(transition: 0)) } }
    @inlinable public static var stepCenter: InterpolationMethod { get { .init(.step(transition: 0.5)) } }
    @inlinable public static var stepEnd: InterpolationMethod { get { .init(.step(transition: 1)) } }
}

extension InterpolationMethod: CustomStringConvertible {
    public var description: String {
        switch storage {
        case .linear: "linear"
        case .cardinal(let tension): tension == 0 ? "cardinal" : "cardinal(tension: \(tension))"
        case .catmullRom(let alpha): alpha == 0.5 ? "catmullRom" : "catmullRom(alpha: \(alpha))"
        case .step(let transition): transition == 0 ? "stepStart" : transition == 0.5 ? "stepCenter" : transition == 1 ? "stepEnd" : "step(transition: \(transition))"
        case .monotone: "monotone"
        }
    }
}

extension InterpolationMethod: Sendable, BitwiseCopyable {}
extension InterpolationMethod.Storage: Sendable, BitwiseCopyable {}
