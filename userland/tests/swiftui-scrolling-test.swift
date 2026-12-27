// SPDX-License-Identifier: MIT OR Apache-2.0
// Scroll views from inside and around, in windows that are never shown: transitions at the edges,
// frames relative to the container, what shows, phases, and coordinate spaces.
import AppKit
import SwiftUI

printImage()

@MainActor var window: NSWindow?

@MainActor func spin(_ seconds: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }

/// A view in a window's content (not as it: that would size the window).
@MainActor func host(_ view: some View, _ width: CGFloat = 100, _ height: CGFloat = 100) -> NSHostingView<AnyView> {
    let hosting = NSHostingView(rootView: AnyView(view))
    hosting.sizingOptions = []
    hosting.frame = CGRect(x: 0, y: 0, width: width, height: height)
    let new = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: true)
    let content = NSView(frame: hosting.frame)
    content.addSubview(hosting)
    new.contentView = content
    window?.contentView = nil
    window = new
    hosting.layoutSubtreeIfNeeded()
    spin(0.1)
    return hosting
}

@Sendable nonisolated func fade(_ content: EmptyVisualEffect, _ phase: ScrollTransitionPhase) -> some VisualEffect {
    content.opacity(phase == .identity ? 1 : phase == .topLeading ? 0.5 : 0)
}

let red = Color(.sRGB, red: 1, green: 0, blue: 0)

@MainActor func transition(_ name: String, _ start: ScrollTransitionConfiguration, _ end: ScrollTransitionConfiguration? = nil,
                           axis: Axis? = nil, at offset: CGFloat, axes: Axis.Set = .vertical) {
    let vertical = axes == .vertical
    let layout = vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
    let view = ScrollView(axes, showsIndicators: false) {
        layout {
            ForEach(0 ..< 8) { _ in
                red.frame(width: 40, height: 40).scrollTransition(topLeading: start, bottomTrailing: end ?? start, axis: axis, transition: fade)
            }
        }
    }
    .scrollPosition(.constant(ScrollPosition(point: vertical ? CGPoint(x: 0, y: offset) : CGPoint(x: offset, y: 0))))
    let hosting = host(view)
    var animates = false
    if case .some = Mirror(reflecting: start).children.first { animates = "\(start)".contains("animated") }
    spin(animates ? 0.6 : 0.05)
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 100, pixelsHigh: 100, bitsPerSample: 8, samplesPerPixel: 4,
                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    let values = (0 ..< 8).compactMap { i -> Double? in
        let low = max(CGFloat(i) * 40 - offset, 0), high = min(CGFloat(i) * 40 - offset + 40, 100)
        guard high > low else { return nil }
        let middle = Int((low + high) / 2)
        return bitmap.colorAt(x: vertical ? 50 : middle, y: vertical ? middle : 50).map { Double($0.alphaComponent) }
    }
    compare("\(name) at \(offset)", "\(values)", within: 0.03)
}

@MainActor func transitions() {
    let linear = ScrollTransitionConfiguration.interactive(timingCurve: .linear)
    for offset in [0, 10, 20, 30, 50, 97] as [CGFloat] { transition("interactive", .interactive, at: offset) }
    for offset in [10, 30] as [CGFloat] {
        transition("animated", .animated, at: offset)
        transition("identity", .identity, at: offset)
        for (name, threshold) in [("visible", ScrollTransitionConfiguration.Threshold.visible), ("hidden", .hidden), ("centered", .centered),
                                  ("half", .visible(0.5)), ("inset", .visible.inset(by: 10)), ("hidden inset", .hidden.inset(by: 10)),
                                  ("mixed", .visible.interpolated(towards: .hidden, amount: 0.25)), ("centered inset", .centered.inset(by: 5)),
                                  ("mixed centered", .centered.interpolated(towards: .visible, amount: 0.5))] {
            transition(name, linear.threshold(threshold), at: offset)
            transition(name + " animated", .animated.threshold(threshold), at: offset)
        }
    }
    transition("across", linear, at: 30, axes: .horizontal)
    transition("other axis", linear, axis: .horizontal, at: 30)
    transition("start only", linear, .identity, at: 30)
    transition("end only", .identity, linear, at: 30)
    print(ScrollTransitionPhase.topLeading.value, ScrollTransitionPhase.identity.isIdentity, ScrollTransitionPhase.bottomTrailing)
}

var sizes: [String: CGSize] = [:]

struct Measured: View {
    var name: String
    var body: some View {
        GeometryReader { proxy in
            let _ = sizes[name] = proxy.size
            Color.red
        }
    }
}

