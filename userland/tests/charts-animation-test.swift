// SPDX-License-Identifier: MIT OR Apache-2.0
// Charts whose data changes with an animation: what is seen on the way is a function of how far
// the animation is, and is checked against that wherever a picture happens to be taken.
import AppKit
import SwiftUI
import Charts

nonisolated(unsafe) var now = 0.0
let red = Color(red: 1, green: 0, blue: 0), green = Color(red: 0, green: 1, blue: 0), blue = Color(red: 0, green: 0, blue: 1)
let names: [String: Color] = ["a": red, "b": green, "c": blue]

struct Meter: View, Animatable {
    var progress: Double
    nonisolated var animatableData: Double { get { progress } set { progress = newValue } }
    var body: some View { now = progress; return Color.clear.frame(width: 1, height: 1) }
}

final class Model: ObservableObject { @Published var isChanged = false }

struct Host<V: View>: View {
    @ObservedObject var model: Model
    let chart: (Bool) -> V
    var body: some View {
        ZStack(alignment: .topLeading) { Meter(progress: model.isChanged ? 1 : 0); chart(model.isChanged) }
            .frame(width: 300, height: 200).background(Color.white).environment(\.colorScheme, .light)
    }
}

/// Where one of the three colours is, and how strong it is there, against its strength at the end.
struct Seen { var box = CGRect.null, strength = 0.0, area = 0.0 }
enum Hue: Int, CaseIterable { case red, green, blue }

@MainActor func picture(_ view: NSView) -> [Hue: Seen] {
    let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: rep)
    let data = rep.bitmapData!, samples = rep.samplesPerPixel, scale = CGFloat(rep.pixelsWide) / view.bounds.width
    var seen: [Hue: Seen] = [:]
    for y in 0..<rep.pixelsHigh {
        for x in 0..<rep.pixelsWide {
            let pixel = data + y * rep.bytesPerRow + x * samples, parts = (0..<3).map { Int(pixel[$0]) }
            let high = parts.max()!, strength = high - parts.min()!
            guard strength > 8, parts.filter({ $0 > high - strength / 2 }).count == 1 else { continue }
            let hue = Hue(rawValue: parts.firstIndex(of: high)!)!
            var one = seen[hue] ?? Seen()
            one.box = one.box.union(CGRect(x: CGFloat(x) / scale, y: CGFloat(y) / scale, width: 1 / scale, height: 1 / scale))
            one.strength += Double(strength)
            one.area += 1
            seen[hue] = one
        }
    }
    return seen.mapValues { Seen(box: $0.box, strength: $0.strength / $0.area, area: $0.area / Double(scale * scale)) }
}

func line(_ a: CGFloat, _ b: CGFloat, _ p: Double) -> CGFloat { a + (b - a) * p }
func box(_ left: CGFloat, _ top: CGFloat, _ right: CGFloat, _ bottom: CGFloat) -> CGRect { CGRect(x: left, y: top, width: right - left, height: bottom - top) }
func box(_ a: CGRect, _ b: CGRect, _ p: Double) -> CGRect { box(line(a.minX, b.minX, p), line(a.minY, b.minY, p), line(a.maxX, b.maxX, p), line(a.maxY, b.maxY, p)) }

struct Way { var hue: Hue; var box: ((Double) -> CGRect)?; var strength: (Double) -> Double = { _ in 1 }; var area: ((Double) -> Double)? }

@MainActor func animate(_ name: String, _ ways: [Way], @ViewBuilder _ chart: @escaping (Bool) -> some View) {
    let model = Model()
    let window = NSWindow(contentRect: CGRect(x: -5000, y: -5000, width: 300, height: 200), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: Host(model: model, chart: chart))
    window.contentView = host
    window.alphaValue = 0
    window.orderFrontRegardless()
    host.layoutSubtreeIfNeeded()
    /// (nothing draws a window by itself where there is no window server)
    func wait(_ time: Double) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: time))
        host.needsDisplay = true
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
    }
    wait(0.1)
    let before = picture(host)
    now = 0
    var shots: [(Double, [Hue: Seen])] = []
    withAnimation(.linear(duration: 1)) { model.isChanged = true }
    for part in [0.2, 0.45, 0.7] {
        let end = Date(timeIntervalSinceNow: 20)
        while now < part, Date() < end { wait(0.004) }
        // (the picture itself may be of the next step)
        let from = now, seen = picture(host)
        shots.append(((from + now) / 2, seen))
    }
    let end = Date(timeIntervalSinceNow: 20)
    while now < 1, Date() < end { wait(0.01) }
    wait(0.15)
    let after = picture(host)
    window.orderOut(nil)
    for way in ways {
        let whole = max(before[way.hue]?.strength ?? 0, after[way.hue]?.strength ?? 0)
        var wrong: [String] = []
        // (a slow machine may take a picture only when the animation has ended, and what isn't animated has changed)
        for (p, seen) in shots where p < 0.99 {
            let strength = way.strength(p)
            // too faint to be told from white
            guard strength > 0.08 else { continue }
            guard let one = seen[way.hue] else { wrong.append(String(format: "%.2f: not there", p)); continue }
            if abs(one.strength / whole - strength) > 0.07 { wrong.append(String(format: "%.2f: strength %.2f, not %.2f", p, one.strength / whole, strength)) }
            if let box = way.box?(p).intersection(CGRect(x: 0, y: 0, width: 300, height: 200)) {
                let off = [one.box.minX - box.minX, one.box.minY - box.minY, one.box.maxX - box.maxX, one.box.maxY - box.maxY].map(abs).max()!
                if off > 6 { wrong.append(String(format: "%.2f: ", p) + "\(one.box), not \(box)") }
            }
            if let area = way.area?(p), abs(one.area - area) > max(0.08 * area, 300) { wrong.append(String(format: "%.2f: area %.0f, not %.0f", p, one.area, area)) }
        }
        print(name, way.hue, wrong.isEmpty ? "ok" : wrong.joined(separator: "; "))
    }
}

