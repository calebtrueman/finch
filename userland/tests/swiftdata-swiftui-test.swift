// SPDX-License-Identifier: MIT OR Apache-2.0
// SwiftData in SwiftUI: what queries give their views as models come, change and go, in their own
// context, in another and in another container of the same file; contexts and containers in the
// environment; identifiers in defaults. Also the managed object models of schemas.
import AppKit
import CoreData
import SwiftData
import SwiftUI

setvbuf(stdout, nil, _IOLBF, 0)
var image = Dl_info()
dladdr(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "$s18_SwiftData_SwiftUI5QueryVMa"), &image)
print(image.dli_fname.map { String(cString: $0) } ?? "?")

@Model final class Item {
    var name: String
    var rank: Int
    @Relationship(inverse: \Tag.items) var tags: [Tag] = []

    init(_ name: String, _ rank: Int) { (self.name, self.rank) = (name, rank) }
}

@Model final class Tag {
    @Attribute(.unique) var x = 0
    var items: [Item] = []

    init() {}
}

@Model final class Alone {
    var y: String?

    init() {}
}

// MARK: Models

func show(_ name: String, _ model: NSManagedObjectModel?) {
    print("model \(name): \(model?.versionIdentifiers.map { "\($0)" }.sorted() ?? [])")
    for entity in (model?.entities ?? []).sorted(by: { $0.name! < $1.name! }) {
        print("  \(entity.name!), a \(entity.managedObjectClassName ?? "-"), unique by \(entity.uniquenessConstraints.map { $0.map { "\($0)" } })")
        for (key, property) in entity.propertiesByName.sorted(by: { $0.key < $1.key }) {
            let kind = (property as? NSAttributeDescription).map { "\($0.attributeType.rawValue)" }
                ?? (property as? NSRelationshipDescription).map { "to \($0.destinationEntity?.name ?? "-"), \($0.inverseRelationship?.name ?? "-")" } ?? "-"
            print("    \(key): \(kind)")
        }
    }
}

func named(_ name: String, _ versions: Set<AnyHashable> = []) -> NSManagedObjectModel {
    let entity = NSEntityDescription(), extra = NSAttributeDescription(), model = NSManagedObjectModel()
    (extra.name, extra.attributeType) = ("extra", .stringAttributeType)
    (entity.name, entity.properties) = (name, [extra])
    (model.entities, model.versionIdentifiers) = ([entity], versions)
    return model
}

show("of a type", .makeManagedObjectModel(for: [Item.self]))
show("of types", .makeManagedObjectModel(for: Alone.self, Tag.self))
show("of nothing", .makeManagedObjectModel(for: [any PersistentModel.Type]()))
show("of a schema", .makeManagedObjectModel(for: Schema([Item.self], version: .init(2, 1, 0))))
let old = named("Old", ["v"])
show("merged", .makeManagedObjectModel(for: [Alone.self], mergedWith: old))
show("merged with its own", .makeManagedObjectModel(for: [Alone.self], mergedWith: .makeManagedObjectModel(for: [Alone.self])))
show("of the instance", old.makeManagedObjectModel(for: Schema([Alone.self])))
show("of the instance, merged", old.makeManagedObjectModel(for: Schema([Alone.self]), mergedWith: named("Third")))

// MARK: Views

/// What views were last given, by their names.
@MainActor var last: [String: String] = [:]
@MainActor var windows: [NSWindow] = []

@MainActor func see(_ name: String, _ text: String) -> Text {
    if last[name] != text { print("  \(name): \(text)") }
    last[name] = text
    return Text(verbatim: text)
}

@MainActor func wait(_ seconds: Double = 0.15) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }

@MainActor @discardableResult func host(_ view: some View) -> NSHostingView<AnyView> {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
    let hosting = NSHostingView(rootView: AnyView(view))
    window.contentView = hosting
    windows.append(window)
    hosting.layoutSubtreeIfNeeded()
    wait()
    return hosting
}

