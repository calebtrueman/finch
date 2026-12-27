// SPDX-License-Identifier: MIT OR Apache-2.0
// Containers' contents: views' subviews and sections as collections, the values they carry and
// their layout, corners concentric with the container's, and images tiled in shapes.
import AppKit
import SwiftUI

printImage()

extension ContainerValues {
    @Entry var number = 0
    @Entry var name = "-"
}

var printed: Set<String> = []

/// Prints a line once: how often a body runs is each framework's own.
func say(_ parts: Any...) {
    let line = parts.map { "\($0)" }.joined(separator: " ")
    if printed.insert(line).inserted { print(line) }
}

@MainActor func size(_ name: String, _ view: some View) {
    print(name, NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 1000, height: 1000)))
}

struct Two: View {
    var body: some View {
        Color.red.frame(width: 10, height: 10)
        Color.blue.frame(width: 20, height: 5)
    }
}

/// Says what it's given to lay out.
struct Row: Layout {
    var name: String

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        say(name, subviews.map { "\($0.priority) \($0.containerValues.number) \($0.sizeThatFits(.unspecified))" })
        return .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {}
}

@MainActor func subviews() {
    let content = Group {
        Color.red.frame(width: 10, height: 10).containerValue(\.number, 5)
        Two()
        ForEach(0 ..< 3) { i in
            Color.green.frame(width: CGFloat(i + 1), height: 7).containerValue(\.number, i).containerValue(\.name, "each \(i)")
        }
        if true { Color.pink.frame(width: 4, height: 4) }
        EmptyView()
    }
    size("group", Group(subviews: content) { subviews in
        let _ = say(subviews.count, subviews.map(\.containerValues.number), subviews.map(\.containerValues.name),
                    Set(subviews.map(\.id)).count, subviews.isEmpty, subviews[1 ... 2].count)
        HStack(spacing: 0) { subviews }
    })
    size("first and rest", Group(subviews: content) { subviews in
        HStack(spacing: 0) {
            if let first = subviews.first { first.padding(3) }
            subviews.dropFirst(4)
        }
    })
    size("slice", Group(subviews: content) { subviews in HStack(spacing: 0) { subviews[2...] } })
    size("each", HStack(spacing: 0) {
        ForEach(subviews: content) { subview in
            let _ = say("each", subview.containerValues.number, subview.containerValues.name)
            subview.padding(1)
        }
    })
    size("a stack is one", Group(subviews: HStack(spacing: 0) { content }) { subviews in
        let _ = say("stack", subviews.count)
        subviews
    })
    size("again", Group(subviews: Group(subviews: content) { $0 }) { subviews in
        let _ = say("again", subviews.map(\.containerValues.number))
        subviews
    })
    size("over", Group(subviews: Group { content }.containerValue(\.number, 9)) { subviews in
        let _ = say("over", subviews.map(\.containerValues.number))
        subviews
    })
    let pair = Group {
        Color.red.frame(width: 1, height: 1).layoutPriority(3).containerValue(\.number, 5)
        Color.red.frame(width: 2, height: 1).containerValue(\.number, 6)
    }
    size("direct", Row(name: "direct") { pair })
    size("collection", Group(subviews: pair) { subviews in Row(name: "collection") { subviews } })
    size("singly", Group(subviews: pair) { subviews in Row(name: "singly") { ForEach(subviews) { $0 } } })
    size("value set again", Group(subviews: pair) { subviews in
        Row(name: "set") {
            subviews[0]
            subviews[1].containerValue(\.number, 8)
        }
    })
    size("padded", Group(subviews: pair) { subviews in
        Row(name: "padded") {
            subviews[0].padding(1)
            subviews[1]
        }
    })
}

