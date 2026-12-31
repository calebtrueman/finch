// SPDX-License-Identifier: MIT OR Apache-2.0
// Selecting values and ranges of a chart with the pointer, and where scrolling with a wheel
// comes to rest, freely and aligned to values. The output is compared with Apple's.
//
// The windows aren't on any screen, and get their events directly.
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

final class KeyWindow: NSWindow { override var canBecomeKey: Bool { true }; override var isKeyWindow: Bool { true } }
@MainActor func spin(_ t: Double = 0.15) { RunLoop.main.run(until: Date(timeIntervalSinceNow: t)) }
@MainActor func settle(_ window: NSWindow) { spin(0.03); window.contentView!.layoutSubtreeIfNeeded(); window.contentView!.displayIfNeeded(); spin(0.03) }
@MainActor func host(_ v: some View, _ w: CGFloat, _ h: CGFloat) -> NSWindow {
    let window = KeyWindow(contentRect: CGRect(x: 0, y: 0, width: w, height: h), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: v.frame(width: w, height: h))
    window.setFrameOrigin(CGPoint(x: -5000, y: -5000))
    window.alphaValue = 0
    window.orderFrontRegardless()
    window.contentView!.layoutSubtreeIfNeeded()
    spin()
    return window
}
@MainActor func mouse(_ w: NSWindow, _ t: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
    let e = NSEvent.mouseEvent(with: t, location: CGPoint(x: x, y: w.contentView!.bounds.height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseUp ? 0 : 1)!
    w.sendEvent(e)
    settle(w)
}

printCharts()
MainActor.assumeIsolated {
 NSApplication.shared.setActivationPolicy(.prohibited)
 @MainActor func areas(_ v: NSView) -> [(NSView, NSTrackingArea)] { v.trackingAreas.map { (v, $0) } + v.subviews.flatMap(areas) }
 final class Rec { var log: [String] = [] }
 struct Q: View { @State var v: Double?; @State var y: Double?; @State var rg: ClosedRange<Double>?; let rec: Rec; let kind: Int
   var body: some View { let c = Chart(0..<20, id: \.self) { LineMark(x: .value("x", $0), y: .value("y", $0)) }.chartYAxis(.hidden).chartXAxis(.hidden)
     sel(c).onChange(of: v) { rec.log.append("v " + (v.map { r($0) } ?? "nil")) }.onChange(of: y) { rec.log.append("y " + (y.map { r($0) } ?? "nil")) }.onChange(of: rg) { rec.log.append("r " + (rg.map { r($0.lowerBound) + "..." + r($0.upperBound) } ?? "nil")) } }
   @ViewBuilder func sel(_ c: some View) -> some View { switch kind {
     case 0: c.chartXSelection(value: $v)
     case 1: c.chartXSelection(range: $rg)
     case 2: c.chartXSelection(value: $v).chartXSelection(range: $rg)
     case 3: c.chartXSelection(value: $v).chartYSelection(value: $y)
     case 4: c.chartYSelection(range: $rg)
     case 5: c.chartScrollableAxes(.horizontal).chartXVisibleDomain(length: 5).chartXSelection(value: $v)
     case 6: c.chartScrollableAxes(.horizontal).chartXVisibleDomain(length: 5).chartXSelection(range: $rg)
     case 7: Chart(0..<3, id: \.self) { SectorMark(angle: .value("a", $0 + 1)) }.chartAngleSelection(value: $v)
     default: c
     } } }
 for kind in 0..<8 { let rec = Rec(); let w = host(Q(rec: rec, kind: kind), 300, 200)
   @MainActor func say(_ s: String) { print("sel\(kind)", s, rec.log); rec.log = [] }
   @MainActor func hover(_ t: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
     for (v, a) in areas(w.contentView!) { let p = CGPoint(x: x, y: 200 - y); guard let o = a.owner as? NSResponder else { continue }
       if t == .mouseMoved { guard a.options.contains(.mouseMoved) else { continue }; o.mouseMoved(with: NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!) }
       else { let e = NSEvent.enterExitEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, trackingNumber: unsafeBitCast(a, to: Int.self), userData: nil)!; if t == .mouseEntered { o.mouseEntered(with: e) } else { o.mouseExited(with: e) } } }
     settle(w) }
   hover(.mouseEntered, 60, 100); say("enter"); hover(.mouseMoved, 90, 80); say("move"); hover(.mouseMoved, 150, 60); say("move")
   mouse(w, .leftMouseDown, 150, 60); say("down"); mouse(w, .leftMouseDragged, 152, 60); say("drag2"); mouse(w, .leftMouseDragged, 180, 70); say("drag"); mouse(w, .leftMouseDragged, 120, 70); say("dragback"); mouse(w, .leftMouseDragged, 340, 70); say("dragout"); mouse(w, .leftMouseUp, 150, 60); say("up")
   hover(.mouseMoved, 60, 60); say("move"); mouse(w, .leftMouseDown, 60, 60); mouse(w, .leftMouseUp, 60, 60); say("click"); spin(0.4); say("later"); hover(.mouseExited, 400, 100); say("exit"); w.orderOut(nil) }


 // MARK: Scrolling
 final class Place { var log: [Double] = [] }
 struct Scrolled: View {
   @State var x: Double
   let place: Place, target: ValueAlignedChartScrollTargetBehavior?
   var body: some View {
     let chart = Chart(0..<60, id: \.self) { LineMark(x: .value("x", $0), y: .value("y", $0 * 3 % 17)) }.chartXAxis(.hidden).chartYAxis(.hidden)
       .chartScrollableAxes(.horizontal).chartXVisibleDomain(length: 10).chartScrollPosition(x: $x).onChange(of: x) { place.log.append(x) }
     if let target { chart.chartScrollTargetBehavior(target) } else { chart }
   }
 }
 /// What takes the wheel's events: a scroll view, or the view in front of it.
 func scroller(_ view: NSView) -> NSView? { view is NSScrollView || "\(type(of: view))" == "WheelView" ? view : view.subviews.lazy.compactMap(scroller).first }
 // the last number is where an aligned target goes by the rule measured from macOS's behaviours
 for (name, target, start, distance, rest) in [("free", nil, 20, -90, 0), ("back", nil, 20, 60, 0), ("start", nil, 1, 300, 0), ("end", nil, 49, -300, 0), ("unit", .init(unit: 1), 20, -100, 23), ("unit back", .init(unit: 1), 20, 40, 19), ("fives", .init(unit: 5), 20, -80, 25), ("fives far", .init(unit: 5), 20, -200, 25), ("major", .init(unit: 1, majorAlignment: .unit(10)), 20, -170, 26)] as [(String, ValueAlignedChartScrollTargetBehavior?, Double, Int32, Double)] {
   let place = Place(), window = host(Scrolled(x: start, place: place, target: target), 300, 200)
   guard let view = scroller(window.contentView!) else { print("nothing scrolls"); continue }
   @MainActor func wheel(_ dx: Int32, _ phase: Int64) {
     let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: dx, wheel3: 0)!
     event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
     event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
     view.scrollWheel(with: NSEvent(cgEvent: event)!)
     settle(window)
   }
   if let view = view as? NSScrollView {
     // macOS takes no made-up wheel events here: its scroll view is moved as in a live scroll,
     // which aligns nothing
     if target != nil { window.orderOut(nil); continue }
     NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: view)
     let end = view.documentView!.frame.width - 300, from = view.contentView.bounds.minX
     for i in 1...10 { view.contentView.scroll(to: CGPoint(x: min(max(from - CGFloat(distance) * CGFloat(i) / 10, 0), end), y: 0)); view.reflectScrolledClipView(view.contentView); NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: view); settle(window) }
     NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: view)
   } else {
     wheel(0, 1)
     for _ in 0..<10 { wheel(distance / 10, 2) }
     wheel(0, 4)
   }
   for _ in 0..<30 { settle(window) }
   var last: Double { ((place.log.last ?? start) * 10).rounded() / 10 }
   // (a slow machine gets there later)
   for _ in 0..<300 where target != nil && last != rest { settle(window) }
   if target == nil { print("scroll \(name): \(r(last))") } else if last != rest { print("scroll \(name): \(r(last)), not \(r(rest))") }
   window.orderOut(nil)
 }
}
