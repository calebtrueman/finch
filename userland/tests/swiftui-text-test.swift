// SPDX-License-Identifier: MIT OR Apache-2.0
// SwiftUI's text beyond drawing it: text renderers and the layouts they are given (lines, runs,
// slices, their bounds, characters and attributes), what they draw, and the layouts' preference;
// and attributed text formatting: what definitions and constraints make of text, in text editors too.
// Set in Liberation Sans (registered from its file); drawings are compared with Apple's measurements.
import AppKit
import SwiftUI

printImage()

let red = Color(.sRGB, red: 1, green: 0, blue: 0), blue = Color(.sRGB, red: 0, green: 0, blue: 1)
let face = Font.custom("Liberation Sans", size: 20)

for file in ["LiberationSans-Regular.ttf", "LiberationSans-Bold.ttf"] {
    let folders = ["/usr/local/share/finch/test-fonts", "build/root/System/Library/Fonts", "/System/Library/Fonts"]
    guard let path = folders.map({ "\($0)/\(file)" }).first(where: FileManager.default.fileExists(atPath:)) else { fatalError("no \(file)") }
    CTFontManagerRegisterFontsForURL(URL(fileURLWithPath: path) as CFURL, .process, nil)
}

struct Mark: TextAttribute { var name: String }
struct Other: TextAttribute {}

func f(_ value: CGFloat) -> String { String(format: "%.2f", value == 0 ? 0 : value) }
func f(_ rect: CGRect) -> String { "[\(f(rect.minX)) \(f(rect.minY)) \(f(rect.width)) \(f(rect.height))]" }
func f(_ bounds: Text.Layout.TypographicBounds) -> String {
    "(\(f(bounds.origin.x)) \(f(bounds.origin.y))) w \(f(bounds.width)) a \(f(bounds.ascent)) d \(f(bounds.descent)) l \(f(bounds.leading)) \(f(bounds.rect))"
}

/// Layouts as last drawn, by name.
nonisolated(unsafe) var described: [String: [String]] = [:]

/// Describes a layout, and draws it.
struct Describer: TextRenderer {
    var name: String

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout { context.draw(line) }
        var lines = ["\(name): \(layout.count) lines, truncated \(layout.isTruncated), equal \(layout == layout) \(layout.first == layout.last)"]
        let start = layout.first?.first?.characterIndices.first
        for line in layout {
            lines.append("  line at \(f(line.origin.x)) \(f(line.origin.y)): \(f(line.typographicBounds)), \(line.count) runs")
            for run in line {
                let characters = run.characterIndices.map { start!.distance(to: $0) }
                lines.append("    run \(f(run.typographicBounds)) \(run.layoutDirection), mark \(run[Mark.self]?.name ?? "-") \(run[Other.self] != nil), characters \(characters)")
                if let first = run.first, let last = run.last {
                    lines.append("      first \(f(first.typographicBounds)) last \(f(last.typographicBounds)) \(first.characterIndices.count) \(first[Mark.self]?.name ?? "-")")
                }
                if run.count > 3 {
                    let slice = run[1..<3]
                    lines.append("      slice \(f(slice.typographicBounds)) \(slice.count) \(slice.startIndex) \(slice.indices) \(slice == run[1..<3]) \(slice == run[0..<3]) \(f(slice[2..<3].typographicBounds)) \(slice.map { f($0.typographicBounds.origin.x) })")
                }
            }
        }
        described[name] = lines
    }
}

/// Prints what it is asked, and answers something else.
struct Sizer: TextRenderer {
    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        context.fill(Path(CGRect(x: -5, y: -5, width: 4, height: 4)), with: .color(blue))
        for line in layout { context.draw(line) }
    }

    func sizeThatFits(proposal: ProposedViewSize, text: TextProxy) -> CGSize {
        let size = text.sizeThatFits(proposal)
        return CGSize(width: size.width + 30, height: size.height + 10)
    }

    var displayPadding: EdgeInsets { EdgeInsets(top: 5, leading: 5, bottom: 5, trailing: 5) }
}

