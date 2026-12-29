// SPDX-License-Identifier: MIT OR Apache-2.0
// The modifiers of chart content.
import SwiftUI

public struct AnnotationPosition: Equatable {
    enum Place { case automatic, overlay, top, bottom, leading, trailing, topLeading, topTrailing, bottomLeading, bottomTrailing }
    let place: Place

    public static let automatic = AnnotationPosition(place: .automatic)
    public static let overlay = AnnotationPosition(place: .overlay)
    public static let top = AnnotationPosition(place: .top)
    public static let bottom = AnnotationPosition(place: .bottom)
    public static let leading = AnnotationPosition(place: .leading)
    public static let trailing = AnnotationPosition(place: .trailing)
    public static let topLeading = AnnotationPosition(place: .topLeading)
    public static let topTrailing = AnnotationPosition(place: .topTrailing)
    public static let bottomLeading = AnnotationPosition(place: .bottomLeading)
    public static let bottomTrailing = AnnotationPosition(place: .bottomTrailing)

    public static func == (a: AnnotationPosition, b: AnnotationPosition) -> Bool { a.place == b.place }
}

public struct AnnotationContext {
    public let targetSize: CGSize
}

public struct AnnotationOverflowResolution {
    let x: Strategy, y: Strategy

    nonisolated public init(x: Strategy = .automatic, y: Strategy = .automatic) {
        self.x = x
        self.y = y
    }

    public struct Strategy {
        enum Kind { case automatic, fit(Boundary.Kind), padScale, disabled }
        let kind: Kind

        public static let fit = Strategy(kind: .fit(.automatic))
        public static func fit(to boundary: Boundary) -> Strategy { Strategy(kind: .fit(boundary.kind)) }
        public static let padScale = Strategy(kind: .padScale)
        public static let disabled = Strategy(kind: .disabled)
        public static let automatic = Strategy(kind: .automatic)
    }

    public struct Boundary {
        enum Kind { case plot, chart, automatic }
        let kind: Kind

        public static let plot = Boundary(kind: .plot)
        public static let chart = Boundary(kind: .chart)
        public static let automatic = Boundary(kind: .automatic)
    }

    public static let automatic = AnnotationOverflowResolution()
}

extension ChartContent {
    nonisolated private func annotated(_ position: AnnotationPosition, _ alignment: Alignment, _ spacing: CGFloat?, _ overflow: AnnotationOverflowResolution, _ content: @escaping (AnnotationContext) -> AnyView) -> some ChartContent {
        styled { $0.annotations.append(MarkAnnotation(position: position, alignment: alignment, spacing: spacing, overflow: overflow, content: content)) }
    }

    nonisolated public func annotation<C>(position: AnnotationPosition = .automatic, alignment: Alignment = .center, spacing: CGFloat? = nil, @ViewBuilder content: () -> C) -> some ChartContent where C: View {
        let view = AnyView(content())
        return annotated(position, alignment, spacing, .automatic) { _ in view }
    }

    nonisolated public func annotation<C>(position: AnnotationPosition = .automatic, alignment: Alignment = .center, spacing: CGFloat? = nil, @ViewBuilder content: @escaping (AnnotationContext) -> C) -> some ChartContent where C: View {
        annotated(position, alignment, spacing, .automatic) { AnyView(content($0)) }
    }

    nonisolated public func annotation<C>(position: AnnotationPosition = .automatic, alignment: Alignment = .center, spacing: CGFloat? = nil, overflowResolution: AnnotationOverflowResolution, @ViewBuilder content: () -> C) -> some ChartContent where C: View {
        let view = AnyView(content())
        return annotated(position, alignment, spacing, overflowResolution) { _ in view }
    }

    nonisolated public func annotation<C>(position: AnnotationPosition = .automatic, alignment: Alignment = .center, spacing: CGFloat? = nil, overflowResolution: AnnotationOverflowResolution, @ViewBuilder content: @escaping (AnnotationContext) -> C) -> some ChartContent where C: View {
        annotated(position, alignment, spacing, overflowResolution) { AnyView(content($0)) }
    }
}

extension ChartContent {
    nonisolated public func compositingLayer() -> some ChartContent { LayeredContent(self) }