@MainActor func container(_ types: any PersistentModel.Type...) -> ModelContainer {
    try! ModelContainer(for: Schema(types), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
}

func text(_ items: [Item]) -> String { items.map { "\($0.name)\($0.rank)" }.joined(separator: " ") }

struct Ranked: View {
    @Environment(\.modelContext) var context
    @Query var items: [Item]
    let name: String

    init(_ name: String, from least: Int, order: SortOrder = .forward) {
        self.name = name
        _items = Query(filter: #Predicate { $0.rank >= least }, sort: \.rank, order: order)
    }

    var body: some View { see(name, "\(text(items)), \(_items.fetchError.map { "\($0)" } ?? "no error"), \(_items.modelContext === context)") }
}

struct Everything: View {
    @Query var items: [Item]
    var name: String
    init(_ name: String) { self.name = name }
    var body: some View { see(name, "\(items.count), \(_items.fetchError.map { "\($0)" } ?? "no error")") }
}

struct Limited: View {
    @Query(Limited.descriptor, animation: .default) var items: [Item]
    static var descriptor: FetchDescriptor<Item> {
        var descriptor = FetchDescriptor<Item>(sortBy: [SortDescriptor(\.rank)])
        (descriptor.fetchLimit, descriptor.fetchOffset) = (2, 1)
        return descriptor
    }
    var body: some View { see("limited", text(items)) }
}

struct Named: View {
    @Query(sort: \Item.name, order: .reverse, transaction: Transaction()) var items: [Item]
    var body: some View { see("named", text(items)) }
}

struct About: View {
    @Environment(\.modelContext) var context
    @Environment(\.undoManager) var undoManager
    var name: String
    var body: some View {
        see(name, """
            \(context.container.schema.entities.map(\.name).sorted()), in memory \(context.container.configurations.map(\.isStoredInMemoryOnly)), \
            main \(context === context.container.mainContext), autosave \(context.autosaveEnabled), \
            undo \(context.undoManager != nil), the window's \(context.undoManager === undoManager)
            """)
    }
}

MainActor.assumeIsolated {
    let k = container(Item.self), main = k.mainContext
    print(main.debugDescription)
    main.insert(Item("a", 1))
    main.insert(Item("z", 0))

    print("a query")
    let hosting = host(Ranked("ranked", from: 1).modelContainer(k))
    let b = Item("b", 2)
    @MainActor func step(_ name: String, _ change: @MainActor () throws -> Void) {
        print(name)
        do { try change() } catch { print("  error \(error)") }
        wait()
    }
    step("inserted") { main.insert(b) }
    step("out of it") { b.rank = 0 }
    step("back in") { b.rank = 5 }
    step("renamed") { b.name = "bb" }
    step("deleted") { main.delete(b) }
    step("saved") { try main.save() }
    step("inserted, then rolled back") {
        main.insert(Item("c", 9))
        wait()
        main.rollback()
    }

    print("another context")
    let other = ModelContext(k), y = Item("y", 3)
    step("inserted, not saved") { other.insert(y) }
    step("saved") { try other.save() }
    step("changed") {
        y.rank = 7
        try other.save()
    }
    step("changed where it has changes here") {
        let mine = try main.fetch(FetchDescriptor<Item>(predicate: #Predicate { $0.name == "y" }))[0]
        mine.rank = 8
        wait()
        y.rank = 9
        try other.save()
    }
    step("saved over it") { try main.save() }
    step("deleted") {
        other.delete(y)
        try other.save()
    }
    step("on another thread") {
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            let context = ModelContext(k)
            context.insert(Item("t", 4))
            try! context.save()
            done.signal()
        }
        done.wait()
        wait(0.5)
    }
    step("all deleted at once") {
        try other.delete(model: Item.self)
        wait(0.5)
    }

    print("other queries")
    for (index, name) in ["a", "b", "c", "d"].enumerated() { main.insert(Item(name, index)) }
    wait()
    step("from 2") { hosting.rootView = AnyView(Ranked("ranked", from: 2).modelContainer(k)) }
    step("reversed") { hosting.rootView = AnyView(Ranked("ranked", from: 2, order: .reverse).modelContainer(k)) }
    step("limited") { host(Limited().modelContainer(k)) }
    step("named") { host(Named().modelContainer(k)) }
    step("saved") { try main.save() }
    step("inserted") { main.insert(Item("0", -1)) }
    step("of another container") {
        let new = container(Item.self)
        new.mainContext.insert(Item("new", 7))
        hosting.rootView = AnyView(Ranked("ranked", from: 2).modelContainer(new))
    }
    step("of a context") {
        let context = ModelContext(k)
        context.insert(Item("own", 40))
        hosting.rootView = AnyView(Ranked("ranked", from: 2).modelContext(context))
    }
    step("without a container") { host(Everything("alone")) }
    step("of a container without them") { host(Everything("wrong").modelContainer(container(Alone.self))) }

    print("a file")
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("finch-swiftdata-swiftui-\(getpid())")
    try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    func file() -> ModelContainer { try! ModelContainer(for: Item.self, configurations: ModelConfiguration(url: directory.appendingPathComponent("a.store"))) }
    let here = file(), there = ModelContext(file()), item = Item("file", 1)
    host(Everything("file").modelContainer(here))
    host(Ranked("ranked in it", from: 2).modelContainer(here))
    step("saved by another container") {
        there.insert(item)
        try there.save()
        wait(0.6)
    }
    step("changed by it") {
        item.rank = 2
        try there.save()
        wait(0.6)
    }
    step("deleted by it at once") {
        try there.delete(model: Item.self)
        wait(0.6)
    }
    try? FileManager.default.removeItem(at: directory)

    print("containers")
    let none = EnvironmentValues().modelContext
    print(none === EnvironmentValues().modelContext, none.container.schema.entities.count, none.container.configurations.map { [$0.name, $0.url.path] })
    host(About(name: "none"))
    host(About(name: "types").modelContainer(for: [Item.self, Alone.self], inMemory: true) { print("  setup", (try? $0.get())?.schema.entities.count ?? -1) })
    host(About(name: "no types").modelContainer(for: [], inMemory: true))
    host(About(name: "no autosave").modelContainer(for: Alone.self, inMemory: true, isAutosaveEnabled: false))
    host(About(name: "undo").modelContainer(for: Alone.self, inMemory: true, isUndoEnabled: true))
}

// MARK: Identifiers

let suite = "org.finch.test.swiftdata-swiftui"
let defaults = UserDefaults(suiteName: suite)!
defaults.removePersistentDomain(forName: suite)
let first = try PersistentIdentifier.identifier(for: "store", entityName: "T", primaryKey: "7")
let second = try PersistentIdentifier.identifier(for: "store", entityName: "T", primaryKey: "8")

struct Stored: View {
    @AppStorage("a", store: defaults) var a: PersistentIdentifier?
    @AppStorage("b", store: defaults) var b: PersistentIdentifier = first
    @SceneStorage("c") var c: PersistentIdentifier?
    @SceneStorage("d") var d: PersistentIdentifier = first
    var body: some View { see("stored", "\([a, b, c, d].map { $0 == first ? "first" : $0 == second ? "second" : "none" })") }
}

MainActor.assumeIsolated {
    print("identifiers")
    host(Stored())
    (Stored().a, Stored().b) = (second, second)
    wait()
    for key in ["a", "b"] {
        let data = defaults.data(forKey: key)!
        let kept = try! JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: data), options: .sortedKeys)
        print("  \(key) is kept as", String(decoding: kept, as: UTF8.self))
    }
}
defaults.removePersistentDomain(forName: suite)