struct Closure: TextRenderer {
    var body: (Text.Layout, inout GraphicsContext) -> Void
    func draw(layout: Text.Layout, in context: inout GraphicsContext) { body(layout, &context) }
}

struct Fade: TextRenderer, Animatable {
    var amount: Double
    var animatableData: Double { get { amount } set { amount = newValue } }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        context.opacity = amount
        for line in layout { context.draw(line) }
    }
}

/// How much of each colour a view has, where its ink is.
/// How much red, blue and any ink the text has where nothing is changed: both systems' glyphs
/// weigh a little differently, so drawings are measured in parts of it.
nonisolated(unsafe) var whole = [0.0, 0.0, 0.0]

/// Where a drawing is, and its ink in hundredths of the text's (or as it is, for shapes).
@MainActor func ink<V: View>(_ name: String, _ view: V, shapes: Bool = false) {
    let pixels = Pixels(view)
    var left = pixels.width, right = 0, top = pixels.height, bottom = 0, sum = [0.0, 0.0, 0.0]
    for y in 0..<pixels.height {
        for x in 0..<pixels.width where pixels[x, y][3] > 40 {
            (left, right, top, bottom) = (min(left, x), max(right, x), min(top, y), max(bottom, y))
            sum[0] += Double(pixels[x, y][0]) / 255
            sum[1] += Double(pixels[x, y][2]) / 255
            sum[2] += Double(pixels[x, y][3]) / 255
        }
    }
    compare(name + " place", "\(pixels.width) \(pixels.height) \(left) \(right) \(top) \(bottom)", within: 1.01)
    if name == "plain" { whole = sum }
    let values = shapes ? sum : zip(sum, whole).map { $0 / $1 * 100 }
    compare(name + " ink", values.map { String(format: "%.1f", $0) }.joined(separator: " "), within: shapes ? sum[2] * 0.05 : 5)
}

@MainActor func draws(_ text: some View) { _ = Pixels(text) }

func say(_ names: String...) {
    guard !measuring else { return }
    for name in names { print((described[name] ?? ["\(name): not drawn"]).joined(separator: "\n")) }
}

@MainActor func layouts() {
    let two = Text("Hello ").foregroundStyle(red) + Text("world").foregroundStyle(blue).customAttribute(Mark(name: "w"))
    draws(two.font(face).textRenderer(Describer(name: "one line")))
    draws(Text("The quick brown fox jumps over the lazy dog").font(face).frame(width: 120).textRenderer(Describer(name: "wrapped")))
    draws(Text("The quick brown fox\njumps").font(face).multilineTextAlignment(.center).textRenderer(Describer(name: "centred")))
    draws(Text("The quick brown fox jumps over").font(face).lineLimit(1).frame(width: 120).textRenderer(Describer(name: "truncated")))
    draws(Text("a\n\nb").font(face).textRenderer(Describer(name: "empty line")))
    draws(Text("a\nb").font(face).lineSpacing(6).textRenderer(Describer(name: "spaced")))
    draws(Text("inner").customAttribute(Mark(name: "in")).customAttribute(Mark(name: "out")).customAttribute(Other()).font(face)
        .textRenderer(Describer(name: "attributes")))
    draws(Text("שלום ab").font(face).textRenderer(Describer(name: "both ways")))
    draws(Text("padded").font(face).padding(10).textRenderer(Describer(name: "padded")))
    draws(VStack { Text("one").font(face); Text("two").font(face) }.textRenderer(Describer(name: "outer")).textRenderer(Describer(name: "outermost")))
    say("one line", "wrapped", "centred", "truncated", "empty line", "spaced", "attributes", "both ways", "padded", "outer", "outermost")
}

