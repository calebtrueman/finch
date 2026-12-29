// SPDX-License-Identifier: MIT OR Apache-2.0
// SwiftUICore's value types: HDR and animated colours, corners, springs, fonts resolved, what is
// coded and how, line heights, and paths made, trimmed and cut.
import AppKit
import SwiftUI

printImage()
let env = EnvironmentValues()

func json<T: Encodable>(_ value: T) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    do { return String(decoding: try encoder.encode(value), as: UTF8.self) } catch { return "can't be encoded" }
}

func decoded<T: Codable>(_ value: T) -> T? { try? JSONDecoder().decode(T.self, from: JSONEncoder().encode(value)) }

func colors() {
    let color = Color.Resolved(red: 0.5, green: 0.25, blue: 1, opacity: 0.5)
    let hdr = Color.ResolvedHDR(color, headroom: 2)
    print(hdr, Color.ResolvedHDR(color), hdr == Color.ResolvedHDR(color), json(hdr), json(Color.ResolvedHDR(color)), decoded(hdr) == hdr)
    print(Color(hdr).resolveHDR(in: env), Color(hdr).headroom(4).resolveHDR(in: env), Color.red.headroom(3).resolveHDR(in: env),
          Color.red.resolveHDR(in: env), Color(hdr).headroom(nil).resolveHDR(in: env), Color(hdr).resolve(in: env))
    print(Color.red.exposureAdjust(1).resolveHDR(in: env), Color.red.exposureAdjust(1).resolve(in: env), Color.red.exposureAdjust(1),
          Color.red.headroom(3), Color.red.headroom(nil), Color(hdr))
    print(Color.red.headroom(3).opacity(0.5).resolveHDR(in: env), Color.red.headroom(2).exposureAdjust(1).resolveHDR(in: env),
          Color.red.headroom(3) == Color.red.headroom(3))
    for (r, g, b, a) in [(1, 0, 0, 1), (0, 1, 0, 1), (0, 0, 1, 1), (1, 1, 1, 0.5), (0.001, 0, 0, 1), (-1, 0, 0, 1), (2, 0, 0, 1), (1, 1, 1, 0)] as [(Float, Float, Float, Float)] {
        let resolved = Color.Resolved(colorSpace: .sRGBLinear, red: r, green: g, blue: b, opacity: a)
        let v = resolved.animatableData
        var half = resolved, data = v
        data.scale(by: 0.5)
        half.animatableData = data
        compare("animates \(r) \(g) \(b) \(a)", "\(v.first) \(v.second.first) \(v.second.second.first) \(v.second.second.second) half \(half.linearRed) \(half.linearGreen) \(half.linearBlue) \(half.opacity)", within: 0.001)
    }
}

func corners() {
    print(Edge.Corner.allCases, Edge.Corner.Set.top, Edge.Corner.Set.all, Edge.Corner.Set.none, Edge.Corner.Set.trailing)
    print([Edge.Corner.Set.none, .topLeading, .topTrailing, .bottomLeading, .bottomTrailing, .all, .leading, .trailing, .bottom, .top].map(\.rawValue),
          Edge.Corner.Set.top.contains(.topLeading), Edge.Corner.Set(.bottomLeading).rawValue)
    print([Edge.Corner.Style.fixed(3), .concentric, .concentric(minimum: 4), .concentric(minimum: .concentric), 5].map {
        "\($0 == .concentric(minimum: 4)) \($0.animatableData.magnitudeSquared)"
    })
    let insets = RectangleCornerInsets(topLeading: CGSize(width: 1, height: 2), topTrailing: CGSize(width: 3, height: 4),
                                       bottomLeading: CGSize(width: 5, height: 6), bottomTrailing: CGSize(width: 7, height: 8))
    for edges: Edge.Set in [.all, .top, .leading, .bottom, .trailing, .horizontal, .vertical, [.top, .leading], []] {
        print(edges.rawValue, EdgeInsets(top: 1, leading: 2, bottom: 3, trailing: 4).inset(by: insets, edges: edges))
    }
}

