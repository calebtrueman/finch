// SPDX-License-Identifier: MIT OR Apache-2.0
// Shape styles, drawn offscreen by ImageRenderer in both colour schemes: the system's
// hierarchy of colours and backgrounds, gradients in their colour spaces, a colour's
// standard gradient, and mesh gradients; and colours mixed. Compared with Apple's measured
// pixels, within a tolerance.
import AppKit
import SwiftUI

printImage()

let red = Color(.sRGB, red: 1, green: 0, blue: 0), green = Color(.sRGB, red: 0, green: 1, blue: 0)
let black = Color(.sRGB, red: 0, green: 0, blue: 0), white = Color(.sRGB, red: 1, green: 1, blue: 1)

@MainActor func system() {
    for scheme in [ColorScheme.light, .dark] {
        for contrast in [ColorSchemeContrast.standard, .increased] {
            let styles: [(String, AnyShapeStyle)] = [
                ("primary", AnyShapeStyle(.primary)), ("secondary", AnyShapeStyle(.secondary)), ("tertiary", AnyShapeStyle(.tertiary)),
                ("quaternary", AnyShapeStyle(.quaternary)), ("quinary", AnyShapeStyle(.quinary)), ("separator", AnyShapeStyle(.separator)),
                ("placeholder", AnyShapeStyle(.placeholder)), ("link", AnyShapeStyle(.link)), ("fill", AnyShapeStyle(.fill)),
                ("fill 2", AnyShapeStyle(.fill.secondary)), ("fill 3", AnyShapeStyle(.fill.tertiary)), ("fill 4", AnyShapeStyle(.fill.quaternary)),
                ("background", AnyShapeStyle(.background)), ("background 2", AnyShapeStyle(.background.secondary)),
                ("background 3", AnyShapeStyle(.background.tertiary)), ("background 4", AnyShapeStyle(.background.quaternary)),
                ("selection", AnyShapeStyle(.selection)), ("window", AnyShapeStyle(.windowBackground)),
                ("red", AnyShapeStyle(.red)), ("orange", AnyShapeStyle(.orange)), ("yellow", AnyShapeStyle(.yellow)), ("green", AnyShapeStyle(.green)),
                ("teal", AnyShapeStyle(.teal)), ("mint", AnyShapeStyle(.mint)), ("cyan", AnyShapeStyle(.cyan)), ("blue", AnyShapeStyle(.blue)),
                ("indigo", AnyShapeStyle(.indigo)), ("purple", AnyShapeStyle(.purple)), ("pink", AnyShapeStyle(.pink)), ("brown", AnyShapeStyle(.brown)),
                ("gray", AnyShapeStyle(.gray)),
            ]
            for (name, style) in styles {
                check("\(scheme) \(contrast) \(name)", Rectangle().fill(style).frame(width: 4, height: 4)
                    .environment(\._colorSchemeContrast, contrast).colorScheme(scheme), [(2, 2)])
            }
        }
    }
}

@MainActor func hierarchy() {
    let gradient = LinearGradient(colors: [red, red], startPoint: .top, endPoint: .bottom)
    func one(_ name: String, _ view: some View) { check(name, view.frame(width: 4, height: 4), [(2, 2)]) }
    one("colour's secondary", Rectangle().fill(red.secondary))
    one("colour's tertiary", Rectangle().fill(red.tertiary))
    one("colour's quaternary", Rectangle().fill(red.quaternary))
    one("colour's quinary", Rectangle().fill(red.quinary))
    one("gradient's secondary", Rectangle().fill(gradient.secondary))
    one("secondary of a foreground", Rectangle().fill(.secondary).foregroundStyle(red))
    one("secondary of three", Rectangle().fill(.secondary).foregroundStyle(red, green, black))
    one("tertiary of three", Rectangle().fill(.tertiary).foregroundStyle(red, green, black))
    one("tint", Rectangle().fill(.tint).tint(red))
    one("tint's secondary", Rectangle().fill(.tint.secondary).tint(red))
}

