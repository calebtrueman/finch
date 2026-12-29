// SPDX-License-Identifier: MIT OR Apache-2.0
// Plots of whole collections: a mark for each element, its values read by key paths, and plots
// of functions.
import SwiftUI

/// The marks of a collection's elements.
struct ElementMarks<Element>: @unchecked Sendable {
    let data: any RandomAccessCollection<Element>
    let mark: (Element) -> Mark

    @MainActor func render(_ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs {
        var index = 0
        func id(_ element: some Identifiable) -> AnyHashable { AnyHashable(element.id) }
        for element in data {
            var mark = mark(element)
            let inputs = inputs.part((element as? any Identifiable).map { id($0) } ?? AnyHashable(index))
            index += 1
            mark.style = inputs.style.elementChanges.isEmpty ? inputs.style : inputs.style.applied(to: element)
            inputs.collector.items.append(.mark(mark))
        }
        return .init()
    }
}

private struct ElementContent<Element>: ChartContent {
    typealias Body = Never
    let marks: ElementMarks<Element>
    var body: Never { fatalError() }

    static func _renderChartContent(_ content: ElementContent<Element>, _ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs {
        content.marks.render(inputs)
    }
}

// MARK: - Area plots

public struct AreaPlot<Content> { let content: Content }

extension AreaPlot: ChartContent where Content: ChartContent { @MainActor @preconcurrency public var body: some ChartContent { content } }
extension AreaPlot: VectorizedChartContent where Content: VectorizedChartContent { public typealias DataElement = Content.DataElement }

@MainActor @preconcurrency public struct VectorizedAreaPlotContent<Data>: VectorizedChartContent where Data: RandomAccessCollection {
    public typealias DataElement = Data.Element
    let marks: ElementMarks<Data.Element>
    nonisolated init(_ data: Data, _ mark: @escaping (Data.Element) -> Mark) { marks = ElementMarks(data: data, mark: mark) }
    public var body: some ChartContent { ElementContent(marks: marks) }
}

extension VectorizedAreaPlotContent: Sendable {}

extension AreaPlot {
    nonisolated public init<Data>(_ data: Data, x: PlottableProjection<AreaPlot<Content>.DataElement, some Plottable>, y: PlottableProjection<AreaPlot<Content>.DataElement, some Plottable>, stacking: MarkStackingMethod = .standard) where Content == VectorizedAreaPlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.area, x: .value(x.plotted(element)), y: .value(y.plotted(element)), stacking: stacking) }
    }

    nonisolated public init<Data, X>(_ data: Data, xStart: PlottableProjection<AreaPlot<Content>.DataElement, X>, xEnd: PlottableProjection<AreaPlot<Content>.DataElement, X>, y: PlottableProjection<AreaPlot<Content>.DataElement, some Plottable>) where Content == VectorizedAreaPlotContent<Data>, Data: RandomAccessCollection, X: Plottable {
        content = .init(data) { element in Mark(.area, x: .range(xStart.plotted(element), xEnd.plotted(element)), y: .value(y.plotted(element))) }
    }

    nonisolated public init<Data, Y>(_ data: Data, x: PlottableProjection<AreaPlot<Content>.DataElement, some Plottable>, yStart: PlottableProjection<AreaPlot<Content>.DataElement, Y>, yEnd: PlottableProjection<AreaPlot<Content>.DataElement, Y>) where Content == VectorizedAreaPlotContent<Data>, Data: RandomAccessCollection, Y: Plottable {
        content = .init(data) { element in Mark(.area, x: .value(x.plotted(element)), y: .range(yStart.plotted(element), yEnd.plotted(element))) }
    }

    nonisolated public init<Data>(_ data: Data, x: PlottableProjection<AreaPlot<Content>.DataElement, some Plottable>, y: PlottableProjection<AreaPlot<Content>.DataElement, some Plottable>, series: PlottableProjection<AreaPlot<Content>.DataElement, some Plottable>, stacking: MarkStackingMethod = .standard) where Content == VectorizedAreaPlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.area, x: .value(x.plotted(element)), y: .value(y.plotted(element)), series: series.plotted(element), stacking: stacking) }
    }

    nonisolated public init<Data, X>(_ data: Data, xStart: PlottableProjection<AreaPlot<Content>.DataElement, X>, xEnd: PlottableProjection<AreaPlot<Content>.DataElement, X>, y: PlottableProjection<AreaPlot<Content>.DataElement, some Plottable>, series: PlottableProjection<AreaPlot<Content>.DataElement, some Plottable>) where Content == VectorizedAreaPlotContent<Data>, Data: RandomAccessCollection, X: Plottable {
        content = .init(data) { element in Mark(.area, x: .range(xStart.plotted(element), xEnd.plotted(element)), y: .value(y.plotted(element)), series: series.plotted(element)) }
    }

    nonisolated public init<Data, Y>(_ data: Data, x: PlottableProjection<AreaPlot<Content>.DataElement, some Plottable>, yStart: PlottableProjection<AreaPlot<Content>.DataElement, Y>, yEnd: PlottableProjection<AreaPlot<Content>.DataElement, Y>, series: PlottableProjection<AreaPlot<Content>.DataElement, some Plottable>) where Content == VectorizedAreaPlotContent<Data>, Data: RandomAccessCollection, Y: Plottable {
        content = .init(data) { element in Mark(.area, x: .value(x.plotted(element)), y: .range(yStart.plotted(element), yEnd.plotted(element)), series: series.plotted(element)) }
    }
}

