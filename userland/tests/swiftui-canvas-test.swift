// SPDX-License-Identifier: MIT OR Apache-2.0
// Canvas and GraphicsContext, drawn offscreen by ImageRenderer: shadings, transforms, clips,
// layers, filters, blend modes, images, text and symbols, and that a copied context's changes
// are its own. Pixels are compared with Apple's measured ones, within a tolerance.
import AppKit
import SwiftUI

printImage()

let red = Color(.sRGB, red: 1, green: 0, blue: 0), green = Color(.sRGB, red: 0, green: 1, blue: 0)
let blue = Color(.sRGB, red: 0, green: 0, blue: 1), orange = Color(.sRGB, red: 0.8, green: 0.3, blue: 0.1)

@MainActor func canvas(_ name: String, _ points: [(Int, Int)], within tolerance: Double = tolerance,
                       _ draw: @escaping (inout GraphicsContext, CGSize) -> Void) {
    check(name, Canvas { context, size in draw(&context, size) }.frame(width: 40, height: 40), points, within: tolerance)
}

func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> Path { Path(CGRect(x: x, y: y, width: w, height: h)) }

@MainActor func shadings() {
    let stops = Gradient(colors: [red, blue])
    let across = [(1, 5), (10, 5), (20, 5), (30, 5), (38, 5)]
    canvas("color", [(5, 5), (30, 30)]) { c, s in c.fill(box(0, 0, 20, 20), with: .color(orange)) }
    canvas("color components", [(5, 5), (30, 5)]) { c, s in
        c.fill(box(0, 0, 20, 20), with: .color(red: 0.5, green: 0.25, blue: 1, opacity: 0.5))
        c.fill(box(20, 0, 20, 20), with: .color(white: 0.5))
    }
    canvas("linear", across) { c, s in c.fill(box(0, 0, 40, 40), with: .linearGradient(stops, startPoint: .zero, endPoint: CGPoint(x: 40, y: 0))) }
    canvas("linear repeat", across) { c, s in
        c.fill(box(0, 0, 40, 40), with: .linearGradient(stops, startPoint: .zero, endPoint: CGPoint(x: 15, y: 0), options: .repeat))
    }
    canvas("linear mirror", across) { c, s in
        c.fill(box(0, 0, 40, 40), with: .linearGradient(stops, startPoint: .zero, endPoint: CGPoint(x: 15, y: 0), options: .mirror))
    }
    canvas("linear light", across) { c, s in
        c.fill(box(0, 0, 40, 40), with: .linearGradient(stops, startPoint: .zero, endPoint: CGPoint(x: 40, y: 0), options: .linearColor))
    }
    canvas("radial", across + [(20, 20), (20, 30)]) { c, s in
        c.fill(box(0, 0, 40, 40), with: .radialGradient(stops, center: CGPoint(x: 20, y: 20), startRadius: 2, endRadius: 16))
    }
    canvas("conic", [(30, 21), (20, 30), (10, 20), (20, 10)]) { c, s in
        c.fill(box(0, 0, 40, 40), with: .conicGradient(stops, center: CGPoint(x: 20, y: 20)))
    }
    canvas("palette", [(5, 5)]) { c, s in c.fill(box(0, 0, 20, 20), with: .palette([.color(green), .color(red)])) }
    canvas("foreground", [(5, 5)]) { c, s in c.fill(box(0, 0, 20, 20), with: .foreground) }
    canvas("style", [(5, 5), (30, 5), (5, 30), (30, 30)]) { c, s in
        c.fill(box(0, 0, 20, 20), with: .style(blue.opacity(0.5)))
        c.fill(box(20, 0, 20, 20), with: .style(LinearGradient(colors: [red, green], startPoint: .leading, endPoint: .trailing)))
    }
    // each over the path's own bounds, from end to end
    canvas("style gradients", [(1, 5), (10, 5), (18, 5), (30, 10), (38, 10), (10, 23), (10, 36), (30, 22), (22, 30), (37, 38)]) { c, s in
        c.fill(box(0, 0, 20, 20), with: .style(LinearGradient(colors: [red, green], startPoint: .leading, endPoint: .trailing)))
        c.fill(box(20, 0, 20, 20), with: .style(RadialGradient(colors: [red, green], center: .center, startRadius: 0, endRadius: 10)))
        c.fill(box(0, 20, 20, 20), with: .style(blue.gradient))
        c.fill(box(20, 20, 20, 20), with: .style(AngularGradient(colors: [red, green], center: .center)))
    }
    canvas("even odd", [(3, 3), (20, 20)]) { c, s in
        var path = box(0, 0, 40, 40)
        path.addRect(CGRect(x: 10, y: 10, width: 20, height: 20))
        c.fill(path, with: .color(red), style: FillStyle(eoFill: true))
    }
    canvas("stroke", [(10, 5), (10, 10), (20, 20), (13, 20)]) { c, s in
        c.stroke(box(10, 10, 20, 20), with: .color(red), lineWidth: 4)
    }
    canvas("stroke gradient", [(10, 20), (20, 10), (30, 20), (20, 20)]) { c, s in
        c.stroke(box(10, 10, 20, 20), with: .linearGradient(stops, startPoint: .zero, endPoint: CGPoint(x: 40, y: 0)), style: StrokeStyle(lineWidth: 6))
    }
}