@MainActor func gradients() {
    let colors = Gradient(colors: [red, green])
    let across = [(1, 5), (10, 5), (20, 5), (30, 5)], down = [(5, 1), (5, 10), (5, 20), (5, 30), (5, 39)]
    let around = [10, 45, 80, 100, 180, 220, 230, 260, 300].map { (d: Double) -> (Int, Int) in
        (Int(20 + 15 * cos(d * .pi / 180)), Int(20 + 15 * sin(d * .pi / 180)))
    }
    func one(_ name: String, _ view: some View, _ points: [(Int, Int)]) { check(name, view.frame(width: 40, height: 40), points) }
    one("linear", LinearGradient(gradient: colors, startPoint: .leading, endPoint: .trailing), across)
    one("radial", RadialGradient(gradient: colors, center: .leading, startRadius: 0, endRadius: 40), across)
    one("elliptical", EllipticalGradient(gradient: colors), [(20, 20), (30, 20), (20, 5), (2, 2)])
    one("angular", AngularGradient(gradient: colors, center: .center), around)
    one("angular part", AngularGradient(gradient: colors, center: .center, startAngle: .zero, endAngle: .degrees(90)), around)
    one("angular backwards", AngularGradient(gradient: colors, center: .center, startAngle: .degrees(90), endAngle: .zero), around)
    one("angular two turns", AngularGradient(gradient: colors, center: .center, startAngle: .zero, endAngle: .degrees(720)), around)
    one("to clear", LinearGradient(colors: [red, .clear], startPoint: .leading, endPoint: .trailing), across)
    one("as a style", Rectangle().fill(colors), down)
    one("erased", Rectangle().fill(AnyGradient(colors)), down)
    one("device", Rectangle().fill(colors.colorSpace(.device)), down)
    one("perceptual", Rectangle().fill(colors.colorSpace(.device).colorSpace(.perceptual)), down)
    one("erased linear", Rectangle().fill(.linearGradient(colors.colorSpace(.device), startPoint: .leading, endPoint: .trailing)), across)
    for (name, color) in [("red", red), ("black", black), ("white", white), ("grey", Color(.sRGB, white: 0.5)), ("blue", Color(.sRGB, red: 0.2, green: 0.4, blue: 0.6))] {
        one("\(name)'s own", Rectangle().fill(color.gradient), down)
    }
    print("equal:", AnyGradient(colors) == AnyGradient(colors), AnyGradient(colors) == colors.colorSpace(.device), red.gradient == red.gradient)
}

@MainActor func meshes() {
    let square: [SIMD2<Float>] = [[0, 0], [1, 0], [0, 1], [1, 1]]
    let bent: [SIMD2<Float>] = [[0, 0], [0.5, 0], [1, 0], [0, 0.5], [0.8, 0.3], [1, 0.5], [0, 1], [0.5, 1], [1, 1]]
    let across = [(2, 20), (10, 20), (20, 20), (30, 20), (38, 20)]
    func one(_ name: String, _ mesh: MeshGradient, _ points: [(Int, Int)], within tolerance: Double = tolerance) {
        check(name, mesh.frame(width: 40, height: 40), points, within: tolerance)
    }
    one("mesh", MeshGradient(width: 2, height: 2, points: square, colors: [black, white, black, white]), across)
    one("mesh plain", MeshGradient(width: 2, height: 2, points: square, colors: [red, white, black, white], smoothsColors: false), [(10, 10), (30, 10), (10, 30)])
    one("mesh perceptual", MeshGradient(width: 2, height: 2, points: square, colors: [black, white, black, white], smoothsColors: false, colorSpace: .perceptual), across)
    one("mesh bent", MeshGradient(width: 3, height: 3, points: bent, colors: [black, black, black, black, white, black, black, black, black], smoothsColors: false),
        [(32, 12), (20, 8), (10, 20), (28, 24)], within: 14)
    one("mesh on red", MeshGradient(width: 2, height: 2, points: [[0.2, 0.2], [0.8, 0.2], [0.2, 0.8], [0.8, 0.8]], colors: [black, white, black, white], background: red),
        [(2, 2), (20, 20), (38, 20)])
}

func mixes() {
    let environment = EnvironmentValues()
    for t in [0, 0.25, 0.5, 0.75, 1] {
        for (name, color) in [("perceptual", red.mix(with: green, by: t)), ("device", red.mix(with: green, by: t, in: .device)),
                              ("clear", red.mix(with: .clear, by: t))] {
            let c = color.resolve(in: environment)
            compare("mix \(name) \(t)", "\([c.red, c.green, c.blue, c.opacity].map { ($0 * 1000).rounded() / 1000 })", within: 0.01)
        }
    }
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    system()
    hierarchy()
    gradients()
    meshes()
    mixes()
}
