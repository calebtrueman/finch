// SPDX-License-Identifier: MIT OR Apache-2.0
// Where charts have their plots, labels and legends, what a proxy says of places and values, the
// sizes of scrolled charts and the values on their axes. The numbers are Apple's
// (charts-layout.pixels), within the width of a letter: the text is Finch's own font's.
import AppKit
import Charts
import SwiftUI

func r(_ v: CGFloat) -> String { var s = String(format: "%.3f", v); while s.contains(".") && (s.hasSuffix("0") || s.hasSuffix(".")) { let d = s.hasSuffix("."); s.removeLast(); if d { break } }; return s }
func r(_ v: CGRect) -> String { "(\(r(v.minX)) \(r(v.minY)) \(r(v.width)) \(r(v.height)))" }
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
struct D: Identifiable { var id = UUID(); var n: String; var v: Double; var g = "g"; var x = 0.0 }

/// What was noted last under each name, as a view can be laid out more than once.
nonisolated(unsafe) var notes: [(name: String, value: String)] = []
func note(_ name: String, _ value: String) {
    if let index = notes.firstIndex(where: { $0.name == name }) { notes[index].value = value } else { notes.append((name, value)) }
}
@MainActor func flush(within tolerance: Double = 2.5) {
    for (name, value) in notes { compare(name, value, within: tolerance) }
    notes = []
}
@MainActor func save(_ name: String, _ view: some View) { _ = ImageRenderer(content: view).cgImage; flush() }

/// A window that isn't on any screen.
@MainActor func host(_ v: some View, _ w: CGFloat, _ h: CGFloat) -> NSWindow {
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: w, height: h), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: v.frame(width: w, height: h))
    window.setFrameOrigin(CGPoint(x: -5000, y: -5000))
    window.alphaValue = 0
    window.orderFrontRegardless()
    window.contentView!.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
    return window
}
@MainActor func go(_ n: String, _ c: some View, _ w: CGFloat = 300, _ h: CGFloat = 200) {
    save(n, c.chartOverlay { p in GeometryReader { g in
        let _ = note(n, r(p.plotFrame.map { g[$0] } ?? .zero) + " " + r(p.plotContainerFrame.map { g[$0] } ?? .zero) + " " + r(p.plotSize.width) + " " + r(p.plotSize.height))
        Color.clear
    } }.frame(width: w, height: h))
}
func f(_ n: String, _ s: String) -> some View { Text(s) }

printCharts()
let bars = [D(n: "A", v: 3), D(n: "B", v: 7), D(n: "C", v: 5)]
let pts: [D] = (0..<10).map { (i: Int) -> D in let v = Double((i * 7) % 11) * 13; return D(n: "\(i)", v: v, g: i % 2 == 0 ? "even" : "odd", x: Double(i) * 1.7) }

MainActor.assumeIsolated {
 go("bar", Chart(bars) { BarMark(x: .value("Name", $0.n), y: .value("Value", $0.v)) })
 go("hbar", Chart(bars) { BarMark(x: .value("Value", $0.v), y: .value("Name", $0.n)) })
 go("line", Chart(pts) { LineMark(x: .value("X", $0.x), y: .value("Value", $0.v)) })
 go("lines", Chart(pts) { LineMark(x: .value("X", $0.x), y: .value("Value", $0.v)).foregroundStyle(by: .value("Kind", $0.g)) })
 go("points", Chart(pts) { PointMark(x: .value("X", $0.x), y: .value("Value", $0.v)).foregroundStyle(by: .value("Kind", $0.g)).symbol(by: .value("Kind", $0.g)) })
 go("area", Chart(pts) { AreaMark(x: .value("X", $0.x), y: .value("Value", $0.v)).foregroundStyle(by: .value("Kind", $0.g)) })
 go("rule", Chart { RuleMark(y: .value("Y", 5.0)); RuleMark(x: .value("X", 3.0)); PointMark(x: .value("X", 1.0), y: .value("Y", 2.0)) })
 go("sector", Chart(bars) { SectorMark(angle: .value("V", $0.v), innerRadius: .ratio(0.5), angularInset: 2).foregroundStyle(by: .value("N", $0.n)) })
 go("empty", Chart { })
 go("stack", Chart(pts) { BarMark(x: .value("K", Int($0.x) % 3 == 0 ? "p" : "q"), y: .value("Value", $0.v)).foregroundStyle(by: .value("Kind", $0.g)) })
}