@MainActor func bare(_ chart: some View) -> some View { chart.chartXAxis(.hidden).chartYAxis(.hidden).chartLegend(.hidden) }
@MainActor func ten(_ chart: some View) -> some View { bare(chart.chartXScale(domain: 0...10).chartYScale(domain: 0...10)) }
func bar(_ name: String, _ value: Double = 2) -> some ChartContent { BarMark(x: .value("x", name), y: .value("y", value)).foregroundStyle(names[name]!) }

@MainActor func kept() {
    animate("a bar's height", [Way(hue: .red) { box(box(130, 180, 170, 200), box(130, 20, 170, 200), $0) }]) { on in
        ten(Chart { BarMark(x: .value("x", 5), y: .value("y", on ? 9 : 1), width: 40).foregroundStyle(red) })
    }
    animate("a point's place", [Way(hue: .red) { box(box(40, 4, 80, 36), box(220, 164, 260, 196), $0).insetBy(dx: 4, dy: 0) }]) { on in
        ten(Chart { PointMark(x: .value("x", on ? 8 : 2), y: .value("y", on ? 1 : 9)).foregroundStyle(red).symbolSize(800) })
    }
    animate("a point's area", [Way(hue: .red, area: { 1000 + 9000 * $0 })]) { on in
        ten(Chart { PointMark(x: .value("x", 5), y: .value("y", 5)).foregroundStyle(red).symbolSize(on ? 10000 : 1000) })
    }
    // the picture goes on a straight line, not the scale
    animate("a scale", [Way(hue: .red) { box(box(130, 0, 170, 200), box(130, 150, 170, 200), $0) }]) { on in
        bare(Chart { BarMark(x: .value("x", 5), y: .value("y", 5), width: 40).foregroundStyle(red) }.chartXScale(domain: 0...10).chartYScale(domain: 0...(on ? 20 : 5)))
    }
    animate("a logarithmic scale", [Way(hue: .red) { box(box(0, 184, 300, 216), box(0, -16, 300, 16), $0).insetBy(dx: 134, dy: 0) }]) { on in
        bare(Chart { PointMark(x: .value("x", 5), y: .value("y", on ? 1000 : 1)).foregroundStyle(red).symbolSize(800) }.chartXScale(domain: 0...10).chartYScale(domain: 1...1000, type: .log))
    }
    animate("a line", [Way(hue: .red) { box(box(0, 95, 300, 105), box(0, 15, 300, 185), $0) }]) { on in
        ten(Chart { ForEach(0..<3, id: \.self) { i in LineMark(x: .value("x", i * 5), y: .value("y", on ? [1, 9, 1][i] : 5)).foregroundStyle(red).lineStyle(.init(lineWidth: 10, lineCap: .butt, lineJoin: .bevel)) } })
    }
    animate("an area", [Way(hue: .red, area: { 30000 + 15000 * $0 })]) { on in
        ten(Chart { ForEach(0..<3, id: \.self) { i in AreaMark(x: .value("x", i * 5), y: .value("y", on ? [5, 10, 5][i] : 5)).foregroundStyle(red) } })
    }
    animate("a sector", [Way(hue: .red, area: { 100 * 100 * .pi * (0.25 + 0.5 * $0) })]) { on in
        Chart { SectorMark(angle: .value("v", on ? 3 : 1)).foregroundStyle(red); SectorMark(angle: .value("v", on ? 1 : 3)).foregroundStyle(blue) }
    }
    animate("a rule", [Way(hue: .red) { box(box(0, 35, 300, 45), box(0, 145, 300, 175), $0) }]) { on in
        ten(Chart { RuleMark(y: .value("y", on ? 2 : 8)).foregroundStyle(red).lineStyle(.init(lineWidth: on ? 30 : 10)) })
    }
    animate("an opacity", [Way(hue: .red, strength: { 0.2 + 0.8 * $0 })]) { on in ten(Chart { bar("a").opacity(on ? 1 : 0.2) }.chartXScale(domain: ["a"])) }
    animate("a layer", [Way(hue: .red) { box(box(170, 100, 250, 200), box(50, 100, 130, 200), $0) }]) { on in
        ten(Chart { Plot { BarMark(x: .value("x", on ? 3 : 7), y: .value("y", 5), width: 80).foregroundStyle(red) }.compositingLayer() })
    }
    animate("an annotation", [Way(hue: .blue) { box(box(135, 36, 165, 56), box(135, 156, 165, 176), $0) }]) { on in
        ten(Chart { PointMark(x: .value("x", 5), y: .value("y", on ? 1 : 7)).foregroundStyle(red).symbolSize(0.1).annotation(spacing: 4) { Rectangle().fill(blue).frame(width: 30, height: 20) } })
    }
    animate("elements of a plot", [Way(hue: .red) { box(box(76, 144, 224, 176), box(76, 24, 224, 56), $0) }]) { on in
        ten(Chart { PointPlot((0..<2).map { Element(id: $0, x: Double($0) * 4 + 3, y: on ? 8 : 2) }, x: .value("x", \.x), y: .value("y", \.y)).foregroundStyle(red).symbolSize(800) })
    }
    animate("the drawing order", [Way(hue: .green, area: { _ in 8000 }), Way(hue: .red, area: { _ in 3000 })]) { on in
        ten(Chart { ForEach(on ? ["b", "a"] : ["a", "b"], id: \.self) { BarMark(x: .value("x", $0 == "a" ? 4.5 : 5.5), y: .value("y", 5), width: 80).foregroundStyle(names[$0]!) } })
    }
}