// MARK: - Bar plots

public struct BarPlot<Content> { let content: Content }

extension BarPlot: ChartContent where Content: ChartContent { @MainActor @preconcurrency public var body: some ChartContent { content } }
extension BarPlot: VectorizedChartContent where Content: VectorizedChartContent { public typealias DataElement = Content.DataElement }

@MainActor @preconcurrency public struct VectorizedBarPlotContent<Data>: VectorizedChartContent where Data: RandomAccessCollection {
    public typealias DataElement = Data.Element
    let marks: ElementMarks<Data.Element>
    nonisolated init(_ data: Data, _ mark: @escaping (Data.Element) -> Mark) { marks = ElementMarks(data: data, mark: mark) }
    public var body: some ChartContent { ElementContent(marks: marks) }
}

extension VectorizedBarPlotContent: Sendable {}

extension BarPlot {
    nonisolated public init<Data>(_ data: Data, x: PlottableProjection<BarPlot<Content>.DataElement, some Plottable>, y: PlottableProjection<BarPlot<Content>.DataElement, some Plottable>, width: MarkDimensions<BarPlot<Content>.DataElement> = .automatic, height: MarkDimensions<BarPlot<Content>.DataElement> = .automatic, stacking: MarkStackingMethod = .standard) where Content == VectorizedBarPlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.bar, x: .value(x.plotted(element)), y: .value(y.plotted(element)), width: width.value(element), height: height.value(element), stacking: stacking) }
    }

    nonisolated public init<Data, X>(_ data: Data, xStart: PlottableProjection<BarPlot<Content>.DataElement, X>, xEnd: PlottableProjection<BarPlot<Content>.DataElement, X>, y: PlottableProjection<BarPlot<Content>.DataElement, some Plottable>, height: MarkDimensions<BarPlot<Content>.DataElement> = .automatic) where Content == VectorizedBarPlotContent<Data>, Data: RandomAccessCollection, X: Plottable {
        content = .init(data) { element in Mark(.bar, x: .range(xStart.plotted(element), xEnd.plotted(element)), y: .value(y.plotted(element)), height: height.value(element)) }
    }

    nonisolated public init<Data, Y>(_ data: Data, x: PlottableProjection<BarPlot<Content>.DataElement, some Plottable>, yStart: PlottableProjection<BarPlot<Content>.DataElement, Y>, yEnd: PlottableProjection<BarPlot<Content>.DataElement, Y>, width: MarkDimensions<BarPlot<Content>.DataElement> = .automatic) where Content == VectorizedBarPlotContent<Data>, Data: RandomAccessCollection, Y: Plottable {
        content = .init(data) { element in Mark(.bar, x: .value(x.plotted(element)), y: .range(yStart.plotted(element), yEnd.plotted(element)), width: width.value(element)) }
    }

    nonisolated public init<Data>(_ data: Data, x: PlottableProjection<BarPlot<Content>.DataElement, some Plottable>, yStart: CGFloat? = nil, yEnd: CGFloat? = nil, width: MarkDimensions<BarPlot<Content>.DataElement> = .automatic, stacking: MarkStackingMethod = .standard) where Content == VectorizedBarPlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.bar, x: .value(x.plotted(element)), y: .points(yStart, yEnd), width: width.value(element), stacking: stacking) }
    }

    nonisolated public init<Data>(_ data: Data, xStart: CGFloat? = nil, xEnd: CGFloat? = nil, y: PlottableProjection<BarPlot<Content>.DataElement, some Plottable>, height: MarkDimensions<BarPlot<Content>.DataElement> = .automatic, stacking: MarkStackingMethod = .standard) where Content == VectorizedBarPlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.bar, x: .points(xStart, xEnd), y: .value(y.plotted(element)), height: height.value(element), stacking: stacking) }
    }

    nonisolated public init<Data, X>(_ data: Data, xStart: PlottableProjection<BarPlot<Content>.DataElement, X>, xEnd: PlottableProjection<BarPlot<Content>.DataElement, X>, yStart: CGFloat? = nil, yEnd: CGFloat? = nil) where Content == VectorizedBarPlotContent<Data>, Data: RandomAccessCollection, X: Plottable {
        content = .init(data) { element in Mark(.bar, x: .range(xStart.plotted(element), xEnd.plotted(element)), y: .points(yStart, yEnd)) }
    }

    nonisolated public init<Data, Y>(_ data: Data, xStart: CGFloat? = nil, xEnd: CGFloat? = nil, yStart: PlottableProjection<BarPlot<Content>.DataElement, Y>, yEnd: PlottableProjection<BarPlot<Content>.DataElement, Y>) where Content == VectorizedBarPlotContent<Data>, Data: RandomAccessCollection, Y: Plottable {
        content = .init(data) { element in Mark(.bar, x: .points(xStart, xEnd), y: .range(yStart.plotted(element), yEnd.plotted(element))) }
    }

    nonisolated public init<Data>(_ data: Data, x: PlottableProjection<BarPlot<Content>.DataElement, some Plottable>, yStart: KeyPath<BarPlot<Content>.DataElement, CGFloat>, yEnd: KeyPath<BarPlot<Content>.DataElement, CGFloat>, width: MarkDimensions<BarPlot<Content>.DataElement> = .automatic, stacking: MarkStackingMethod = .standard) where Content == VectorizedBarPlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.bar, x: .value(x.plotted(element)), y: .points(element[keyPath: yStart], element[keyPath: yEnd]), width: width.value(element), stacking: stacking) }
    }

    nonisolated public init<Data>(_ data: Data, xStart: KeyPath<BarPlot<Content>.DataElement, CGFloat>, xEnd: KeyPath<BarPlot<Content>.DataElement, CGFloat>, y: PlottableProjection<BarPlot<Content>.DataElement, some Plottable>, height: MarkDimensions<BarPlot<Content>.DataElement> = .automatic, stacking: MarkStackingMethod = .standard) where Content == VectorizedBarPlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.bar, x: .points(element[keyPath: xStart], element[keyPath: xEnd]), y: .value(y.plotted(element)), height: height.value(element), stacking: stacking) }
    }

    nonisolated public init<Data, X>(_ data: Data, xStart: PlottableProjection<BarPlot<Content>.DataElement, X>, xEnd: PlottableProjection<BarPlot<Content>.DataElement, X>, yStart: KeyPath<BarPlot<Content>.DataElement, CGFloat>, yEnd: KeyPath<BarPlot<Content>.DataElement, CGFloat>) where Content == VectorizedBarPlotContent<Data>, Data: RandomAccessCollection, X: Plottable {
        content = .init(data) { element in Mark(.bar, x: .range(xStart.plotted(element), xEnd.plotted(element)), y: .points(element[keyPath: yStart], element[keyPath: yEnd])) }
    }

    nonisolated public init<Data, Y>(_ data: Data, xStart: KeyPath<BarPlot<Content>.DataElement, CGFloat>, xEnd: KeyPath<BarPlot<Content>.DataElement, CGFloat>, yStart: PlottableProjection<BarPlot<Content>.DataElement, Y>, yEnd: PlottableProjection<BarPlot<Content>.DataElement, Y>) where Content == VectorizedBarPlotContent<Data>, Data: RandomAccessCollection, Y: Plottable {
        content = .init(data) { element in Mark(.bar, x: .points(element[keyPath: xStart], element[keyPath: xEnd]), y: .range(yStart.plotted(element), yEnd.plotted(element))) }
    }
}