var cal = Calendar.current
let t0 = cal.date(from: DateComponents(year: 2024, month: 1, day: 10, hour: 8, minute: 7))!
let day = 86400.0
func items(_ n: Int) -> [D] { (0..<n).map { (i: Int) -> D in let v = Double((i * 7) % 11) * 13; return D(n: "Item \(i)", v: v, g: ["even", "odd", "third"][i % 3], x: Double(i)) } }
@MainActor func dates(_ n: String, _ len: Double) { go("d" + n, Chart(0..<5, id: \.self) { i in LineMark(x: .value("d", t0 + len * Double(i) / 4), y: .value("v", Double(i * i))) }) }
@MainActor func dated() {
 dates("0-5m", 300); dates("1-3h", 3*3600); dates("2-1d", day); dates("3-6d", 6*day); dates("4-20d", 20*day); dates("5-90d", 90*day); dates("6-1y", 366*day); dates("7-5y", 1827*day)
 go("e0", Chart(0..<5, id: \.self) { i in BarMark(x: .value("d", t0 + day * Double(i), unit: .day), y: .value("v", Double(i * i + 1))) })
 go("e1", Chart(items(12)) { BarMark(x: .value("d", $0.n), y: .value("v", $0.v)) })
 go("e2", Chart(items(12)) { BarMark(x: .value("d", $0.v), y: .value("v", $0.n)) })
 go("e3", Chart(items(6)) { BarMark(x: .value("d", Int($0.x)), y: .value("v", $0.v)) })
 go("e4", Chart(items(6)) { BarMark(x: .value("d", $0.n), y: .value("v", $0.v)).position(by: .value("g", $0.g)).foregroundStyle(by: .value("g", $0.g)) })
 go("e5", Chart(items(6)) { PointMark(x: .value("d", $0.x), y: .value("v", $0.v)) }.chartXAxisLabel("Across").chartYAxisLabel("Up"))
}
@MainActor func labelled() {
 let c = Chart(items(8)) { LineMark(x: .value("d", $0.x), y: .value("v", $0.v)) }
 go("f0", c.chartYAxis { AxisMarks(position: .leading) })
 go("f1", c.chartXAxis { AxisMarks(position: .top) }.chartYAxis(.hidden))
 go("f2", c.chartXAxis { AxisMarks(preset: .aligned) }.chartYAxis { AxisMarks(preset: .aligned) })
 go("f3", c.chartXAxis { AxisMarks(preset: .extended) }.chartYAxis { AxisMarks(preset: .extended) })
 go("f4", c.chartXAxis { AxisMarks(preset: .inset) }.chartYAxis { AxisMarks(preset: .inset) })
 go("f5", c.chartXAxis { AxisMarks(values: [0.0, 3, 7]) }.chartYAxis { AxisMarks(values: .automatic(desiredCount: 6)) })
 go("f6", c.chartXAxis { AxisMarks { AxisTick(); AxisValueLabel("L", centered: true) } }.chartYAxis { AxisMarks { v in AxisValueLabel { VStack { Text("a"); Text("\(v.index)/\(v.count)") } } } })
 go("f7", c.chartXScale(domain: -2...9).chartYScale(domain: 10...100))
 go("f8", c.chartXScale(domain: -2...9, range: .plotDimension(padding: 20)).chartYScale(domain: .automatic(includesZero: false)).chartPlotStyle { $0.background(.yellow.opacity(0.3)).border(.red) })
}
@MainActor func drawn() {
 go("g3", Chart { RectangleMark(xStart: .value("a", 1), xEnd: .value("b", 3), yStart: .value("c", 2), yEnd: .value("d", 5)); RectangleMark(x: .value("a", 5), y: .value("b", 4)); RuleMark(xStart: .value("a", 2), xEnd: .value("b", 6), y: .value("y", 3)).foregroundStyle(.red).lineStyle(StrokeStyle(lineWidth: 3, dash: [4, 2])) })
 go("g4", Chart(items(8)) { d in AreaMark(x: .value("d", d.x), y: .value("v", d.v)).interpolationMethod(.monotone).foregroundStyle(.linearGradient(colors: [.red, .blue], startPoint: .top, endPoint: .bottom)) })
 go("g5", Chart(items(8)) { d in PointMark(x: .value("d", d.x), y: .value("v", d.v)).foregroundStyle(by: .value("v", d.v)) })
 go("g6", Chart { LinePlot(x: "x", y: "sin", function: { sin($0) }) }.chartXScale(domain: -5...5).chartYScale(domain: -1...1))
 go("g7", Chart(items(4)) { d in RectangleMark(x: .value("d", d.n), y: .value("v", d.g)).foregroundStyle(by: .value("v", d.v)) })
 go("g8", Chart(items(9)) { d in LineMark(x: .value("d", d.x), y: .value("v", d.v)).foregroundStyle(by: .value("g", d.g)).symbol(by: .value("g", d.g)).lineStyle(by: .value("g", d.g)) })
}
MainActor.assumeIsolated { dated(); labelled(); drawn() }