struct Element: Identifiable { var id: Int, x: Double, y: Double }

@MainActor func coming() {
    animate("a name comes", [Way(hue: .red) { box(box(22, 0, 128, 200), box(15, 0, 85, 200), $0) },
                             Way(hue: .blue, box: { box(box(300, 0, 300, 200), box(215, 0, 285, 200), $0) }, strength: { $0 * $0 })]) { on in
        bare(Chart { ForEach(on ? ["a", "b", "c"] : ["a", "b"], id: \.self) { bar($0) } })
    }
    animate("a name goes", [Way(hue: .green, box: { box(box(115, 0, 185, 200), box(150, 0, 150, 200), $0) }, strength: { (1 - $0) * (1 - $0) })]) { on in
        bare(Chart { ForEach(on ? ["a", "c"] : ["a", "b", "c"], id: \.self) { bar($0) } })
    }
    animate("one instead of another", [Way(hue: .blue, box: { _ in box(160, 100, 200, 200) }, strength: { $0 * $0 }), Way(hue: .red, box: { _ in box(40, 100, 80, 200) }, strength: { (1 - $0) * (1 - $0) })]) { on in
        ten(Chart { if on { BarMark(x: .value("x", 6), y: .value("y", 5), width: 40).foregroundStyle(blue) } else { BarMark(x: .value("x", 2), y: .value("y", 5), width: 40).foregroundStyle(red) } })
    }
    animate("a point comes", [Way(hue: .blue, strength: { $0 }, area: { 5000 * $0 })]) { on in ten(Chart { if on { PointMark(x: .value("x", 5), y: .value("y", 5)).foregroundStyle(blue).symbolSize(5000) } }) }
    animate("a rule comes", [Way(hue: .blue, strength: { $0 }, area: { 300 * 40 * $0 })]) { on in ten(Chart { if on { RuleMark(y: .value("y", 5)).foregroundStyle(blue).lineStyle(.init(lineWidth: 40)) } }) }
    animate("a rectangle comes", [Way(hue: .blue, box: { _ in box(30, 20, 270, 180) }, strength: { $0 })]) { on in
        ten(Chart { if on { RectangleMark(xStart: .value("x", 1), xEnd: .value("x", 9), yStart: .value("y", 1), yEnd: .value("y", 9)).foregroundStyle(blue) } })
    }
    animate("a line comes", [Way(hue: .blue, strength: { $0 }, area: { 300 * 40 * $0 })]) { on in
        ten(Chart { ForEach(0..<(on ? 2 : 0), id: \.self) { i in LineMark(x: .value("x", i * 10), y: .value("y", 5)).foregroundStyle(blue).lineStyle(.init(lineWidth: 40)) } })
    }
    animate("a line's point comes", [Way(hue: .red) { _ in box(0, 95, 300, 105) }]) { on in
        ten(Chart { ForEach(0..<(on ? 3 : 2), id: \.self) { i in LineMark(x: .value("x", i * 5), y: .value("y", 5)).foregroundStyle(red).lineStyle(.init(lineWidth: 10)) } })
    }
    animate("a line's point goes", [Way(hue: .red) { _ in box(0, 95, 300, 105) }]) { on in
        ten(Chart { ForEach(0..<(on ? 2 : 3), id: \.self) { i in LineMark(x: .value("x", i * 5), y: .value("y", 5)).foregroundStyle(red).lineStyle(.init(lineWidth: 10)) } })
    }
    animate("a stack grows", [Way(hue: .red) { box(box(45, 100, 255, 200), box(45, 133, 255, 200), $0) }, Way(hue: .blue, box: { box(box(45, -100, 255, 0), box(45, 0, 255, 67), $0) }, strength: { $0 * $0 })]) { on in
        bare(Chart { ForEach(on ? ["a", "b", "c"] : ["a", "b"], id: \.self) { BarMark(x: .value("x", "n"), y: .value("y", 2)).foregroundStyle(names[$0]!) } }.chartYScale(domain: 0...(on ? 6 : 4)))
    }
    animate("an annotation comes", [Way(hue: .red, box: { _ in box(135, 26, 165, 46) }, strength: { $0 })]) { on in
        ten(Chart { if on { PointMark(x: .value("x", 5), y: .value("y", 5)).foregroundStyle(blue).symbolSize(8000).annotation(spacing: 4) { Rectangle().fill(red).frame(width: 30, height: 20).offset(y: -5) } } })
    }
}

