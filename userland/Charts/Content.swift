// SPDX-License-Identifier: MIT OR Apache-2.0
// Chart content: how a chart finds the marks in it. Rendering content hands its marks, with the
// styles of everything around them, to the chart's collector; the chart then lays them out.
import SwiftUI

@_typeEraser(AnyChartContent) @preconcurrency @MainActor public protocol ChartContent {
    associatedtype Body: ChartContent
    @ChartContentBuilder var body: Self.Body { get }
    static func _layoutChartContent(_ content: Self, _ inputs: _ChartContentLayoutInputs)
    static func _renderChartContent(_ content: Self, _ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs
}

/// Content isn't laid out by itself: the chart lays out the marks that rendering found.
public struct _ChartContentLayoutInputs {}

public struct _ChartContentRenderInputs {
    let collector: MarkCollector
    var style = MarkStyle()

    /// For a part of the content.
    func part(_ id: AnyHashable) -> Self { styled { $0.id.append(id) } }

    func styled(_ change: (inout MarkStyle) -> Void) -> Self {
        var copy = self
        change(&copy.style)
        return copy
    }
}

public struct _ChartContentRenderOutputs {}

extension ChartContent {
    public static func _layoutChartContent(_ content: Self, _ inputs: _ChartContentLayoutInputs) {}

    public static func _renderChartContent(_ content: Self, _ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs {
        Body._renderChartContent(content.body, inputs)
    }
}

public protocol VectorizedChartContent<DataElement>: ChartContent {
    associatedtype DataElement
}

/// The marks that a chart's content comes to, in order.
@MainActor final class MarkCollector {
    var items: [ChartItem] = []
    /// views that marks have as symbols
    var symbolViews: [SymbolView] = []

    /// What some content comes to, kept apart from the rest.
    func group(_ body: () -> Void) -> [ChartItem] {
        let outer = items
        items = []
        body()
        defer { items = outer }
        return items
    }
}

/// A view that is a symbol, drawn wherever the symbol is.
final class SymbolView {
    let view: AnyView
    init(_ view: AnyView) { self.view = view }
}

enum ChartItem {
    case mark(Mark)
    /// drawn as one picture
    case layer([ChartItem], MarkStyle, LayerStyle? = nil)
}

/// What a layer's style makes of the picture of its marks.
final class LayerStyle {
    let apply: @MainActor (AnyView) -> AnyView
    init(_ apply: @escaping @MainActor (AnyView) -> AnyView) { self.apply = apply }
}

extension Never: ChartContent {
    public var body: Never { fatalError() }
    public static func _layoutChartContent(_ content: Never, _ inputs: _ChartContentLayoutInputs) {}
    public static func _renderChartContent(_ content: Never, _ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs {}
}

extension Optional: ChartContent where Wrapped: ChartContent {
    public typealias Body = Never
    public var body: Never { fatalError() }

    public static func _layoutChartContent(_ content: Wrapped?, _ inputs: _ChartContentLayoutInputs) {
        if let content { Wrapped._layoutChartContent(content, inputs) }
    }

    public static func _renderChartContent(_ content: Wrapped?, _ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs {
        if let content { Wrapped._renderChartContent(content, inputs) } else { .init() }
    }
}

@frozen @MainActor @preconcurrency public struct AnyChartContent {
    @usableFromInline internal let storage: any ChartContent

    @inlinable nonisolated public init(_ content: any ChartContent) { self.storage = content }
    @inlinable nonisolated public init(erasing content: some ChartContent) { self.init(content) }
}

extension AnyChartContent: ChartContent {
    public typealias Body = Never
    public var body: Never { fatalError() }

    public static func _layoutChartContent(_ content: AnyChartContent, _ inputs: _ChartContentLayoutInputs) {
        func open<C: ChartContent>(_ content: C) { C._layoutChartContent(content, inputs) }
        open(content.storage)
    }

    public static func _renderChartContent(_ content: AnyChartContent, _ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs {
        func open<C: ChartContent>(_ content: C) -> _ChartContentRenderOutputs { C._renderChartContent(content, inputs) }
        return open(content.storage)
    }
}

extension AnyChartContent: Sendable {}

/// Several marks where one is wanted.
@MainActor @preconcurrency public struct Plot<Content> where Content: ChartContent {
    let content: Content
    nonisolated public init(@ChartContentBuilder content: () -> Content) { self.content = content() }
}

extension Plot: ChartContent {
    public typealias Body = Never
    public var body: Never { fatalError() }

    public static func _layoutChartContent(_ content: Plot<Content>, _ inputs: _ChartContentLayoutInputs) {
        Content._layoutChartContent(content.content, inputs)
    }

    public static func _renderChartContent(_ content: Plot<Content>, _ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs {
        Content._renderChartContent(content.content, inputs)
    }
}

extension Plot: Sendable {}

extension ForEach: ChartContent where Content: ChartContent {
    public typealias Body = Never
    @MainActor @preconcurrency public var body: Never { fatalError() }

    @MainActor @preconcurrency public static func _layoutChartContent(_ content: ForEach<Data, ID, Content>, _ inputs: _ChartContentLayoutInputs) {
        for element in content.data { Content._layoutChartContent(content.content(element), inputs) }
    }

