// SPDX-License-Identifier: MIT OR Apache-2.0
// Lists: where each style has its rows, headers and footers, with the insets rows ask for; the
// lines between rows, their colours and which are hidden; the backgrounds; the scroll view's edges
// under bars; headers that stay at the top while their sections scroll; where what is dropped on a
// list goes.
import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor var frames: [String: CGRect] = [:]
/// The windows of what is measured, which nothing else holds.
@MainActor var windows: [NSWindow] = []

extension View {
    /// Notes where the view is.
    func at(_ name: String) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames[name] = $0 }
    }
}

@MainActor func box(_ name: String, width: CGFloat? = 30, height: CGFloat = 20) -> some View {
    Color.clear.frame(width: width, height: height).at(name)
}

@MainActor func host(_ content: some View, width: CGFloat = 300, height: CGFloat = 400) -> NSHostingView<AnyView> {
    frames = [:]
    let view = NSHostingView(rootView: AnyView(content))
    view.frame = NSRect(x: 0, y: 0, width: width, height: height)
    let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .aqua)
    window.contentView = view
    windows.append(window)
    for _ in 0..<4 {
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
    }
    return view
}

@MainActor func show(_ name: String, _ content: some View) {
    _ = host(content)
    print("  \(name)")
    for (name, frame) in frames.sorted(by: { ($0.value.minY, $0.value.minX, $0.key) < ($1.value.minY, $1.value.minX, $1.key) }) {
        print(String(format: "    %@ %.1f %.1f %.1f %.1f", name, frame.minX, frame.minY, frame.width, frame.height))
    }
}

@MainActor func styles(_ name: String, _ content: some View) {
    show(name + ", inset", content.listStyle(.inset))
    show(name + ", plain", content.listStyle(.plain))
    show(name + ", sidebar", content.listStyle(.sidebar))
    show(name + ", bordered", content.listStyle(.bordered))
}

/// The lines across most of a list: where they start and end, and whether they are red.
@MainActor func lines(_ name: String, height: CGFloat = 130, _ content: some View) {
    let view = host(content, height: height)
    let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: image)
    let scale = CGFloat(image.pixelsWide) / view.bounds.width
    func color(_ x: Int, _ y: Int) -> [Int] {
        guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return [] }
        return [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 10).rounded(.down)) }
    }
    print("  \(name)")
    for y in stride(from: 0, to: image.pixelsHigh, by: Int(scale)) {
        let ground = color(image.pixelsWide / 2, max(0, y - Int(4 * scale)))
        let line = color(image.pixelsWide / 2, y)
        guard line != ground, y + Int(scale) < image.pixelsHigh, color(image.pixelsWide / 2, y + Int(scale)) != line else { continue }
        let across = (0..<image.pixelsWide).filter { color($0, y) == line }
        print("    \(CGFloat(y) / scale): \(CGFloat(across.first!) / scale) to \(CGFloat(across.last! + 1) / scale)", line[0] > line[1] + 3 ? "red" : "grey")
    }
}

@MainActor func layouts() {
    styles("rows", List { box("a"); box("b", height: 5); box("c", width: nil, height: 40) })
    let sections = List {
        Section { box("a") } header: { box("a header", height: 14) } footer: { box("a footer", height: 14) }
        Section { box("b") } header: { box("b header", height: 14) }
        Section { box("c") }
    }
    styles("sections", sections)
    styles("insets", List {
        box("all").listRowInsets(EdgeInsets(top: 1, leading: 30, bottom: 11, trailing: 5))
        box("leading").listRowInsets(.leading, 9)
        box("vertical").listRowInsets(.vertical, 12)
        box("none").listRowInsets(nil)
        box("last")
    })
    show("a minimum height", List { box("a"); box("b", height: 50) }.environment(\.defaultMinListRowHeight, 44))
    show("row backgrounds", List { box("a").listRowBackground(box("behind a", width: nil, height: 28)); box("b") })
    for size in [SidebarRowSize.small, .medium, .large] {
        show("a sidebar's \(size) rows", List { box("a", height: 10); box("b", height: 10) }.listStyle(.sidebar).environment(\.sidebarRowSize, size))
    }
    let labels = List {
        Label { box("title") } icon: { box("icon", width: 10, height: 10) }
        Label { box("another") } icon: { box("wide icon", width: 30, height: 10) }
    }
    show("labels", labels)
    show("labels, sidebar", labels.listStyle(.sidebar))
    let list = List { box("a") }
    print("  a list's own size", host(list).fittingSize)
    show("in a stack", VStack(spacing: 0) { box("top"); list.at("list"); box("bottom") })
}

