// SPDX-License-Identifier: MIT OR Apache-2.0
// Forms: where the rows, headers, footers and actions of a grouped form's sections are, and the
// columns of a form of columns; the sections of a view with their actions; the properties of
// scroll target behaviours.
import AppKit
import SwiftUI

@MainActor var frames: [String: CGRect] = [:]

extension View {
    /// Notes where the view is.
    func at(_ name: String) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames[name] = $0 }
    }
}

@MainActor func box(_ name: String, width: CGFloat = 30, height: CGFloat = 20) -> some View {
    Color.clear.frame(width: width, height: height).at(name)
}

@MainActor func host(_ content: some View, width: CGFloat = 220, height: CGFloat = 500) -> NSHostingView<AnyView> {
    frames = [:]
    let view = NSHostingView(rootView: AnyView(content))
    view.frame = NSRect(x: 0, y: 0, width: width, height: height)
    let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = view
    for _ in 0..<4 {
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
    }
    return view
}

@MainActor func show(_ name: String, width: CGFloat = 220, height: CGFloat = 500, _ content: some View) {
    _ = host(content, width: width, height: height)
    print("  \(name)")
    for (name, frame) in frames.sorted(by: { ($0.value.minY, $0.value.minX, $0.key) < ($1.value.minY, $1.value.minX, $1.key) }) {
        print(String(format: "    %@ %.1f %.1f %.1f %.1f", name, frame.minX, frame.minY, frame.width, frame.height))
    }
}

@MainActor func grouped() {
    show("rows", Form { box("a", height: 10); box("b", height: 40) }.formStyle(.grouped))
    show("sections", Form {
        Section { box("a") } header: { box("a header") } footer: { box("a footer") }
        Section { box("b") } header: { box("b header") }
        Section { box("c") } footer: { box("c footer") }
        Section { box("d") }
        box("loose")
        box("loose too")
    }.formStyle(.grouped))
    show("actions", height: 700, Form {
        Section { box("a") }.sectionActions { box("a 1"); box("a 2", height: 26) }
        Section { box("b") } footer: { box("b footer", height: 10) }.sectionActions { box("b 1") }
        Section { box("c") } header: { box("c header") } footer: { box("c footer", height: 30) }.sectionActions { box("c 1") }
        Section { box("d") }
    }.formStyle(.grouped))
    show("between others", height: 300, VStack(spacing: 0) { box("top"); Form { box("a") }.formStyle(.grouped).at("form"); box("bottom") })
    // (narrower than its rows would like to be)
    show("narrow", height: 200, Form { LabeledContent { box("value") } label: { box("label") } }.formStyle(.grouped))
    colours(.light)
    colours(.dark)
}

/// The colours down a grouped form, where they change.
@MainActor func colours(_ scheme: ColorScheme) {
    let view = host(Form { box("a"); box("b") }.formStyle(.grouped).environment(\.colorScheme, scheme), height: 150)
    let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: image)
    var changes: [String] = [], last = -1
    for y in 0..<image.pixelsHigh {
        guard let color = image.colorAt(x: image.pixelsWide / 2, y: y)?.usingColorSpace(.sRGB) else { continue }
        let value = Int((color.redComponent * 255).rounded())
        if value != last { changes.append("\(Double(y) * view.bounds.height / Double(image.pixelsHigh)): \(value)") }
        last = value
    }
    print("  colours, \(scheme):", changes)
}

@MainActor func columns() {
    show("shapes", height: 300, Form {
        Section { box("a") } header: { box("a header") } footer: { box("a footer") }.sectionActions { box("never seen") }
        box("b")
    }.formStyle(.columns))
    // (labels of one size, as the fonts aren't the same)
    show("labels", width: 300, height: 200, Form {
        LabeledContent { box("one") } label: { box("one's label", width: 40) }
        LabeledContent { Color.clear.frame(height: 20).at("two") } label: { box("two's label", width: 70) }
        Color.clear.frame(height: 20).at("no label")
        LabeledContent { LabeledContent { box("inner") } label: { box("inner's label") } } label: { box("outer's label") }
        LabeledContent { box("hidden") } label: { box("hidden's label") }.labelsHidden()
    })
    show("between others", height: 300, VStack(spacing: 0) { box("top"); Form { box("a"); box("b") }.at("form"); box("bottom") })
}

@MainActor func labels() {
    // controls begin where their column does, whatever they are
    _ = host(Form {
        TextField("Field", text: .constant("x")).at("field")
        SecureField("A secure field", text: .constant("x")).at("secure")
        Picker("Picker", selection: .constant(1)) { Text("one").tag(1) }.at("picker")
        Slider(value: .constant(0.5)) { Text("Slider") }.at("slider")
        Stepper("Stepper", value: .constant(1)).at("stepper")
        LabeledContent("The longest label of all of them", value: "value").at("longest")
        Button("Button") {}.at("button")
        Toggle("Toggle", isOn: .constant(true)).at("toggle")
    }, width: 400, height: 400)
    let column = frames["button"]!.minX
    print("  the longest label begins at", frames["longest"]!.minX)
    print("  a toggle is in the controls' column", abs(frames["toggle"]!.minX - column) < 3)
    print("  every other label begins after it", ["field", "secure", "picker", "slider", "stepper"].allSatisfy { frames[$0]!.minX > 0 && frames[$0]!.minX < column })
    print("  fields and sliders reach the end", ["field", "secure", "slider"].allSatisfy { frames[$0]!.maxX == 400 })
    print("  pickers and steppers don't", ["picker", "stepper"].allSatisfy { frames[$0]!.maxX < 390 })
}

@MainActor func sections() {
    let content = Group {
        Section { box("a") } header: { box("a header") }.sectionActions { box("a 1"); box("a 2") }
        Section { box("b") } footer: { box("b footer") }
    }
    show("by themselves", VStack(alignment: .leading, spacing: 0) { content })
    show("taken apart", VStack(alignment: .leading, spacing: 0) {
        Group(sections: content) { sections in
            ForEach(sections) { section in
                HStack(spacing: 0) {
                    section.header
                    Color.clear.frame(width: 1, height: 1)
                    section.actions
                    Color.clear.frame(width: 1, height: 1)
                    section.footer
                }
                .at("a section")
            }
        }
    })
}

struct Asked: ScrollTargetBehavior {
    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {}

    func properties(context: PropertiesContext) -> Properties {
        let plain = Properties()
        let limits: [ViewAlignedScrollTargetBehavior.LimitBehavior] = [.automatic, .always, .alwaysByFew, .alwaysByOne, .never]
        print("  asked, axes \(context.axes.rawValue): paging is plain", PagingScrollTargetBehavior().properties(context: context) == plain,
              "aligned are", limits.map { ViewAlignedScrollTargetBehavior(limitBehavior: $0).properties(context: context) == plain })
        return plain
    }
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    printImage()
    print("grouped forms")
    grouped()
    print("forms of columns")
    columns()
    labels()
    print("sections")
    sections()
    print("scroll target properties")
    _ = host(ScrollView { Color.red.frame(height: 900) }.scrollTargetBehavior(Asked()))
    _ = host(ScrollView(.horizontal) { Color.red.frame(width: 900) }.scrollTargetBehavior(Asked()))
}