@MainActor func state() {
    canvas("copy", [(5, 5), (25, 25), (35, 35)]) { c, s in
        var copy = c
        copy.translateBy(x: 20, y: 20)
        copy.opacity = 0.5
        copy.fill(box(0, 0, 10, 10), with: .color(red))
        c.fill(box(0, 0, 10, 10), with: .color(blue))
        copy.fill(box(10, 10, 10, 10), with: .color(green))
    }
    canvas("transforms", [(20, 10), (10, 20), (30, 20), (20, 35), (3, 3)]) { c, s in
        c.translateBy(x: 20, y: 20)
        c.rotate(by: .degrees(90))
        c.scaleBy(x: 2, y: 1)
        c.concatenate(CGAffineTransform(translationX: 1, y: 0))
        c.fill(box(0, -2, 8, 4), with: .color(red))
    }
    canvas("transform value", [(5, 5), (25, 5)]) { c, s in
        c.translateBy(x: 5, y: 5)
        let t = c.transform
        c.transform = CGAffineTransform(translationX: 20, y: 0)
        c.fill(box(0, 0, 10, 10), with: .color(t.tx == 5 && t.ty == 5 && t.a == 1 ? green : red))
    }
    canvas("clip", [(5, 5), (15, 15), (25, 25)]) { c, s in
        var copy = c
        copy.clip(to: box(10, 10, 10, 10))
        copy.fill(box(0, 0, 40, 40), with: .color(red))
        c.fill(box(20, 20, 20, 20), with: .color(copy.clipBoundingRect == CGRect(x: 10, y: 10, width: 10, height: 10) ? green : blue))
    }
    canvas("clip inverse", [(5, 5), (15, 15), (25, 25)]) { c, s in
        c.clip(to: box(10, 10, 10, 10), options: .inverse)
        c.fill(box(0, 0, 40, 40), with: .color(red))
    }
    canvas("clip to layer", [(5, 5), (15, 5), (25, 5)]) { c, s in
        c.clipToLayer(opacity: 0.5) { layer in
            layer.fill(box(0, 0, 10, 10), with: .color(red))
            layer.fill(box(10, 0, 10, 10), with: .color(red.opacity(0.5)))
        }
        c.fill(box(0, 0, 40, 40), with: .color(blue))
    }
    canvas("layer", [(5, 5), (15, 5), (25, 5)]) { c, s in
        c.opacity = 0.5
        c.drawLayer { layer in
            layer.fill(box(0, 0, 20, 10), with: .color(red))
            layer.fill(box(10, 0, 20, 10), with: .color(blue))
        }
    }
    canvas("opacity each", [(5, 5), (15, 5), (25, 5)]) { c, s in
        c.opacity = 0.5
        c.fill(box(0, 0, 20, 10), with: .color(red))
        c.fill(box(10, 0, 20, 10), with: .color(blue))
    }
    canvas("blend", [(5, 5), (15, 5), (25, 5)]) { c, s in
        c.fill(box(0, 0, 20, 10), with: .color(orange))
        c.blendMode = .multiply
        c.fill(box(10, 0, 20, 10), with: .color(red: 0.5, green: 0.5, blue: 1))
    }
}