    nonisolated public func compositingLayer<V>(style: (PlaceholderContentView<Self>) -> V) -> some ChartContent where V: View {
        // (the placeholder has nothing in it but its type)
        let styled = style(unsafeBitCast((), to: PlaceholderContentView<Self>.self))
        return LayeredContent(self, LayerStyle { [styled = UncheckedView(view: styled)] in Placeholder.fill(Self.self, in: AnyView(styled.view), with: $0) })
    }

    nonisolated public func mask<C>(@ChartContentBuilder content: () -> C) -> some ChartContent where C: ChartContent {
        let mask = content()
        return StyledContent(LayeredContent(self)) { style, collector in
            style.masks.append(collector.group { _ = C._renderChartContent(mask, _ChartContentRenderInputs(collector: collector)) })
        }
    }

    nonisolated public func clipShape(_ shape: some Shape, style: FillStyle = FillStyle()) -> some ChartContent {
        styled { $0.clips.append(({ shape.path(in: $0) }, style)) }
    }

    nonisolated public func foregroundStyle<S>(_ style: S) -> some ChartContent where S: ShapeStyle {
        styled { ($0.foreground, $0.foregroundBy) = (AnyShapeStyle(style), nil) }
    }

    nonisolated public func foregroundStyle<D>(by value: PlottableValue<D>) -> some ChartContent where D: Plottable {
        styled { ($0.foreground, $0.foregroundBy) = (nil, value.plotted) }
    }

    nonisolated public func alignsMarkStylesWithPlotArea(_ aligns: Bool = true) -> some ChartContent { styled { $0.stylesWithPlot = aligns } }

    nonisolated public func position<P>(by value: PlottableValue<P>, axis: Axis? = nil, span: MarkDimension = .automatic) -> some ChartContent where P: Plottable {
        styled { $0.positionBy = (value.plotted, axis, span) }
    }

    nonisolated public func opacity(_ value: Double) -> some ChartContent { styled { $0.opacity *= value } }
    nonisolated public func lineStyle(_ style: StrokeStyle) -> some ChartContent { styled { ($0.line, $0.lineBy) = (style, nil) } }

    nonisolated public func lineStyle<D>(by value: PlottableValue<D>) -> some ChartContent where D: Plottable {
        styled { ($0.line, $0.lineBy) = (nil, value.plotted) }
    }

    nonisolated public func symbol<S>(_ symbol: S) -> some ChartContent where S: ChartSymbolShape {
        styled { ($0.symbol, $0.symbolBy) = (.shape(AnyChartSymbolShape(symbol)), nil) }
    }

    nonisolated public func symbol<D>(by value: PlottableValue<D>) -> some ChartContent where D: Plottable {
        styled { ($0.symbol, $0.symbolBy) = (nil, value.plotted) }
    }

    nonisolated public func symbol<V>(@ViewBuilder symbol: () -> V) -> some ChartContent where V: View {
        let view = AnyView(symbol())
        return StyledContent(self) { style, collector in
            collector.symbolViews.append(SymbolView(view))
            (style.symbol, style.symbolBy) = (.view(collector.symbolViews.count - 1), nil)
        }
    }

    nonisolated public func symbolSize(_ area: CGFloat) -> some ChartContent { styled { ($0.symbolArea, $0.symbolSize, $0.symbolSizeBy) = (area, nil, nil) } }
    nonisolated public func symbolSize(_ size: CGSize) -> some ChartContent { styled { ($0.symbolArea, $0.symbolSize, $0.symbolSizeBy) = (nil, size, nil) } }

    nonisolated public func symbolSize<D>(by value: PlottableValue<D>) -> some ChartContent where D: Plottable {
        styled { ($0.symbolArea, $0.symbolSize, $0.symbolSizeBy) = (nil, nil, value.plotted) }
    }

    nonisolated public func offset(x: CGFloat = 0, y: CGFloat = 0) -> some ChartContent { offset(xStart: x, xEnd: x, yStart: y, yEnd: y) }
    nonisolated public func offset(_ value: CGSize) -> some ChartContent { offset(xStart: value.width, xEnd: value.width, yStart: value.height, yEnd: value.height) }

