// SPDX-License-Identifier: MIT OR Apache-2.0
// SwiftData's stores: predicates of every kind on Finch's and on Apple's, sorting, and a store of an
// app's own, which is asked for snapshots, refuses what it can't do and has it done in memory.

import Foundation
import SwiftData

setvbuf(stdout, nil, _IOLBF, 0)
var image = Dl_info()
dladdr(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "$s9SwiftData14ModelContainerCMa"), &image)
print(image.dli_fname.map { String(cString: $0) } ?? "?")

struct Spot: Codable, Hashable { var city: String; var lat: Double }

@Model final class Author {
    var name: String
    @Relationship(deleteRule: .cascade, inverse: \Book.author) var books: [Book] = []
    init(_ name: String) { self.name = name }
}

@Model final class Book {
    @Attribute(.unique) var title: String
    var pages: Int?
    var price = 1.5
    var out = Date(timeIntervalSinceReferenceDate: 0)
    var isRead = false
    var spot: Spot?
    var words: String
    var kinds: [Spot] = []
    var author: Author?
    init(_ title: String, _ pages: Int?) { self.title = title; self.pages = pages; words = "w " + title }
}

let schema = Schema([Author.self, Book.self])

print("== predicates")
do {
    let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]), context = ModelContext(container)
    context.autosaveEnabled = false
    let a = Author("A"), b = Book("B", 3), z = Author("Zoë")
    context.insert(a); context.insert(z); context.insert(b)
    b.author = a
    for i in 0..<4 {
        let book = Book("k\(i)", i == 2 ? nil : i)
        book.author = i < 2 ? a : i == 3 ? z : nil
        (book.price, book.isRead, book.out) = (Double(i) + 0.25, i % 2 == 0, Date(timeIntervalSinceReferenceDate: Double(i) * 100))
        context.insert(book)
    }
    try context.save()
    func p(_ name: String, _ predicate: Predicate<Book>) {
        do { print(name + ":", try ModelContext(container).fetch(FetchDescriptor(predicate: predicate, sortBy: [SortDescriptor(\.title)])).map(\.title).joined(separator: " ")) } catch { print(name, "threw", error) }
    }
    func q(_ name: String, _ predicate: Predicate<Author>) {
        do { print(name + ":", try ModelContext(container).fetch(FetchDescriptor(predicate: predicate, sortBy: [SortDescriptor(\.name)])).map(\.name).joined(separator: " ")) } catch { print(name, "threw", error) }
    }
    let names = ["B", "k1"], three = 3, same = ComparisonResult.orderedSame, aid = a.persistentModelID, date = Date(timeIntervalSinceReferenceDate: 150), nothing: Int? = nil
    p("equal", #Predicate { $0.title == "B" }); p("not equal", #Predicate { $0.title != "B" }); p("less", #Predicate { $0.price < 1.5 }); p("at most", #Predicate { $0.price <= 1.5 })
    p("more", #Predicate { $0.price > 1.5 }); p("dates", #Predicate { $0.out > date }); p("a flag", #Predicate { $0.isRead }); p("not a flag", #Predicate { !$0.isRead }); p("flag equal", #Predicate { $0.isRead == true })
    p("optional", #Predicate { $0.pages == three }); p("nil", #Predicate { $0.pages == nil }); p("a nil value", #Predicate { $0.pages == nothing }); p("not nil", #Predicate { $0.author != nil })
    p("or else", #Predicate { ($0.pages ?? 100) > 1 }); p("if let", #Predicate { if let pages = $0.pages { pages > 1 } else { false } }); p("and or", #Predicate { $0.isRead && $0.price > 1 || $0.title == "k1" })
    p("one of", #Predicate { names.contains($0.title) }); p("not one of", #Predicate { !names.contains($0.title) })
    p("starts", #Predicate { $0.title.starts(with: "k") }); p("contains", #Predicate { $0.title.contains("1") }); p("as people search", #Predicate { $0.title.localizedStandardContains("K") }); p("empty", #Predicate { $0.title.isEmpty })
    p("in order", #Predicate { $0.title.localizedCompare("k1") == same }); p("whatever the case", #Predicate { $0.title.caseInsensitiveCompare("K1") == same })
    p("arithmetic", #Predicate { ($0.pages ?? 0) * 2 + 1 == 7 }); p("remainder", #Predicate { ($0.pages ?? 0) % 2 == 1 }); p("negative", #Predicate { -($0.pages ?? 0) == -1 }); p("quotient", #Predicate { $0.price / 2 > 1 }); p("whole quotient", #Predicate { ($0.pages ?? 0) / 2 == 1 })
    p("which of two", #Predicate { ($0.title == "B" ? 1 : 2) == 1 }); p("a range", #Predicate { ($0.pages ?? 0) >= 1 && ($0.pages ?? 0) < 3 }); p("true", #Predicate { _ in true }); p("false", #Predicate { _ in false })
    p("through one", #Predicate { $0.author?.name == "A" }); p("the one", #Predicate { $0.author?.persistentModelID == aid }); p("all of its", #Predicate { $0.author?.books.allSatisfy { $0.title != "k3" } ?? false })
    q("some of many", #Predicate { $0.books.contains { $0.title == "B" } }); q("none of many", #Predicate { !$0.books.contains { $0.title == "B" } }); q("all of many", #Predicate { $0.books.allSatisfy { $0.price > 2 } })
    q("how many", #Predicate { $0.books.count > 1 }); q("none", #Predicate { $0.books.isEmpty }); q("filtered", #Predicate { $0.books.filter { $0.price < 2 }.count == 3 }); q("accents", #Predicate { $0.name.localizedStandardContains("zoe") })

    print("== in order")
    print(try context.fetch(FetchDescriptor<Book>(sortBy: [SortDescriptor(\.pages), SortDescriptor(\.title, order: .reverse)])).map(\.title))
    print(try context.fetch(FetchDescriptor<Book>(sortBy: [SortDescriptor(\.price, order: .reverse)])).map(\.title))
    print(try context.fetch(FetchDescriptor<Book>(sortBy: [SortDescriptor(\.author?.name), SortDescriptor(\.title)])).map(\.title))
    var some = FetchDescriptor<Book>(sortBy: [SortDescriptor(\.title)])
    some.propertiesToFetch = [\.title]
    some.relationshipKeyPathsForPrefetching = [\.author]
    print("partial", try ModelContext(container).fetch(some).map { "\($0.title) \($0.pages ?? -1)" })
}

print("== an app's own store")

/// Every snapshot, in memory; predicates and orders are left to the context.
final class Memory: DataStore {
    final class Settings: DataStoreConfiguration {
        typealias Store = Memory
        var name = "memory"
        var schema: Schema?
        static func == (a: Settings, b: Settings) -> Bool { a === b }
        func hash(into hasher: inout Hasher) { hasher.combine(name) }
    }
    typealias Configuration = Settings
    typealias Snapshot = DefaultSnapshot

    let configuration: Settings, schema: Schema, identifier = "memory-id"
    nonisolated(unsafe) static var all: [PersistentIdentifier: DefaultSnapshot] = [:]
    var next = 0

    init(_ configuration: Settings, migrationPlan: (any SchemaMigrationPlan.Type)?) throws {
        (self.configuration, schema) = (configuration, configuration.schema!)
        print("made", schema.entities.map(\.name))
    }

    func fetch<T>(_ request: DataStoreFetchRequest<T>) throws -> DataStoreFetchResult<T, DefaultSnapshot> where T: PersistentModel {
        if request.descriptor.predicate != nil { throw DataStoreError.preferInMemoryFilter }
        if !request.descriptor.sortBy.isEmpty { throw DataStoreError.preferInMemorySort }
        return DataStoreFetchResult(descriptor: request.descriptor, fetchedSnapshots: Self.all.values.filter { $0.persistentIdentifier.entityName == Schema.entityName(for: T.self) }, relatedSnapshots: Self.all)
    }

    func save(_ request: DataStoreSaveChangesRequest<DefaultSnapshot>) throws -> DataStoreSaveChangesResult<DefaultSnapshot> {
        func names(_ snapshots: [DefaultSnapshot]) -> [String] { snapshots.map(\.persistentIdentifier.entityName).sorted() }
        print("save", names(request.inserted), names(request.updated), names(request.deleted), request.editingState.author as Any)
        var remapped: [PersistentIdentifier: PersistentIdentifier] = [:]
        for snapshot in request.inserted.sorted(by: { $0.persistentIdentifier.entityName < $1.persistentIdentifier.entityName }) {
            next += 1
            remapped[snapshot.persistentIdentifier] = try PersistentIdentifier.identifier(for: identifier, entityName: snapshot.persistentIdentifier.entityName, primaryKey: next)
        }
        for snapshot in request.inserted {
            let copy = snapshot.copy(persistentIdentifier: remapped[snapshot.persistentIdentifier]!, remappedIdentifiers: remapped)
            Self.all[copy.persistentIdentifier] = copy
        }
        for snapshot in request.updated { Self.all[snapshot.persistentIdentifier] = snapshot }
        for snapshot in request.deleted { Self.all[snapshot.persistentIdentifier] = nil }
        return DataStoreSaveChangesResult(for: identifier, remappedIdentifiers: remapped)
    }
}

do {
    let settings = Memory.Settings()
    settings.schema = schema
    let container = try ModelContainer(for: schema, configurations: [settings]), context = ModelContext(container)
    context.autosaveEnabled = false
    context.author = "me"
    let a = Author("A"), b = Book("B", 3)
    b.spot = Spot(city: "c", lat: 1)
    b.kinds = [Spot(city: "k", lat: 2)]
    context.insert(a); context.insert(b)
    b.author = a
    try context.save()
    print(a.persistentModelID.storeIdentifier as Any, a.books.count, b.author === a)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
    func show() throws { for snapshot in Memory.all.values.sorted(by: { $0.persistentIdentifier.entityName < $1.persistentIdentifier.entityName }) { print(String(decoding: try encoder.encode(snapshot), as: UTF8.self)) } }
    try show()
    b.pages = nil
    try context.save()
    try show()
    let other = ModelContext(container), books = try other.fetch(FetchDescriptor<Book>())
    print(books.map(\.title), books[0].author?.name as Any, books[0].spot as Any, books[0].words, books[0].kinds, books[0].author?.books.count as Any)
    print("in memory", try other.fetch(FetchDescriptor<Book>(predicate: #Predicate { $0.title == "B" })).count, try other.fetchCount(FetchDescriptor<Book>()), try other.fetch(FetchDescriptor<Book>(sortBy: [SortDescriptor(\.title)])).count)
    other.delete(books[0])
    try other.save()
    print("left", Memory.all.count)
}
