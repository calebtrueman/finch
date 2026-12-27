// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Text renderers: the lines, runs and glyphs a text is drawn as, given to a renderer that
// draws them with a GraphicsContext, and the same layouts as a preference. The lines are those
// Finch's string drawing lays out (userland/UIFoundation/NSStringDrawing.m), so a renderer that
// draws every line draws what the text alone would.

import CoreText
public import Foundation
import OpenAttributeGraphShims
public import OpenCoreGraphicsShims
import OpenSwiftUI_SPI
import UIFoundation_Private

// MARK: - Lines

/// What UIFoundation's lines answer. Points are from the text's top left, downwards.
@objc private protocol _FinchDrawnLine {
    func _finchRunCount() -> Int
    func _finchOrigin() -> CGPoint
    func _finchBounds() -> CGRect
    func _finchRunAt(_ index: Int) -> AnyObject
    func _finchAttributesOfRunAt(_ index: Int) -> NSDictionary?
    func _finchDrawRunAt(_ index: Int, glyphs: NSRange, at point: CGPoint, background: Bool, in context: CGContext)
}

@objc private protocol _FinchLaidOutString {
    func _finchLinesInSize(_ size: CGSize, context: NSStringDrawingContext?, truncated: UnsafeMutablePointer<ObjCBool>) -> [AnyObject]
}

/// A line of a layout, wherever it's moved to.
final class _FinchTextLine {
    private let line: _FinchDrawnLine
    let origin: CGPoint
    let runCount: Int

    init(_ line: AnyObject) {
        self.line = unsafeBitCast(line, to: _FinchDrawnLine.self)
        origin = self.line._finchOrigin()
        runCount = self.line._finchRunCount()
    }

    private func run(_ index: Int) -> CTRun { line._finchRunAt(index) as! CTRun }

    func bounds(at origin: CGPoint) -> Text.Layout.TypographicBounds {
        let bounds = line._finchBounds()
        var result = Text.Layout.TypographicBounds()
        result.origin = origin
        result.width = bounds.width
        result.ascent = -bounds.minY
        result.descent = bounds.maxY
        return result
    }

    func glyphCount(ofRun index: Int) -> Int { CTRunGetGlyphCount(run(index)) }

    func attributes(ofRun index: Int) -> Text.CustomAttributes? {
        line._finchAttributesOfRunAt(index)?[NSAttributedString.Key.customAttributes] as? Text.CustomAttributes
    }

    func layoutDirection(ofRun index: Int) -> LayoutDirection {
        CTRunGetStatus(run(index)).contains(.rightToLeft) ? .rightToLeft : .leftToRight
    }

    func bounds(ofRun index: Int, glyphs: Range<Int>, at origin: CGPoint) -> Text.Layout.TypographicBounds {
        let run = run(index)
        var result = Text.Layout.TypographicBounds()
        result.origin = origin
        guard !glyphs.isEmpty else { return result }
        var position = CGPoint.zero
        CTRunGetPositions(run, CFRange(location: glyphs.lowerBound, length: 1), &position)
        result.origin.x += position.x
        result.width = CTRunGetTypographicBounds(run, CFRange(location: glyphs.lowerBound, length: glyphs.count),
                                                 &result.ascent, &result.descent, &result.leading)
        return result
    }

    func characters(ofRun index: Int, glyphs: Range<Int>) -> [Text.Layout.CharacterIndex] {
        guard !glyphs.isEmpty else { return [] }
        var indices = [CFIndex](repeating: 0, count: glyphs.count)
        CTRunGetStringIndices(run(index), CFRange(location: glyphs.lowerBound, length: glyphs.count), &indices)
        return indices.map { .init(value: $0) }   // from the paragraph's start, as Apple's
    }

    func characterRange(ofRun index: Int) -> Range<Text.Layout.CharacterIndex> {
        let range = CTRunGetStringRange(run(index)), start = range.location
        return .init(value: start) ..< .init(value: start + range.length)
    }

    var characterRange: Range<Text.Layout.CharacterIndex> {
        let ranges = (0 ..< runCount).map(characterRange(ofRun:))
        guard let start = ranges.map(\.lowerBound).min(), let end = ranges.map(\.upperBound).max() else {
            return .init(value: 0) ..< .init(value: 0)
        }
        return start ..< end
    }

    func draw(run index: Int, glyphs: Range<Int>, at origin: CGPoint, background: Bool, in context: CGContext) {
        line._finchDrawRunAt(index, glyphs: NSRange(glyphs), at: origin, background: background, in: context)
    }
}

extension Text.Layout {
    /// The layout of a string as string drawing draws it in a rectangle.
    init(_ string: NSAttributedString, in rect: CGRect, context: NSStringDrawingContext) {
        var truncated: ObjCBool = false
        let lines = unsafeBitCast(string, to: _FinchLaidOutString.self)
            ._finchLinesInSize(rect.size, context: context, truncated: &truncated)
            .map(_FinchTextLine.init)
        self.init(lines: lines.map { Line($0, origin: CGPoint(x: rect.minX + $0.origin.x, y: rect.minY + $0.origin.y)) },
                  isTruncated: truncated.boolValue)
    }
}