    nonisolated public func offset(x: CGFloat = 0, yStart: CGFloat = 0, yEnd: CGFloat = 0) -> some ChartContent {
        offset(xStart: x, xEnd: x, yStart: yStart, yEnd: yEnd)
    }

    nonisolated public func offset(xStart: CGFloat = 0, xEnd: CGFloat = 0, y: CGFloat = 0) -> some ChartContent {
        offset(xStart: xStart, xEnd: xEnd, yStart: y, yEnd: y)
    }

    nonisolated public func offset(xStart: CGFloat = 0, xEnd: CGFloat = 0, yStart: CGFloat = 0, yEnd: CGFloat = 0) -> some ChartContent {
        styled {
            $0.offset.xStart += xStart
            $0.offset.xEnd += xEnd
            $0.offset.yStart += yStart
            $0.offset.yEnd += yEnd
        }
    }

    nonisolated public func cornerRadius(_ radius: CGFloat, style: RoundedCornerStyle = .continuous) -> some ChartContent { styled { $0.cornerRadius = (radius, style) } }
    nonisolated public func interpolationMethod(_ method: InterpolationMethod) -> some ChartContent { styled { $0.interpolation = method } }
    nonisolated public func blur(radius: CGFloat) -> some ChartContent { styled { $0.blur += radius } }

    nonisolated public func shadow(color: Color = Color(.sRGBLinear, white: 0, opacity: 0.33), radius: CGFloat, x: CGFloat = 0, y: CGFloat = 0) -> some ChartContent {
        styled { $0.shadows.append((color, radius, x, y)) }
    }

    nonisolated public func zIndex(_ value: Double) -> some ChartContent { styled { $0.zIndex = value } }
}

extension VectorizedChartContent {
    nonisolated public func foregroundStyle(_ keyPath: KeyPath<Self.DataElement, some ShapeStyle>) -> some VectorizedChartContent<Self.DataElement> {
        styledByElement { ($1.foreground, $1.foregroundBy) = (AnyShapeStyle($0[keyPath: keyPath]), nil) }
    }

    nonisolated public func foregroundStyle(by value: PlottableProjection<Self.DataElement, some Plottable>) -> some VectorizedChartContent<Self.DataElement> {
        styledByElement { ($1.foreground, $1.foregroundBy) = (nil, value.plotted($0)) }
    }

    nonisolated public func position(by value: PlottableProjection<Self.DataElement, some Plottable>, axis: Axis? = nil, span: MarkDimension = .automatic) -> some VectorizedChartContent<Self.DataElement> {
        styledByElement { $1.positionBy = (value.plotted($0), axis, span) }
    }

    nonisolated public func opacity(_ keyPath: KeyPath<Self.DataElement, CGFloat>) -> some VectorizedChartContent<Self.DataElement> {
        styledByElement { $1.opacity *= $0[keyPath: keyPath] }
    }

    nonisolated public func lineStyle(_ style: KeyPath<Self.DataElement, StrokeStyle>) -> some VectorizedChartContent<Self.DataElement> {
        styledByElement { ($1.line, $1.lineBy) = ($0[keyPath: style], nil) }
    }

    nonisolated public func lineStyle(by value: PlottableProjection<Self.DataElement, some Plottable>) -> some VectorizedChartContent<Self.DataElement> {
        styledByElement { ($1.line, $1.lineBy) = (nil, value.plotted($0)) }
    }

    nonisolated public func symbol(by value: PlottableProjection<Self.DataElement, some Plottable>) -> some VectorizedChartContent<Self.DataElement> {
        styledByElement { ($1.symbol, $1.symbolBy) = (nil, value.plotted($0)) }
    }

    nonisolated public func symbolSize(_ area: KeyPath<Self.DataElement, CGFloat>) -> some VectorizedChartContent<Self.DataElement> {
        styledByElement { ($1.symbolArea, $1.symbolSize, $1.symbolSizeBy) = ($0[keyPath: area], nil, nil) }
    }

    nonisolated public func symbolSize(_ size: KeyPath<Self.DataElement, CGSize>) -> some VectorizedChartContent<Self.DataElement> {
        styledByElement { ($1.symbolArea, $1.symbolSize, $1.symbolSizeBy) = (nil, $0[keyPath: size], nil) }
    }