@MainActor func separators() {
    let rows = Group { box("a"); box("b"); box("c") }
    lines("inset", List { rows }.listStyle(.inset))
    lines("plain", List { rows }.listStyle(.plain))
    lines("sidebar", List { rows }.listStyle(.sidebar))
    lines("bordered", List { rows }.listStyle(.bordered))
    lines("alternating", List { rows }.listStyle(.bordered(alternatesRowBackgrounds: true)))
    lines("one hidden", List { box("a"); box("b").listRowSeparator(.hidden); box("c"); box("d") })
    lines("over one hidden", List { box("a"); box("b").listRowSeparator(.hidden, edges: .top); box("c"); box("d") })
    lines("tinted", List { box("a").listRowSeparatorTint(.red); box("b"); box("c") })
    lines("inset rows", List { box("a").listRowInsets(EdgeInsets(top: 4, leading: 40, bottom: 4, trailing: 40)); box("b"); box("c") })
    lines("guides", List {
        box("a").alignmentGuide(.listRowSeparatorLeading) { _ in 20 }.alignmentGuide(.listRowSeparatorTrailing) { _ in 200 }
        box("b")
        box("c")
    })
    lines("labels", List { Label { box("a") } icon: { box("i") }; box("b"); box("c") })
    lines("sections", height: 220, List { Section { box("a"); box("b") }; Section { box("c"); box("d") } })
    lines("hidden between sections", height: 220, List { Section { box("a"); box("b") }.listSectionSeparator(.hidden); Section { box("c"); box("d") } })
    lines("footers", height: 220, List { Section { box("a") } footer: { box("a footer", height: 14) }; Section { box("b") } footer: { box("b footer", height: 14) } })
    lines("by a selected row", height: 140, List(selection: .constant(1)) { ForEach(0..<4) { box("\($0)") } })
}

@MainActor func backgrounds() {
    func corner(_ name: String, _ content: some View) {
        let view = host(content, height: 200)
        let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: image)
        let color = image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh - 10)
        print("  \(name)", color.map { $0.alphaComponent < 0.01 ? "clear" : String(format: "%.1f", $0.redComponent) } ?? "none")
    }
    corner("inset", List { box("a") }.listStyle(.inset))
    corner("plain", List { box("a") }.listStyle(.plain))
    corner("bordered", List { box("a") }.listStyle(.bordered))
    corner("hidden", List { box("a") }.scrollContentBackground(.hidden))
}

@MainActor func bars() {
    func geometry(_ name: String, _ content: (AnyView) -> some View) {
        var said = ""
        let scroll = ScrollView { box("content", height: 900) }
            .onScrollGeometryChange(for: String.self) { geometry in
                "offset \(geometry.contentOffset) insets \(geometry.contentInsets.top) \(geometry.contentInsets.bottom) container \(geometry.containerSize) content \(geometry.contentSize.height) visible \(geometry.visibleRect)"
            } action: { said = $1 }
        _ = host(content(AnyView(scroll)), height: 200)
        print("  \(name):", said, "at", frames["content"]?.minY ?? -1)
    }
    geometry("none") { $0 }
    geometry("a top bar") { $0.safeAreaBar(edge: .top, spacing: 0) { Color.clear.frame(height: 40) } }
    geometry("insets") {
        $0.safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 40) }
            .safeAreaInset(edge: .bottom, spacing: 5) { Color.clear.frame(height: 30) }
            .scrollEdgeEffectStyle(.soft, for: .top).scrollEdgeEffectHidden(true, for: .bottom)
    }
}

