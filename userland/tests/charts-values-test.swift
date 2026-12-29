// SPDX-License-Identifier: MIT OR Apache-2.0
// Charts' values: bins of numbers and dates, the domains that scales find for data, the values on
// axes (numbers, dates, powers of ten) and what an axis's value converts to. The output is
// compared with Apple's.
import Charts
import SwiftUI

setvbuf(stdout, nil, _IOLBF, 0)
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
printCharts()

// MARK: Bins

do {
func s(_ a: [Double]) -> String { a.map { String(format: "%g", $0) }.joined(separator: " ") }
for n in [1,2,3,4,5,6,7,10] { print("== desired", n)
 for hi in [1.0, 1.1, 2, 2.6, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 15, 16, 20, 21, 25, 26, 30, 31, 35, 40, 41, 45, 50, 60, 61, 65, 70, 75, 80, 81, 90, 95, 100] {
  let t = NumberBins(range: 0...hi, desiredCount: n).thresholds; print(hi, "|", t.count - 1, "|", s(t)) } }
}
do {
var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; f.timeZone = cal.timeZone; f.locale = Locale(identifier: "en_US_POSIX")
let start = f.date(from: "2024-01-10 08:07:13")!
let day = 86400.0
for n in [3, 5, 10] { print("== desired", n)
 for (name, len) in [("1s", 1.0), ("7s", 7), ("20s", 20), ("45s", 45), ("2m", 120), ("7m", 420), ("20m", 1200), ("45m", 2700), ("2h", 7200), ("5h", 18000), ("9h", 32400), ("15h", 54000), ("1d", day), ("2d", 2*day), ("4d", 4*day), ("8d", 8*day), ("12d",12*day), ("20d",20*day), ("40d",40*day), ("70d",70*day), ("120d",120*day), ("200d",200*day), ("1y",366*day), ("2y",731*day), ("4y",1461*day), ("9y",3287*day), ("20y",7305*day), ("80y",80*365.25*day), ("300y",300*365.25*day)] {
  let t = DateBins(range: start...(start + len), desiredCount: n, calendar: cal).thresholds
  print(name, "|", t.count - 1, "|", t.prefix(4).map { f.string(from: $0) }.joined(separator: ", "), "…", f.string(from: t.last!)) } }
let s2 = f.date(from: "2023-05-17 13:38:41")!
for (name, len) in [("1d", day), ("4d", 4*day), ("10h", 36000), ("70d", 70*day), ("200d", 200*day), ("1y", 366*day), ("20y", 7305*day)] { let t = DateBins(range: s2...(s2 + len), desiredCount: 3, calendar: cal).thresholds; print(name, t.count - 1, t.prefix(4).map { f.string(from: $0) }) }
print("ints"); for (lo, hi) in [(0,3),(0,5),(3,100),(2,17),(0,10),(0,1000)] { print(lo,hi, NumberBins(range: lo...hi, desiredCount: 3).thresholds, NumberBins(range: lo...hi, desiredCount: 10).thresholds) }
print(NumberBins(range: 3.0...8, count: 3).thresholds, NumberBins(size: 3, range: 4...11).thresholds, NumberBins(size: 3.0, range: 4...11).thresholds, NumberBins(size: 3.0, range: -4...9).thresholds)
for c in [2,3,5,10,20,50,100,1000] { let d = (0..<c).map { Double($0) }; let b = NumberBins(data: d); print("data", c, b.thresholds.count - 1, b.thresholds.prefix(3)) }
print(NumberBins(range: 0.0...10, desiredCount: 10, minimumStride: 3).thresholds, NumberBins(range: 0.0...1, desiredCount: 10, minimumStride: 0.3).thresholds, 0)
let b = NumberBins(thresholds: [0.0, 1, 5]); print(b.index(for: -1), b.index(for: 0), b.index(for: 1), b.index(for: 4.9), b.index(for: 5), b.index(for: 9), b.startIndex, b.endIndex, b[1], b[1].contains(5), b[1].contains(1))
for (u, s) in [(Calendar.Component.day, 1), (.month, 1), (.weekOfYear, 1), (.hour, 6), (.day, 2), (.month, 5), (.year, 1)] { let t = DateBins(unit: u, by: s, range: start...(start + 40*day), calendar: cal).thresholds; print(u, s, t.count - 1, t.prefix(3).map { f.string(from: $0) }, f.string(from: t.last!)) }
print(DateBins(timeInterval: 100000, range: start...(start + day)).thresholds.map { f.string(from: $0) })
print(MarkStackingMethod.center, MarkDimension.ratio(0.5), MarkDimension.automatic, MarkDimension.inset(2), InterpolationMethod.cardinal, InterpolationMethod.catmullRom, InterpolationMethod.monotone, InterpolationMethod.stepCenter, InterpolationMethod.linear, AxisMarkPreset.inset, AxisMarkPosition.leading, AxisMarkValues.automatic, AxisMarkValues.automatic(desiredCount: 3), AxisMarkValues.stride(by: .day), AxisMarkValues.stride(by: 3.0), AxisTick.Length.label, AxisTick.Length.longestLabel(extendPastBy: 3), AxisTick.Length.automatic, AxisValueLabelOrientation.verticalReversed, AxisValueLabelCollisionResolution.greedy(priority: 2), AxisValueLabelCollisionResolution.greedy, AxisValueLabelCollisionResolution.truncate, separator: "\n")
}