MainActor.assumeIsolated {
 let c = Chart(bars) { d in BarMark(x: .value("d", d.n), y: .value("v", d.v)) }
 let l = Chart(bars) { d in LineMark(x: .value("d", d.v), y: .value("v", d.v * 20)) }
 go("labels-bar", c.chartXAxis { AxisMarks { v in AxisGridLine(); AxisTick(); AxisValueLabel { f("x", v.as(String.self)!) } } }.chartYAxis { AxisMarks { v in AxisGridLine(); AxisTick(); AxisValueLabel { f("y", "\(v.as(Int.self)!)") } } })
 for (n, p) in [("auto", AxisMarkPreset.automatic), ("aligned", .aligned), ("extended", .extended), ("inset", .inset)] {
  go("labels-line" + n, l.chartXAxis { AxisMarks(preset: p) { v in AxisGridLine(); AxisTick(); AxisValueLabel { f("x", "\(v.as(Int.self)!)") } } }.chartYAxis { AxisMarks(preset: p) { v in AxisGridLine(); AxisTick(); AxisValueLabel { f("y", "\(v.as(Int.self)!)") } } })
 }
 go("labels-leading", l.chartXAxis { AxisMarks(position: .top) { v in AxisGridLine(); AxisTick(); AxisValueLabel { f("x", "\(v.as(Int.self)!)") } } }.chartYAxis { AxisMarks(position: .leading) { v in AxisGridLine(); AxisTick(); AxisValueLabel { f("y", "\(v.as(Int.self)!)") } } })
 go("labels-labelonly", l.chartXAxis { AxisMarks { v in AxisValueLabel { f("x", "\(v.as(Int.self)!)") } } }.chartYAxis { AxisMarks { v in AxisValueLabel { f("y", "\(v.as(Int.self)!)") } } })
 go("labels-centered", l.chartXAxis { AxisMarks { v in AxisTick(); AxisValueLabel(centered: true) { f("x", "\(v.as(Int.self)!)") } } }.chartYAxis { AxisMarks { v in AxisTick(); AxisValueLabel(centered: true) { f("y", "\(v.as(Int.self)!)") } } })
 go("labels-uncentered", l.chartXAxis { AxisMarks { v in AxisTick(); AxisValueLabel(centered: false) { f("x", "\(v.as(Int.self)!)") } } }.chartYAxis { AxisMarks { v in AxisTick(); AxisValueLabel(centered: false) { f("y", "\(v.as(Int.self)!)") } } })
 go("labels-anchor", l.chartXAxis { AxisMarks { v in AxisTick(); AxisValueLabel(anchor: .topTrailing) { f("x", "\(v.as(Int.self)!)") } } }.chartYAxis { AxisMarks { v in AxisTick(); AxisValueLabel(anchor: .bottomLeading) { f("y", "\(v.as(Int.self)!)") } } })
 go("labels-spacing", l.chartXAxis { AxisMarks { v in AxisTick(length: 10); AxisValueLabel(horizontalSpacing: 9, verticalSpacing: 11) { f("x", "\(v.as(Int.self)!)") } } }.chartYAxis { AxisMarks { v in AxisTick(length: 10); AxisValueLabel(horizontalSpacing: 9, verticalSpacing: 11) { f("y", "\(v.as(Int.self)!)") } } })
 go("labels-orient", l.chartXAxis { AxisMarks { v in AxisTick(); AxisValueLabel(orientation: .vertical) { f("x", "\(v.as(Int.self)!)00") } } }.chartYAxis { AxisMarks { v in AxisTick(); AxisValueLabel(orientation: .verticalReversed) { f("y", "\(v.as(Int.self)!)") } } })
 go("labels-legend", Chart(bars) { d in BarMark(x: .value("d", d.v), y: .value("v", d.v)).foregroundStyle(by: .value("n", d.n)) }.chartLegend { f("l", "legend") })
 go("labels-labels", l.chartXAxisLabel { f("xl", "across") }.chartYAxisLabel { f("yl", "up") })
 go("labels-labels2", l.chartXAxisLabel(position: .bottom) { f("xl", "across") }.chartYAxisLabel(position: .trailing) { f("yl", "up") })
 go("labels-labels3", l.chartXAxisLabel(position: .top, alignment: .trailing) { f("xl", "across") }.chartYAxisLabel(position: .leading, alignment: .bottom, spacing: 9) { f("yl", "up") })
 for (n, p) in [("top", AnnotationPosition.top), ("leading", .leading), ("trailing", .trailing), ("overlay", .overlay), ("bottom", .bottom), ("topTrailing", .topTrailing)] { go("labels-legend" + n, Chart(bars) { d in LineMark(x: .value("d", d.v), y: .value("v", d.v)).foregroundStyle(by: .value("n", d.n)) }.chartLegend(position: p) { f("l", "legend") }) }
}