@MainActor func drawings() {
    let text = Text("Hello ").foregroundStyle(red) + Text("world").foregroundStyle(blue)
    let words = text.font(face).padding(20)
    ink("plain", words)
    ink("lines", words.textRenderer(Closure { layout, context in for line in layout { context.draw(line) } }))
    ink("runs", words.textRenderer(Closure { layout, context in for line in layout { for run in line { context.draw(run) } } }))
    ink("glyphs", words.textRenderer(Closure { layout, context in for line in layout { for run in line { for glyph in run { context.draw(glyph) } } } }))
    let lines = Text("two lines\nof").foregroundStyle(red).font(face)
    ink("leading", lines)
    ink("centred", lines.multilineTextAlignment(.center))
    ink("trailing", lines.multilineTextAlignment(.trailing))
    ink("nothing", words.textRenderer(Fade(amount: 0)))
    ink("first run", words.textRenderer(Closure { layout, context in context.draw(layout[0][0]) }))
    ink("every other glyph", words.textRenderer(Closure { layout, context in
        for run in layout[0] { for (index, glyph) in run.enumerated() where index % 2 == 0 { context.draw(glyph) } }
    }))
    ink("moved", words.textRenderer(Closure { layout, context in
        for (index, run) in layout[0].enumerated() {
            var copy = context
            copy.translateBy(x: 0, y: Double(index) * 3)
            copy.draw(run)
        }
    }))
    ink("cut", words.textRenderer(Closure { layout, context in
        context.translateBy(x: 0, y: 40)
        context.draw(layout[0])
    }))
    ink("faint", words.textRenderer(Fade(amount: 0.5)))
    ink("scaled", words.textRenderer(Closure { layout, context in
        context.scaleBy(x: 0.5, y: 0.5)
        for line in layout { context.draw(line, options: .disablesSubpixelQuantization) }
    }))
    ink("sized", text.font(face).background(red.opacity(0.2)).padding(10).textRenderer(Sizer()), shapes: true)
    ink("behind", words.textRenderer(Closure { layout, context in
        for line in layout { context.fill(Path(line.typographicBounds.rect), with: .color(red)); context.draw(line) }
    }), shapes: true)
    ink("underlined", Text("under").underline().foregroundStyle(red).font(face).padding(10)
        .textRenderer(Closure { layout, context in for line in layout { for run in line { context.draw(run[0..<2]) } } }))
}

struct Reader: View {
    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 10)
            Text("one two").font(face)
            Text("three").font(face)
        }
        .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
            GeometryReader { proxy in
                let _ = described["key"] = layouts.map {
                    "layout at \(f(proxy[$0.origin].x)) \(f(proxy[$0.origin].y)): \($0.layout.count) lines \(f($0.layout[0].typographicBounds.rect))"
                }
                Color.clear
            }
        }
    }
}

// MARK: - Attributed text formatting

typealias SwiftUIScope = AttributeScopes.SwiftUIAttributes

/// Titles are red, and nothing else is blue.
struct Reds: AttributedTextValueConstraint {
    typealias Scope = SwiftUIScope
    typealias AttributeKey = SwiftUIScope.ForegroundColorAttribute
    func constrain(_ container: inout Attributes) {
        if container.font != nil {
            container.foregroundColor = .red
        } else if container.foregroundColor == .blue {
            container.foregroundColor = nil
        }
    }
}

/// What is red is spaced out.
struct Kerns: AttributedTextValueConstraint {
    typealias Scope = SwiftUIScope
    typealias AttributeKey = SwiftUIScope.KerningAttribute
    func constrain(_ container: inout Attributes) { container.kern = container[SwiftUIScope.ForegroundColorAttribute.self] == .red ? 3 : container.kern }
}

struct RedsFirst: AttributedTextFormattingDefinition {
    var body: some AttributedTextFormattingDefinition<SwiftUIScope> {
        Reds()
        Kerns()
        ValueConstraint(for: \.underlineStyle, values: [nil, .single], default: .single)
    }
}

struct KernsFirst: AttributedTextFormattingDefinition {
    var body: some AttributedTextFormattingDefinition<SwiftUIScope> { Kerns(); Reds() }
}

struct Colors: AttributeScope { let foregroundColor: SwiftUIScope.ForegroundColorAttribute }

struct Greens: AttributedTextFormattingDefinition {
    var fallback: Color? = .green
    var body: some AttributedTextFormattingDefinition<Colors> { ValueConstraint(for: \.foregroundColor, values: [.green, nil], default: fallback) }
}

