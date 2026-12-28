// SPDX-License-Identifier: MIT OR Apache-2.0
//
// An app for the headless window server (tools/host-tests.sh swiftui-windows-app-test): windows
// opened, found again, changed and closed by the values they show; a sheet the Escape key
// dismisses, or not; a hosting view as the source of a drag; a tab view's
// customization kept for the scene; a window whose content becomes smaller.
// It prints what happens.
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct Asked: View {
    @Environment(\.dismiss) private var dismiss
    var isDisabled: Bool

    var body: some View {
        Text("sheet").frame(width: 200, height: 100)
            .interactiveDismissDisabled(isDisabled)
            .onAppear { print("sheet, held: \(isDisabled)") }
            .onDisappear { print("sheet gone") }
    }
}

struct Main: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var isAsking = false
    @State private var isHeld = false

    var body: some View {
        VStack(spacing: 0) {
            row("Open 1") { openWindow(value: 1) }
            row("Open 2 by id") { openWindow(id: "numbers", value: 2) }
            row("Open a word") { openWindow(value: "word") }
            row("Open none") { openWindow(id: "numbers") }
            row("Close 1") { dismissWindow(value: 1) }
            row("Ask") { isAsking = true }
            row("Hold") { isHeld = true; isAsking = true }
            row("Let go") { isHeld = false }
        }
        .sheet(isPresented: $isAsking) { Asked(isDisabled: isHeld) }
        .onChange(of: isAsking) { print("asking: \($1)") }
    }

    private func row(_ name: String, _ action: @escaping () -> Void) -> some View {
        Button(name, action: action).frame(width: 200, height: 30)
    }
}

struct Number: View {
    @Binding var number: Int?

    var body: some View {
        Button("Next") { number = (number ?? 0) + 10 }
            .frame(width: 220, height: 60)
            .onAppear { print("number: \(number.map(String.init) ?? "none")") }
            .onChange(of: number) { print("number from \($0.map(String.init) ?? "none") to \($1.map(String.init) ?? "none")") }
            .navigationTitle("Number \(number.map(String.init) ?? "none")")
    }
}

/// Says what the dragging session asks its source, a hosting view.
struct Drags: View {
    @State private var isTargeted = false
    @State private var phase = ""

    var body: some View {
        HStack(spacing: 0) {
            Color.red.frame(width: 100, height: 100)
                .draggable("dragged")
                .dragConfiguration(DragConfiguration(allowMove: true))
                .onDragSessionUpdated {
                    guard "\($0.phase)" != phase else { return }
                    phase = "\($0.phase)"
                    print("drag:", phase)
                }
            Color.blue.frame(width: 100, height: 100)
                .dropDestination(for: String.self) { items, _ in
                    print("dropped: \(items)")
                    return true
                } isTargeted: { if $0 != isTargeted { isTargeted = $0; print("over the target: \($0)") } }
        }
    }
}

struct Tabbed: View {
    @SceneStorage("tabs") private var custom: TabViewCustomization

    var body: some View {
        TabView {
            Tab("Home", image: "none") { Text("home").onAppear { print("home: \(custom[tab: "home"].sidebarVisibility)") } }.customizationID("home")
            TabSection("Section") { Tab("Inner", image: "none") { Text("inner").onAppear { print("inner, home: \(custom[tab: "home"].sidebarVisibility)") } } }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabViewCustomization($custom)
        .tabViewSidebarBottomBar { Button("Hide") { custom[tab: "home"].sidebarVisibility = .hidden } }
        .onChange(of: custom) { print("home becomes: \($1[tab: "home"].sidebarVisibility)") }
    }
}

struct Shrinking: View {
    var anchor: UnitPoint?
    @State private var isSmall = false

    var body: some View {
        Button(isSmall ? "Small" : "Large") { isSmall.toggle() }
            .frame(width: isSmall ? 150 : 250, height: isSmall ? 60 : 120)
            .windowResizeAnchor(anchor)
    }
}

@main
struct Windows: App {
    init() { setvbuf(stdout, nil, _IONBF, 0) }

    var body: some Scene {
        Window("Main", id: "main") { Main() }.windowResizability(.contentSize).defaultPosition(.topLeading).defaultLaunchBehavior(.presented)
        WindowGroup("Words", id: "words", for: String.self) { word in
            Text(word.wrappedValue ?? "").frame(width: 180, height: 50).onAppear { print("word: \(word.wrappedValue ?? "none")") }
        }
        .windowResizability(.contentSize)
        WindowGroup("Number", id: "numbers", for: Int.self) { Number(number: $0) }
            .windowResizability(.contentSize).defaultPosition(.center)
        Window("Drags", id: "drags") { Drags() }.windowResizability(.contentSize).defaultPosition(.bottomLeading).defaultLaunchBehavior(.presented)
        Window("Tabs", id: "tabs") { Tabbed().frame(minWidth: 300, minHeight: 200) }
            .defaultSize(width: 400, height: 250).defaultPosition(.topTrailing).defaultLaunchBehavior(.presented)
        Window("Shrinking", id: "shrinking") { Shrinking() }.windowResizability(.contentSize).defaultPosition(.bottomTrailing)
            .defaultLaunchBehavior(.presented)
        Window("Anchored", id: "anchored") { Shrinking(anchor: .bottomTrailing) }.windowResizability(.contentSize).defaultPosition(.bottom)
            .defaultLaunchBehavior(.presented)
    }
}