MainActor.assumeIsolated {
 let c = Chart(bars) { d in BarMark(x: .value("d", d.n), y: .value("v", d.v)).foregroundStyle(by: .value("n", d.n)) }
 go("legend-default", c)
 for h in [10.0, 16, 20, 40] as [CGFloat] { go("legend-rect\(h)", c.chartLegend { Rectangle().frame(width: 40, height: h) }); go("legend-rects5 \(h)", c.chartLegend(spacing: 5) { Rectangle().frame(width: 40, height: h) }) }
 go("legend-text", c.chartLegend { Text("x").font(.caption) }); go("legend-text2", c.chartLegend { Text("x").font(.title) })
 go("legend-sp0", c.chartLegend(position: .bottom, spacing: 0)); go("legend-sp20", c.chartLegend(position: .bottom, spacing: 20)); go("legend-center", c.chartLegend(position: .bottom, alignment: .center)); go("legend-trail", c.chartLegend(position: .trailing)); go("legend-trailc", c.chartLegend(position: .trailing, alignment: .center)); go("legend-lead", c.chartLegend(position: .leading)); go("legend-top", c.chartLegend(position: .top)); go("legend-over", c.chartLegend(position: .overlay))
 // intrinsic sizes
 func size(_ n: String, _ v: some View) { let h = NSHostingController(rootView: v); note("size-" + n, [CGSize(width: 1000, height: 1000), .zero, CGSize(width: 50, height: 30)].map { s in let q = h.sizeThatFits(in: s); return "\(r(q.width))x\(r(q.height))" }.joined(separator: " ")); MainActor.assumeIsolated { flush() } }
 size("chart", c); size("fixed", c.fixedSize()); size("sector", Chart(bars) { SectorMark(angle: .value("a", $0.v)) }.fixedSize())

 _ = ImageRenderer(content: c.chartBackground { p in
  let _ = note("places", [p.position(forX: "A"), p.positionRange(forX: "A")?.lowerBound, p.positionRange(forX: "A")?.upperBound, p.position(forY: 3)].map { $0.map { r($0) } ?? "nil" }.joined(separator: " "))
  let _ = note("values", [p.value(atY: 100, as: Double.self).map { r($0 * 10) }, p.value(atX: -5, as: String.self) == nil ? "0" : "1", p.value(atX: 100, as: String.self) == "B" ? "1" : "0"].map { $0 ?? "nil" }.joined(separator: " "))
  Color.clear }.frame(width: 300, height: 200)).cgImage
 flush()
}

