// SPDX-License-Identifier: MIT OR Apache-2.0
// Charts' marks drawn without axes: scales and their ranges, stacks, places side by side, ranges,
// bins, symbols, curves, offsets, masks, clips, shadows, gradients over the plot, sectors,
// functions and plots of collections. The means of a grid's cells are Apple's (charts-marks.pixels).
import Charts
import SwiftUI

/// Which Charts and which SwiftUI the comparison ran.
func printCharts() {
    setvbuf(stdout, nil, _IOLBF, 0)
    guard !CommandLine.arguments.contains("--measure") else { return }
    let images = ["$s6Charts10ChartProxyVMn", "$s7SwiftUI4TextVMn"].map { name in
        var info = Dl_info()
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name), dladdr(symbol, &info) != 0 else { return "?" }
        return String(cString: info.dli_fname)
    }
    print("image: \(images.joined(separator: " "))")
}

/// The mean colours of cells about 50 points wide.
@MainActor func save(_ name: String, _ view: some View) {
    let pixels = Pixels(view.chartLegend(.hidden).background(.white))
    let columns = max(pixels.width / 50, 1), rows = max(pixels.height / 50, 1)
    var values: [String] = ["\(pixels.width) \(pixels.height)"]
    for row in 0..<rows { for column in 0..<columns {
        var sums = [0, 0, 0], count = 0
        for y in (row * pixels.height / rows)..<((row + 1) * pixels.height / rows) { for x in (column * pixels.width / columns)..<((column + 1) * pixels.width / columns) {
            let pixel = pixels[x, y]
            for channel in 0..<3 { sums[channel] += pixel[channel] }
            count += 1
        } }
        values.append(sums.map { String($0 / max(count, 1)) }.joined(separator: " "))
    } }
    compare(name, values.joined(separator: ", "), within: 3)
}

struct D: Identifiable { var id = UUID(); var n: String; var v: Double; var g = "g"; var x = 0.0 }
struct R: Identifiable { var id: Int; var x: Double; var y: Double; var k: String; var a: Double; var b: Double }
let rows: [R] = (0..<12).map { (i: Int) -> R in let a = Double(i % 4), y = Double((i * 5) % 7) + 1, c = Double(i % 3); return R(id: i, x: Double(i) * 1.5, y: y, k: ["p", "q", "r"][i % 3], a: a + 1, b: a + 3 + c) }
let days = (0..<9).map { Date(timeIntervalSinceReferenceDate: 86400 * Double($0 * 5)) }

