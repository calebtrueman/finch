// SPDX-License-Identifier: MIT OR Apache-2.0
//
// What SwiftUI views say to assistive apps: the elements of hosting views that are never
// shown (their roles, labels, values, contents and actions), the modifiers that change them,
// and what performing actions and stepping through rotors does.

import Accessibility
import AppKit
import SwiftUI

private func get(_ o: NSObject, _ name: String) -> Any? {
    let s = NSSelectorFromString(name)
    return o.responds(to: s) ? o.perform(s)?.takeUnretainedValue() : nil
}

@discardableResult
private func tell(_ o: NSObject, _ name: String) -> Bool {
    typealias F = @convention(c) (NSObject, Selector) -> Bool
    let s = NSSelectorFromString(name)
    return o.responds(to: s) ? unsafeBitCast(o.method(for: s), to: F.self)(o, s) : false
}

private func rect(_ o: NSObject) -> CGRect {
    typealias F = @convention(c) (NSObject, Selector) -> CGRect
    let s = NSSelectorFromString("accessibilityFrame")
    return unsafeBitCast(o.method(for: s), to: F.self)(o, s)
}

private func point(_ o: NSObject) -> CGPoint {
    typealias F = @convention(c) (NSObject, Selector) -> CGPoint
    let s = NSSelectorFromString("accessibilityActivationPoint")
    return unsafeBitCast(o.method(for: s), to: F.self)(o, s)
}

private func children(_ o: NSObject) -> [NSObject] { get(o, "accessibilityChildren") as? [NSObject] ?? [] }

private func describe(_ o: NSObject, _ depth: Int = 0) {
    var s = String(repeating: "  ", count: depth) + "\(get(o, "accessibilityRole") ?? "-")"
    func add(_ name: String, _ value: Any?) {
        guard let value, !"\(value)".isEmpty, "\(value)" != "()", "\(value)" != "[]" else { return }
        s += " \(name)=\(value)"
    }
    add("subrole", get(o, "accessibilitySubrole"))
    add("label", get(o, "accessibilityLabel"))
    add("value", get(o, "accessibilityValue"))
    add("help", get(o, "accessibilityHelp"))
    add("id", get(o, "accessibilityIdentifier"))
    add("input", get(o, "accessibilityUserInputLabels") as? [String])
    add("described", get(o, "accessibilityRoleDescription"))
    add("content", (get(o, "accessibilityCustomContent") as? [AXCustomContent])?.map { "\($0.label):\($0.value):\($0.importance.rawValue)" })
    add("actions", (get(o, "accessibilityCustomActions") as? [NSAccessibilityCustomAction])?.map(\.name))
    add("rotors", (get(o, "accessibilityCustomRotors") as? [NSAccessibilityCustomRotor])?.map(\.label))
    print(s)
    for child in children(o) { describe(child, depth + 1) }
}

private struct Pair: View {
    @Namespace var names
    var body: some View {
        HStack {
            Text("Name").accessibilityLabeledPair(role: .label, id: 1, in: names)
            Text("Ada").accessibilityLabeledPair(role: .content, id: 1, in: names)
        }
    }
}