// MARK: - Line plots

public struct LinePlot<Content> { let content: Content }

extension LinePlot: ChartContent where Content: ChartContent { @MainActor @preconcurrency public var body: some ChartContent { content } }
extension LinePlot: VectorizedChartContent where Content: VectorizedChartContent { public typealias DataElement = Content.DataElement }

@MainActor @preconcurrency public struct VectorizedLinePlotContent<Data>: VectorizedChartContent where Data: RandomAccessCollection {
    public typealias DataElement = Data.Element
    let marks: ElementMarks<Data.Element>
    nonisolated init(_ data: Data, _ mark: @escaping (Data.Element) -> Mark) { marks = ElementMarks(data: data, mark: mark) }
    public var body: some ChartContent { ElementContent(marks: marks) }
}

extension VectorizedLinePlotContent: Sendable {}

extension LinePlot {
    nonisolated public init<Data>(_ data: Data, x: PlottableProjection<LinePlot<Content>.DataElement, some Plottable>, y: PlottableProjection<LinePlot<Content>.DataElement, some Plottable>) where Content == VectorizedLinePlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.line, x: .value(x.plotted(element)), y: .value(y.plotted(element))) }
    }

    nonisolated public init<Data>(_ data: Data, x: PlottableProjection<LinePlot<Content>.DataElement, some Plottable>, y: PlottableProjection<LinePlot<Content>.DataElement, some Plottable>, series: PlottableProjection<LinePlot<Content>.DataElement, some Plottable>) where Content == VectorizedLinePlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.line, x: .value(x.plotted(element)), y: .value(y.plotted(element)), series: series.plotted(element)) }
    }
}

// MARK: - Point plots

public struct PointPlot<Content> { let content: Content }

extension PointPlot: ChartContent where Content: ChartContent { @MainActor @preconcurrency public var body: some ChartContent { content } }
extension PointPlot: VectorizedChartContent where Content: VectorizedChartContent { public typealias DataElement = Content.DataElement }

@MainActor @preconcurrency public struct VectorizedPointPlotContent<Data>: VectorizedChartContent where Data: RandomAccessCollection {
    public typealias DataElement = Data.Element
    let marks: ElementMarks<Data.Element>
    nonisolated init(_ data: Data, _ mark: @escaping (Data.Element) -> Mark) { marks = ElementMarks(data: data, mark: mark) }

