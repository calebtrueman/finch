// SPDX-License-Identifier: MIT OR Apache-2.0
// SwiftUI's fetch requests: what views show of a Core Data context (a memory store) as objects
// come, change and go, as sort descriptors and predicates change, and in sections. Also what
// images, colours and attributed text give the pasteboard.
import AppKit
import CoreData
import CoreTransferable
import SwiftUI

printImage()

@objc(Item) final class Item: NSManagedObject, Identifiable {
    @NSManaged var name: String
    @NSManaged var kind: String
    @NSManaged var amount: Int
}

func attribute(_ name: String, _ type: NSAttributeType) -> NSAttributeDescription {
    let attribute = NSAttributeDescription()
    attribute.name = name
    attribute.attributeType = type
    attribute.isOptional = true
    return attribute
}

let model: NSManagedObjectModel = {
    let entity = NSEntityDescription(), model = NSManagedObjectModel()
    entity.name = "Item"
    entity.managedObjectClassName = "Item"
    entity.properties = [attribute("name", .stringAttributeType), attribute("kind", .stringAttributeType), attribute("amount", .integer64AttributeType)]
    model.entities = [entity]
    return model
}()

@MainActor func context(_ items: [(String, String, Int)]) -> NSManagedObjectContext {
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    _ = try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
    let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    context.persistentStoreCoordinator = coordinator
    for item in items { add(item, to: context) }
    try! context.save()
    return context
}

@MainActor func add(_ item: (String, String, Int), to context: NSManagedObjectContext) {
    let object = NSEntityDescription.insertNewObject(forEntityName: "Item", into: context) as! Item
    (object.name, object.kind, object.amount) = item
}

/// What views were given, since it was last printed.
nonisolated(unsafe) var seen: [String] = []

@MainActor func see(_ text: String) -> EmptyView {
    if seen.last != text { seen.append(text) }
    return EmptyView()
}

/// Steps the test takes from inside a view.
@MainActor final class Steps: ObservableObject {
    @Published var minimum = 0
    var actions: [String: () -> Void] = [:]
}

func text(_ predicate: NSPredicate?) -> String { predicate?.predicateFormat ?? "nil" }

struct Names: View {
    @FetchRequest(sortDescriptors: [NSSortDescriptor(key: "name", ascending: true)]) var items: FetchedResults<Item>
    var steps: Steps

    var body: some View {
        let names = items.map { "\($0.name) \($0.amount)" }
        see("\(items.nsSortDescriptors.isEmpty ? names.sorted() : names) \(items.count) \(items.nsSortDescriptors.map { "\($0.key ?? "") \($0.ascending)" }) \(text(items.nsPredicate))")
        let _ = steps.actions = [
            "descending": { items.nsSortDescriptors = [NSSortDescriptor(key: "name", ascending: false)] },
            "by size": { items.sortDescriptors = [SortDescriptor(\Item.amount)] },
            "large": { items.nsPredicate = NSPredicate(format: "amount > 2") },
            "binding": { $items.wrappedValue.nsPredicate = nil },
            "both": { $items.wrappedValue = { var c = $0; c.nsSortDescriptors = []; c.nsPredicate = NSPredicate(format: "amount < 3"); return c }($items.wrappedValue) },
        ]
        Text("\(items.count)")
    }
}

struct Filtered: View {
    @FetchRequest var items: FetchedResults<Item>
    var steps: Steps

    init(minimum: Int, steps: Steps) {
        self.steps = steps
        _items = FetchRequest(sortDescriptors: [SortDescriptor(\.amount, order: .reverse)], predicate: NSPredicate(format: "amount >= %ld", minimum), animation: .default)
    }

    var body: some View {
        see("\(items.map(\.amount)) \(text(items.nsPredicate)) \(items.sortDescriptors.map { $0.order == .forward })")
        let _ = steps.actions = ["own": { items.nsPredicate = nil; items.nsSortDescriptors = [NSSortDescriptor(key: "name", ascending: true)] }]
        Text("\(items.count)")
    }
}

struct FilteredParent: View {
    @ObservedObject var steps: Steps
    var body: some View { Filtered(minimum: steps.minimum, steps: steps) }
}

struct Sections: View {
    @SectionedFetchRequest(sectionIdentifier: \.kind, sortDescriptors: [SortDescriptor(\.kind), SortDescriptor(\.name)])
    var sections: SectionedFetchResults<String, Item>
    var steps: Steps

    var body: some View {
        see("\(sections.count) sections \(sections.map { section in "\(section.id): \(section.map(\.name))" })")
        let _ = steps.actions = [
            "by name": { sections.sectionIdentifier = \.name; sections.nsSortDescriptors = [NSSortDescriptor(key: "name", ascending: false)] },
            "by amount": { sections.sortDescriptors = [SortDescriptor(\.amount)] },
            "only b": { sections.nsPredicate = NSPredicate(format: "kind == 'b'") },
            "binding": { $sections.wrappedValue.sortDescriptors = [SortDescriptor(\.amount)] },
        ]
        Text("\(sections.count)")
    }
}

struct Requested: View {
    @FetchRequest(fetchRequest: {
        let request = NSFetchRequest<Item>(entityName: "Item")
        request.sortDescriptors = [NSSortDescriptor(key: "amount", ascending: false)]
        request.fetchLimit = 2
        return request
    }()) var items: FetchedResults<Item>

    var body: some View {
        see("\(items.map(\.name)) \(items.first?.name ?? "-") \(items.startIndex) \(items.endIndex)")
        Text("\(items.count)")
    }
}