@MainActor func axes() {
    func axis(_ on: Bool, _ values: [Int]) -> some View {
        Chart { PointMark(x: .value("x", 5), y: .value("y", 5)).foregroundStyle(.gray) }
            .chartXScale(domain: 0...(on ? 20 : 10)).chartYScale(domain: 0...10).chartYAxis(.hidden)
            .chartXAxis { AxisMarks(values: values) { value in AxisGridLine(stroke: .init(lineWidth: 20)).foregroundStyle(value.as(Int.self) == 5 ? green : blue) } }
    }
    animate("a value stays", [Way(hue: .green) { box(box(140, 0, 160, 200), box(65, 0, 85, 200), $0) }]) { on in axis(on, [5]) }
    animate("a value comes", [Way(hue: .blue, box: { p in box(line(325, 225, p) - 10 * p, 0, line(325, 225, p) + 10 * p, 200) }, strength: { $0 * $0 })]) { on in axis(on, on ? [5, 15] : [5]) }
    animate("a value goes", [Way(hue: .blue, box: { p in box(line(240, 140, p) - 10 * (1 - p), 0, line(240, 140, p) + 10 * (1 - p), 200) }, strength: { (1 - $0) * (1 - $0) })]) { on in axis(on, on ? [5] : [5, 8]) }
    func label(_ on: Bool, _ values: [Int]) -> some View {
        Chart { PointMark(x: .value("x", 5), y: .value("y", 5)).foregroundStyle(.gray) }
            .chartXScale(domain: 0...(on ? 20 : 10)).chartYScale(domain: 0...10).chartYAxis(.hidden)
            .chartXAxis { AxisMarks(values: values) { value in AxisValueLabel(anchor: .top) { Rectangle().fill(value.as(Int.self) == 5 ? green : blue).frame(width: 20, height: 20) } } }
    }
    animate("a label comes", [Way(hue: .blue, box: { p in box(line(325, 225, p) - 10, 180, line(325, 225, p) + 10, 200) }, strength: { $0 })]) { on in label(on, on ? [5, 15] : [5]) }
}

@MainActor func atOnce() {
    animate("a symbol's shape", [Way(hue: .red) { _ in box(101, 51, 199, 149) }]) { on in ten(Chart { PointMark(x: .value("x", 5), y: .value("y", 5)).foregroundStyle(red).symbolSize(9000).symbol(on ? .square : .circle) }) }
    animate("a function", [Way(hue: .red) { _ in box(0, 35, 300, 45) }]) { on in ten(Chart { LinePlot(x: "x", y: "y") { _ in on ? 8 : 2 }.foregroundStyle(red).lineStyle(.init(lineWidth: 10)) }) }
    animate("without an animation", [Way(hue: .red) { _ in box(130, 20, 170, 200) }]) { on in ten(Chart { BarMark(x: .value("x", 5), y: .value("y", on ? 9 : 1), width: 40).foregroundStyle(red) }).animation(nil, value: on) }
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.prohibited)
    var info = Dl_info()
    let symbol = unsafeBitCast(BarMark.self as Any.Type, to: UnsafeRawPointer.self)
    if dladdr(symbol, &info) != 0 { print("image:", String(cString: info.dli_fname)) }
    kept()
    coming()
    axes()
    atOnce()
}