@MainActor func sections() {
    let content = Group {
        Color.gray.frame(width: 1, height: 1)
        Section("Title") {
            Color.red.frame(width: 10, height: 3)
            Color.red.frame(width: 11, height: 3)
        }.containerValue(\.number, 7)
        Color.gray.frame(width: 2, height: 1)
        Color.gray.frame(width: 3, height: 1)
        Section {
            Color.blue.frame(width: 5, height: 5)
        } header: {
            Color.black.frame(width: 6, height: 6)
            Color.black.frame(width: 6, height: 6)
        } footer: {
            Color.white.frame(width: 7, height: 7)
        }
        Section {}
        ForEach(0 ..< 2) { i in
            Section {
                Color.orange.frame(width: CGFloat(i), height: 1).containerValue(\.number, i)
            } footer: {
                Color.white.frame(width: 3, height: 3)
            }
        }
    }
    func describe(_ section: SectionConfiguration) -> String {
        "\(section.header.count)/\(section.content.count)/\(section.footer.count) \(section.containerValues.number) \(section.content.map(\.containerValues.number))"
    }
    size("sections", Group(sections: content) { sections in
        let _ = say(sections.count, sections.map(describe), Set(sections.map(\.id)).count)
        VStack(spacing: 0) { ForEach(sections) { section in HStack(spacing: 0) { section.content; section.footer } } }
    })
    size("each section", VStack(spacing: 0) { ForEach(sections: content) { $0.content } })
    size("no sections", Group(sections: Two()) { sections in
        let _ = say("none", sections.map(describe))
        ForEach(sections) { $0.content }
    })
    size("nothing", Group(sections: EmptyView()) { sections in
        let _ = say("empty", sections.count)
        Color.red.frame(width: 3, height: 3)
    })
    size("in a section", Group(sections: Section {
        Section { Two() } header: { Color.red.frame(width: 1, height: 1) }
        Two()
    } header: { Text("x") }) { sections in
        let _ = say("nested", sections.map(describe))
        Color.red.frame(width: 3, height: 3)
    })
}

/// A shape that says where its corners leave its sides.
struct Measured<S: Shape>: Shape {
    var shape: S
    var name: String

    nonisolated func path(in rect: CGRect) -> Path {
        let path = shape.path(in: rect), b = path.boundingRect
        var points: [CGPoint] = []
        path.forEach { element in
            switch element {
            case let .move(p), let .line(p), let .curve(p, _, _), let .quadCurve(p, _): points.append(p)
            default: break
            }
        }
        func reach(_ y: CGFloat, _ from: (CGPoint) -> CGFloat) -> String {
            String(format: "%.2f", points.filter { abs($0.y - y) < 0.01 }.map(from).min() ?? -1)
        }
        say(name, rect.size, reach(b.minY) { $0.x - b.minX }, reach(b.minY) { b.maxX - $0.x }, reach(b.maxY) { $0.x - b.minX },
            reach(b.maxY) { b.maxX - $0.x }, points.count)
        return path
    }
}