@MainActor func relative() {
    func show(_ view: some View) {
        sizes = [:]
        _ = host(view, 200, 100)
        spin(0.1)
        for (name, size) in sizes.sorted(by: { $0.key < $1.key }) { print("relative", name, size) }
    }
    show(Measured(name: "window").containerRelativeFrame(.horizontal))
    show(Measured(name: "padded").containerRelativeFrame([.horizontal, .vertical]).padding(20))
    show(ScrollView {
        Measured(name: "height").containerRelativeFrame(.vertical)
        Measured(name: "both").containerRelativeFrame([.vertical, .horizontal])
    })
    show(ScrollView(.horizontal) {
        HStack(spacing: 10) {
            Measured(name: "a third").containerRelativeFrame(.horizontal, count: 3, spacing: 10)
            Measured(name: "two thirds").containerRelativeFrame(.horizontal, count: 3, span: 2, spacing: 10)
            Measured(name: "by function").containerRelativeFrame(.horizontal) { length, _ in length * 0.4 }
        }
    })
    show(ScrollView { Measured(name: "margins").containerRelativeFrame([.vertical, .horizontal]) }.contentMargins(15))
    show(ScrollView { red.frame(width: 10, height: 10).containerRelativeFrame(.horizontal, alignment: .trailing).background(Measured(name: "small")) })
    show(HStack {
        ScrollView { Measured(name: "beside").containerRelativeFrame([.vertical, .horizontal]) }
        Color.red
    })
}

@MainActor func visibility() {
    for threshold in [0, 0.25, 0.5, 1] {
        var events: [String] = [], phases: [String] = [], targets: [[Int]] = []
        func view(at y: CGFloat) -> AnyView {
            AnyView(ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(0 ..< 6), id: \.self) { i in
                        red.frame(width: 40, height: 40).onScrollVisibilityChange(threshold: threshold) { events.append("\(i)\($0 ? "+" : "-")") }
                    }
                }
                .scrollTargetLayout()
            }
            .scrollPosition(.constant(ScrollPosition(point: CGPoint(x: 0, y: y))))
            .onScrollTargetVisibilityChange(idType: Int.self, threshold: threshold) { targets.append($0) }
            .onScrollPhaseChange { phases.append("\($0) \($1) \($2.geometry.contentSize) \($2.velocity as Any)") })
        }
        let hosting = host(view(at: 0))
        print("shows \(threshold)", events.sorted())
        for y in [10, 20, 30, 50, 140] as [CGFloat] {
            events = []
            hosting.rootView = view(at: y)
            spin(0.15)
            print("shows \(threshold) at \(y)", events.sorted())
        }
        print("targets \(threshold)", threshold > 0 ? targets : [])
        print("phases", phases.map { $0.split(separator: " ").prefix(2) })
    }
    _ = host(red.onScrollVisibilityChange { print("outside", $0) })
}

/// Scrolling to a collection's elements by their ids.
@MainActor func reader() {
    var proxy: ScrollViewProxy?, offset: CGFloat = 0
    let hosting = host(ScrollViewReader { reader in
        let _ = proxy = reader
        ScrollView {
            VStack(spacing: 0) {
                ForEach(["a", "b", "c", "d", "e", "f"], id: \.self) { _ in red.frame(width: 40, height: 40) }
            }
        }
        .onScrollGeometryChange(for: CGFloat.self, of: \.contentOffset.y) { offset = $1 }
    })
    for (id, anchor) in [("d", nil), ("b", .top), ("e", .center), ("a", nil), ("f", nil), ("x", nil)] as [(String, UnitPoint?)] {
        proxy?.scrollTo(id, anchor: anchor)
        spin(0.15)
        print("scrolled to", id, offset)
    }
    _ = hosting
}

struct Places: View {
    var body: some View {
        GeometryReader { proxy in
            let _ = places = [proxy.frame(in: .scrollView), proxy.frame(in: .scrollView(axis: .vertical)), proxy.frame(in: .scrollView(axis: .horizontal)),
                              proxy.bounds(of: .scrollView) ?? .null, proxy.bounds(of: .scrollView(axis: .horizontal)) ?? .null]
            red
        }
        .frame(width: 30, height: 30)
    }
}

var places: [CGRect] = []

@MainActor func spaces() {
    _ = host(VStack(spacing: 0) {
        Color.blue.frame(height: 20)
        ScrollView {
            VStack(spacing: 0) {
                Color.blue.frame(width: 100, height: 25)
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        Color.blue.frame(width: 15, height: 30)
                        Places()
                        Color.blue.frame(width: 500, height: 30)
                    }
                }
            }
        }
    })
    print("places", places)
}

MainActor.assumeIsolated {
    transitions()
    relative()
    visibility()
    reader()
    spaces()
}