@MainActor func animations() {
    let spring = Spring(duration: 0.5, bounce: 0.2)
    compare("spring", "\(spring.settlingDuration(fromValue: 0.0, toValue: 10, initialVelocity: 0, epsilon: 0.01)) \(spring.value(fromValue: 0.0, toValue: 10, initialVelocity: 3, time: 0.1)) \(spring.velocity(fromValue: 0.0, toValue: 10, initialVelocity: 3, time: 0.1)) \(spring.force(fromValue: 0.0, toValue: 10, position: 4, velocity: 2))", within: 1e-6)
    print(Animation.timingCurve(.easeInOut, duration: 2) == .easeInOut(duration: 2),
          Animation.spring(spring, blendDuration: 1) == .spring(response: 0.5, dampingFraction: 0.8, blendDuration: 1))
    print([ScrollPhase.idle, .tracking, .interacting, .decelerating, .animating].map { "\($0.debugDescription) \($0.isScrolling)" })
    var values = AnimatableValues(1.0, CGFloat(2), Float(3))
    values.scale(by: 2)
    print(values.value, values.magnitudeSquared, (values + values).value, (values - values) == .zero)
    let sizes = [ControlSize.small ... .large, .regular ... .regular, .large ... .extraLarge]
    print(ControlSize.mini < .small, ControlSize.extraLarge < .large)
    for size in ControlSize.allCases {
        for range in sizes { _ = Pixels(Size(name: "\(size) in \(range)").controlSize(range).controlSize(size).frame(width: 5, height: 5)) }
    }
}

var seen: Set<String> = []

struct Size: View {
    @Environment(\.controlSize) var size
    var name: String
    var body: some View {
        let _ = seen.insert(name).inserted ? print(name, size) : ()
        Color.red
    }
}

@MainActor func fonts() {
    let fonts: [(String, Font)] = [
        ("body", .body), ("title", .title), ("bold caption", .caption2.bold()), ("light", .system(size: 20, weight: .light)),
        ("monospaced", .body.monospaced()), ("italic", .body.italic()), ("small caps", .body.smallCaps()), ("tight", .body.leading(.tight)),
        ("condensed", .body.width(.condensed)), ("heavy", .body.weight(.heavy)), ("Helvetica", .custom("Helvetica", size: 14)),
        ("size", .body.pointSize(30)), ("scaled", .body.scaled(by: 2)), ("not bold", .body.bold().bold(false)),
        ("not italic", .body.italic().italic(false)), ("lower", .body.lowercaseSmallCaps(true)), ("upper", .body.uppercaseSmallCaps(true)),
        ("headline", .headline), ("headline not bold", .headline.bold(false)),
    ]
    for (name, font) in fonts {
        let r = font.resolve(in: env.fontResolutionContext)
        print(name, r.isBold, r.isItalic, r.pointSize, r.weight, r.width, r.leading, r.isMonospaced, r.isLowercaseSmallCaps, r.isUppercaseSmallCaps, r.isSmallCaps)
    }
    print(env.fontResolutionContext.debugDescription)
    let text = Text("one\ntwo\nthree").font(.custom("Helvetica", size: 20))
    let heights: [(String, AttributedString.LineHeight?)] = [
        // (the fonts' own heights are the fonts')
        ("normal", .normal), ("tight", .tight), ("loose", .loose), ("double", .multiple(factor: 2)),
        ("leading", .leading(increase: 5)), ("exact", .exact(points: 30)), ("small", .exact(points: 10)),
    ]
    for (name, height) in heights {
        print("line height", name, NSHostingView(rootView: text.lineHeight(height)).fittingSize,
              NSHostingView(rootView: Text("one").font(.custom("Times", size: 40)).lineHeight(height)).fittingSize)
    }
}

struct Coded<K: CodableAttributedStringKey>: Encodable {
    let value: K.Value
    func encode(to encoder: any Encoder) throws { try K.encode(value, to: encoder) }
}

struct Decoded<K: CodableAttributedStringKey>: Decodable {
    let value: K.Value
    init(from decoder: any Decoder) throws { value = try K.decode(from: decoder) }
}