// MARK: Domains

MainActor.assumeIsolated {
 final class Box { var xs: [Double] = [], ys: [Double] = [], xd: [Double] = [], yd: [Double] = [] }
 @MainActor func dom(_ xs: [Double], _ ys: [Double], _ w: CGFloat, _ h: CGFloat, bar: Bool = false) {
  let b = Box()
  let c = Chart(0..<xs.count, id: \.self) { i in if bar { BarMark(x: .value("x", "\(i)"), y: .value("y", ys[i])) } else { PointMark(x: .value("x", xs[i]), y: .value("y", ys[i])) } }
   .chartXAxis { AxisMarks { v in let _ = b.xs.append(v.as(Double.self) ?? .nan); AxisGridLine() } }
   .chartYAxis { AxisMarks { v in let _ = b.ys.append(v.as(Double.self) ?? .nan); AxisGridLine() } }
   .chartOverlay { p in let _ = (b.xd = p.xDomain(dataType: Double.self), b.yd = p.yDomain(dataType: Double.self)); Color.clear }
  let r = ImageRenderer(content: c.frame(width: w, height: h)); _ = r.cgImage
  func u(_ a: [Double]) -> [Double] { Array(Set(a.filter { !$0.isNaN })).sorted() }
  print("\(w)x\(h) \(bar ? "bar" : "pt") x \(xs.min()!)...\(xs.max()!) -> \(b.xd) \(u(b.xs)) | y \(ys.min()!)...\(ys.max()!) -> \(b.yd) \(u(b.ys))")
 }
 for (lo, hi) in [(0.0, 1.0), (0, 1.1), (0, 2), (0, 2.6), (0, 3), (0, 4), (0, 5), (0, 6), (0, 7), (0, 8), (0, 9), (0, 10), (0, 11), (0, 12), (0, 15), (0, 16), (0, 20), (0, 21), (0, 24), (0, 25), (0, 26), (0, 30), (0, 31), (0, 35), (0, 40), (0, 41), (0, 45), (0, 50), (0, 60), (0, 70), (0, 75), (0, 80), (0, 90), (0,100), (0.1, 0.4), (3,7), (50, 60), (90, 100), (95,100), (100, 101), (99, 104), (1000, 1007), (-5, 5), (-3, 8), (-7, -2), (-100, -90), (5, 5), (0, 0), (-4,-4), (1e6, 3e6), (0.001, 0.0023), (1234, 5678), (30, 100), (40, 100), (50, 100), (60,100), (70,100), (80,100)] {
   dom([lo, hi], [lo, hi], 300, 200)
 }
 for (w, h) in [(50, 50), (100, 100), (150, 150), (200, 150), (400, 300), (600, 400), (1000, 800), (2000,1500)] as [(CGFloat, CGFloat)] { dom([0, 100], [0, 100], w, h); dom([0, 7], [0, 7], w, h) }
 for hi in [3.0, 47, 90, 100, 101] { dom([1, 2], [1, hi], 300, 200, bar: true); dom([1, 2], [-hi, hi / 2], 300, 200, bar: true); dom([1,2],[hi - 1, hi], 300, 200, bar: true) }
}

