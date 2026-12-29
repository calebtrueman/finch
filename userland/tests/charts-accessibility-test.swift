// SPDX-License-Identifier: MIT OR Apache-2.0
// What assistive technologies find in charts: an element for each name or round step along an axis,
// and in it the marks by what sets them apart. The words are compared as they are, the places with
// Apple's (charts-accessibility.pixels), within the width of a letter. No window comes on the screen.
import Accessibility
import AppKit
import Charts
import SwiftUI

setenv("TZ", "UTC", 1)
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
func r(_ v: CGFloat) -> String { var s = String(format: "%.3f", v); while s.contains(".") && (s.hasSuffix("0") || s.hasSuffix(".")) { let d = s.hasSuffix("."); s.removeLast(); if d { break } }; return s }
func r(_ v: CGRect) -> String { "(\(r(v.minX)) \(r(v.minY)) \(r(v.width)) \(r(v.height)))" }

private func get(_ o: NSObject, _ name: String) -> Any? {
    let selector = NSSelectorFromString(name)
    return o.responds(to: selector) ? o.perform(selector)?.takeUnretainedValue() : nil
}

private func frame(_ o: NSObject) -> CGRect {
    typealias Function = @convention(c) (NSObject, Selector) -> CGRect
    let selector = NSSelectorFromString("accessibilityFrame")
    return unsafeBitCast(o.method(for: selector), to: Function.self)(o, selector)
}

private func children(_ o: NSObject) -> [NSObject] { get(o, "accessibilityChildren") as? [NSObject] ?? [] }

private func words(_ o: NSObject) -> String {
    var words = [get(o, "accessibilityRole") as? String ?? "-"]
    for (name, key) in [("label", "accessibilityLabel"), ("id", "accessibilityIdentifier")] {
        if let text = get(o, key) as? String, !text.isEmpty { words.append("\(name) \(text.debugDescription)") }
    }
    if let content = get(o, "accessibilityCustomContent") as? [AXCustomContent], !content.isEmpty { words.append("content \(content.map { "\($0.label): \($0.value)" })") }
    return words.joined(separator: " ")
}

