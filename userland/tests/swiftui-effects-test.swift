// SPDX-License-Identifier: MIT OR Apache-2.0
// SwiftUI's effects, drawn offscreen by ImageRenderer and looked at pixel by pixel: colour
// effects, blur, blend modes, shadows, transforms, visual effects, and views made from
// preferences. Colours are compared with Apple's measured ones, within a tolerance.
import AppKit
import SwiftUI

printImage()

struct Swatches: View {
    var body: some View {
        HStack(spacing: 0) {
            Color(.sRGB, red: 0.8, green: 0.3, blue: 0.1).frame(width: 20, height: 20)
            Color(.sRGB, red: 0.2, green: 0.6, blue: 0.9).frame(width: 20, height: 20)
            Color(.sRGB, red: 0.5, green: 0.5, blue: 0.5, opacity: 0.5).frame(width: 20, height: 20)
        }
    }
}

struct SizeKey: PreferenceKey {
    static let defaultValue: [Int] = []
    static func reduce(value: inout [Int], nextValue: () -> [Int]) { value += nextValue() }
}

struct BoundsKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = nextValue() ?? value }
}

@MainActor func effects() {
    let three = [(10, 10), (30, 10), (50, 10)]
    check("plain", Swatches(), three)
    check("grayscale 1", Swatches().grayscale(1), three)
    check("grayscale 0.4", Swatches().grayscale(0.4), three)
    check("saturation 0.5", Swatches().saturation(0.5), three)
    check("saturation 1.5", Swatches().saturation(1.5), three)
    check("contrast 0.5", Swatches().contrast(0.5), three)
    check("contrast 1.4", Swatches().contrast(1.4), three)
    check("brightness 0.2", Swatches().brightness(0.2), three)
    check("brightness -0.2", Swatches().brightness(-0.2), three)
    check("invert", Swatches().colorInvert(), three)
    check("hue 90", Swatches().hueRotation(.degrees(90)), three)
    check("multiply", Swatches().colorMultiply(Color(.sRGB, red: 1, green: 0.5, blue: 0.25)), three)
    check("luminance to alpha", Swatches().luminanceToAlpha(), three)
    check("two effects", Swatches().grayscale(1).colorMultiply(Color(.sRGB, red: 1, green: 0, blue: 0)), three)
}

@MainActor func compositing() {
    let square = Color(.sRGB, red: 1, green: 0, blue: 0).frame(width: 20, height: 20)
    let points = [(30, 30), (20, 30), (16, 30), (12, 30), (30, 20), (2, 2)]
    check("blur 4", square.padding(20).blur(radius: 4), points)
    check("shadow", square.shadow(color: .black, radius: 3, x: 8, y: 6).padding(20), [(30, 30), (44, 34), (30, 44), (50, 50), (15, 30)])
    let under = Color(.sRGB, red: 0.8, green: 0.5, blue: 0.2)
    let over = Color(.sRGB, red: 0.4, green: 0.6, blue: 0.9)
    for (name, mode) in [("multiply", BlendMode.multiply), ("screen", .screen), ("overlay", .overlay), ("darken", .darken),
                         ("lighten", .lighten), ("difference", .difference), ("plusLighter", .plusLighter), ("hardLight", .hardLight)] {
        check("blend \(name)", ZStack { under; over.blendMode(mode) }.frame(width: 20, height: 20), [(10, 10)])
    }
    check("compositing group", ZStack { under; ZStack { over; over.blendMode(.multiply) }.compositingGroup() }.frame(width: 20, height: 20), [(10, 10)])
}

@MainActor func transforms() {
    let square = Color(.sRGB, red: 0, green: 0, blue: 1).frame(width: 20, height: 20)
    let grid = [(5, 5), (15, 15), (25, 25), (35, 35), (35, 15), (15, 35)]
    check("transform", square.transformEffect(CGAffineTransform(translationX: 10, y: 10)).frame(width: 40, height: 40, alignment: .topLeading), grid)
    check("projection", square.projectionEffect(ProjectionTransform(CGAffineTransform(scaleX: 2, y: 1)))
        .frame(width: 40, height: 40, alignment: .topLeading), grid)
    check("visual offset", square.visualEffect { effect, proxy in effect.offset(x: proxy.size.width) }
        .frame(width: 40, height: 40, alignment: .topLeading), grid)
    check("visual several", square.visualEffect { effect, proxy in effect.scaleEffect(0.5, anchor: .topLeading).opacity(0.5).grayscale(1) }
        .frame(width: 40, height: 40, alignment: .topLeading), grid)
}

@MainActor func preferences() {
    let red = Color(.sRGB, red: 1, green: 0, blue: 0), green = Color(.sRGB, red: 0, green: 1, blue: 0)
    let blue = Color(.sRGB, red: 0, green: 0, blue: 1)
    let row = HStack(spacing: 0) {
        red.frame(width: 20, height: 20).preference(key: SizeKey.self, value: [8])
        green.frame(width: 20, height: 20).preference(key: SizeKey.self, value: [4])
            .anchorPreference(key: BoundsKey.self, value: .bounds) { $0 }
    }
    let points = [(1, 1), (6, 10), (20, 10), (38, 1), (38, 18)]
    check("overlay value", row.overlayPreferenceValue(SizeKey.self, alignment: .leading) { sizes in
        blue.frame(width: CGFloat(sizes.reduce(0, +)), height: 20)
    }, points)
    check("background value", row.padding(4).backgroundPreferenceValue(SizeKey.self) { sizes in
        sizes.count == 2 ? blue : green
    }, [(1, 1), (10, 10), (30, 10), (46, 26)])
    check("anchor overlay", row.overlayPreferenceValue(BoundsKey.self) { anchor in
        GeometryReader { proxy in
            if let anchor {
                blue.frame(width: proxy[anchor].width / 2, height: 10).offset(x: proxy[anchor].minX, y: proxy[anchor].minY)
            }
        }
    }, points + [(24, 4), (24, 14)])
    check("transformed anchor", row.transformAnchorPreference(key: SizeKey.self, value: .bounds) { sizes, _ in sizes.append(20) }
        .overlayPreferenceValue(SizeKey.self, alignment: .leading) { sizes in blue.frame(width: CGFloat(sizes.reduce(0, +)), height: 20) }, points)
    check("delayed", SizeKey._delay { value in
        row.overlay(value._force { sizes in blue.frame(width: CGFloat(sizes.count * 5), height: 5) })
    }, points + [(20, 9)])
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    effects()
    compositing()
    transforms()
    preferences()
}