    @MainActor @preconcurrency public static func _renderChartContent(_ content: ForEach<Data, ID, Content>, _ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs {
        let id = content.identity
        for (index, element) in content.data.enumerated() { _ = Content._renderChartContent(content.content(element), inputs.part(id?(element) ?? AnyHashable(index))) }
        return .init()
    }
}

extension ForEach {
    /// What its elements are known by, which it keeps to itself. (Nil for a range: their places.)
    var identity: ((Data.Element) -> AnyHashable)? {
        guard let generator = Mirror(reflecting: self).children.first(where: { $0.label == "idGenerator" })?.value else { return nil }
        for child in Mirror(reflecting: generator).children { if let path = child.value as? KeyPath<Data.Element, ID> { return { AnyHashable($0[keyPath: path]) } } }
        return nil
    }
}

extension ForEach where ID == Data.Element.ID, Content: ChartContent, Data.Element: Identifiable {
    nonisolated public init(_ data: Data, @ChartContentBuilder content: @escaping (Data.Element) -> Content) {
        self = makeForEach(data, \.id, content)
    }
}

extension ForEach where Content: ChartContent {
    nonisolated public init(_ data: Data, id: KeyPath<Data.Element, ID>, @ChartContentBuilder content: @escaping (Data.Element) -> Content) {
        self = makeForEach(data, id, content)
    }
}

// MARK: - Styles

enum SymbolChoice {
    case shape(AnyChartSymbolShape)
    /// one of the collector's views
    case view(Int)
}

struct Insets { var xStart: CGFloat = 0, xEnd: CGFloat = 0, yStart: CGFloat = 0, yEnd: CGFloat = 0 }

struct MarkAnnotation {
    var position: AnnotationPosition
    var alignment: Alignment
    var spacing: CGFloat?
    var overflow: AnnotationOverflowResolution
    var content: (AnnotationContext) -> AnyView
}

/// Everything that modifiers say of a mark. What is nearest to the mark wins.
struct MarkStyle {
    /// where in the chart's content the mark is: the builders' places and the data's identities
    var id: [AnyHashable] = []
    var foreground: AnyShapeStyle?
    var foregroundBy: Plotted?
    var opacity = 1.0
    var line: StrokeStyle?
    var lineBy: Plotted?
    var symbol: SymbolChoice?
    var symbolBy: Plotted?
    var symbolArea: CGFloat?
    var symbolSize: CGSize?
    var symbolSizeBy: Plotted?
    var positionBy: (value: Plotted, axis: Axis?, span: MarkDimension)?
    var offset = Insets()
    var cornerRadius: (radius: CGFloat, style: RoundedCornerStyle)?
    var interpolation = InterpolationMethod.linear
    var blur: CGFloat = 0
    var shadows: [(color: Color, radius: CGFloat, x: CGFloat, y: CGFloat)] = []
    var zIndex = 0.0
    var stylesWithPlot = false
    var clips: [(path: (CGRect) -> Path, style: FillStyle)] = []
    var masks: [[ChartItem]] = []
    var annotations: [MarkAnnotation] = []
    var accessibilityLabel: Text?
    var accessibilityValue: Text?
    var accessibilityIdentifier: String?
    var accessibilityHidden = false
    /// what a vectorized plot's key paths say, for each element of its data
    var elementChanges: [(Any, inout MarkStyle) -> Void] = []

    func applied(to element: Any) -> MarkStyle {
        var copy = self
        copy.elementChanges = []
        for change in elementChanges { change(element, &copy) }
        return copy
    }
}

/// Content with something said of all its marks.
struct StyledContent<Content: ChartContent>: ChartContent {
    typealias Body = Never
    var content: Content
    var change: @MainActor (inout MarkStyle, MarkCollector) -> Void

    nonisolated init(_ content: Content, _ change: @escaping @MainActor (inout MarkStyle, MarkCollector) -> Void) {
        self.content = content
        self.change = change
    }

    var body: Never { fatalError() }

    static func _renderChartContent(_ content: StyledContent<Content>, _ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs {
        Content._renderChartContent(content.content, inputs.styled { content.change(&$0, inputs.collector) })
    }
}

extension StyledContent: VectorizedChartContent where Content: VectorizedChartContent {
    typealias DataElement = Content.DataElement
}

struct LayeredContent<Content: ChartContent>: ChartContent {
    typealias Body = Never
    var content: Content
    var layerStyle: LayerStyle?
    nonisolated init(_ content: Content, _ layerStyle: LayerStyle? = nil) { (self.content, self.layerStyle) = (content, layerStyle) }
    var body: Never { fatalError() }

    static func _renderChartContent(_ content: LayeredContent<Content>, _ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs {
        if let style = content.layerStyle {
            // the effects are the marks' own, inside what the style makes of them
            let items = inputs.collector.group { _ = Content._renderChartContent(content.content, inputs) }
            var plain = MarkStyle()
            plain.id = inputs.style.id
            inputs.collector.items.append(.layer(items, plain, style))
            return .init()
        }
        // the layer has the effects, its content the styles
        var inner = inputs
        inner.style.opacity = 1
        inner.style.blur = 0
        inner.style.shadows = []
        inner.style.clips = []
        inner.style.masks = []
        inner.style.zIndex = 0
        let items = inputs.collector.group { _ = Content._renderChartContent(content.content, inner) }
        if items.count == 1, case .mark(let mark) = items[0], mark.kind == .line || mark.kind == .area, mark.function == nil {
            // a point of a series is no picture: the series has its first point's effects
            _ = Content._renderChartContent(content.content, inputs)
        } else {
            inputs.collector.items.append(.layer(items, inputs.style))
        }
        return .init()
    }
}

extension ChartContent {
    nonisolated func styled(_ change: @escaping @MainActor (inout MarkStyle) -> Void) -> StyledContent<Self> { StyledContent(self) { style, _ in change(&style) } }
}

extension VectorizedChartContent {
    nonisolated func styledByElement(_ change: @escaping (DataElement, inout MarkStyle) -> Void) -> StyledContent<Self> {
        StyledContent(self) { style, _ in style.elementChanges.append { element, style in if let element = element as? DataElement { change(element, &style) } } }
    }
}