printCharts()
MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.prohibited)
    (NSApplication.shared as NSObject).accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
    @MainActor func go(_ name: String, _ view: some View) {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 200), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: 300, height: 200))
        window.setFrameOrigin(CGPoint(x: -5000, y: -5000))
        window.alphaValue = 0
        window.orderFrontRegardless()
        window.contentView!.layoutSubtreeIfNeeded()
        _ = window.contentView!.accessibilityChildren()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        var places: [String] = []
        // the chart's group, and what is in it
        for group in children(window.contentView!) where !children(group).isEmpty {
            let group = children(group).count == 1 && !children(children(group)[0]).isEmpty ? children(group)[0] : group
            if !CommandLine.arguments.contains("--measure") { print("\(name): \(words(group))") }
            for element in children(group) {
                let place = frame(element)
                if !CommandLine.arguments.contains("--measure") { print("  \(words(element))") }
                places.append(r(CGRect(x: place.minX + 5000, y: -4800 - place.maxY, width: place.width, height: place.height)))
            }
        }
        compare("\(name) places", places.joined(separator: " "), within: 3)
        window.orderOut(nil)
    }
    go("bars", Chart(0..<3, id: \.self) { BarMark(x: .value("Name", "n\($0)"), y: .value("Amount", $0 * 2 + 1)) })
    go("lines", Chart(0..<4, id: \.self) { LineMark(x: .value("X", Double($0) + 0.5), y: .value("Y", $0)).foregroundStyle(by: .value("Kind", $0 % 2 == 0 ? "even" : "odd")) })
    go("labels", Chart(0..<3, id: \.self) { i in PointMark(x: .value("X", i), y: .value("Y", i)).accessibilityLabel("L\(i)").accessibilityValue("V\(i)").accessibilityIdentifier("I\(i)").accessibilityHidden(i == 1) })
    go("label only", Chart(0..<3, id: \.self) { i in PointMark(x: .value("X", i), y: .value("Y", i)).accessibilityLabel("L\(i)") })
    go("value only", Chart(0..<3, id: \.self) { i in PointMark(x: .value("X", i), y: .value("Y", i)).accessibilityValue("V\(i)") })
    go("dates", Chart(0..<3, id: \.self) { i in BarMark(x: .value("D", Date(timeIntervalSinceReferenceDate: Double(i) * 86400 + 40000), unit: .day), y: .value("Y", Double(i) * 1.23456)) })
    go("range", Chart { RectangleMark(xStart: .value("A", 1), xEnd: .value("B", 2), yStart: .value("C", 3), yEnd: .value("D", 5)); RuleMark(y: .value("R", 4)); RuleMark(xStart: .value("p", 1), xEnd: .value("q", 2), y: .value("R", 4)) })
    go("sector", Chart(0..<3, id: \.self) { SectorMark(angle: .value("A", $0 + 1)).foregroundStyle(by: .value("K", "k\($0)")) })
    go("area", Chart(0..<3, id: \.self) { AreaMark(x: .value("X", $0), yStart: .value("Lo", $0), yEnd: .value("Hi", $0 + 2)).symbol(by: .value("S", "a")) })
    go("label chart", Chart(0..<2, id: \.self) { PointMark(x: .value("X", $0), y: .value("Y", $0)) }.accessibilityLabel("Whole"))
    for n in [5, 9, 10, 11, 12, 20, 25, 80] { go("n\(n)", Chart(0..<n, id: \.self) { PointMark(x: .value("X", $0), y: .value("Y", $0 * 7 % 13)) }) }
    for n in [9, 14, 40] { go("names\(n)", Chart(0..<n, id: \.self) { BarMark(x: .value("X", "n\($0)"), y: .value("Y", $0 * 7 % 13)) }) }
    go("two", Chart(0..<6, id: \.self) { BarMark(x: .value("X", "n\($0 / 2)"), y: .value("Y", $0 * 7 % 13 + 1)).foregroundStyle(by: .value("K", "k\($0 % 2)")) })
    go("hbars", Chart(0..<4, id: \.self) { BarMark(x: .value("X", $0 + 1), y: .value("Y", "n\($0)")) })
    go("vals", Chart(0..<4, id: \.self) { BarMark(x: .value("X", "n\($0 / 2)"), y: .value("Y", $0 + 1)).accessibilityLabel("L\($0)").accessibilityValue("V\($0)") })
    go("days", Chart(0..<30, id: \.self) { i in LineMark(x: .value("D", Date(timeIntervalSinceReferenceDate: Double(i) * 86400 + 40000)), y: .value("Y", Double(i) * 1.23456)) })
    go("frac", Chart(0..<4, id: \.self) { PointMark(x: .value("X", Double($0) * 1234.5678), y: .value("Y", $0)) })
    for n in [1, 3, 4, 5, 6, 8, 9, 10, 11, 13] { go("per\(n)", Chart(0..<n, id: \.self) { PointMark(x: .value("X", 3), y: .value("Y", $0)) }) }
    for n in [1, 3, 5, 6, 7] { go("name per\(n)", Chart(0..<(n * 2), id: \.self) { BarMark(x: .value("X", "n\($0 / n)"), y: .value("Y", $0)) }) }
    for (a, b) in [(0.0, 1.0), (0, 3), (0, 7), (2, 5), (-3, 4), (0, 37), (0, 99), (5, 6), (1000, 1100)] { for n in [2, 7, 30] { let q: [Double] = (0..<n).map { (i: Int) -> Double in a + (b - a) * Double(i) / Double(n - 1) }; go("dom \(a) \(b) \(n)", Chart(q, id: \.self) { (x: Double) in PointMark(x: .value("X", x), y: .value("Y", 1)) }) } }
    for l in [3600.0, 86400, 86400 * 5, 86400 * 60, 86400 * 400, 86400 * 4000] as [Double] { let q: [Date] = (0..<7).map { (i: Int) -> Date in Date(timeIntervalSinceReferenceDate: 1000 + l * Double(i) / 6) }; go("date \(Int(l))", Chart(q, id: \.self) { (d: Date) in PointMark(x: .value("X", d), y: .value("Y", 1)) }) }
    for (n, u) in [("hour", Calendar.Component.hour), ("weekOfYear", .weekOfYear), ("month", .month), ("year", .year)] { go("unit \(n)", Chart(0..<4, id: \.self) { BarMark(x: .value("X", Calendar.current.date(byAdding: u, value: ($0 as Int), to: Date(timeIntervalSinceReferenceDate: 1000))!, unit: u), y: .value("Y", $0)) }) }
    go("multi", Chart { ForEach(0..<3, id: \.self) { BarMark(x: .value("X", "n\($0)"), y: .value("Y", $0)) }; RuleMark(y: .value("Avg", 1.5)); PointMark(x: .value("X", "n1"), y: .value("Z", 2)) })
    go("hnum", Chart(0..<4, id: \.self) { BarMark(x: .value("X", $0 + 1), y: .value("Y", $0 * 3), height: 5) })
    go("heat", Chart(0..<4, id: \.self) { RectangleMark(x: .value("X", "x\($0 / 2)"), y: .value("Y", "y\($0 % 2)")).foregroundStyle(by: .value("V", $0)) })
    go("sym", Chart(0..<4, id: \.self) { PointMark(x: .value("X", $0), y: .value("Y", $0)).foregroundStyle(by: .value("C", "c\($0)")).symbol(by: .value("S", "s\($0 % 2)")).symbolSize(by: .value("Z", $0 * 10)) })
    // a legend whose rows fit one by one, though its columns together don't
    go("legend rows", Chart(0..<8, id: \.self) { PointMark(x: .value("X", 1), y: .value("Y", $0)).foregroundStyle(by: .value("C", ["long name one", "b", "c", "d", "e", "another long name, longer", "a third long name", "g"][$0])) })
    go("axisel", Chart(0..<3, id: \.self) { PointMark(x: .value("X", $0), y: .value("Y", $0)) }.chartXAxisLabel("Across").chartYAxis { AxisMarks { AxisValueLabel() } }.chartLegend(.visible))
    go("ann", Chart(0..<3, id: \.self) { i in PointMark(x: .value("X", i), y: .value("Y", i)).annotation { Text("an\(i)") } })
    go("lines2", Chart(0..<24, id: \.self) { i in LineMark(x: .value("X", i / 2), y: .value("Y", i)).foregroundStyle(by: .value("S", "s\(i % 2)")) })
    go("numstyle2", Chart(0..<4, id: \.self) { i in PointMark(x: .value("X", "n\(i / 2)"), y: .value("Y", i)).foregroundStyle(by: .value("Z", Double(i) * 1.23456)) })
    go("numx style", Chart(0..<24, id: \.self) { i in PointMark(x: .value("X", i), y: .value("Y", i)).foregroundStyle(by: .value("Z", Double(i) * 1.23456)) })
    go("ranges2", Chart(0..<4, id: \.self) { i in BarMark(xStart: .value("A", i), xEnd: .value("B", i + 2), y: .value("Y", "y\(i / 2)")) })
    go("rects2", Chart(0..<4, id: \.self) { i in RectangleMark(xStart: .value("A", 0), xEnd: .value("B", 1), yStart: .value("C", i), yEnd: .value("D", i + 1)) })
    go("units2", Chart(0..<4, id: \.self) { i in BarMark(x: .value("X", Date(timeIntervalSinceReferenceDate: Double(i / 2) * 86400 + 40000), unit: .day), y: .value("Y", i)).foregroundStyle(by: .value("K", "k\(i % 2)")) })
    go("labelx", Chart(0..<12, id: \.self) { i in PointMark(x: .value("X", i), y: .value("Y", i)).accessibilityLabel("L\(i)") })
    go("valuex", Chart(0..<12, id: \.self) { i in PointMark(x: .value("X", i), y: .value("Y", i)).accessibilityValue("V\(i)") })
    go("dodged one", Chart(0..<3, id: \.self) { i in BarMark(x: .value("X", "n\(i / 2)"), y: .value("Y", i)).position(by: .value("P", "p\(i % 2)")) })
    go("line and rule", Chart { ForEach(0..<3, id: \.self) { i in LineMark(x: .value("X", i), y: .value("Y", i)); PointMark(x: .value("X", i), y: .value("Y", i)) }; RuleMark(xStart: .value("a", 0), xEnd: .value("b", 1), y: .value("Y", 2)).accessibilityLabel("goal") })
    go("small", Chart(0..<3, id: \.self) { i in PointMark(x: .value("X", i), y: .value("Y", Double(i) * 0.123456)) })
    go("rect names", Chart(0..<2, id: \.self) { i in RectangleMark(x: .value("X", "x\(i)"), y: .value("Y", "y\(i)")).foregroundStyle(by: .value("V", i)) })
    for l in [40.0, 200, 700, 9000, 40000, 86400 * 9, 86400 * 130, 86400 * 1000, 86400 * 9000, 86400 * 30000] as [Double] { let q: [Date] = (0..<3).map { (i: Int) -> Date in Date(timeIntervalSinceReferenceDate: 1000 + l * Double(i) / 2) }; go("date \(Int(l))", Chart(q, id: \.self) { (d: Date) in PointMark(x: .value("X", d), y: .value("Y", 1)) }) }
    for m in [0.004, 0.03, 0.3, 9.9, 10, 100, 999, 12345, 2e6] as [Double] { let q: [Double] = (0..<20).map { (i: Int) -> Double in m * Double(i) / 19 }; go("num \(m)", Chart(q, id: \.self) { (d: Double) in PointMark(x: .value("X", d), y: .value("Y", 5 + d / 7)) }) }
    go("function", Chart { LinePlot(x: "x", y: "y", domain: -1...1) { $0 * $0 } })
    go("label some", Chart(0..<4, id: \.self) { i in BarMark(x: .value("X", "n\(i / 2)"), y: .value("Y", i + 1)).accessibilityLabel("L\(i)") })
    go("value some", Chart(0..<4, id: \.self) { i in BarMark(x: .value("X", "n\(i / 2)"), y: .value("Y", i + 1)).accessibilityValue("V\(i)") })
    go("one labelled", Chart(0..<2, id: \.self) { i in let m = BarMark(x: .value("X", "n"), y: .value("Y", i + 1)); if i == 0 { m.accessibilityLabel("L").accessibilityIdentifier("I") } else { m } })
    go("hidden some", Chart(0..<6, id: \.self) { i in BarMark(x: .value("X", "n\(i / 3)"), y: .value("Y", i + 1)).accessibilityHidden(i % 3 == 1).accessibilityIdentifier("I\(i)") })
    go("hidden most", Chart(0..<4, id: \.self) { i in BarMark(x: .value("X", "n\(i / 2)"), y: .value("Y", i + 1)).accessibilityHidden(i % 2 == 1) })
    go("series", Chart(0..<6, id: \.self) { i in LineMark(x: .value("X", i / 2), y: .value("Y", i), series: .value("S", "s\(i % 2)")) })
    go("series1", Chart(0..<3, id: \.self) { i in LineMark(x: .value("X", i), y: .value("Y", i), series: .value("S", "s\(i % 2)")) })
    go("three", Chart(0..<8, id: \.self) { i in PointMark(x: .value("X", "n\(i / 4)"), y: .value("Y", i)).foregroundStyle(by: .value("A", "a\(i % 2)")).symbol(by: .value("B", "b\(i / 2 % 2)")) })
    go("dup", Chart(0..<4, id: \.self) { i in PointMark(x: .value("X", "n\(i / 2)"), y: .value("Y", i)).foregroundStyle(by: .value("A", "a")) })
    go("same", Chart(0..<4, id: \.self) { i in PointMark(x: .value("X", "n\(i / 2)"), y: .value("Y", 1)) })
    go("size", Chart(0..<2, id: \.self) { i in PointMark(x: .value("X", "n\(i)"), y: .value("Y", i)).symbolSize(by: .value("Z", "z\(i)")).lineStyle(by: .value("L", "l\(i)")) })
    go("numstyle", Chart(0..<2, id: \.self) { i in PointMark(x: .value("X", "n\(i)"), y: .value("Y", i)).foregroundStyle(by: .value("Z", i)) })
    go("pos", Chart(0..<4, id: \.self) { i in BarMark(x: .value("X", "n\(i / 2)"), y: .value("Y", i)).position(by: .value("P", "p\(i % 2)")) })
    go("bothnames", Chart(0..<4, id: \.self) { i in PointMark(x: .value("X", "x\(i)"), y: .value("Y", "y\(i % 2)")) })
    go("ygroups", Chart(0..<4, id: \.self) { i in PointMark(x: .value("X", i), y: .value("Y", "y\(i % 2)")).foregroundStyle(by: .value("C", "c")) })
    go("ydates", Chart(0..<3, id: \.self) { i in BarMark(x: .value("X", i + 1), y: .value("Y", Date(timeIntervalSinceReferenceDate: Double(i) * 86400), unit: .day)) })
    go("gantt", Chart(0..<3, id: \.self) { i in BarMark(xStart: .value("A", i), xEnd: .value("B", i + 2), y: .value("Y", "y\(i)")) })
    go("barrange", Chart(0..<3, id: \.self) { i in BarMark(x: .value("X", "n\(i)"), yStart: .value("A", i), yEnd: .value("B", i + 2)) })
    go("ruleX", Chart(0..<3, id: \.self) { i in RuleMark(x: .value("X", i), yStart: .value("A", i), yEnd: .value("B", i + 2)); RuleMark(x: .value("X", 1.5)) })
    go("one d", Chart(0..<3, id: \.self) { i in BarMark(x: .value("X", i + 1)).foregroundStyle(by: .value("K", "k\(i)")) })
    go("reversed", Chart(0..<3, id: \.self) { i in PointMark(x: .value("X", i), y: .value("Y", i)) }.chartXScale(domain: .automatic(reversed: true)))
    go("domain", Chart(0..<5, id: \.self) { i in PointMark(x: .value("X", i), y: .value("Y", i)) }.chartXScale(domain: 1...3))
    go("sector ann", Chart(0..<2, id: \.self) { i in SectorMark(angle: .value("A", i + 1), innerRadius: .ratio(0.5)).foregroundStyle(by: .value("K", "k\(i)")).accessibilityLabel("L\(i)").accessibilityValue("V") })
    go("neg", Chart(0..<3, id: \.self) { i in BarMark(x: .value("X", i - 1), y: .value("Y", i - 1), width: 10) })
    go("bars num wide", Chart(0..<3, id: \.self) { i in BarMark(x: .value("X", i), y: .value("Y", i), width: .fixed(30)) })
    go("rect num", Chart(0..<3, id: \.self) { i in RectangleMark(x: .value("X", i), y: .value("Y", i), width: 20, height: 10) })
    go("order", Chart([3, 1, 2], id: \.self) { i in PointMark(x: .value("X", i), y: .value("Y", i)) })
    go("order names", Chart(["b", "a", "c"], id: \.self) { i in BarMark(x: .value("X", i), y: .value("Y", 1)) }.chartXScale(domain: ["a", "b", "c", "d"]))
    let two = Chart(0..<2, id: \.self) { i in PointMark(x: .value("X", i), y: .value("Y", i)) }
    go("button annotation", Chart(0..<2, id: \.self) { i in PointMark(x: .value("X", i), y: .value("Y", i)).annotation { Button("b\(i)") {} } })
    go("overlay", two.chartOverlay { _ in Button("over") {} })
    go("background", two.chartBackground { _ in Text("behind") })
    go("legend", two.chartLegend { Button("legend") {} })
    go("plot style", two.chartPlotStyle { $0.accessibilityLabel("plot").overlay { Text("on") } })
    go("symbol view", Chart(0..<2, id: \.self) { i in PointMark(x: .value("X", i), y: .value("Y", i)).symbol { Text("s\(i)") } })
    go("in stack", VStack { Text("above"); two })
    go("legend text", two.chartLegend { Text("legend") })
    go("legend text pos", two.chartLegend(position: .bottom) { Text("legend") })
    go("legend visible", two.chartLegend(.visible))
    go("legend styled", Chart(0..<2, id: \.self) { i in PointMark(x: .value("X", i), y: .value("Y", i)).foregroundStyle(by: .value("K", "k")) }.chartLegend { Text("legend") })
    go("hidden", two.accessibilityHidden(true))
}