@MainActor func concentric() {
    func draw(_ name: String, _ shape: some Shape = ConcentricRectangle(), insets: EdgeInsets = EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10),
              in container: some InsettableShape = RoundedRectangle(cornerRadius: 30, style: .circular)) {
        _ = Pixels(Measured(shape: shape, name: name).padding(insets).frame(width: 200, height: 100).containerShape(container))
    }
    func draw(_ name: String, _ shape: ConcentricRectangle, round container: some RoundedRectangularShape) {
        _ = Pixels(Measured(shape: shape, name: name).padding(10).frame(width: 200, height: 100).containerShape(container))
    }
    for (name, shape) in [("alone", ConcentricRectangle()), ("alone, 8", ConcentricRectangle(corners: 8)),
                          ("alone, at least 6", ConcentricRectangle(corners: .concentric(minimum: 6)))] {
        _ = Pixels(Measured(shape: shape, name: name).frame(width: 100, height: 50))
    }
    let uneven = UnevenRoundedRectangle(topLeadingRadius: 40, bottomLeadingRadius: 10, bottomTrailingRadius: 20, topTrailingRadius: 30)
    draw("fixed", ConcentricRectangle(corners: 12), round: RoundedRectangle(cornerRadius: 30))
    draw("too big", ConcentricRectangle(corners: 100), round: RoundedRectangle(cornerRadius: 30))
    draw("mixed", ConcentricRectangle(topLeadingCorner: 4, topTrailingCorner: .concentric, bottomLeadingCorner: .concentric(minimum: 25),
                                      bottomTrailingCorner: 0), round: RoundedRectangle(cornerRadius: 30))
    draw("uneven", ConcentricRectangle(), round: uneven)
    draw("uniform", ConcentricRectangle(corners: .concentric, isUniform: true), round: uneven)
    draw("top and bottom", ConcentricRectangle(uniformTopCorners: .concentric, uniformBottomCorners: .concentric), round: uneven)
    draw("sides", ConcentricRectangle(uniformLeadingCorners: .concentric, uniformTrailingCorners: .concentric), round: uneven)
    draw("capsule", ConcentricRectangle(), round: Capsule())
    draw("circle", ConcentricRectangle(), round: Circle())
    draw("rectangle", ConcentricRectangle(), round: Rectangle())
    for inset in [0, 25, 35] as [CGFloat] {
        _ = Pixels(Measured(shape: ConcentricRectangle(), name: "inset \(inset)").padding(inset).frame(width: 200, height: 100)
            .containerShape(RoundedRectangle(cornerRadius: 30)))
    }
    _ = Pixels(Measured(shape: ConcentricRectangle(), name: "corner").frame(width: 50, height: 40).position(x: 40, y: 30)
        .frame(width: 200, height: 100).containerShape(RoundedRectangle(cornerRadius: 30)))
    draw("another shape", in: Ellipse())
    draw("relative", ContainerRelativeShape(), in: RoundedRectangle(cornerRadius: 30))
    let size = CGSize(width: 10, height: 20)
    for (name, corners) in [("rounded", RoundedRectangle(cornerRadius: 7).corners(in: size)), ("rectangle", Rectangle().corners(in: nil)),
                            ("capsule", Capsule().corners(in: size)), ("any capsule", Capsule().corners(in: nil)),
                            ("circle", Circle().corners(in: size)), ("uneven", uneven.corners(in: size))] {
        print("corners", name, corners.map { c in
            [c.topLeading, c.topTrailing, c.bottomLeading, c.bottomTrailing].map(\.animatableData.magnitudeSquared)
        } ?? [])
    }
}

@MainActor func images() {
    let tile = Image(size: CGSize(width: 10, height: 10), label: nil, opaque: false, colorMode: .nonLinear) { context in
        context.fill(Path(CGRect(x: 0, y: 0, width: 5, height: 10)), with: .color(Color(.sRGB, red: 1, green: 0, blue: 0)))
        context.fill(Path(CGRect(x: 5, y: 5, width: 5, height: 5)), with: .color(Color(.sRGB, red: 0, green: 0, blue: 1)))
    }
    let points = [(2, 2), (7, 2), (7, 7), (12, 2), (17, 7), (22, 12), (27, 17)]
    check("drawn", tile, points)
    check("drawn as a template", tile.renderingMode(.template), points)
    check("drawn with edges", tile.resizable(capInsets: EdgeInsets(top: 2, leading: 2, bottom: 6, trailing: 2)).frame(width: 20, height: 20),
          [(2, 2), (15, 2), (15, 12), (2, 12), (15, 17), (19, 19)])
    check("drawn repeated", tile.resizable(resizingMode: .tile).frame(width: 30, height: 20), points)
    check("arrow", Image(systemName: "arrow.up").resizable().frame(width: 20, height: 20), [(10, 10), (1, 1), (18, 1), (1, 18), (18, 18)], within: 60)
    let bitmap = CGContext(data: nil, width: 10, height: 10, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    bitmap.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    bitmap.fill(CGRect(x: 0, y: 0, width: 5, height: 10))
    bitmap.fill(CGRect(x: 5, y: 0, width: 5, height: 5))
    let image = bitmap.makeImage()!
    for orientation in Image.Orientation.allCases {
        check("orientation \(orientation)", Image(decorative: image, scale: 1, orientation: orientation), [(2, 2), (7, 2), (2, 7), (7, 7)])
    }
    check("tiled", Rectangle().fill(ImagePaint(image: tile)).frame(width: 30, height: 20), points)
    check("tiled style", Rectangle().fill(.image(tile, scale: 2)).frame(width: 30, height: 20), points)
    check("tiled part", Rectangle().fill(ImagePaint(image: tile, sourceRect: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)))
        .frame(width: 30, height: 20), points)
}

MainActor.assumeIsolated {
    subviews()
    sections()
    concentric()
    images()
}
