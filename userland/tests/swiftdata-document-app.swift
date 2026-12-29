// SPDX-License-Identifier: MIT OR Apache-2.0
//
// A document app whose documents are SwiftData's, for swiftdata-document-app-test: packages with
// a store in them, edited, undone and saved; and a window whose scene has a container.
//   Cards --make FILE NAME...    makes a document
//   Cards --list FILE            prints what is in one

import SwiftData
import SwiftUI
import UniformTypeIdentifiers

@Model final class Card {
    var name: String

    init(_ name: String) { self.name = name }
}

struct Cards: View {
    var title: String
    @Query(sort: \Card.name) private var cards: [Card]
    @Environment(\.modelContext) private var context
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openWindow) private var openWindow
    @Environment(\.newDocument) private var newDocument

    private var text: String { cards.map(\.name).joined(separator: ", ") }

    var body: some View {
        VStack(spacing: 0) {
            Text(text).frame(width: 300, height: 40)
            Button("Add") { context.insert(Card("card \(cards.count + 1)")) }.frame(width: 300, height: 40)
            Button("Rename") { cards.first?.name = "renamed" }.frame(width: 300, height: 40)
            Button("Undo") { undoManager?.undo() }.frame(width: 300, height: 40)
            Button("Window") { openWindow(id: "window") }.frame(width: 300, height: 40)
            Button("New") { newDocument(contentType: .rtfd) { $0.insert(Card("given")) } }.frame(width: 300, height: 40)
        }
        .onChange(of: text, initial: true) { _, text in print("\(title): \(text)") }
        .onAppear { print("\(title) undoes \(context.undoManager === undoManager), saves by itself \(context.autosaveEnabled)") }
    }
}

@main
struct CardsApp: App {
    init() {
        setvbuf(stdout, nil, _IOLBF, 0)
        let arguments = CommandLine.arguments
        guard arguments.count > 2, arguments[1].hasPrefix("--") else { return }
        do {
            let package = URL(fileURLWithPath: arguments[2])
            try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
            let context = ModelContext(try ModelContainer(for: Card.self, configurations: ModelConfiguration(url: package.appendingPathComponent("StoreContent"))))
            for name in arguments.dropFirst(3) { context.insert(Card(name)) }
            try context.save()
            if arguments[1] == "--list" { print(try context.fetch(FetchDescriptor<Card>(sortBy: [SortDescriptor(\.name)])).map(\.name).joined(separator: ", ")) }
            exit(0)
        } catch { fatalError("\(error)") }
    }

    var body: some Scene {
        DocumentGroup(editing: Card.self, contentType: .rtfd) {
            Cards(title: "document")
        } prepareDocument: {
            $0.insert(Card("prepared"))
        }
        WindowGroup("Window", id: "window") { Cards(title: "window") }
            .modelContainer(for: Card.self, inMemory: true, isUndoEnabled: true) { result in print("container \((try? result.get()) != nil)") }
    }
}