    public typealias Body = Never
    public var body: Never { fatalError() }
    public static func _layoutChartContent(_ content: VectorizedPointPlotContent<Data>, _ inputs: _ChartContentLayoutInputs) {}
    public static func _renderChartContent(_ content: VectorizedPointPlotContent<Data>, _ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs { content.marks.render(inputs) }
}

extension VectorizedPointPlotContent: Sendable {}

extension PointPlot {
    nonisolated public init<Data>(_ data: Data, x: PlottableProjection<PointPlot<Content>.DataElement, some Plottable>, y: PlottableProjection<PointPlot<Content>.DataElement, some Plottable>) where Content == VectorizedPointPlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.point, x: .value(x.plotted(element)), y: .value(y.plotted(element))) }
    }

    nonisolated public init<Data>(_ data: Data, x: PlottableProjection<PointPlot<Content>.DataElement, some Plottable>, y: CGFloat? = nil) where Content == VectorizedPointPlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.point, x: .value(x.plotted(element)), y: .point(y)) }
    }

    nonisolated public init<Data>(_ data: Data, x: PlottableProjection<PointPlot<Content>.DataElement, some Plottable>, y: KeyPath<PointPlot<Content>.DataElement, CGFloat>) where Content == VectorizedPointPlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.point, x: .value(x.plotted(element)), y: .point(element[keyPath: y])) }
    }

    nonisolated public init<Data>(_ data: Data, x: CGFloat? = nil, y: PlottableProjection<PointPlot<Content>.DataElement, some Plottable>) where Content == VectorizedPointPlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.point, x: .point(x), y: .value(y.plotted(element))) }
    }

    nonisolated public init<Data>(_ data: Data, x: KeyPath<Data.Element, CGFloat>, y: PlottableProjection<PointPlot<Content>.DataElement, some Plottable>) where Content == VectorizedPointPlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.point, x: .point(element[keyPath: x]), y: .value(y.plotted(element))) }
    }
}

// MARK: - Rectangle plots

public struct RectanglePlot<Content> { let content: Content }

extension RectanglePlot: ChartContent where Content: ChartContent { @MainActor @preconcurrency public var body: some ChartContent { content } }
extension RectanglePlot: VectorizedChartContent where Content: VectorizedChartContent { public typealias DataElement = Content.DataElement }

@MainActor @preconcurrency public struct VectorizedRectanglePlotContent<Data>: VectorizedChartContent where Data: RandomAccessCollection {
    public typealias DataElement = Data.Element
    let marks: ElementMarks<Data.Element>
    nonisolated init(_ data: Data, _ mark: @escaping (Data.Element) -> Mark) { marks = ElementMarks(data: data, mark: mark) }