// MARK: Scrolled charts

struct Scrolled<C: View>: View {
    let name: String, chart: C
    var body: some View {
        chart.chartOverlay { p in GeometryReader { g in
            let _ = note(name, r(p.plotFrame.map { g[$0] } ?? .zero) + " " + r(p.plotContainerFrame.map { g[$0] } ?? .zero) + " " + r(p.plotSize.width) + " " + r(p.plotSize.height) + " " + (p.value(atX: 0, as: Double.self).map { r($0) } ?? "nil") + " " + (p.position(forX: 5).map { r($0) } ?? "nil"))
            Color.clear
        } }
    }
}
MainActor.assumeIsolated {
 NSApplication.shared.setActivationPolicy(.prohibited)
 @MainActor func base(_ n: Int = 20) -> some View { Chart(0..<n, id: \.self) { LineMark(x: .value("x", $0), y: .value("y", $0 * 3 % 17)) } }
 @MainActor func see(_ name: String, _ v: some View) { let w = host(Scrolled(name: name, chart: v), 300, 200); w.orderOut(nil); flush(within: 5) }
 see("plain", base())
 see("axes", base().chartScrollableAxes(.horizontal))
 see("len", base().chartScrollableAxes(.horizontal).chartXVisibleDomain(length: 5))
 see("len30", base().chartScrollableAxes(.horizontal).chartXVisibleDomain(length: 30))
 see("lenonly", base().chartXVisibleDomain(length: 5))
 see("init", base().chartScrollableAxes(.horizontal).chartXVisibleDomain(length: 5).chartScrollPosition(initialX: 7))
 see("initend", base().chartScrollableAxes(.horizontal).chartXVisibleDomain(length: 5).chartScrollPosition(initialX: 18))
 see("v", base().chartScrollableAxes(.vertical).chartYVisibleDomain(length: 5))
 see("both", base().chartScrollableAxes([.horizontal, .vertical]).chartYVisibleDomain(length: 5).chartXVisibleDomain(length: 5))
 see("names", Chart(0..<12, id: \.self) { BarMark(x: .value("x", "n\($0)"), y: .value("y", $0)) }.chartScrollableAxes(.horizontal).chartXVisibleDomain(length: 4))
 see("names0", Chart(0..<40, id: \.self) { BarMark(x: .value("x", "n\($0)"), y: .value("y", $0)) }.chartScrollableAxes(.horizontal))
 see("dates", Chart(0..<40, id: \.self) { BarMark(x: .value("x", Date(timeIntervalSinceReferenceDate: Double($0) * 86400), unit: .day), y: .value("y", $0)) }.chartScrollableAxes(.horizontal).chartXVisibleDomain(length: 86400 * 7))
 see("dates0", Chart(0..<400, id: \.self) { BarMark(x: .value("x", Date(timeIntervalSinceReferenceDate: Double($0) * 86400), unit: .day), y: .value("y", $0)) }.chartScrollableAxes(.horizontal))

 // the values on the axes, in the order of their places
 @MainActor func ax(_ n: String, _ v: some View, _ w: CGFloat = 300, _ h: CGFloat = 200) {
  var seen: [String: [Int: String]] = [:]
  func see(_ axis: String, _ v: AxisValue) {
   if v.index == 0 { seen[axis] = [:] }
   seen[axis, default: [:]][v.index] = v.as(Double.self).map { r($0) } ?? v.as(Date.self).map { "\(Int($0.timeIntervalSinceReferenceDate / 3600))" } ?? v.as(String.self) ?? "?"
  }
  let window = host(v.chartXAxis { AxisMarks { v in let _ = see("x", v); AxisGridLine(); AxisValueLabel() } }.chartYAxis { AxisMarks { v in let _ = see("y", v); AxisGridLine(); AxisValueLabel() } }, w, h)
  window.orderOut(nil)
  for axis in ["x", "y"] { compare("\(n) \(axis)", (seen[axis] ?? [:]).sorted { $0.key < $1.key }.map(\.value).joined(separator: " "), within: 0) }
 }
 ax("plain", base()); ax("axes", base().chartScrollableAxes(.horizontal))
 for l in [2, 5, 10, 19, 30, 100] { if l != 100 { ax("len\(l)", base().chartScrollableAxes(.horizontal).chartXVisibleDomain(length: l)) } }
 ax("v5", base().chartScrollableAxes(.vertical).chartYVisibleDomain(length: 5)); ax("v0", base().chartScrollableAxes(.vertical))
 ax("dom", base().chartXScale(domain: 0...19).chartScrollableAxes(.horizontal).chartXVisibleDomain(length: 5))
 for l in [7.0, 30, 90] { ax("dates\(l)", Chart(0..<200, id: \.self) { BarMark(x: .value("x", Date(timeIntervalSinceReferenceDate: Double($0) * 86400), unit: .day), y: .value("y", $0)) }.chartScrollableAxes(.horizontal).chartXVisibleDomain(length: 86400 * l)) }
 ax("cnt", base().chartScrollableAxes(.horizontal).chartXVisibleDomain(length: 5), 500)
 ax("names", Chart(0..<12, id: \.self) { BarMark(x: .value("x", "n\($0)"), y: .value("y", $0)) }.chartScrollableAxes(.horizontal).chartXVisibleDomain(length: 4))
}

