// SPDX-License-Identifier: MIT OR Apache-2.0
//
// An app for the headless window server (tools/host-tests.sh swiftui-desktop-test): scenes'
// windows opened as their modifiers say, an alert and a menu bar extra as scenes, a split
// view's divider and a list's rows dragged, rows selected and deleted by keys, focus states of
// text fields, a search field, and the app's state in all of them. It prints what happens.
import AppKit
import SwiftUI

struct Pane: View {
    var name: String
    var color: Color
    var body: some View {
        color.onGeometryChange(for: CGFloat.self, of: \.size.width) { print("\(name) pane: \($0)") }
    }
}

struct Names: View {
    @State private var names = ["Ada", "Bo", "Cy", "Di"]
    @State private var selection: String?

    var body: some View {
        List(selection: $selection) {
            ForEach(names, id: \.self) { Text($0) }
                .onMove { from, to in
                    print("move \(Array(from)) to \(to)")
                    names.move(fromOffsets: from, toOffset: to)
                }
                .onDelete { offsets in
                    print("delete \(Array(offsets))")
                    names.remove(atOffsets: offsets)
                }
        }
        .onChange(of: names) { print("names: \($1)") }
        .onChange(of: selection) { print("selected: \($1 ?? "none")") }
    }
}

struct Main: View {
    @Binding var asks: Bool
    var stars: Int
    @State private var first = ""
    @State private var second = ""
    @FocusState private var focus: Int?

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                Pane(name: "left", color: .red)
                Pane(name: "right", color: .blue)
            }
            .frame(height: 40)
            HStack {
                TextField("first", text: $first).focused($focus, equals: 1)
                TextField("second", text: $second).focused($focus, equals: 2)
                Button("Ask") { asks = true }
            }
            .frame(height: 40)
            .defaultFocus($focus, 2)
            .onChange(of: focus) { print("focus: \($1.map(String.init) ?? "none")") }
            .onChange(of: stars) { print("stars: \($1)") }
            .onChange(of: first) { print("first: \($1)") }
            .onChange(of: second) { print("second: \($1)") }
            Names()
        }
    }
}

struct Search: View {
    @State private var text = ""

    var body: some View {
        Text(text.isEmpty ? "Everything" : text)
            .frame(width: 300, height: 100)
            .searchable(text: $text, placement: .toolbar, prompt: "Find")
            .onSubmit(of: .search) { print("search for \(text)") }
            .onChange(of: text) { print("searching: \($1)") }
    }
}

struct Tools: Commands {
    var body: some Commands { CommandMenu("Tools") { Button("Hammer") {} } }
}

@main
struct Desktop: App {
    @State private var asks = false
    @State private var stars = 1

    init() { setvbuf(stdout, nil, _IONBF, 0) }

    var body: some Scene {
        WindowGroup("Main", id: "main") { Main(asks: $asks, stars: stars).frame(minWidth: 300, minHeight: 200) }
            .defaultSize(width: 401, height: 260)
            .defaultPosition(.topLeading)
            .defaultLaunchBehavior(.presented)
            .commands { Tools() }
            .commandsReplaced { CommandMenu("Kept") { Button("One") { stars += 1; }.keyboardShortcut("1") } }
        Window("Search", id: "search") { Search() }
            .windowResizability(.contentSize)
            .defaultLaunchBehavior(.presented)
            .defaultWindowPlacement { _, context in
                WindowPlacement(x: context.defaultDisplay.visibleRect.minX + 450, y: context.defaultDisplay.visibleRect.minY + 10)
            }
        UtilityWindow("Palette", id: "palette") { Text("Palette") }
        MenuBarExtra("Stars", systemImage: "star") { Button("Star \(stars)") {} }
        AlertScene("Really?", isPresented: $asks) {
            Button("Go") { print("went") }
            Button("Stop", role: .cancel) { print("stopped") }
        } message: { Text("It matters.") }
    }
}