private struct Rotors: View {
    @Namespace var names
    @State var count = 3
    var body: some View {
        VStack {
            ForEach(0..<count, id: \.self) { i in
                Text("row \(i)").accessibilityRotorEntry(id: i, in: names)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityRotor("Odd") {
            ForEach([1, 3], id: \.self) { i in
                AccessibilityRotorEntry("entry \(i)", i, in: names) { print("prepare \(i)"); count = 4 }
            }
        }
        .accessibilityRotor(.headings) {
            AccessibilityRotorEntry(Text("first"), id: 0, in: names)
            if count > 100 { AccessibilityRotorEntry(Text("never"), id: 1, in: names) }
        }
    }
}

private struct Changing: View {
    @State var on = false
    @State var level = 1
    var body: some View {
        VStack {
            Text(on ? "on" : "off")
            Button("Flip") { on.toggle() }
            Toggle("Same", isOn: $on)
            Text("Level").accessibilityValue("\(level)")
                .accessibilityAdjustableAction { level += $0 == .increment ? 1 : -1 }
                .accessibilityAction(named: "Reset") { level = 0 }
                .accessibilityAction(.escape) { print("escape") }
        }
    }
}

private struct Chart: AXChartDescriptorRepresentable {
    func makeChartDescriptor() -> AXChartDescriptor {
        AXChartDescriptor(title: "Rain", summary: "Wet", xAxis: AXNumericDataAxisDescriptor(
            title: "day", range: 0...7, gridlinePositions: [], valueDescriptionProvider: { "\($0)" }),
            yAxis: nil, additionalAxes: [], series: [])
    }
}


printImage()
struct Backed: ButtonStyle { func makeBody(configuration: Configuration) -> some View { configuration.label.background(.blue) } }

MainActor.assumeIsolated {
    // assistive apps are here (for this process only)
    (NSApplication.shared as NSObject).accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
    var windows: [NSWindow] = []

    func host<V: View>(_ view: V) -> NSObject {
        let host = NSHostingView(rootView: view.frame(width: 200, height: 100))
        host.frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        windows.append(window)
        host.layoutSubtreeIfNeeded()
        return host
    }

    func show<V: View>(_ name: String, _ view: V) {
        print("-- \(name)")
        for child in children(host(view)) { describe(child) }
    }

    print("== text and shapes")
    show("text", Text("a"))
    show("label", Text("a").accessibilityLabel("Lab"))
    show("value", Text("a").accessibilityValue("Val"))
    show("hint", Text("a").accessibilityHint("Hin"))
    show("identifier", Text("a").accessibilityIdentifier("ident"))
    show("input labels", Text("a").accessibilityInputLabels(["One", "Two"]))
    show("stack", VStack { Text("a"); HStack { Text("b"); Text("c") } })
    show("shape", Color.red)
    show("labelled shape", Color.red.accessibilityLabel("Red"))
    show("hidden", VStack { Text("a").accessibilityHidden(true); Text("b") })
    show("transparent", Text("a").opacity(0))
    show("labelled image", Image(systemName: "star").accessibilityLabel("Star"))
    show("decorative image", Image(decorative: "none"))

    print("== traits")
    show("header", Text("a").accessibilityAddTraits(.isHeader))
    show("heading level", Text("a").accessibilityHeading(.h2))
    show("link", Text("a").accessibilityAddTraits(.isLink))
    show("button", Text("a").accessibilityAddTraits(.isButton))
    show("selected", Text("a").accessibilityAddTraits(.isSelected))
    show("toggle", Text("a").accessibilityAddTraits(.isToggle))
    show("image", Text("a").accessibilityAddTraits(.isImage))
    show("no trait", Text("a").accessibilityRemoveTraits(.isStaticText))

    print("== controls")
    show("button", Button("Go") {}.accessibilityHint("Goes"))
    show("button with a label", Button {} label: { Label("Lb", systemImage: "star") })
    show("plain button", Button("Go") {}.buttonStyle(.plain))
    show("disabled button", Button("Go") {}.disabled(true))
    show("toggle", Toggle("T", isOn: .constant(true)))
    show("link", Link("Lk", destination: URL(string: "https://example.org")!))
    show("progress", ProgressView(value: 0.5))
    show("gauge", Gauge(value: 0.25) { Text("g") })
    show("labelled content", LabeledContent("L", value: "V"))
    show("group box", GroupBox("G") { Text("in") })
    show("section", Section("Sec") { Text("in") })
    show("label", Label("Lb", systemImage: "star"))

    print("== elements of several views")
    show("contain", HStack { Text("a"); Text("b") }.accessibilityElement(children: .contain).accessibilityLabel("Box"))
    show("ignore", HStack { Text("a"); Text("b") }.accessibilityElement().accessibilityLabel("Both"))
    show("combine", HStack { Text("a"); Text("b") }.accessibilityElement(children: .combine))
    show("combine buttons", HStack { Text("a"); Button("b") {}; Button("c") {} }.accessibilityElement(children: .combine))
    show("representation", Color.red.accessibilityRepresentation { Text("rep") })
    show("children", Color.red.accessibilityChildren { Text("c1"); Text("c2") })

    print("== modifiers")
    show("content", Text("a").accessibilityCustomContent("k", "v").accessibilityCustomContent(Text("k2"), Text("v2"), importance: .high))
    show("content again", Text("a").accessibilityCustomContent("k", "v").accessibilityCustomContent("k", "w"))
    let key = AccessibilityCustomContentKey(Text("Shown"), id: "id")
    show("content by key", Text("a").accessibilityCustomContent(key, "v").accessibilityCustomContent(key, Text("w"), importance: .high))
    show("content cleared", Text("a").accessibilityCustomContent(key, "v").accessibilityCustomContent(key, nil))
    show("label of views", Text("a").accessibilityLabel { label in Text("x"); label })
    show("named actions", Text("a").accessibilityAction(named: "N") {}.accessibilityAction(named: Text("M")) {})
    show("others", Text("a").accessibilityTextContentType(.sourceCode).accessibilityRespondsToUserInteraction(false)
        .accessibilityScrollStatus("page 1").accessibilityZoomAction { _ in }
        .accessibilityDragPoint(.leading, description: "drag").accessibilityDropPoint(.trailing, description: "drop"))
    let chart = children(host(Text("a").accessibilityChartDescriptor(Chart()))).first
    print("chart:", (chart.flatMap { get($0, "accessibilityChartDescriptor") } as? AXChartDescriptor)?.title ?? "none")

    print("== places")
    let placed = host(HStack(spacing: 0) {
        Color.red.frame(width: 40, height: 20).accessibilityLabel("one")
        Color.red.frame(width: 60, height: 30).accessibilityLabel("two").accessibilityActivationPoint(.topLeading)
        Color.red.frame(width: 60, height: 30).accessibilityLabel("three").accessibilityActivationPoint(CGPoint(x: 5, y: 6))
    })
    let origin = windows.last!.frame.origin
    for child in children(placed) {
        let r = rect(child).offsetBy(dx: -origin.x, dy: -origin.y), p = point(child)
        print(get(child, "accessibilityLabel") ?? "-", r, CGPoint(x: p.x - origin.x, y: p.y - origin.y))
    }

    print("== actions")
    let changing = host(Changing())
    func element(_ label: String) -> NSObject {
        (changing as? NSView)?.layoutSubtreeIfNeeded()
        return children(changing).first { get($0, "accessibilityLabel") as? String == label } ?? NSObject()
    }
    func state(_ name: String) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        print(name, "->", children(changing).map { "\(get($0, "accessibilityValue") ?? "-")" })
    }
    state("at first")
    print("press", tell(element("Flip"), "accessibilityPerformPress")); state("pressed")
    print("press toggle", tell(element("Same"), "accessibilityPerformPress")); state("toggled")
    print("increment", tell(element("Level"), "accessibilityPerformIncrement")); state("incremented")
    print("decrement", tell(element("Level"), "accessibilityPerformDecrement"))
    print("decrement", tell(element("Level"), "accessibilityPerformDecrement")); state("decremented")
    print("cancel", tell(element("Level"), "accessibilityPerformCancel"))
    (get(element("Level"), "accessibilityCustomActions") as? [NSAccessibilityCustomAction])?.first { $0.name == "Reset" }?.handler?()
    state("reset")
    let scrolled = children(host(Text("s").accessibilityScrollAction { print("scroll \($0)") })).first!
    for name in ["Up", "Down", "Left", "Right"] {
        scrolled.accessibilityPerformAction(NSAccessibility.Action(rawValue: "AXScroll\(name)ByPage"))
    }

    print("== rotors")
    /// The element an item is, or that its token loads.
    func target(_ item: NSAccessibilityCustomRotor.ItemResult, of rotor: NSAccessibilityCustomRotor) -> NSObject? {
        (item.targetElement ?? item.itemLoadingToken.flatMap { rotor.itemLoadingDelegate?.accessibilityElement(withToken: $0) }) as? NSObject
    }
    func range(_ item: NSAccessibilityCustomRotor.ItemResult, of rotor: NSAccessibilityCustomRotor) -> NSRange {
        item.itemLoadingToken.flatMap { rotor.itemLoadingDelegate?.accessibilityRangeInTargetElement?(withToken: $0) } ?? item.targetRange
    }
    let rotors = children(host(Rotors())).first!
    describe(rotors)
    for rotor in get(rotors, "accessibilityCustomRotors") as? [NSAccessibilityCustomRotor] ?? [] {
        print("rotor", rotor.type.rawValue, rotor.label)
        for direction in [NSAccessibilityCustomRotor.SearchDirection.next, .previous] {
            let search = NSAccessibilityCustomRotor.SearchParameters()
            search.searchDirection = direction
            for _ in 0..<4 {
                guard let item = rotor.itemSearchDelegate?.rotor(rotor, resultFor: search) else { print("end"); break }
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
                print(direction == .next ? "next" : "previous", target(item, of: rotor).flatMap { get($0, "accessibilityValue") } ?? "-", item.customLabel ?? "-")
                search.currentItem = item
            }
        }
    }
    let text = "one two three"
    let ranged = children(host(Text(text).accessibilityRotor("Words", textRanges: [text.range(of: "two")!, text.range(of: "three")!]))).first!
    if let rotor = (get(ranged, "accessibilityCustomRotors") as? [NSAccessibilityCustomRotor])?.first {
        let search = NSAccessibilityCustomRotor.SearchParameters()
        while let item = rotor.itemSearchDelegate?.rotor(rotor, resultFor: search) {
            print("range", range(item, of: rotor), item.customLabel ?? "-", target(item, of: rotor) === ranged)
            search.currentItem = item
        }
    }

    print("== relations")
    let pair = children(host(Pair()))
    print("title of content:", pair.last.flatMap { get($0, "accessibilityTitleUIElement") as? NSObject }.flatMap { get($0, "accessibilityValue") } ?? "none")
    print("title for:", (pair.first.flatMap { get($0, "accessibilityServesAsTitleForUIElements") } as? [NSObject])?.map { get($0, "accessibilityValue") ?? "-" } ?? [])

    // where elements are: at their own content, whatever is around it says of them
    let shape = Rectangle().frame(width: 20, height: 20)
    func frames(_ name: String, _ view: some View) {
        func leaves(_ element: NSObject) -> [NSObject] {
            let children = get(element, "accessibilityChildren") as? [NSObject] ?? []
            return children.isEmpty ? [element] : children.flatMap(leaves)
        }
        let view = host(view) as! NSView, window = view.window!
        print("frames, \(name):", leaves(view).map { element in
            typealias Frame = @convention(c) (NSObject, Selector) -> CGRect
            let selector = NSSelectorFromString("accessibilityFrame")
            let frame = unsafeBitCast(element.method(for: selector), to: Frame.self)(element, selector)
            return "\(Int(frame.minX - window.frame.minX)) \(Int(frame.minY - window.frame.minY)) \(Int(frame.width))x\(Int(frame.height))"
        })
    }
    frames("padded", shape.accessibilityElement().padding(10).accessibilityLabel("a").padding(10).accessibilityIdentifier("id"))
    frames("labelled", shape.accessibilityLabel("a").padding(10).accessibilityIdentifier("id"))
    frames("two named", VStack(spacing: 0) { shape.accessibilityLabel("a"); shape.accessibilityLabel("b") }.accessibilityIdentifier("id"))
    frames("button", Button { } label: { shape }.buttonStyle(.plain).padding(10).accessibilityIdentifier("id"))
    // a button is where something is drawn, not the room around it
    frames("plain button with room", Button { } label: { shape.padding(10) }.buttonStyle(.plain))
    frames("borderless button with room", Button { } label: { shape.padding(10) }.buttonStyle(.borderless))
    frames("plain button with a shape", Button { } label: { shape.padding(10).contentShape(Rectangle()) }.buttonStyle(.plain))
    frames("plain button with a circle", Button { } label: { Circle().frame(width: 40, height: 20) }.buttonStyle(.plain))
    frames("plain button with two", Button { } label: { HStack(spacing: 30) { shape; shape } }.buttonStyle(.plain))
    frames("button of its own style", Button { } label: { shape.padding(10) }.buttonStyle(Backed()).padding(5))
    frames("child", Color.red.accessibilityChildren { shape.accessibilityLabel("a") })
    frames("child of a named view", Color.red.accessibilityChildren { shape.accessibilityElement().accessibilityLabel("a") }.accessibilityIdentifier("id"))
    frames("text as a child", Color.red.accessibilityChildren { Text("a") })
    frames("text for a view", Color.red.accessibilityRepresentation { Text("a").accessibilityLabel("x") }.accessibilityIdentifier("id"))
    frames("button for a view", Color.red.frame(width: 60, height: 40).accessibilityRepresentation { Button("a") {} })
}