// where values are when dates go down, when bars are stacked in one direction, and when the kinds
// of numbers are mixed
MainActor.assumeIsolated {
    @MainActor func places<P: Plottable>(_ name: String, _ chart: some View, _ axis: Axis, _ values: [P]) {
        save(name, chart.chartOverlay { proxy in
            let _ = note(name, r(proxy.plotSize.width) + " " + r(proxy.plotSize.height) + " " + values.map { (axis == .horizontal ? proxy.position(forX: $0) : proxy.position(forY: $0)).map { r($0) } ?? "nil" }.joined(separator: " "))
            Color.clear
        }.frame(width: 300, height: 200))
    }
    let start = Calendar.current.startOfDay(for: Date(timeIntervalSinceReferenceDate: 0)), days = (0..<4).map { Calendar.current.date(byAdding: .day, value: $0, to: start)! }
    let three = Array(0..<3), numbers = [0, 1, 2, 3]
    places("dates down", Chart(three, id: \.self) { PointMark(x: .value("X", $0), y: .value("Y", days[$0])) }, .vertical, days)
    places("days down", Chart(three, id: \.self) { BarMark(x: .value("X", $0 + 1), y: .value("Y", days[$0], unit: .day)) }, .vertical, days)
    places("ranges down", Chart(three, id: \.self) { BarMark(x: .value("X", "\($0)"), yStart: .value("Y", days[$0]), yEnd: .value("Y", days[$0 + 1])) }, .vertical, days)
    places("dates reversed", Chart(three, id: \.self) { PointMark(x: .value("X", $0), y: .value("Y", days[$0])) }.chartYScale(domain: .automatic(reversed: true)), .vertical, days)
    places("one line", Chart(three, id: \.self) { BarMark(x: .value("X", $0 + 1)) }, .horizontal, numbers)
    places("one column", Chart(three, id: \.self) { BarMark(y: .value("Y", $0 + 1)) }, .vertical, numbers)
    places("one line unstacked", Chart(three, id: \.self) { BarMark(x: .value("X", $0 + 1), stacking: .unstacked) }, .horizontal, numbers)
    places("one line of 100", Chart(three, id: \.self) { BarMark(x: .value("X", $0 + 1), stacking: .normalized) }, .horizontal, numbers)
    places("whole first", Chart { BarMark(x: .value("X", "a"), y: .value("Y", 2)); RuleMark(y: .value("Y", 1.5)) }, .vertical, numbers)
    places("part first", Chart { RuleMark(y: .value("Y", 1.5)); BarMark(x: .value("X", "a"), y: .value("Y", 2)) }, .vertical, numbers)
}