func coding() {
    typealias A = AttributeScopes.SwiftUIAttributes
    func code<K: CodableAttributedStringKey>(_ key: K.Type, _ values: K.Value...) {
        for value in values {
            let text = json(Coded<K>(value: value))
            let back = try? JSONDecoder().decode(Decoded<K>.self, from: Data(text.utf8)).value
            print(text, back.map { json(Coded<K>(value: $0)) == text } ?? false)
        }
    }
    code(A.ForegroundColorAttribute.self, .red, Color(.sRGBLinear, red: 1, green: 0.5, blue: 0, opacity: 0.25), .primary.opacity(0.5), .accentColor)
    code(A.FontAttribute.self, .body, .title.bold(), .system(size: 12), .custom("Helvetica", size: 14), .caption.italic())
    code(A.UnderlineStyleAttribute.self, .single, .init(pattern: .dash, color: .red), .init(pattern: .dot), .init(pattern: .dashDotDot))
    print(json([UnitPoint(x: 0.25, y: 1)]), json([Angle.degrees(90)]), json(Font.TextStyle.allCases), decoded(UnitPoint.bottom) == .bottom,
          decoded(Font.TextStyle.title3) == .title3)
}

func describe(_ path: Path) -> String {
    func text(_ points: CGPoint...) -> String { points.map { String(format: "%.3f %.3f", $0.x, $0.y) }.joined(separator: " ") }
    var result: [String] = []
    path.forEach { element in
        switch element {
        case let .move(p): result.append("m " + text(p))
        case let .line(p): result.append("l " + text(p))
        case let .quadCurve(p, c): result.append("q " + text(c, p))
        case let .curve(p, c, d): result.append("c " + text(c, d, p))
        case .closeSubpath: result.append("h")
        }
    }
    return result.joined(separator: " ")
}

func paths() {
    let rect = CGRect(x: 10, y: 20, width: 200, height: 100)
    func path(_ name: String, _ path: Path, within tolerance: Double = 0.002) { compare("path " + name, describe(path), within: tolerance) }
    for style in [RoundedCornerStyle.circular, .continuous] {
        for (name, tl, bl, br, tr) in [("mixed", 10, 20, 30, 40), ("none", 0, 0, 0, 0), ("one", 10, 0, 0, 0), ("crowded", 80, 40, 80, 10),
                                       ("half", 50, 50, 50, 50), ("huge", 500, 70, 90, 60)] as [(String, CGFloat, CGFloat, CGFloat, CGFloat)] {
            path("\(name) \(style)", Path(roundedRect: rect, cornerRadii: .init(topLeading: tl, bottomLeading: bl, bottomTrailing: br, topTrailing: tr), style: style))
        }
        path("round \(style)", RoundedRectangle(cornerRadius: 40, style: style).path(in: rect))
        path("inset \(style)", RoundedRectangle(cornerRadius: 10, style: style).inset(by: 2).path(in: rect))
        path("oval corners \(style)", Path(roundedRect: rect, cornerSize: CGSize(width: 9, height: 5), style: style))
        path("capsule \(style)", Capsule(style: style).path(in: rect))
    }
    var lines = Path()
    lines.move(to: .zero)
    lines.addLine(to: CGPoint(x: 100, y: 0))
    lines.move(to: CGPoint(x: 0, y: 10))
    lines.addLine(to: CGPoint(x: 100, y: 10))
    lines.addQuadCurve(to: CGPoint(x: 200, y: 10), control: CGPoint(x: 150, y: 60))
    lines.addCurve(to: CGPoint(x: 300, y: 10), control1: CGPoint(x: 220, y: 90), control2: CGPoint(x: 280, y: -70))
    // (Apple measures lengths less closely)
    for (from, to) in [(0.1, 0.6), (0, 1), (0.5, 1), (0, 0.75), (-1, 0.2), (0.8, 2), (0.5, 0.5), (0.7, 0.5)] as [(CGFloat, CGFloat)] {
        path("rectangle \(from) to \(to)", Path(rect).trimmedPath(from: from, to: to), within: 0.5)
        path("lines \(from) to \(to)", lines.trimmedPath(from: from, to: to), within: 0.5)
    }
    path("ellipse", Path(ellipseIn: rect).trimmedPath(from: 0.3, to: 0.9), within: 0.5)
    path("moved", lines.offsetBy(dx: 5, dy: 6))
    var line = Path()
    print("point", line.currentPoint as Any, lines.currentPoint as Any)
    line.move(to: CGPoint(x: 0, y: 50))
    line.addLine(to: CGPoint(x: 300, y: 50))
    path("line inside", line.lineIntersection(Path(rect)))
    path("line outside", line.lineSubtraction(Path(rect)))
    line.addRoundedRect(in: rect, cornerRadii: .init(topLeading: 5, bottomTrailing: 8), style: .circular, transform: .init(translationX: 1, y: 2))
    path("added", line)
}