    public typealias Body = Never
    public var body: Never { fatalError() }
    public static func _layoutChartContent(_ content: VectorizedRectanglePlotContent<Data>, _ inputs: _ChartContentLayoutInputs) {}
    public static func _renderChartContent(_ content: VectorizedRectanglePlotContent<Data>, _ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs { content.marks.render(inputs) }
}

extension VectorizedRectanglePlotContent: Sendable {}

extension RectanglePlot {
    nonisolated public init<Data>(_ data: Data, x: PlottableProjection<RectanglePlot<Content>.DataElement, some Plottable>, y: PlottableProjection<RectanglePlot<Content>.DataElement, some Plottable>, width: MarkDimensions<RectanglePlot<Content>.DataElement> = .automatic, height: MarkDimensions<RectanglePlot<Content>.DataElement> = .automatic) where Content == VectorizedRectanglePlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.rectangle, x: .value(x.plotted(element)), y: .value(y.plotted(element)), width: width.value(element), height: height.value(element)) }
    }

    nonisolated public init<Data, X>(_ data: Data, xStart: PlottableProjection<RectanglePlot<Content>.DataElement, X>, xEnd: PlottableProjection<RectanglePlot<Content>.DataElement, X>, y: PlottableProjection<RectanglePlot<Content>.DataElement, some Plottable>, height: MarkDimensions<RectanglePlot<Content>.DataElement> = .automatic) where Content == VectorizedRectanglePlotContent<Data>, Data: RandomAccessCollection, X: Plottable {
        content = .init(data) { element in Mark(.rectangle, x: .range(xStart.plotted(element), xEnd.plotted(element)), y: .value(y.plotted(element)), height: height.value(element)) }
    }

    nonisolated public init<Data, Y>(_ data: Data, x: PlottableProjection<RectanglePlot<Content>.DataElement, some Plottable>, yStart: PlottableProjection<RectanglePlot<Content>.DataElement, Y>, yEnd: PlottableProjection<RectanglePlot<Content>.DataElement, Y>, width: MarkDimensions<RectanglePlot<Content>.DataElement> = .automatic) where Content == VectorizedRectanglePlotContent<Data>, Data: RandomAccessCollection, Y: Plottable {
        content = .init(data) { element in Mark(.rectangle, x: .value(x.plotted(element)), y: .range(yStart.plotted(element), yEnd.plotted(element)), width: width.value(element)) }
    }

    nonisolated public init<Data, X, Y>(_ data: Data, xStart: PlottableProjection<RectanglePlot<Content>.DataElement, X>, xEnd: PlottableProjection<RectanglePlot<Content>.DataElement, X>, yStart: PlottableProjection<RectanglePlot<Content>.DataElement, Y>, yEnd: PlottableProjection<RectanglePlot<Content>.DataElement, Y>) where Content == VectorizedRectanglePlotContent<Data>, Data: RandomAccessCollection, X: Plottable, Y: Plottable {
        content = .init(data) { element in Mark(.rectangle, x: .range(xStart.plotted(element), xEnd.plotted(element)), y: .range(yStart.plotted(element), yEnd.plotted(element))) }
    }

    nonisolated public init<Data>(_ data: Data, x: PlottableProjection<RectanglePlot<Content>.DataElement, some Plottable>, yStart: CGFloat? = nil, yEnd: CGFloat? = nil, width: MarkDimensions<RectanglePlot<Content>.DataElement> = .automatic) where Content == VectorizedRectanglePlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.rectangle, x: .value(x.plotted(element)), y: .points(yStart, yEnd), width: width.value(element)) }
    }

    nonisolated public init<Data>(_ data: Data, xStart: CGFloat? = nil, xEnd: CGFloat? = nil, y: PlottableProjection<RectanglePlot<Content>.DataElement, some Plottable>, height: MarkDimensions<RectanglePlot<Content>.DataElement> = .automatic) where Content == VectorizedRectanglePlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.rectangle, x: .points(xStart, xEnd), y: .value(y.plotted(element)), height: height.value(element)) }
    }

    nonisolated public init<Data, X>(_ data: Data, xStart: PlottableProjection<RectanglePlot<Content>.DataElement, X>, xEnd: PlottableProjection<RectanglePlot<Content>.DataElement, X>, yStart: CGFloat? = nil, yEnd: CGFloat? = nil) where Content == VectorizedRectanglePlotContent<Data>, Data: RandomAccessCollection, X: Plottable {
        content = .init(data) { element in Mark(.rectangle, x: .range(xStart.plotted(element), xEnd.plotted(element)), y: .points(yStart, yEnd)) }
    }

    nonisolated public init<Data, Y>(_ data: Data, xStart: CGFloat? = nil, xEnd: CGFloat? = nil, yStart: PlottableProjection<RectanglePlot<Content>.DataElement, Y>, yEnd: PlottableProjection<RectanglePlot<Content>.DataElement, Y>) where Content == VectorizedRectanglePlotContent<Data>, Data: RandomAccessCollection, Y: Plottable {
        content = .init(data) { element in Mark(.rectangle, x: .points(xStart, xEnd), y: .range(yStart.plotted(element), yEnd.plotted(element))) }
    }

    nonisolated public init<Data>(_ data: Data, x: PlottableProjection<RectanglePlot<Content>.DataElement, some Plottable>, yStart: KeyPath<RectanglePlot<Content>.DataElement, CGFloat>, yEnd: KeyPath<RectanglePlot<Content>.DataElement, CGFloat>, width: MarkDimensions<RectanglePlot<Content>.DataElement> = .automatic) where Content == VectorizedRectanglePlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.rectangle, x: .value(x.plotted(element)), y: .points(element[keyPath: yStart], element[keyPath: yEnd]), width: width.value(element)) }
    }

    nonisolated public init<Data>(_ data: Data, xStart: KeyPath<RectanglePlot<Content>.DataElement, CGFloat>, xEnd: KeyPath<RectanglePlot<Content>.DataElement, CGFloat>, y: PlottableProjection<RectanglePlot<Content>.DataElement, some Plottable>, height: MarkDimensions<RectanglePlot<Content>.DataElement> = .automatic) where Content == VectorizedRectanglePlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.rectangle, x: .points(element[keyPath: xStart], element[keyPath: xEnd]), y: .value(y.plotted(element)), height: height.value(element)) }
    }

    nonisolated public init<Data, X>(_ data: Data, xStart: PlottableProjection<RectanglePlot<Content>.DataElement, X>, xEnd: PlottableProjection<RectanglePlot<Content>.DataElement, X>, yStart: KeyPath<RectanglePlot<Content>.DataElement, CGFloat>, yEnd: KeyPath<RectanglePlot<Content>.DataElement, CGFloat>) where Content == VectorizedRectanglePlotContent<Data>, Data: RandomAccessCollection, X: Plottable {
        content = .init(data) { element in Mark(.rectangle, x: .range(xStart.plotted(element), xEnd.plotted(element)), y: .points(element[keyPath: yStart], element[keyPath: yEnd])) }
    }

    nonisolated public init<Data, Y>(_ data: Data, xStart: KeyPath<RectanglePlot<Content>.DataElement, CGFloat>, xEnd: KeyPath<RectanglePlot<Content>.DataElement, CGFloat>, yStart: PlottableProjection<RectanglePlot<Content>.DataElement, Y>, yEnd: PlottableProjection<RectanglePlot<Content>.DataElement, Y>) where Content == VectorizedRectanglePlotContent<Data>, Data: RandomAccessCollection, Y: Plottable {
        content = .init(data) { element in Mark(.rectangle, x: .points(element[keyPath: xStart], element[keyPath: xEnd]), y: .range(yStart.plotted(element), yEnd.plotted(element))) }
    }

    nonisolated public init<Data>(_ data: Data, xStart: KeyPath<RectanglePlot<Content>.DataElement, CGFloat>, xEnd: KeyPath<RectanglePlot<Content>.DataElement, CGFloat>, yStart: KeyPath<RectanglePlot<Content>.DataElement, CGFloat>, yEnd: KeyPath<RectanglePlot<Content>.DataElement, CGFloat>) where Content == VectorizedRectanglePlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.rectangle, x: .points(element[keyPath: xStart], element[keyPath: xEnd]), y: .points(element[keyPath: yStart], element[keyPath: yEnd])) }
    }
}