extension ResolvedStyledText {
    /// The text drawn by a renderer, whose padding is around the drawing area and the size.
    func _finchDraw(in area: CGRect, with size: CGSize, applyingMarginOffsets: Bool, renderer: TextRendererBoxBase) {
        let padding = renderer.displayPadding
        let size = CGSize(width: size.width - padding.horizontal, height: size.height - padding.vertical)
        guard let layout = layoutValue(in: CGRect(origin: .zero, size: size), with: size, applyingMarginOffsets: applyingMarginOffsets)
        else { return }
        let context = CoreGraphicsContext.current.cgContext
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: area.minX + padding.leading, y: area.minY + padding.top)
        GraphicsContext.renderingTo(cgContext: context, environment: renderer.environment, deviceScale: nil) {
            renderer.draw(layout: layout, in: &$0)
        }
    }
}

// MARK: - Drawing

@available(OpenSwiftUI_v5_0, *)
extension GraphicsContext {
    private func draw(_ options: Text.Layout.DrawingOptions, _ pieces: [(line: _FinchTextLine, run: Int, glyphs: Range<Int>, origin: CGPoint)]) {
        withCGContext { context in
            if options.contains(.disablesSubpixelQuantization) { context.setShouldSubpixelQuantizeFonts(false) }
            for background in [true, false] {
                for piece in pieces {
                    piece.line.draw(run: piece.run, glyphs: piece.glyphs, at: piece.origin, background: background, in: context)
                }
            }
        }
    }

    public func draw(_ line: Text.Layout.Line, options: Text.Layout.DrawingOptions = .init()) {
        guard let drawn = line._finchLine else { return }
        draw(options, (0 ..< drawn.runCount).map { (drawn, $0, 0 ..< drawn.glyphCount(ofRun: $0), line.origin) })
    }

    public func draw(_ run: Text.Layout.Run, options: Text.Layout.DrawingOptions = .init()) {
        draw(run[run.startIndex ..< run.endIndex], options: options)
    }

    public func draw(_ slice: Text.Layout.RunSlice, options: Text.Layout.DrawingOptions = .init()) {
        guard let drawn = slice.run._finchLine else { return }
        draw(options, [(drawn, slice.run.index, slice.indices, slice.run.lineOrigin)])
    }
}

// MARK: - Renderers

@available(OpenSwiftUI_v5_0, *)
public protocol TextRenderer: Animatable {
    func draw(layout: Text.Layout, in ctx: inout GraphicsContext)

    @available(OpenSwiftUI_v6_0, *)
    func sizeThatFits(proposal: ProposedViewSize, text: TextProxy) -> CGSize

    @available(OpenSwiftUI_v6_0, *)
    var displayPadding: EdgeInsets { get }
}

@available(OpenSwiftUI_v5_0, *)
extension TextRenderer {
    @available(OpenSwiftUI_v6_0, *)
    public func sizeThatFits(proposal: ProposedViewSize, text: TextProxy) -> CGSize {
        text.sizeThatFits(proposal)
    }

    @available(OpenSwiftUI_v6_0, *)
    public var displayPadding: EdgeInsets { EdgeInsets() }
}

private final class _FinchTextRendererBox<Renderer>: TextRendererBoxBase where Renderer: TextRenderer {
    let renderer: Renderer

    init(renderer: Renderer, environment: EnvironmentValues) {
        self.renderer = renderer
        super.init(environment: environment)
    }

    override func draw(layout: Text.Layout, in context: inout GraphicsContext) { renderer.draw(layout: layout, in: &context) }
    override func sizeThatFits(proposal: ProposedViewSize, text: TextProxy) -> CGSize { renderer.sizeThatFits(proposal: proposal, text: text) }
    override var displayPadding: EdgeInsets { renderer.displayPadding }
}

@available(OpenSwiftUI_v5_0, *)
@frozen
public struct _TextRendererViewModifier<Renderer> where Renderer: TextRenderer {
    @usableFromInline
    var renderer: Renderer

    init(renderer: Renderer) {
        self.renderer = renderer
    }

    public typealias Body = Never

    fileprivate struct Box: Rule, AsyncAttribute {
        @Attribute var renderer: Renderer
        @Attribute var environment: EnvironmentValues

        var value: TextRendererBoxBase { _FinchTextRendererBox(renderer: renderer, environment: environment) }
    }
}

/// The renderer goes to the texts inside, where the innermost one is used.
@available(OpenSwiftUI_v5_0, *)
extension _TextRendererViewModifier: ViewModifier, PrimitiveViewModifier, MultiViewModifier {
    nonisolated public static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs,
                                             body: @escaping (_Graph, _ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        var inputs = inputs
        let renderer = Renderer.makeAnimatable(value: modifier[offset: { .of(&$0.renderer) }], inputs: inputs.base)
        inputs.textRenderer = WeakAttribute(Attribute(Box(renderer: renderer, environment: inputs.environment)))
        return body(_Graph(), inputs)
    }
}

@available(OpenSwiftUI_v5_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension View {
    nonisolated public func textRenderer<T>(_ renderer: T) -> some View where T: TextRenderer {
        modifier(_TextRendererViewModifier(renderer: renderer))
    }
}
