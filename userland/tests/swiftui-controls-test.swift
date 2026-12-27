// SPDX-License-Identifier: MIT OR Apache-2.0
//
// SwiftUI's values for tabs and controls: the types that tab builders make, tab view
// customizations and their coding, edit actions and what editable collections hand out, the
// labels of button roles, and configurations drawn again by a style. The same lines with
// Apple's and Finch's; nothing is shown on the screen.
import AppKit
import SwiftUI

@MainActor func wait(_ seconds: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }

@MainActor var windows: [NSWindow] = []

/// Puts the view in a window that is never shown.
@MainActor func host(_ view: some View) {
    let hosting = NSHostingView(rootView: AnyView(view))
    hosting.sizingOptions = []
    hosting.frame = CGRect(x: 0, y: 0, width: 300, height: 200)
    let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: true)
    window.contentView = NSView(frame: hosting.frame)
    window.contentView!.addSubview(hosting)
    windows.append(window)
    hosting.layoutSubtreeIfNeeded()
    wait(0.05)
}

@MainActor func type<T>(of value: T, _ name: String) { print("\(name): \(T.self)") }

struct Row: Identifiable, Equatable {
    var id: Int
    var name: String
    var rows: [Row]?
}

/// Draws a toggle by drawing the toggle around it again.
struct Again: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack { Toggle(configuration) }.onAppear { print("again: \(configuration.isOn)") }
    }
}

struct Outer: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onAppear {
            print("outer: \(configuration.isOn)")
            configuration.isOn = true
        }
    }
}

struct Pair: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View { LabeledContent(configuration) }
}

struct OuterPair: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) { configuration.content; configuration.label }
    }
}

struct Holder: View {
    @State private var isOn = false
    var body: some View {
        Toggle(isOn: $isOn) { Color.red.frame(width: 5, height: 5) }
            .toggleStyle(Again()).toggleStyle(Outer())
            .onChange(of: isOn) { print("on: \($1)") }
    }
}

@TabContentBuilder<Int> @MainActor func tabs(_ more: Bool) -> some TabContent<Int> {
    Tab("One", systemImage: "1.circle", value: 1) { Text("one") }
    TabSection("More") {
        ForEach(2 ..< 4) { n in Tab("\(n)", systemImage: "circle", value: n) { Text("\(n)") } }
    }
    if more { Tab(value: 9, role: .search) { Text("search") } }
}

printImage()
MainActor.assumeIsolated {
    print("sizes: \(MemoryLayout<TabRole>.size) \(MemoryLayout<TabViewCustomization>.size) \(MemoryLayout<TabSearchActivation>.size) \(MemoryLayout<TabBarMinimizeBehavior>.size)")
    print("placements: \(AdaptableTabBarPlacement.tabBar == .automatic) \(TabPlacement.pinned == .sidebarOnly) \(TabRole.search == .search)")

    // customizations
    var custom = TabViewCustomization()
    print("fresh: \(custom[tab: "a"].sidebarVisibility) \(custom[section: "s"].tabOrder as Any) \(custom == TabViewCustomization())")
    let first = custom
    custom[tab: "a"].sidebarVisibility = .hidden
    print("hidden: \(custom[tab: "a"].sidebarVisibility) \(custom[tab: "b"].sidebarVisibility) \(custom == first)")
    custom[section: "s"].resetTabOrder()
    print("section: \(custom[section: "s"].tabOrder as Any)")
    let data = try! JSONEncoder().encode(custom)
    let object = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    print("keys: \(object.keys.sorted())")
    let options: JSONSerialization.WritingOptions = [.sortedKeys]
    print("tabs: \(String(decoding: try! JSONSerialization.data(withJSONObject: object["perTabState"]!, options: options), as: UTF8.self))")
    print("decoded: \(try! JSONDecoder().decode(TabViewCustomization.self, from: data) == custom)")
    print("empty: \((try? JSONDecoder().decode(TabViewCustomization.self, from: Data("{}".utf8))) == nil)")
    custom.resetVisibility()
    print("reset: \(custom[tab: "a"].sidebarVisibility)")

    // builders
    type(of: Tab("One", systemImage: "circle", value: 1) { Text("one") }, "tab")
    type(of: Tab("One", image: "circle", value: 1 as Int?, role: .search) { Text("one") }, "optional tab")
    type(of: Tab(value: "x", role: .search) { Text("one") }, "search tab")
    type(of: Tab(value: "x") { Text("one") } label: { Color.red }, "labelled tab")
    type(of: TabSection("More") { Tab("One", systemImage: "circle", value: 1) { Text("one") } }, "section")
    type(of: AnyTabContent(tabs(true)), "any")

    // edit actions
    print("actions: \(EditActions<[Int]>.delete.rawValue) \(EditActions<[Int]>.move.rawValue) \(EditActions<[Int]>.all.rawValue) \(EditActions<Slice<[Int]>>.all.contains(.move)) \(EditActions<Set<Int>>.all.rawValue) \(EditActions<UnsafeMutableBufferPointer<Int>>.all.rawValue)")
    var rows = [Row(id: 5, name: "a", rows: [Row(id: 7, name: "c")]), Row(id: 6, name: "b")]
    let binding = Binding(get: { rows }, set: { rows = $0 })
    let editable = ForEach(binding, editActions: .all) { $row in TextField("name", text: $row.name) }
    type(of: editable, "editable")
    print("places: \(editable.data.count) \(editable.data.startIndex) \(editable.data.index(before: editable.data.endIndex)) \(Array(editable.data).count)")
    type(of: editable.content(editable.data.first!), "editable row")
    type(of: List(binding, editActions: .move) { $row in Text(row.name) }, "editable list")
    type(of: List(binding, id: \.name, editActions: .delete, selection: .constant(Set<String>())) { $row in Text(row.name) }, "with selection")
    type(of: OutlineGroup(binding, children: \.rows) { $row in Text(row.name) }, "outline")
    type(of: List(binding, children: \.rows) { $row in Text(row.name) }, "outline list")

    // controls
    for role in [ButtonRole.cancel, .destructive, .close, .confirm] {
        let label = Mirror(reflecting: Button(role: role) {}).descendant("label") as! DefaultButtonLabel
        var text = ""
        dump(label.body, to: &text)
        let quoted = text.split(separator: "\"")
        print("role: \(["Cancel", "Delete", "Close", "Done"].filter { quoted.contains($0[...]) }) \(["xmark", "trash", "checkmark"].filter { quoted.contains($0[...]) })")
    }
    type(of: Stepper("Amount", value: .constant(3.5), in: 0 ... 5, format: .number), "stepper")
    type(of: Toggle("On", image: ImageResource(name: "x", bundle: .main), isOn: .constant(true)), "toggle")
    type(of: Picker("Pick", image: ImageResource(name: "x", bundle: .main), selection: .constant(1)) { Text("1").tag(1) }, "picker")
    host(Holder())
    let pair = LabeledContent { Color.red.frame(width: 10, height: 10) } label: { Color.blue.frame(width: 20, height: 5) }
    let size = NSHostingView(rootView: pair.labeledContentStyle(Pair()).labeledContentStyle(OuterPair())).fittingSize
    print("pair: \(size.width) x \(size.height)")
    print("feedback: \(SensoryFeedback.press(.button) == .press(.button)) \(SensoryFeedback.press(.slider) == .release(.slider)) \(SensoryFeedback.selection(.on) == .selection)")
}