// MARK: - Rule plots

public struct RulePlot<Content> { let content: Content }

extension RulePlot: ChartContent where Content: ChartContent { @MainActor @preconcurrency public var body: some ChartContent { content } }
extension RulePlot: VectorizedChartContent where Content: VectorizedChartContent { public typealias DataElement = Content.DataElement }

@MainActor @preconcurrency public struct VectorizedRulePlotContent<Data>: VectorizedChartContent where Data: RandomAccessCollection {
    public typealias DataElement = Data.Element
    let marks: ElementMarks<Data.Element>
    nonisolated init(_ data: Data, _ mark: @escaping (Data.Element) -> Mark) { marks = ElementMarks(data: data, mark: mark) }

    public typealias Body = Never
    public var body: Never { fatalError() }
    public static func _layoutChartContent(_ content: VectorizedRulePlotContent<Data>, _ inputs: _ChartContentLayoutInputs) {}
    public static func _renderChartContent(_ content: VectorizedRulePlotContent<Data>, _ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs { content.marks.render(inputs) }
}

extension VectorizedRulePlotContent: Sendable {}

extension RulePlot {
    nonisolated public init<Data, X>(_ data: Data, xStart: PlottableProjection<RulePlot<Content>.DataElement, X>, xEnd: PlottableProjection<RulePlot<Content>.DataElement, X>, y: PlottableProjection<RulePlot<Content>.DataElement, some Plottable>) where Content == VectorizedRulePlotContent<Data>, Data: RandomAccessCollection, X: Plottable {
        content = .init(data) { element in Mark(.rule, isThin: true, x: .range(xStart.plotted(element), xEnd.plotted(element)), y: .value(y.plotted(element))) }
    }

    nonisolated public init<Data, Y>(_ data: Data, x: PlottableProjection<RulePlot<Content>.DataElement, some Plottable>, yStart: PlottableProjection<RulePlot<Content>.DataElement, Y>, yEnd: PlottableProjection<RulePlot<Content>.DataElement, Y>) where Content == VectorizedRulePlotContent<Data>, Data: RandomAccessCollection, Y: Plottable {
        content = .init(data) { element in Mark(.rule, isThin: true, x: .value(x.plotted(element)), y: .range(yStart.plotted(element), yEnd.plotted(element))) }
    }

    nonisolated public init<Data>(_ data: Data, xStart: CGFloat? = nil, xEnd: CGFloat? = nil, y: PlottableProjection<RulePlot<Content>.DataElement, some Plottable>) where Content == VectorizedRulePlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.rule, isThin: true, x: .points(xStart, xEnd), y: .value(y.plotted(element))) }
    }

    nonisolated public init<Data, X>(_ data: Data, xStart: PlottableProjection<RulePlot<Content>.DataElement, X>, xEnd: PlottableProjection<RulePlot<Content>.DataElement, X>, y: CGFloat? = nil) where Content == VectorizedRulePlotContent<Data>, Data: RandomAccessCollection, X: Plottable {
        content = .init(data) { element in Mark(.rule, isThin: true, x: .range(xStart.plotted(element), xEnd.plotted(element)), y: .point(y)) }
    }

    nonisolated public init<Data>(_ data: Data, x: PlottableProjection<RulePlot<Content>.DataElement, some Plottable>, yStart: CGFloat? = nil, yEnd: CGFloat? = nil) where Content == VectorizedRulePlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.rule, isThin: true, x: .value(x.plotted(element)), y: .points(yStart, yEnd)) }
    }

    nonisolated public init<Data, Y>(_ data: Data, x: CGFloat? = nil, yStart: PlottableProjection<RulePlot<Content>.DataElement, Y>, yEnd: PlottableProjection<RulePlot<Content>.DataElement, Y>) where Content == VectorizedRulePlotContent<Data>, Data: RandomAccessCollection, Y: Plottable {
        content = .init(data) { element in Mark(.rule, isThin: true, x: .point(x), y: .range(yStart.plotted(element), yEnd.plotted(element))) }
    }

    nonisolated public init<Data>(_ data: Data, xStart: KeyPath<RulePlot<Content>.DataElement, CGFloat>, xEnd: KeyPath<RulePlot<Content>.DataElement, CGFloat>, y: PlottableProjection<RulePlot<Content>.DataElement, some Plottable>) where Content == VectorizedRulePlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.rule, isThin: true, x: .points(element[keyPath: xStart], element[keyPath: xEnd]), y: .value(y.plotted(element))) }
    }

    nonisolated public init<Data, X>(_ data: Data, xStart: PlottableProjection<RulePlot<Content>.DataElement, X>, xEnd: PlottableProjection<RulePlot<Content>.DataElement, X>, y: KeyPath<RulePlot<Content>.DataElement, CGFloat>) where Content == VectorizedRulePlotContent<Data>, Data: RandomAccessCollection, X: Plottable {
        content = .init(data) { element in Mark(.rule, isThin: true, x: .range(xStart.plotted(element), xEnd.plotted(element)), y: .point(element[keyPath: y])) }
    }

    nonisolated public init<Data>(_ data: Data, x: PlottableProjection<RulePlot<Content>.DataElement, some Plottable>, yStart: KeyPath<RulePlot<Content>.DataElement, CGFloat>, yEnd: KeyPath<RulePlot<Content>.DataElement, CGFloat>) where Content == VectorizedRulePlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.rule, isThin: true, x: .value(x.plotted(element)), y: .points(element[keyPath: yStart], element[keyPath: yEnd])) }
    }

    nonisolated public init<Data, Y>(_ data: Data, x: KeyPath<RulePlot<Content>.DataElement, CGFloat>, yStart: PlottableProjection<RulePlot<Content>.DataElement, Y>, yEnd: PlottableProjection<RulePlot<Content>.DataElement, Y>) where Content == VectorizedRulePlotContent<Data>, Data: RandomAccessCollection, Y: Plottable {
        content = .init(data) { element in Mark(.rule, isThin: true, x: .point(element[keyPath: x]), y: .range(yStart.plotted(element), yEnd.plotted(element))) }
    }
}