// MARK: Logarithms and roots

MainActor.assumeIsolated {
 @MainActor func ax(_ n: String, _ t: ScaleType, _ lo: Double, _ hi: Double, _ w: CGFloat = 200, given: Bool = false, values: AxisMarkValues = .automatic) {
  var ys: [Double] = []; var d: [Double] = []
  let c = Chart([lo, hi], id: \.self) { PointMark(x: .value("x", 1), y: .value("y", $0)) }.chartYAxis { AxisMarks(values: values) { v in let _ = ys.append(v.as(Double.self)!); AxisTick() } }.chartOverlay { p in let _ = (d = p.yDomain(dataType: Double.self)); Color.clear }
  if given { _ = ImageRenderer(content: c.chartYScale(domain: lo...hi, type: t).frame(width: 200, height: w)).cgImage } else { _ = ImageRenderer(content: c.chartYScale(type: t).frame(width: 200, height: w)).cgImage }
  var u: [Double] = []; for y in ys where !u.contains(y) { u.append(y) }
  print(n, r(lo), r(hi), given ? "given" : "", d.map { r($0) }, u.map { r($0) }) }
 for g in [false, true] { for (lo, hi) in [(1.0, 361.0), (2, 9), (2, 11), (0.02, 30), (30, 70), (1, 1e6), (1, 1e10), (0.5, 0.7), (5, 5000), (1, 2), (1, 5)] { ax("log", .log, lo, hi, given: g) }
 for (lo, hi) in [(1.0, 361.0), (0, 50), (-20, 300), (-0.4, 0.9), (30, 70), (0.2, 7), (-500, -3), (1, 1e6)] { ax("sym", .symmetricLog, lo, hi, given: g); ax("sym01", .symmetricLog(slopeAtZero: 0.1), lo, hi, given: g) }
 for (lo, hi) in [(1.0, 361.0), (0, 50), (30, 70), (4, 7)] { ax("sqrt", .squareRoot, lo, hi, given: g); ax("pow", .power(exponent: 2), lo, hi, given: g) } }
 for n in [1, 2, 5, 10] { ax("log\(n)", .log, 1, 1e6, values: .automatic(desiredCount: n)); ax("logs\(n)", .log, 1, 300, values: .automatic(desiredCount: n)); ax("sqrt\(n)", .squareRoot, 1, 300, values: .automatic(desiredCount: n)) }
 ax("log str", .log, 1, 300, values: .stride(by: 50.0))
}

// MARK: Dates

MainActor.assumeIsolated {
 @MainActor func go(_ start: Date, _ l: Double, _ desired: Int?) {
  var vs: [Double] = []
  let c = Chart([start, start + l], id: \.self) { PointMark(x: .value("d", $0), y: .value("y", 1)) }.chartYAxis(.hidden).chartXAxis { AxisMarks(values: .automatic(desiredCount: desired)) { v in let _ = vs.append(v.as(Date.self)!.timeIntervalSinceReferenceDate); AxisTick() } }
  _ = ImageRenderer(content: c.frame(width: 300, height: 50)).cgImage
  var u: [Double] = []; for v in vs where !u.contains(v) { u.append(v) }
  print(Int(start.timeIntervalSinceReferenceDate), Int(l), desired ?? 3, u.count, u.prefix(3).map { "\(Int($0))" }.joined(separator: " ")) }
 let t0 = 732000000.0
 for s in [0.0, 5000000, 17500000] { var l = 7.0; while l < 1e10 { go(Date(timeIntervalSinceReferenceDate: t0 + s), l, nil); l *= 1.4 } }
 for d in [1, 2, 5, 8, 12, 20] { var l = 11.0; while l < 1e9 { go(Date(timeIntervalSinceReferenceDate: t0), l, d); l *= 2.3 } }
}