struct Choice: AttributedTextFormattingDefinition {
    var reds: Bool, kerns: Bool
    var body: some AttributedTextFormattingDefinition<SwiftUIScope> {
        if reds { Reds() } else { AttributedTextFormatting.EmptyDefinition<SwiftUIScope>() }
        if kerns { Kerns() }
    }
}

func runs(_ text: AttributedString) -> [String] {
    text.runs.map { run in
        let has = [("font", run.font != nil), ("link", run.link != nil), ("intent", run.inlinePresentationIntent != nil), ("expansion", run.appKit.expansion != nil)]
        return "\(String(text[run.range].characters)):\(run.foregroundColor.map { "\($0)" } ?? "-") \(run.kern.map { "\($0)" } ?? "-") \(run.underlineStyle == nil ? "-" : run.underlineStyle == .single ? "single" : "other") \(has.filter(\.1).map(\.0))"
    }
}

let sample: AttributedString = {
    var text = AttributedString("one ")
    text += AttributedString("two ", attributes: AttributeContainer().font(.title).foregroundColor(.blue))
    text += AttributedString("three", attributes: AttributeContainer().foregroundColor(.blue).link(URL(string: "a:b")!))
    var last = AttributedString(" four", attributes: AttributeContainer().underlineStyle(Text.LineStyle(pattern: .dash)))
    last.inlinePresentationIntent = .emphasized
    last.appKit.expansion = 2
    return text + last
}()

func constrained(_ definition: some AttributedTextFormattingDefinition) -> [String] {
    var text = sample
    definition.constrain(&text)
    return runs(text)
}

nonisolated(unsafe) var bound = AttributedString()

struct Editor<Definition: AttributedTextFormattingDefinition>: View {
    @State var text = sample
    var definition: Definition

    var body: some View {
        let _ = bound = text
        TextEditor(text: $text).attributedTextFormattingDefinition(definition)
    }
}

@MainActor func edited(_ name: String, _ definition: some AttributedTextFormattingDefinition) {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: Editor(definition: definition))
    func turn() {
        for _ in 0..<3 {
            window.contentView!.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
        }
    }
    func find(_ view: NSView) -> NSTextView? { (view as? NSTextView) ?? view.subviews.lazy.compactMap(find).first }
    turn()
    guard let view = find(window.contentView!) else { return print(name, "no text view") }
    print(name, "the binding's text is as it was", bound == sample)
    view.insertText("X", replacementRange: NSRange(location: 6, length: 0))
    turn()
    print(name, "edited", runs(bound))
}

@MainActor func formatting() {
    print("reds first", constrained(RedsFirst()))
    print("kerns first", constrained(KernsFirst()))
    print("greens", constrained(Greens()))
    print("a default that isn't allowed", constrained(Greens(fallback: .red)))
    for (reds, kerns) in [(true, true), (true, false), (false, true), (false, false)] { print("choice", reds, kerns, constrained(Choice(reds: reds, kerns: kerns))) }
    print("nil", constrained(nil as RedsFirst?), "any", constrained(AttributedTextFormatting.AnyDefinition(RedsFirst())) == constrained(RedsFirst()))
    var container = AttributeContainer().font(.body).foregroundColor(.blue).link(URL(string: "a:b")!)
    RedsFirst().constrain(&container)
    print("container", container.foregroundColor as Any, container.kern as Any, container.link as Any)
    Greens().constrain(&container)
    print("container", container.foregroundColor as Any, container.kern as Any, container.link as Any)
    let a = AttributedTextFormatting.ValueConstraint(for: \Colors.foregroundColor, values: [.green], default: .green)
    let b = AttributedTextFormatting.ValueConstraint(for: \Colors.foregroundColor, values: [.green], default: .red)
    print("equal", a == a, a == b, a.hashValue == a.hashValue)
    edited("greens", Greens())
    edited("reds", RedsFirst())
}

MainActor.assumeIsolated {
    if !measuring { formatting() }
    layouts()
    drawings()
    draws(Reader())
    say("key")
}