// MARK: - Sector plots

public struct SectorPlot<Content> { let content: Content }

extension SectorPlot: ChartContent where Content: ChartContent { @MainActor @preconcurrency public var body: some ChartContent { content } }
extension SectorPlot: VectorizedChartContent where Content: VectorizedChartContent { public typealias DataElement = Content.DataElement }

@MainActor @preconcurrency public struct VectorizedSectorPlotContent<Data>: VectorizedChartContent where Data: RandomAccessCollection {
    public typealias DataElement = Data.Element
    let marks: ElementMarks<Data.Element>
    nonisolated init(_ data: Data, _ mark: @escaping (Data.Element) -> Mark) { marks = ElementMarks(data: data, mark: mark) }
    public var body: some ChartContent { ElementContent(marks: marks) }
}

extension VectorizedSectorPlotContent: Sendable {}

extension SectorPlot {
    nonisolated public init<Data>(_ data: Data, angle: PlottableProjection<SectorPlot<Content>.DataElement, some Plottable>, innerRadius: MarkDimensions<SectorPlot<Content>.DataElement> = .automatic, outerRadius: MarkDimensions<SectorPlot<Content>.DataElement> = .automatic, angularInset: CGFloat? = nil) where Content == VectorizedSectorPlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.sector, angle: angle.plotted(element), innerRadius: innerRadius.value(element), outerRadius: outerRadius.value(element), angularInset: angularInset) }
    }

    nonisolated public init<Data>(_ data: Data, angle: PlottableProjection<SectorPlot<Content>.DataElement, some Plottable>, innerRadius: MarkDimensions<SectorPlot<Content>.DataElement> = .automatic, outerRadius: MarkDimensions<SectorPlot<Content>.DataElement> = .automatic, angularInset: KeyPath<SectorPlot<Content>.DataElement, CGFloat>) where Content == VectorizedSectorPlotContent<Data>, Data: RandomAccessCollection {
        content = .init(data) { element in Mark(.sector, angle: angle.plotted(element), innerRadius: innerRadius.value(element), outerRadius: outerRadius.value(element), angularInset: element[keyPath: angularInset]) }
    }
}

// MARK: - Functions

@MainActor @preconcurrency public struct FunctionLinePlotContent { let mark: Mark }

extension FunctionLinePlotContent: ChartContent {
    public typealias Body = Never
    public var body: Never { fatalError() }
    public static func _layoutChartContent(_ content: FunctionLinePlotContent, _ inputs: _ChartContentLayoutInputs) {}
    public static func _renderChartContent(_ content: FunctionLinePlotContent, _ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs { content.mark.render(inputs) }
}

extension FunctionLinePlotContent: Sendable {}

@MainActor @preconcurrency public struct FunctionAreaPlotContent { let mark: Mark }

extension FunctionAreaPlotContent: ChartContent {
    public typealias Body = Never
    public var body: Never { fatalError() }
    public static func _layoutChartContent(_ content: FunctionAreaPlotContent, _ inputs: _ChartContentLayoutInputs) {}
    public static func _renderChartContent(_ content: FunctionAreaPlotContent, _ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs { content.mark.render(inputs) }
}

extension FunctionAreaPlotContent: Sendable {}

private func functionMark(_ kind: Mark.Kind, _ function: Mark.Function, _ domain: ClosedRange<Double>?) -> Mark {
    var mark = Mark(kind, x: .points(nil, nil), y: .points(nil, nil))
    mark.function = (function, domain)
    return mark
}

extension LinePlot where Content == FunctionLinePlotContent {
    nonisolated public init(x: Text, y: Text, domain: ClosedRange<Double>? = nil, function: @escaping @Sendable (Double) -> Double) {
        content = .init(mark: functionMark(.line, .line(function), domain))
    }