/// Where headers are when rows are scrolled to: the one whose section is at the top stays there,
/// until the next one takes over.
@MainActor func pinned() {
    var scroll: ((Int, UnitPoint) -> Void)?
    func headers(_ name: String, _ style: some ListStyle) {
        let view = host(ScrollViewReader { proxy in
            let _ = scroll = { proxy.scrollTo($0, anchor: $1) }
            List {
                ForEach(0..<3) { i in
                    Section { ForEach((0..<6).map { 100 + i * 10 + $0 }, id: \.self) { _ in Text("row") } } header: { [Color.red, .green, .blue][i].frame(width: 60, height: 12) }
                }
            }.listStyle(style)
        }, width: 200, height: 160)
        for (row, anchor) in [(0, UnitPoint.top), (2, .top), (3, .top), (4, .top), (5, .top), (12, .top), (10, .top), (25, .bottom), (0, .top)] {
            scroll?(100 + row, anchor)
            for _ in 0..<5 {
                view.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
            }
            let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: image)
            let scale = CGFloat(image.pixelsWide) / view.bounds.width
            var found: [String] = [], last = ""
            for y in 0..<160 {
                let color = image.colorAt(x: Int(40 * scale), y: Int((CGFloat(y) + 0.5) * scale))?.usingColorSpace(.deviceRGB)
                let parts = [color?.redComponent ?? 0, color?.greenComponent ?? 0, color?.blueComponent ?? 0]
                let name = parts.max()! - parts.min()! < 0.25 ? "" : ["red", "green", "blue"][parts.firstIndex(of: parts.max()!)!]
                if name != last, name != "" { found.append("\(name) at \(y)") }
                last = name
            }
            print("  \(name) row \(row):", found)
        }
    }
    headers("inset", .inset)
    headers("plain", .plain)
}

final class Drag: NSObject, NSDraggingInfo {
    let board = NSPasteboard(name: .init("org.finch.swiftui-list-test")), window: NSWindow?
    var place = NSPoint.zero
    init(_ window: NSWindow?) {
        self.window = window
        board.clearContents()
        board.setString("x", forType: .string)
    }
    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { [.copy, .move, .generic] }
    var draggingLocation: NSPoint { place }
    var draggedImageLocation: NSPoint { place }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { board }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any], using: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

/// Drops text at every point down a list and tells where each place begins: a row's first quarter is
/// before it; over the first row and under the last is after the last, where the style has a margin.
@MainActor func drops() {
    var got = ""
    func target(_ view: NSView, _ point: NSPoint) -> NSView? {
        guard !view.isHidden, let above = view.superview, view.frame.contains(above.convert(point, from: nil)) else { return nil }
        for sub in view.subviews.reversed() { if let found = target(sub, point) { return found } }
        return view.registeredDraggedTypes.isEmpty ? nil : view
    }
    func drop(_ name: String, _ content: some View) {
        let view = host(content, width: 200, height: 120)
        var last = "", places: [String] = []
        for y in 2..<118 {
            got = "none"
            let drag = Drag(view.window)
            drag.place = NSPoint(x: 80, y: 120 - Double(y) - 0.5)
            if let target = target(view, drag.place) {
                if target.draggingEntered(drag).union(target.draggingUpdated(drag)).isEmpty {
                    target.draggingExited(drag)
                } else {
                    if target.prepareForDragOperation(drag), target.performDragOperation(drag) { target.concludeDragOperation(drag) }
                    for _ in 0..<2 { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005)) }
                }
            }
            if got != last { places.append("\(y): \(got)") }
            last = got
        }
        print("  \(name)", places)
    }
    let rows = ForEach(0..<2, id: \.self) { Text("row \($0)") }.onInsert(of: [.plainText]) { index, providers in got = "\(index)" }
    drop("inset", List { rows }.listStyle(.inset))
    drop("plain", List { rows }.listStyle(.plain))
    drop("bordered", List { rows }.listStyle(.bordered))
    drop("sidebar", List { rows }.listStyle(.sidebar))
    drop("after another row", List { Text("t"); rows }.listStyle(.inset))
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    printImage()
    print("layouts")
    layouts()
    print("separators")
    separators()
    print("backgrounds")
    backgrounds()
    print("scroll views under bars")
    bars()
    print("headers that stay")
    pinned()
    print("drops")
    drops()
}
