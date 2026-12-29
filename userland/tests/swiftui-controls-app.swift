// SPDX-License-Identifier: MIT OR Apache-2.0
//
// An app for the headless window server (tools/host-tests.sh swiftui-controls-app-test): tabs
// chosen in a bar and in a sidebar, a stepper's field, text fields and editors that report
// and take a selection, attributed text typed into, editable lists, outlines of bindings, and
// a button of each style.
// It prints what happens.
import AppKit
import SwiftUI

struct Item: Identifiable, Equatable {
    var id: String
    var isOn = false
    var items: [Item]?
}

struct Numbers: View {
    @State private var amount = 2.0
    @State private var text = "hello"
    @State private var selection: TextSelection?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Stepper("", value: $amount, in: 0 ... 5, step: 0.5, format: .number).frame(height: 40)
            TextField("text", text: $text, selection: $selection).frame(width: 200, height: 40)
            Button("Select") { selection = TextSelection(range: text.index(after: text.startIndex) ..< text.endIndex) }.frame(height: 40)
        }
        .onChange(of: amount) { print("amount: \($1)") }
        .onChange(of: text) { print("text: \($1)") }
        .onChange(of: selection) {
            guard case let .selection(range)? = $1?.indices else { return }
            print("text selection: \(range.lowerBound.utf16Offset(in: text)) to \(range.upperBound.utf16Offset(in: text))")
        }
    }
}

struct Editing: View {
    @State private var text: AttributedString = {
        var text = AttributedString("plain red")
        text[text.range(of: "red")!].foregroundColor = .red
        return text
    }()
    @State private var selection = AttributedTextSelection()

    var body: some View {
        TextEditor(text: $text, selection: $selection)
            .onChange(of: text) {
                print("runs: \($1.runs.map { "\(String(text[$0.range].characters)) \($0.foregroundColor == .red ? "red" : "-")" })")
            }
            .onChange(of: selection) {
                if case let .insertionPoint(index) = $1.indices(in: text) { print("typing at \(text.characters.distance(from: text.startIndex, to: index))") }
            }
    }
}

struct Rows: View {
    @State private var items = [Item(id: "a"), Item(id: "b"), Item(id: "c")]
    @State private var selection: String?

    var body: some View {
        List($items, editActions: .all, selection: $selection) { $item in Toggle(item.id, isOn: $item.isOn) }
            .onChange(of: items) { print("rows: \($1.map { "\($0.id)\($0.isOn ? "+" : "")" })") }
            .onChange(of: selection) { print("row: \($1 ?? "none")") }
    }
}

struct Outline: View {
    @State private var items = [Item(id: "top", items: [Item(id: "inside")])]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            OutlineGroup($items, children: \.items) { $item in Toggle(item.id, isOn: $item.isOn).frame(height: 30) }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .onChange(of: items) { print("outline: \($1[0].isOn) \($1[0].items![0].isOn)") }
    }
}

struct Bar: View {
    @State private var tab = 1

    var body: some View {
        TabView(selection: $tab) {
            Tab("One", image: "none", value: 1) { Numbers() }
            Tab("Two", image: "none", value: 2) { Editing() }
            Tab("Three", image: "none", value: 3) { Rows() }
            Tab("Four", image: "none", value: 4) { Outline() }.badge(4)
            Tab("Hidden", image: "none", value: 5) { Text("no") }.hidden()
        }
        .onChange(of: tab) { print("tab: \($1)") }
    }
}

struct Page: View {
    var name: String
    @Environment(\.tabBarPlacement) private var placement
    @MainActor static var shown: Set<String> = []
    var body: some View {
        Color.blue.onAppear { if Page.shown.insert(name).inserted { print("page \(name) \(placement == .sidebar)") } }
    }
}

struct Side: View {
    @State private var custom = TabViewCustomization()

    var body: some View {
        TabView {
            Tab("Home", image: "none") { Page(name: "home") }.customizationID("home")
            TabSection("Section") {
                Tab("Inner", image: "none") { Page(name: "inner") }.customizationID("inner")
                Tab("Off", image: "none") { Page(name: "off") }.disabled(true)
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabViewCustomization($custom)
        .onChange(of: custom) { print("home: \($1[tab: "home"].sidebarVisibility)") }
        .tabViewSidebarBottomBar { Button("Hide") { custom[tab: "home"].sidebarVisibility = .hidden } }
    }
}

struct Tinted: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.padding(4).background(.yellow) }
}

/// A button of each style, 30 points a row.
struct Buttons: View {
    @State private var isOn = false

    private func row(_ name: String) -> some View { Button(name) { print("pressed: \(name)") }.frame(width: 160, height: 30) }

    var body: some View {
        VStack(spacing: 0) {
            row("default")
            row("bordered").buttonStyle(.bordered)
            row("prominent").buttonStyle(.borderedProminent)
            row("borderless").buttonStyle(.borderless)
            row("plain").buttonStyle(.plain)
            row("link").buttonStyle(.link)
            row("bar").buttonStyle(.accessoryBar)
            row("own style").buttonStyle(Tinted())
            Toggle("toggle", isOn: $isOn).toggleStyle(.button).frame(width: 160, height: 30)
        }
        .onChange(of: isOn) { print("pressed: toggle \($1)") }
    }
}

@main
struct Controls: App {
    init() { setvbuf(stdout, nil, _IONBF, 0) }

    var body: some Scene {
        Window("Bar", id: "bar") { Bar().frame(minWidth: 300, minHeight: 200) }
            .defaultSize(width: 400, height: 250).defaultPosition(.topLeading).defaultLaunchBehavior(.presented)
        Window("Side", id: "side") { Side().frame(minWidth: 300, minHeight: 200) }
            .defaultSize(width: 400, height: 250).defaultPosition(.topTrailing).defaultLaunchBehavior(.presented)
        Window("Buttons", id: "buttons") { Buttons() }
            .windowResizability(.contentSize).defaultPosition(.bottomTrailing).defaultLaunchBehavior(.presented)
    }
}
