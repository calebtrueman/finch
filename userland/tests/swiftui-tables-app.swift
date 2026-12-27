// SPDX-License-Identifier: MIT OR Apache-2.0
//
// An app for the headless window server (tools/host-tests.sh swiftui-tables-app-test): a table
// whose rows are disclosed, selected, hovered, dragged between others and have a menu, and
// whose section closes. It prints what happens.
import AppKit
import SwiftUI

struct Entry: Identifiable, Equatable {
    var id: String
    var kids: [Entry]?
}

struct Entries: View {
    @State private var entries = [Entry(id: "a"), Entry(id: "b"), Entry(id: "c")]
    @State private var selection: Set<String> = []
    @State private var isOpen = true
    private let tree = Entry(id: "top", kids: [Entry(id: "inside", kids: [Entry(id: "deep")]), Entry(id: "beside")])

    private func shown(_ name: String) -> some View {
        Text(name).onAppear { print("shown \(name)") }
    }

    var body: some View {
        Table(of: Entry.self, selection: $selection) {
            TableColumn("Name") { shown($0.id) }
            TableColumn("Count") { Text("\($0.kids?.count ?? 0)") }
        } rows: {
            OutlineGroup(tree, children: \.kids)
            TableRow(Entry(id: "fixed")).selectionDisabled().onHover { print("hover \($0)") }
            Section("More", isExpanded: $isOpen) {
                ForEach(entries) { entry in
                    TableRow(entry).draggable(entry.id).contextMenu { Button("Rename") { print("rename \(entry.id)") } }
                }
                .dropDestination(for: String.self) { index, names in
                    print("drop \(names) at \(index)")
                }
            }
        }
        .onChange(of: selection) { print("selection: \($1.sorted())") }
        .onChange(of: isOpen) { print("section: \($1)") }
    }
}

@main
struct Tables: App {
    init() {
        setvbuf(stdout, nil, _IONBF, 0)
        // the window has its size and place before it is seen
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { note in
                MainActor.assumeIsolated {
                    guard let window = note.object as? NSWindow, window.isVisible, window.title == "Tables" else { return }
                    print("the shown window changed: \(window.frame)")
                }
            }
        }
    }

    var body: some Scene {
        Window("Tables", id: "tables") { Entries().frame(minWidth: 300, minHeight: 300) }
            .defaultSize(width: 400, height: 350).defaultPosition(.topLeading)
    }
}