    nonisolated public func symbolSize(by value: PlottableProjection<Self.DataElement, some Plottable>) -> some VectorizedChartContent<Self.DataElement> {
        styledByElement { ($1.symbolArea, $1.symbolSize, $1.symbolSizeBy) = (nil, nil, value.plotted($0)) }
    }
}

// MARK: - Accessibility

extension ChartContent {
    nonisolated public func accessibilityLabel(_ label: Text) -> some ChartContent { styled { $0.accessibilityLabel = label } }
    nonisolated public func accessibilityLabel(_ labelKey: LocalizedStringKey) -> some ChartContent { accessibilityLabel(Text(labelKey)) }

    @_disfavoredOverload @_alwaysEmitIntoClient nonisolated public func accessibilityLabel(_ labelResource: LocalizedStringResource) -> some ChartContent {
        accessibilityLabel(Text(labelResource))
    }

    @_disfavoredOverload nonisolated public func accessibilityLabel<S>(_ label: S) -> some ChartContent where S: StringProtocol { accessibilityLabel(Text(label)) }
    nonisolated public func accessibilityValue(_ valueDescription: Text) -> some ChartContent { styled { $0.accessibilityValue = valueDescription } }
    nonisolated public func accessibilityValue(_ valueKey: LocalizedStringKey) -> some ChartContent { accessibilityValue(Text(valueKey)) }

    @_disfavoredOverload @_alwaysEmitIntoClient nonisolated public func accessibilityValue(_ valueResource: LocalizedStringResource) -> some ChartContent {
        accessibilityValue(Text(valueResource))
    }

    @_disfavoredOverload nonisolated public func accessibilityValue<S>(_ value: S) -> some ChartContent where S: StringProtocol { accessibilityValue(Text(value)) }
    nonisolated public func accessibilityIdentifier(_ identifier: String) -> some ChartContent { styled { $0.accessibilityIdentifier = identifier } }
    nonisolated public func accessibilityHidden(_ hidden: Bool) -> some ChartContent { styled { $0.accessibilityHidden = hidden } }
}

extension VectorizedChartContent {
    nonisolated public func accessibilityLabel(_ label: KeyPath<Self.DataElement, Text>) -> some VectorizedChartContent<Self.DataElement> {
        styledByElement { $1.accessibilityLabel = $0[keyPath: label] }
    }

    nonisolated public func accessibilityLabel(_ labelKey: KeyPath<Self.DataElement, LocalizedStringKey>) -> some VectorizedChartContent<Self.DataElement> {
        styledByElement { $1.accessibilityLabel = Text($0[keyPath: labelKey]) }
    }

    nonisolated public func accessibilityLabel(_ label: KeyPath<Self.DataElement, some StringProtocol>) -> some VectorizedChartContent<Self.DataElement> {
        styledByElement { $1.accessibilityLabel = Text($0[keyPath: label]) }
    }

    nonisolated public func accessibilityValue(_ valueDescription: KeyPath<Self.DataElement, Text>) -> some VectorizedChartContent<Self.DataElement> {
        styledByElement { $1.accessibilityValue = $0[keyPath: valueDescription] }
    }

    nonisolated public func accessibilityValue(_ valueKey: KeyPath<Self.DataElement, LocalizedStringKey>) -> some VectorizedChartContent<Self.DataElement> {
        styledByElement { $1.accessibilityValue = Text($0[keyPath: valueKey]) }
    }

    nonisolated public func accessibilityValue(_ value: KeyPath<Self.DataElement, some StringProtocol>) -> some VectorizedChartContent<Self.DataElement> {
        styledByElement { $1.accessibilityValue = Text($0[keyPath: value]) }
    }

    nonisolated public func accessibilityIdentifier(_ identifier: KeyPath<Self.DataElement, String>) -> some VectorizedChartContent<Self.DataElement> {
        styledByElement { $1.accessibilityIdentifier = $0[keyPath: identifier] }
    }

    nonisolated public func accessibilityHidden(_ hidden: KeyPath<Self.DataElement, Bool>) -> some VectorizedChartContent<Self.DataElement> {
        styledByElement { $1.accessibilityHidden = $0[keyPath: hidden] }
    }
}