printCharts()
MainActor.assumeIsolated {
 @MainActor func go(_ n: String, _ c: some View, _ w: CGFloat = 300, _ h: CGFloat = 200) { save(n, c.chartXAxis(.hidden).chartYAxis(.hidden).chartLegend(.hidden).frame(width: w, height: h)) }
 for (n, t) in [("log", ScaleType.log), ("sqrt", .squareRoot), ("pow", .power(exponent: 2)), ("sym", .symmetricLog), ("sym2", .symmetricLog(slopeAtZero: 3)), ("date", .linear)] {
  go("s-" + n, Chart(1..<20, id: \.self) { LineMark(x: .value("x", $0), y: .value("y", $0 * $0)) }.chartYScale(type: t))
  go("t-" + n, Chart(1..<20, id: \.self) { LineMark(x: .value("x", $0), y: .value("y", $0 * $0)) }.chartYScale(domain: 1...1000, type: t).chartXScale(range: .plotDimension(padding: 20))) }
 go("range1", Chart(rows) { PointMark(x: .value("x", $0.x), y: .value("y", $0.y)) }.chartXScale(range: 50...200).chartYScale(range: .plotDimension(startPadding: 10, endPadding: 30)))
 go("rev", Chart(rows) { PointMark(x: .value("x", $0.x), y: .value("y", $0.y)) }.chartXScale(domain: .automatic(includesZero: false, reversed: true)).chartYScale(domain: [9, 0]))
 go("catdom", Chart(rows) { BarMark(x: .value("x", $0.k), y: .value("y", $0.y)) }.chartXScale(domain: ["r", "p", "z", "q"]))
 for (n, s) in [("standard", MarkStackingMethod.standard), ("normalized", .normalized), ("center", .center), ("unstacked", .unstacked)] {
  go("stackbar-" + n, Chart(rows) { BarMark(x: .value("x", Int($0.a)), y: .value("y", $0.y), stacking: s).foregroundStyle(by: .value("k", $0.k)) })
  go("stackarea-" + n, Chart(rows) { AreaMark(x: .value("x", $0.id / 3), y: .value("y", $0.y), stacking: s).foregroundStyle(by: .value("k", $0.k)) }) }
 go("position", Chart(rows) { BarMark(x: .value("x", "g\(Int($0.a))"), y: .value("y", $0.y)).foregroundStyle(by: .value("k", $0.k)).position(by: .value("k", $0.k)) })
 go("position2", Chart(rows) { BarMark(x: .value("x", "g\(Int($0.a))"), y: .value("y", $0.y), width: .ratio(0.5)).position(by: .value("k", $0.k), axis: .horizontal, span: .ratio(0.6)) })
 go("position3", Chart(rows) { PointMark(x: .value("x", "g\(Int($0.a))"), y: .value("y", $0.y)).position(by: .value("k", $0.k), span: 30) })
 go("rangebar", Chart(rows) { BarMark(x: .value("x", "g\($0.id)"), yStart: .value("a", $0.a), yEnd: .value("b", $0.b)) })
 go("rangebarh", Chart(rows) { BarMark(xStart: .value("a", $0.a), xEnd: .value("b", $0.b), y: .value("x", "g\($0.id)"), height: .inset(3)) })
 go("rangearea", Chart(rows) { AreaMark(x: .value("x", $0.x), yStart: .value("a", $0.a), yEnd: .value("b", $0.b)).interpolationMethod(.catmullRom) })
 go("bin", Chart(rows) { BarMark(x: .value("x", ($0.id * 2)..<($0.id * 2 + 2)), y: .value("y", $0.y)) })
 go("days", Chart(days, id: \.self) { d in BarMark(x: .value("d", d, unit: .weekOfYear), y: .value("y", 3)) })
 go("rect", Chart(rows) { RectangleMark(x: .value("x", "g\(Int($0.a))"), y: .value("k", $0.k)).foregroundStyle(by: .value("v", $0.y)) })
 go("rect2", Chart(rows) { RectangleMark(xStart: .value("x", $0.x), xEnd: .value("x", $0.x + 1), yStart: .value("a", $0.a), yEnd: .value("b", $0.b)).opacity(0.5) })
 go("rect3", Chart(rows) { RectangleMark(x: .value("x", $0.x), y: .value("a", $0.a), width: 12, height: 6) })
 go("rules", Chart(rows) { RuleMark(x: .value("x", $0.x), yStart: .value("a", $0.a), yEnd: .value("b", $0.b)).lineStyle(StrokeStyle(lineWidth: 5, lineCap: .round)).foregroundStyle(.red) })
 go("rules2", Chart(rows) { RuleMark(xStart: .value("a", $0.a), xEnd: .value("b", $0.b), y: .value("x", "g\($0.id)")); RuleMark(xStart: 20, xEnd: 50, y: .value("x", "g\($0.id)")).foregroundStyle(.green) })
 go("offset", Chart(rows) { PointMark(x: .value("x", $0.x), y: .value("y", $0.y)).offset(x: 10, y: -5); RectangleMark(x: .value("x", $0.x), y: .value("y", $0.y), width: 10, height: 10).offset(xStart: -5, xEnd: 5).foregroundStyle(.orange.opacity(0.4)) })
 go("z", Chart(rows) { PointMark(x: .value("x", $0.x), y: .value("y", 3)).symbolSize(900).foregroundStyle(by: .value("k", $0.k)).zIndex($0.k == "p" ? 1 : 0).opacity(0.8) })
 go("symview", Chart(rows) { r in PointMark(x: .value("x", r.x), y: .value("y", r.y)).symbol { Capsule().fill(.purple).frame(width: 20, height: 8) } })
 go("mask", Chart(rows) { r in BarMark(x: .value("x", r.x), y: .value("y", 7), width: 14).mask { PointMark(x: .value("x", r.x), y: .value("y", r.y)).symbolSize(2000) } })
 go("maskarea", Chart(rows) { r in AreaMark(x: .value("x", r.x), y: .value("y", 7)).mask { PointMark(x: .value("x", r.x), y: .value("y", r.y)).symbolSize(2000) } })
 go("clip", Chart(rows) { r in BarMark(x: .value("x", r.x), y: .value("y", r.y), width: 12).clipShape(Circle()).shadow(radius: 3) })
 go("clip2", Chart(rows) { r in PointMark(x: .value("x", r.x), y: .value("y", r.y)).symbolSize(900).shadow(color: .red, radius: 6).clipShape(Rectangle().inset(by: 3)) })
 go("mask2", Chart(rows) { r in PointMark(x: .value("x", r.x), y: .value("y", r.y)).symbolSize(900).shadow(color: .red, radius: 6).blur(radius: 1).mask { RectangleMark(x: .value("x", r.x), y: .value("y", r.y), width: 20, height: 40) } })
 go("mask3", Chart(rows) { r in PointMark(x: .value("x", r.x), y: .value("y", r.y)).symbolSize(900).mask { RectangleMark(x: .value("x", r.x), y: .value("y", r.y), width: 20, height: 40) }.shadow(color: .red, radius: 6).blur(radius: 1) })
 go("align", Chart(rows) { r in BarMark(x: .value("x", "g\(r.id)"), y: .value("y", r.y)).foregroundStyle(.linearGradient(colors: [.red, .blue], startPoint: .bottom, endPoint: .top)).alignsMarkStylesWithPlotArea() })
 go("noalign", Chart(rows) { r in BarMark(x: .value("x", "g\(r.id)"), y: .value("y", r.y)).foregroundStyle(.linearGradient(colors: [.red, .blue], startPoint: .bottom, endPoint: .top)) })
 go("scaleset", Chart(rows) { r in PointMark(x: .value("x", r.x), y: .value("y", r.y)).foregroundStyle(by: .value("k", r.k)).symbol(by: .value("k", r.k)).symbolSize(by: .value("y", r.y)) }.chartForegroundStyleScale(["p": .red, "q": .green, "r": .black]).chartSymbolScale(["p": .plus, "q": .cross, "r": .asterisk]).chartSymbolSizeScale(range: 50...400))
 go("lines", Chart(rows) { r in LineMark(x: .value("x", r.x), y: .value("y", r.y), series: .value("k", r.k)).lineStyle(by: .value("k", r.k)) })
 go("sectors", Chart(rows) { r in SectorMark(angle: .value("y", r.y), innerRadius: .fixed(30), outerRadius: .inset(10), angularInset: 1.5).cornerRadius(4).foregroundStyle(by: .value("k", r.k)) })
 go("sectorsr", Chart(rows) { r in SectorMark(angle: .value("y", r.y), outerRadius: .ratio(0.7)).foregroundStyle(by: .value("k", "\(r.id)")) })
 go("lineplot", Chart { LinePlot(x: "x", y: "y") { sin($0) }.foregroundStyle(.red); AreaPlot(x: "x", y: "y") { $0 * 0.1 }.opacity(0.3); AreaPlot(x: "x", yStart: "a", yEnd: "b", domain: -2...2) { (yStart: $0, yEnd: $0 + 1) }.foregroundStyle(.green) }.chartXScale(domain: -5...5).chartYScale(domain: -2...2))
 go("param", Chart { LinePlot(x: "x", y: "y", t: "t", domain: 0...(2 * .pi)) { (x: cos($0), y: sin(2 * $0)) } })
 go("barplot", Chart { BarPlot(rows, x: .value("x", \.x), y: .value("y", \.y), width: 9).foregroundStyle(by: .value("k", \.k)) })
 go("pointplot", Chart { PointPlot(rows, x: .value("x", \.x), y: .value("y", \.y)).symbol(by: .value("k", \.k)).symbolSize(by: .value("a", \.a)) })
 go("lineplot2", Chart { LinePlot(rows, x: .value("x", \.x), y: .value("y", \.y)).interpolationMethod(.monotone).lineStyle(StrokeStyle(lineWidth: 4)); RulePlot(rows, x: .value("x", \.x), yStart: .value("a", \.a), yEnd: .value("b", \.b)).foregroundStyle(.gray) })
 go("rectplot", Chart { RectanglePlot(rows, xStart: .value("x", \.a), xEnd: .value("x", \.b), y: .value("y", \.y), height: 5).opacity(0.4) })
 go("sectorplot", Chart { SectorPlot(rows, angle: .value("y", \.y), innerRadius: .ratio(0.3)).foregroundStyle(by: .value("k", \.k)) })
 let many = (0..<10).map { D(n: "c\($0)", v: 1) }
  let l = Chart(many) { d in ForEach(0..<2, id: \.self) { i in LineMark(x: .value("x", i), y: .value("v", Int(d.n.dropFirst())!)).symbol(by: .value("n", d.n)) } }
 save("linesym", l.chartXAxis(.hidden).chartYAxis(.hidden).frame(width: 300, height: 250))
 save("linesymbig", Chart(many) { d in LineMark(x: .value("x", Int(d.n.dropFirst())!), y: .value("v", 1)).symbol(.circle).symbolSize(400) }.chartXAxis(.hidden).chartYAxis(.hidden).frame(width: 300, height: 60))
 save("sizenames", Chart(many) { d in PointMark(x: .value("x", d.n), y: .value("v", 1)).symbolSize(by: .value("n", d.n)) }.chartXAxis(.hidden).chartYAxis(.hidden).frame(width: 600, height: 150))
 for (k, hi) in ([10, 100, 1000] as [Double]).enumerated() { save("sizenum\(k)", Chart(1..<6, id: \.self) { (i: Int) in PointMark(x: .value("x", i), y: .value("v", 1)).symbolSize(by: .value("n", Double(i) * hi / 5)) }.chartXAxis(.hidden).chartYAxis(.hidden).frame(width: 300, height: 100)) }
 save("sizeneg", Chart(1..<6, id: \.self) { (i: Int) in PointMark(x: .value("x", i), y: .value("v", 1)).symbolSize(by: .value("n", Double(i) + 20)) }.chartXAxis(.hidden).chartYAxis(.hidden).frame(width: 300, height: 100))
 let b = Chart(0..<4, id: \.self) { i in BarMark(x: .value("x", i), y: .value("y", "I\(i)"), width: 5) }.chartXAxis(.hidden)
 for h in [40.0, 60, 72, 80, 100, 150] as [CGFloat] { save("hb\(h)", b.frame(width: 100, height: h)) }
 save("corner", Chart(0..<4, id: \.self) { i in BarMark(x: .value("x", "I\(i % 2)"), y: .value("y", i + 3)).cornerRadius(8).foregroundStyle(by: .value("k", "\(i)")) }.chartXAxis(.hidden).chartYAxis(.hidden).frame(width: 200, height: 150))
 for (n, m) in [("cat", InterpolationMethod.catmullRom), ("card", .cardinal), ("mono", .monotone), ("s", .stepStart), ("c", .stepCenter), ("e", .stepEnd)] { save("curve-" + n, Chart(0..<9, id: \.self) { i in AreaMark(x: .value("x", Double(i * i)), y: .value("y", (i * 7) % 11)).interpolationMethod(m).opacity(0.3); LineMark(x: .value("x", Double(i * i)), y: .value("y", (i * 7) % 11)).interpolationMethod(m) }.chartXAxis(.hidden).chartYAxis(.hidden).frame(width: 200, height: 150)) }
 for (n, a) in [("top", AnnotationPosition.top), ("bottom", .bottom), ("leading", .leading), ("trailing", .trailing), ("topLeading", .topLeading), ("bottomTrailing", .bottomTrailing), ("overlay", .overlay)] { save("ann-" + n, Chart(0..<3, id: \.self) { i in BarMark(x: .value("x", "I\(i)"), y: .value("y", i + 4)).annotation(position: a, alignment: .trailing) { Color.red.frame(width: 12, height: 10) } }.chartXAxis(.hidden).frame(width: 200, height: 150)) }
 // a layer whose style is a view around the picture of its marks
 @MainActor func layer(_ name: String, @ChartContentBuilder _ content: () -> some ChartContent) { save("layer-" + name, Chart(content: content).chartXScale(domain: 0...10).chartYScale(domain: 0...10).chartXAxis(.hidden).chartYAxis(.hidden).frame(width: 200, height: 150)) }
 @MainActor func box(_ x: Double) -> some ChartContent { RectangleMark(xStart: .value("x", x), xEnd: .value("x", x + 3), yStart: .value("y", 2), yEnd: .value("y", 8)) }
 layer("plain") { box(1).foregroundStyle(.red).compositingLayer { $0 } }
 layer("background") { box(0).foregroundStyle(.green); box(1).foregroundStyle(.red).compositingLayer { $0.background(.blue.opacity(0.5)) }; box(5).foregroundStyle(.green) }
 layer("opacity") { Plot { box(1).foregroundStyle(.red); box(3).foregroundStyle(.blue) }.compositingLayer { $0.opacity(0.5) } }
 layer("twice") { box(1).foregroundStyle(.red).compositingLayer { layer in ZStack { layer; layer.offset(x: 80) } } }
 layer("without") { box(1).foregroundStyle(.red).compositingLayer { _ in Color.clear } }
 layer("stack") { box(1).foregroundStyle(.red).compositingLayer { layer in VStack(spacing: 0) { layer; Color.blue } } }
 layer("frame") { box(1).foregroundStyle(.red).compositingLayer { $0.frame(width: 100, height: 50) } }
 layer("padding") { box(1).foregroundStyle(.red).compositingLayer { $0.padding(20).background(.blue) } }
 layer("effects") { box(1).foregroundStyle(.red).compositingLayer { $0.background(.blue) }.opacity(0.5).offset(x: 40) }
 layer("order") { box(1).foregroundStyle(.red).compositingLayer { $0.background(.blue) }.zIndex(1); box(5).foregroundStyle(.green) }
 layer("annotation") { box(1).foregroundStyle(.red).annotation(position: .overlay) { Color.green.frame(width: 20, height: 20) }.compositingLayer { $0.offset(x: 80) } }
 layer("style") { box(1).compositingLayer { $0.foregroundStyle(.green) } }
 // the style of what has none
 save("foreground", Chart { box(1); box(5).foregroundStyle(.secondary) }.chartXAxis(.hidden).chartYAxis(.hidden).foregroundStyle(.red).frame(width: 200, height: 150))
 save("foreground-none", Chart { box(1).foregroundStyle(.primary); box(5).foregroundStyle(.secondary) }.chartXAxis(.hidden).chartYAxis(.hidden).frame(width: 200, height: 150))
 save("foreground-annotation", Chart { box(1).annotation(position: .overlay) { Rectangle().frame(width: 50, height: 50) } }.chartXAxis(.hidden).chartYAxis(.hidden).foregroundStyle(.red).frame(width: 200, height: 150))
 save("foreground-symbol", Chart { PointMark(x: .value("x", 5), y: .value("y", 5)).symbol { Rectangle().frame(width: 60, height: 60) } }.chartXAxis(.hidden).chartYAxis(.hidden).frame(width: 200, height: 150))
}