    nonisolated public init(x: LocalizedStringKey, y: LocalizedStringKey, domain: ClosedRange<Double>? = nil, function: @escaping @Sendable (Double) -> Double) {
        self.init(x: Text(x), y: Text(y), domain: domain, function: function)
    }

    @_disfavoredOverload @_alwaysEmitIntoClient nonisolated public init(x: LocalizedStringResource, y: LocalizedStringResource, domain: ClosedRange<Double>? = nil, function: @escaping @Sendable (Double) -> Double) {
        self.init(x: Text(x), y: Text(y), domain: domain, function: function)
    }

    @_disfavoredOverload nonisolated public init<S1, S2>(x: S1, y: S2, domain: ClosedRange<Double>? = nil, function: @escaping @Sendable (Double) -> Double) where S1: StringProtocol, S2: StringProtocol {
        self.init(x: Text(x), y: Text(y), domain: domain, function: function)
    }

    nonisolated public init(x: Text, y: Text, t: Text, domain: ClosedRange<Double>, function: @escaping @Sendable (Double) -> (x: Double, y: Double)) {
        content = .init(mark: functionMark(.line, .parametric(function, domain), nil))
    }

    nonisolated public init(x: LocalizedStringKey, y: LocalizedStringKey, t: LocalizedStringKey, domain: ClosedRange<Double>, function: @escaping @Sendable (Double) -> (x: Double, y: Double)) {
        self.init(x: Text(x), y: Text(y), t: Text(t), domain: domain, function: function)
    }

    @_disfavoredOverload @_alwaysEmitIntoClient nonisolated public init(x: LocalizedStringResource, y: LocalizedStringResource, t: LocalizedStringResource, domain: ClosedRange<Double>, function: @escaping @Sendable (Double) -> (x: Double, y: Double)) {
        self.init(x: Text(x), y: Text(y), t: Text(t), domain: domain, function: function)
    }

    @_disfavoredOverload nonisolated public init<S1, S2, S3>(x: S1, y: S2, t: S3, domain: ClosedRange<Double>, function: @escaping @Sendable (Double) -> (x: Double, y: Double)) where S1: StringProtocol, S2: StringProtocol, S3: StringProtocol {
        self.init(x: Text(x), y: Text(y), t: Text(t), domain: domain, function: function)
    }
}

extension AreaPlot where Content == FunctionAreaPlotContent {
    nonisolated public init(x: Text, yStart: Text, yEnd: Text, domain: ClosedRange<Double>? = nil, function: @escaping @Sendable (Double) -> (yStart: Double, yEnd: Double)) {
        content = .init(mark: functionMark(.area, .area(function), domain))
    }

    nonisolated public init(x: LocalizedStringKey, yStart: LocalizedStringKey, yEnd: LocalizedStringKey, domain: ClosedRange<Double>? = nil, function: @escaping @Sendable (Double) -> (yStart: Double, yEnd: Double)) {
        self.init(x: Text(x), yStart: Text(yStart), yEnd: Text(yEnd), domain: domain, function: function)
    }

    @_disfavoredOverload @_alwaysEmitIntoClient nonisolated public init(x: LocalizedStringResource, yStart: LocalizedStringResource, yEnd: LocalizedStringResource, domain: ClosedRange<Double>? = nil, function: @escaping @Sendable (Double) -> (yStart: Double, yEnd: Double)) {
        self.init(x: Text(x), yStart: Text(yStart), yEnd: Text(yEnd), domain: domain, function: function)
    }

    @_disfavoredOverload nonisolated public init<S1, S2, S3>(x: S1, yStart: S2, yEnd: S3, domain: ClosedRange<Double>? = nil, function: @escaping @Sendable (Double) -> (yStart: Double, yEnd: Double)) where S1: StringProtocol, S2: StringProtocol, S3: StringProtocol {
        self.init(x: Text(x), yStart: Text(yStart), yEnd: Text(yEnd), domain: domain, function: function)
    }

    nonisolated public init(x: Text, y: Text, domain: ClosedRange<Double>? = nil, function: @escaping @Sendable (Double) -> Double) {
        content = .init(mark: functionMark(.area, .area { (0, function($0)) }, domain))
    }

    nonisolated public init(x: LocalizedStringKey, y: LocalizedStringKey, domain: ClosedRange<Double>? = nil, function: @escaping @Sendable (Double) -> Double) {
        self.init(x: Text(x), y: Text(y), domain: domain, function: function)
    }

    @_disfavoredOverload @_alwaysEmitIntoClient nonisolated public init(x: LocalizedStringResource, y: LocalizedStringResource, domain: ClosedRange<Double>? = nil, function: @escaping @Sendable (Double) -> Double) {
        self.init(x: Text(x), y: Text(y), domain: domain, function: function)
    }

    @_disfavoredOverload nonisolated public init<S1, S2>(x: S1, y: S2, domain: ClosedRange<Double>? = nil, function: @escaping @Sendable (Double) -> Double) where S1: StringProtocol, S2: StringProtocol {
        self.init(x: Text(x), y: Text(y), domain: domain, function: function)
    }
}