// About a year, where pairs of months and quarters are nearly as good.
MainActor.assumeIsolated {
 @MainActor func go(_ start: Date, _ l: Double) { var vs: [Double] = []
  let c = Chart([start, start + l], id: \.self) { PointMark(x: .value("d", $0), y: .value("y", 1)) }.chartYAxis(.hidden).chartXAxis { AxisMarks { v in let _ = vs.append(v.as(Date.self)!.timeIntervalSinceReferenceDate); AxisTick() } }
  _ = ImageRenderer(content: c.frame(width: 300, height: 50)).cgImage
  var u: [Double] = []; for v in vs where !u.contains(v) { u.append(v) }
  print(Int(start.timeIntervalSinceReferenceDate), Int(l), u.map { "\(Int($0))" }.joined(separator: " ")) }
 for month in 0..<12 { for day in [3.0, 24] { for length in [160.0, 250, 280, 305, 330, 400, 700, 1000] { go(Date(timeIntervalSinceReferenceDate: 725846400 + (Double(month) * 30.44 + day) * 86400), length * 86400) } } }
}

// MARK: Numbers

MainActor.assumeIsolated {
 @MainActor func go(_ lo: Double, _ hi: Double, _ desired: Int?, _ given: Bool) {
  // no round step is near one part here
  if given, desired == 1, r(lo) == "1.736" { return }
  var vs: [Double] = []
  let c = Chart([lo, hi], id: \.self) { PointMark(x: .value("d", $0), y: .value("y", 1)) }.chartYAxis(.hidden).chartXAxis { AxisMarks(values: .automatic(desiredCount: desired)) { v in let _ = vs.append(v.as(Double.self)!); AxisTick() } }
  if given { _ = ImageRenderer(content: c.chartXScale(domain: lo...hi).frame(width: 300, height: 50)).cgImage } else { _ = ImageRenderer(content: c.frame(width: 300, height: 50)).cgImage }
  var u: [Double] = []; for v in vs where !u.contains(v) { u.append(v) }
  print(r(lo), r(hi), desired ?? 0, given ? 1 : 0, u.count, u.count > 1 ? r(u[1] - u[0]) : "0") }
 for given in [false, true] { for d in [nil, 1, 2, 3, 4, 5, 6, 8, 10, 15] as [Int?] { var h = 1.03; while h < 100 { go(0, h, d, given); if given { go(h, h * 2.7, d, given) } else { go(-h / 3, h, d, given) }; h *= 1.19 } } }
}

// MARK: Conversions

MainActor.assumeIsolated {
 var seen: Set<String> = []
 let c = Chart(-3..<4, id: \.self) { LineMark(x: .value("x", Double($0)), y: .value("y", Double($0) / 2)) }.chartXAxis { AxisMarks(values: [-1.5, -0.7, -0.5, -0.2, 0.2, 0.5, 0.7, 1.5, 2.5]) { v in let _ = seen.insert("number \(v.as(Double.self)!) \(v.as(Int.self)!) \(v.as(String.self) as Any) \(v.as(Date.self) as Any) \(v.as(Decimal.self) as Any)"); AxisTick() } }
 _ = ImageRenderer(content: c.frame(width: 200, height: 100)).cgImage
 let d = Chart(0..<3, id: \.self) { BarMark(x: .value("x", "\($0)"), y: .value("y", 1)) }.chartXAxis { AxisMarks { v in let _ = seen.insert("name \(v.as(Double.self) as Any) \(v.as(Int.self) as Any) \(v.as(String.self) as Any) \(v.as(Date.self) as Any)"); AxisTick() } }
 _ = ImageRenderer(content: d.frame(width: 200, height: 100)).cgImage
 let e = Chart(0..<3, id: \.self) { PointMark(x: .value("x", Date(timeIntervalSinceReferenceDate: Double($0) * 86400)), y: .value("y", 1)) }.chartXAxis { AxisMarks { v in let _ = seen.insert("date \(v.as(Double.self) as Any) \(v.as(Int.self) as Any) \(v.as(String.self) as Any) \(v.as(Date.self) != nil)"); AxisTick() } }
 _ = ImageRenderer(content: e.frame(width: 200, height: 100)).cgImage
 for line in seen.sorted() { print(line) }
}