@MainActor func filters() {
    canvas("filter order", [(5, 5)]) { c, s in
        c.addFilter(.grayscale(1))
        c.addFilter(.colorMultiply(red))
        c.fill(box(0, 0, 20, 20), with: .color(orange))
    }
    canvas("filter each", [(5, 5), (15, 5), (25, 5), (35, 5), (5, 25), (15, 25)]) { c, s in
        let all: [GraphicsContext.Filter] = [.hueRotation(.degrees(90)), .saturation(0.5), .brightness(0.2), .contrast(0.5), .colorInvert(), .luminanceToAlpha]
        for (i, filter) in all.enumerated() {
            var copy = c
            copy.addFilter(filter)
            copy.fill(box(CGFloat(i % 4) * 10, CGFloat(i / 4) * 20, 10, 10), with: .color(orange))
        }
    }
    canvas("filter blur", [(20, 20), (10, 20), (6, 20), (1, 1)], within: 10) { c, s in
        c.addFilter(.blur(radius: 3))
        c.fill(box(10, 10, 20, 20), with: .color(red))
    }
    canvas("filter blur scaled", [(20, 20), (10, 20), (6, 20), (2, 20)]) { c, s in
        c.addFilter(.blur(radius: 2))
        c.scaleBy(x: 2, y: 2)
        c.fill(box(5, 5, 10, 10), with: .color(red))
    }
    canvas("filter shadow", [(10, 10), (26, 15), (30, 30), (15, 27)], within: 10) { c, s in
        c.addFilter(.shadow(color: .black, radius: 2, x: 6, y: 6))
        c.fill(box(5, 5, 20, 20), with: .color(red))
    }
    canvas("filter shadow only", [(10, 10), (20, 20), (26, 15)]) { c, s in
        c.addFilter(.shadow(color: blue, radius: 0, x: 6, y: 6, options: .shadowOnly))
        c.fill(box(5, 5, 20, 20), with: .color(red))
    }
    canvas("filter threshold", [(5, 5), (15, 5)]) { c, s in
        c.addFilter(.alphaThreshold(min: 0.5, color: green))
        c.fill(box(0, 0, 10, 10), with: .color(red.opacity(0.4)))
        c.fill(box(10, 0, 10, 10), with: .color(red.opacity(0.6)))
    }
    canvas("filter projection", [(5, 5), (15, 5), (25, 5)]) { c, s in
        c.addFilter(.projectionTransform(ProjectionTransform(CGAffineTransform(translationX: 10, y: 0))))
        c.fill(box(0, 0, 10, 10), with: .color(red))
    }
}

@MainActor func pictures() {
    let picture = NSImage(size: NSSize(width: 10, height: 10), flipped: true) { _ in
        NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 10, height: 5).fill()
        NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1).setFill()
        NSRect(x: 0, y: 5, width: 10, height: 5).fill()
        return true
    }
    let points = [(17, 17), (20, 23), (12, 20), (3, 3), (3, 18), (30, 5), (30, 36)]
    canvas("image at", points) { c, s in c.draw(Image(nsImage: picture), at: CGPoint(x: 20, y: 20)) }
    canvas("image in", points) { c, s in c.draw(Image(nsImage: picture), in: CGRect(x: 0, y: 0, width: 40, height: 20)) }
    canvas("image resolved", points) { c, s in
        let image = c.resolve(Image(nsImage: picture))
        c.draw(image, at: .zero, anchor: .topLeading)
        c.fill(box(25, 0, 15, 15), with: .color(image.size == CGSize(width: 10, height: 10) ? green : red))
    }
    canvas("tiled", [(3, 3), (3, 8), (3, 13), (33, 38)]) { c, s in c.fill(box(0, 0, 40, 40), with: .tiledImage(Image(nsImage: picture))) }
    let text = Text(verbatim: "\u{2588}\u{2588}").font(.system(size: 20)).foregroundColor(red)
    canvas("text", [(20, 20), (12, 20), (2, 2), (38, 38)]) { c, s in c.draw(text, at: CGPoint(x: 20, y: 20)) }
    // (the fonts differ: what two lines measure against one)
    check("text size", Canvas { c, s in
        let one = c.resolve(Text(verbatim: "Hello")), two = c.resolve(Text(verbatim: "Hello\nHello"))
        let room = CGSize(width: 200, height: 200), a = one.measure(in: room), b = two.measure(in: room)
        c.fill(box(0, 0, 20, 20), with: .color(a.width == b.width && a.height * 2 == b.height ? green : red))
        c.fill(box(20, 0, 20, 20), with: .color(one.firstBaseline(in: a) == one.lastBaseline(in: a) ? green : red))
        c.fill(box(0, 20, 20, 20), with: .color(two.lastBaseline(in: b) == a.height + one.lastBaseline(in: a) ? green : red))
    }.frame(width: 40, height: 40), [(5, 5), (25, 5), (5, 25)])
    check("symbols", Canvas { c, s in
        if let one = c.resolveSymbol(id: 1) { c.draw(one, at: CGPoint(x: 5, y: 5)); c.draw(one, at: CGPoint(x: 35, y: 35)) }
        if let two = c.resolveSymbol(id: 2) {
            c.draw(two, in: CGRect(x: 0, y: 20, width: 20, height: 20))
            c.fill(box(20, 0, 5, 5), with: .color(two.size == CGSize(width: 6, height: 6) ? green : red))
        }
        if c.resolveSymbol(id: 3) == nil { c.fill(box(30, 0, 5, 5), with: .color(green)) }
    } symbols: {
        red.frame(width: 8, height: 8).tag(1)
        blue.frame(width: 6, height: 6).tag(2)
    }.frame(width: 40, height: 40), [(5, 5), (35, 35), (10, 30), (22, 2), (32, 2), (15, 15)])
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    shadings()
    state()
    filters()
    pictures()
}