struct Entity: View {
    @FetchRequest(entity: model.entities[0], sortDescriptors: [], predicate: NSPredicate(format: "kind == 'a'")) var items: FetchedResults<Item>
    var body: some View {
        see("\(items.map(\.name).sorted())")
        Text("\(items.count)")
    }
}

@MainActor func host<V: View>(_ view: V) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: view)
    return window
}

@MainActor func turn(_ window: NSWindow) {
    for _ in 0..<4 {
        window.contentView!.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
    }
}

@MainActor func say(_ name: String, _ window: NSWindow) {
    turn(window)
    print("  \(name): \(seen.isEmpty ? "the same" : seen.last!)")
    seen = []
}

@MainActor func fetches() {
    let items = [("pear", "b", 3), ("apple", "a", 1), ("fig", "b", 2), ("cherry", "a", 5)]
    do {
        print("names")
        let context = context(items), steps = Steps()
        let window = host(Names(steps: steps).environment(\.managedObjectContext, context))
        say("first", window)
        add(("date", "c", 4), to: context)
        say("inserted", window)
        try! context.save()
        say("saved", window)
        let all = try! context.fetch(NSFetchRequest<Item>(entityName: "Item")).sorted { $0.name < $1.name }
        all[0].name = "zebra"
        say("renamed", window)
        all[2].amount = 7
        say("another amount", window)
        context.delete(all[1])
        say("deleted", window)
        for step in ["descending", "large", "by size", "binding"] {
            steps.actions[step]!()
            say(step, window)
        }
        all[3].amount = 0
        say("changed", window)
        context.rollback()
        say("rolled back", window)
        steps.actions["both"]!()
        say("both", window)
    }
    do {
        print("filtered")
        let context = context(items), steps = Steps()
        let window = host(FilteredParent(steps: steps).environment(\.managedObjectContext, context))
        say("first", window)
        steps.minimum = 3
        say("from 3", window)
        steps.actions["own"]!()
        say("its own", window)
        steps.objectWillChange.send()
        say("evaluated again", window)
        steps.minimum = 6
        say("from 6", window)
        steps.minimum = 2
        add(("date", "c", 9), to: context)
        say("from 2, with 9", window)
    }
    do {
        print("sections")
        let context = context(items), steps = Steps()
        let window = host(Sections(steps: steps).environment(\.managedObjectContext, context))
        say("first", window)
        add(("date", "c", 4), to: context)
        say("inserted", window)
        for step in ["by amount", "by name", "only b", "binding"] {
            steps.actions[step]!()
            say(step, window)
        }
    }
    do {
        print("others")
        let first = context(items), second = context([("only", "a", 1)])
        say("limited", host(Requested().environment(\.managedObjectContext, context(items))))
        let entity = host(Entity().environment(\.managedObjectContext, first))
        say("entity", entity)
        let apple = try! first.fetch(NSFetchRequest<Item>(entityName: "Item")).first { $0.name == "apple" }!
        apple.name = "apples"
        say("renamed", entity)
        add(("almond", "a", 2), to: first)
        say("inserted", entity)
        try! first.save()
        say("saved", entity)
        say("another context", host(Entity().environment(\.managedObjectContext, second)))
        let context = EnvironmentValues().managedObjectContext
        print("  default context", context.persistentStoreCoordinator == nil, context.concurrencyType.rawValue)
    }
}

@MainActor func transfers() async {
    func types<T: Transferable>(_ value: T) -> String {
        "\(T.exportedContentTypes().map(\.identifier)) \(T.importedContentTypes().map(\.identifier))"
    }
    print("color", types(Color.red))
    print("image", types(Image(systemName: "star")))
    print("text", types(AttributedTextFormatting.Transferable(text: "a", in: EnvironmentValues())))
    for (name, color) in [("mixed", Color(.sRGB, red: 0.25, green: 0.5, blue: 0.75, opacity: 0.5)), ("p3", Color(.displayP3, red: 1, green: 0, blue: 0))] {
        do {
            let data = try await color.exported(as: Color.exportedContentTypes()[0])
            let back = try await Color(importing: data, contentType: Color.importedContentTypes()[0]).resolve(in: EnvironmentValues())
            print("  \(name)", [back.red, back.green, back.blue, back.opacity].map { String(format: "%.3f", $0) })
        } catch { print("  \(name) threw", type(of: error)) }
    }
    let picture = NSImage(size: NSSize(width: 4, height: 3), flipped: false) { NSColor.red.setFill(); $0.fill(); return true }
    do {
        let data = try await Image(nsImage: picture).exported(as: .png)
        print("  png", NSBitmapImageRep(data: data).map { "\($0.pixelsWide)x\($0.pixelsHigh)" } ?? "none")
        _ = try await Image(importing: data, contentType: .png)
        print("  read back")
    } catch { print("  image threw", type(of: error)) }
    do {
        var text = AttributedString("plain "), bold = AttributedString("bold")
        bold.font = .body.bold()
        bold.foregroundColor = .red
        text += bold
        let transferable = AttributedTextFormatting.Transferable(text: text, in: EnvironmentValues())
        let type = AttributedTextFormatting.Transferable.exportedContentTypes()[0]
        let data = try await transferable.exported(as: type)
        let back = try await AttributedTextFormatting.Transferable(importing: data, contentType: type)
        let result = try AttributedString(transferable: back, in: EnvironmentValues())
        print("  text", result.runs.map { "\(String(result[$0.range].characters)) \($0.swiftUI.font != nil) \($0.swiftUI.foregroundColor.map { $0.resolve(in: EnvironmentValues()).red > 0.9 } as Any)" })
    } catch { print("  text threw", type(of: error)) }
}

fetches()
await transfers()