/// An app's own style that is a colour with a headroom.
struct Bright: ShapeStyle, Hashable {
    var headroom: Float
    func resolve(in environment: EnvironmentValues) -> Color.ResolvedHDR {
        Color.ResolvedHDR(Color.Resolved(red: 1, green: 0.5, blue: 0.25), headroom: headroom)
    }
}

struct Shift: GeometryEffect, Equatable {
    var offset: CGFloat
    var animatableData: CGFloat { get { offset } set { offset = newValue } }
    func effectValue(size: CGSize) -> ProjectionTransform { ProjectionTransform(CGAffineTransform(translationX: offset, y: 0)) }
}

@MainActor func pieces() {
    let env = EnvironmentValues()
    print("own style", Color(Bright(headroom: 2)).resolveHDR(in: env), Color(Bright(headroom: 2)) == Color(Bright(headroom: 2)), Color(Bright(headroom: 2)) == Color(Bright(headroom: 3)))
    print("materials", type(of: Material.ultraThick), type(of: Color.red.opacity(0.5) as any ShapeStyle))
    let effect = Shift(offset: 30).ignoredByLayout()
    print("ignored", type(of: effect)._affectsLayout, Shift._affectsLayout, effect.animatableData, effect.effectValue(size: .zero).m31, effect == Shift(offset: 30).ignoredByLayout())
    nonisolated(unsafe) var frames: [String: CGRect] = [:]
    func reader(_ name: String) -> some View {
        GeometryReader { proxy in
            let _ = frames[name] = proxy.frame(in: .named("all"))
            Color.clear
        }.frame(width: 10, height: 10)
    }
    let view = NSHostingView(rootView: VStack(spacing: 0) {
        reader("moved").modifier(Shift(offset: 30))
        reader("ignored").modifier(Shift(offset: 30).ignoredByLayout())
    }.coordinateSpace(.named("all")))
    view.frame = CGRect(x: 0, y: 0, width: 10, height: 20)
    view.layoutSubtreeIfNeeded()
    print("frames", frames["moved"] as Any, frames["ignored"] as Any)
    check("half red", Rectangle().fill(HierarchicalShapeStyle.primary.opacity(0.5)).frame(width: 10, height: 10), [(5, 5)])
    var text = AttributedString("one")
    text.alignment = .center
    text.lineHeight = .loose
    print("paragraph", text.alignment as Any, text.lineHeight == .loose, text.runs.first?.swiftUI.alignment as Any)
}

func contents() {
    let square = CGRect(x: 0, y: 0, width: 10, height: 10)
    var two = Path(square)
    two.addPath(Path(square.offsetBy(dx: 20, dy: 0)))
    var ring = Path(square)
    ring.addRect(square.insetBy(dx: 3, dy: 3))
    var triangle = Path()
    triangle.addLines([CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 0, y: 10)])
    for (name, path) in [("none", Path()), ("square", Path(square)), ("circle", Path(ellipseIn: square)), ("round", Path(roundedRect: square, cornerRadius: 5)), ("two", two), ("ring", ring), ("triangle", triangle), ("moved", two.applying(.init(translationX: 5, y: 0)))] {
        let points = [CGPoint(x: 5.5, y: 4), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 9, y: 9), CGPoint(x: 16, y: 5), CGPoint(x: 24, y: 5)]
        print("contents \(name)", points.map { path.contains($0) ? 1 : 0 }, points.map { path.contains($0, eoFill: true) ? 1 : 0 })
    }
}

MainActor.assumeIsolated {
    contents()
    colors()
    pieces()
    corners()
    animations()
    fonts()
    coding()
    paths()
}
