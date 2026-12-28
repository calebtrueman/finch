// SPDX-License-Identifier: MIT OR Apache-2.0
// SwiftData's contexts: what is inserted, changed, related and deleted, before and after it is
// saved, in this context and as others see it; undo, transactions, notices, history, batches,
// subclasses, unique values, observation and autosave.

import Foundation
import Observation
import SwiftData

setvbuf(stdout, nil, _IOLBF, 0)
var image = Dl_info()
dladdr(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "$s9SwiftData14ModelContainerCMa"), &image)
print(image.dli_fname.map { String(cString: $0) } ?? "?")

@Model final class Tag {
    @Attribute(.unique) var name: String
    var value = 1
    var trips: [Trip] = []
    init(_ name: String) { self.name = name }
}

@Model final class Trip {
    var title: String
    var count: Int
    @Attribute(.preserveValueOnDeletion) var kept: Int = 6
    @Relationship(deleteRule: .cascade, inverse: \Stop.trip) var stops: [Stop] = []
    @Relationship(inverse: \Tag.trips) var tags: [Tag] = []
    init(_ title: String, _ count: Int) { self.title = title; self.count = count }
}

@Model final class Stop {
    var name: String
    var trip: Trip?
    init(_ name: String) { self.name = name }
}

@Model class Animal {
    var name = "n"
    @Relationship(inverse: \Farm.animals) var farm: Farm?
    init(name: String) { self.name = name }
}

@available(macOS 26, *) @Model final class Dog: Animal {
    var tricks = 1
    init(tricks: Int) { self.tricks = tricks; super.init(name: "dog") }
}

@Model final class Farm {
    var animals: [Animal] = []
    init() {}
}

@Model class Thing {
    var name = "t"
    init(name: String) { self.name = name }
}

@available(macOS 26, *) @Model final class Big: Thing {
    var size = 1
    init(size: Int) { self.size = size; super.init(name: "big") }
}

@Model final class Unlinked {
    var name: String
    @Relationship(deleteRule: .deny, inverse: \Owned.owner) var all: [Owned] = []
    init(_ name: String) { self.name = name }
}

@Model final class Owned {
    var name: String
    var owner: Unlinked?
    init(_ name: String) { self.name = name }
}

let folder = FileManager.default.temporaryDirectory.appendingPathComponent("swiftdata-context-\(getpid())")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let container = try ModelContainer(for: Trip.self, Stop.self, Tag.self, Animal.self, Dog.self, Farm.self, Thing.self, Big.self, Unlinked.self, Owned.self, configurations: ModelConfiguration(url: folder.appendingPathComponent("a.store")))
func context() -> ModelContext { let new = ModelContext(container); new.autosaveEnabled = false; return new }
print(container.schema.entities.map(\.name), container.configurations.count, container.configurations.first!.name)
for name in [ModelContext.willSave, ModelContext.didSave] {
    NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { note in
        print("note", note.name.rawValue, note.object is ModelContext, (note.userInfo ?? [:]).map { "\($0.key) \(type(of: $0.key)) \(($0.value as? [Any])?.count ?? -1) \(type(of: $0.value))" }.sorted())
    }
}

print("== without a context")
let x = ModelContext(container)
print("autosave", x.autosaveEnabled, x.undoManager == nil, x.author as Any)
x.autosaveEnabled = false
x.author = "me"
let a = Trip("a", 1), b = Trip("b", 2), t = Tag("t")
print("new", a.modelContext == nil, a.hasChanges, a.isDeleted, a.persistentModelID.storeIdentifier as Any, a.persistentModelID.entityName)
let loose = Stop("loose")
a.stops = [loose]
print("alone", loose.trip === a, a.stops.count)
let other = Stop("other")
other.trip = a
print("the other way", a.stops.count, a.modelContext == nil)
let hash = a.hashValue, id = a.persistentModelID

print("== inserted")
x.insert(a); x.insert(b)
print("in", a.hashValue == hash, a.persistentModelID == id, loose.modelContext === x, a.hasChanges, x.insertedModelsArray.count)
a.tags = [t]; b.tags = [t]; a.stops = [Stop("1"), Stop("2")]; b.stops = [Stop("3")]
print("inverse", t.trips.count, loose.trip == nil)
print("pending", try x.fetch(FetchDescriptor<Trip>(sortBy: [SortDescriptor(\.title)])).map(\.title), try x.fetchCount(FetchDescriptor<Trip>()), try x.fetchIdentifiers(FetchDescriptor<Trip>()).count)
var stored = FetchDescriptor<Trip>()
stored.includePendingChanges = false
print("stored", try x.fetch(stored).count)
try x.save()
print("saved", x.hasChanges, a.hasChanges, a.persistentModelID.storeIdentifier != nil, a.persistentModelID == id, Set([a]).contains(a))
try x.save()

print("== another context")
let y = context()
let trips = try y.fetch(FetchDescriptor<Trip>(predicate: #Predicate { $0.stops.contains { $0.name == "3" } }))
print("by what is related", trips.map(\.title), trips[0].tags.map(\.name), trips[0].tags[0].trips.count, trips[0] == b, trips[0].hashValue == b.hashValue, trips[0].id == b.id)
print("through one", try y.fetch(FetchDescriptor<Stop>(predicate: #Predicate { $0.trip?.title == "a" }, sortBy: [SortDescriptor(\.name)])).map(\.name))
print("sorted through one", try y.fetch(FetchDescriptor<Stop>(predicate: #Predicate { $0.trip != nil }, sortBy: [SortDescriptor(\.trip?.title, order: .reverse), SortDescriptor(\.name)])).map(\.name))
trips[0].count = 7
print("changed", y.hasChanges, y.changedModelsArray.count, trips[0].hasChanges)
try y.save()
print("fetched anew", try context().fetch(FetchDescriptor<Trip>(sortBy: [SortDescriptor(\.title)])).map(\.count))

print("== identifiers")
let i = b.persistentModelID
print(x.model(for: i) === b, (x.registeredModel(for: i) as Trip?) === b, (y.registeredModel(for: i) as Trip?)?.title as Any, (context().registeredModel(for: i) as Trip?) == nil, (context().model(for: i) as? Trip)?.title as Any)
print(try JSONDecoder().decode(PersistentIdentifier.self, from: JSONEncoder().encode(i)) == i, i < i, i.hashValue == i.hashValue)

print("== deleted")
x.delete(a)
print("deleting", a.isDeleted, x.deletedModelsArray.count, try x.fetchCount(FetchDescriptor<Trip>()), try x.fetch(FetchDescriptor<Trip>()).count)
try x.save()
print("deleted", a.isDeleted, a.modelContext == nil, a.title, a.persistentModelID.storeIdentifier != nil, t.trips.map(\.title), try x.fetchCount(FetchDescriptor<Stop>()))
let denied = Unlinked("p"), one = Owned("k")
denied.all = [one]
x.insert(denied); try x.save()
x.delete(denied)
print("denied", x.deletedModelsArray.count)
try x.save()
print("all the same", one.owner == nil, try context().fetchCount(FetchDescriptor<Unlinked>()))

print("== transactions")
try x.transaction { b.title = "bb"; x.insert(Trip("c", 3)) }
print("done", x.hasChanges, try y.fetchCount(FetchDescriptor<Trip>()))
struct Bad: Error {}
do { try x.transaction { b.title = "no"; throw Bad() } } catch { print("threw", error, b.title, x.hasChanges) }
b.title = "bb"
try x.save()

print("== parts of a fetch")
var part = FetchDescriptor<Trip>(sortBy: [SortDescriptor(\.count, order: .reverse)])
part.fetchOffset = 1; part.fetchLimit = 1
print(try x.fetch(part).map(\.title), try x.fetchCount(part))
var batched = FetchDescriptor<Trip>(sortBy: [SortDescriptor(\.count)])
batched.includePendingChanges = false
let results = try x.fetch(batched, batchSize: 1)
print(results.count, results.map(\.title))
var seen: [String] = []
try x.enumerate(FetchDescriptor<Trip>(sortBy: [SortDescriptor(\.count)])) { seen.append($0.title) }
print("each", seen)
do {
    let z = context()
    z.insert(Trip("d", 4))
    do { _ = try z.fetch(FetchDescriptor<Trip>(), batchSize: 2); print("fine") } catch { print("batches with changes", error) }
    let ids = try z.fetchIdentifiers(FetchDescriptor<Trip>())
    print("ids", ids.count, ids.filter { $0.storeIdentifier == nil }.count)
    do { print(try z.fetchIdentifiers(FetchDescriptor<Trip>(sortBy: [SortDescriptor(\.title)])).count) } catch { print("ids in order", error) }
    print("in order", try z.fetch(FetchDescriptor<Trip>(predicate: #Predicate { $0.title != "bb" }, sortBy: [SortDescriptor(\.title, order: .reverse)])).map(\.title))
    z.rollback()
    print("rolled back", z.hasChanges, try z.fetchCount(FetchDescriptor<Trip>()))
}

print("== history")
let history = try x.fetchHistory(HistoryDescriptor<DefaultHistoryTransaction>())
print(history.count, history.map { $0.author ?? "-" }, history.allSatisfy { $0.storeIdentifier == i.storeIdentifier })
for transaction in history {
    for change in transaction.changes {
        if case .delete(let deleted as DefaultHistoryDelete<Trip>) = change { print("tombstone", deleted.tombstone[\.kept] as Any, Array(deleted.tombstone).count) }
        if case .update(let updated as DefaultHistoryUpdate<Trip>) = change, transaction.author == "me" { print("updated", updated.updatedAttributes.map { "\($0)" }.sorted()) }
    }
}
let token = history[1].token
print("after", try x.fetchHistory(HistoryDescriptor<DefaultHistoryTransaction>(predicate: #Predicate { $0.token > token })).count, "author", try x.fetchHistory(HistoryDescriptor<DefaultHistoryTransaction>(predicate: #Predicate { $0.author == "me" })).count,
      token.tokenValue!.count, String(decoding: try JSONEncoder().encode(token), as: UTF8.self).replacingOccurrences(of: i.storeIdentifier!, with: "S"))
try x.deleteHistory(HistoryDescriptor<DefaultHistoryTransaction>(predicate: #Predicate { $0.token < token }))
print("left", try x.fetchHistory(HistoryDescriptor<DefaultHistoryTransaction>()).count)

print("== subclasses")
let farm = Farm(), dog = Dog(tricks: 4), cat = Animal(name: "cat")
x.insert(farm)
farm.animals = [dog, cat]
try x.save()
print(farm.animals.map(\.name).sorted(), try y.fetch(FetchDescriptor<Animal>(sortBy: [SortDescriptor(\.name)])).map { "\(type(of: $0)) \($0.name) \(($0 as? Dog)?.tricks ?? 0)" }, dog.farm === farm, dog.persistentModelID.entityName)
print(try y.fetch(FetchDescriptor<Dog>(predicate: #Predicate { $0.name == "dog" && $0.tricks == 4 })).count, try y.fetchCount(FetchDescriptor<Animal>(predicate: #Predicate { $0 is Dog })), try y.fetch(FetchDescriptor<Farm>())[0].animals.count)
do { print(try y.fetchCount(FetchDescriptor<Animal>(predicate: #Predicate { if let dog = $0 as? Dog { dog.tricks > 3 } else { false } }))) } catch { print("as", error) }

print("== batches")
for name in ["a", "b"] { x.insert(Thing(name: name)) }
let big = Big(size: 2)
x.insert(big)
try x.save()
try x.delete(model: Thing.self, where: #Predicate { $0.name == "a" })
print("some", x.hasChanges, x.deletedModelsArray.count, try x.fetchCount(FetchDescriptor<Thing>()), try context().fetchCount(FetchDescriptor<Thing>()))
try x.delete(model: Thing.self, includeSubclasses: false)
print("not subclasses", try context().fetch(FetchDescriptor<Thing>()).map(\.name), big.isDeleted, big.modelContext == nil)
try x.delete(model: Thing.self)
print("all", try context().fetchCount(FetchDescriptor<Thing>()), big.isDeleted)

print("== unique values")
let again = Tag("t")
again.value = 5
x.insert(again)
try x.save()
let tags = try x.fetch(FetchDescriptor<Tag>())
print(tags.map { "\($0.value) \($0 === t) \($0 === again)" }, again.modelContext == nil, again.persistentModelID.storeIdentifier != nil, t.trips.map(\.title))

print("== undo")
do {
    let z = context(), undo = UndoManager()
    undo.groupsByEvent = false
    z.undoManager = undo
    func step(_ change: () -> Void) { undo.beginUndoGrouping(); change(); z.processPendingChanges(); undo.endUndoGrouping() }
    let trip = Trip("u", 3), tag = Tag("u")
    step { z.insert(trip); trip.tags = [tag] }
    try z.save()
    step { trip.count = 9 }
    undo.undo()
    print(trip.count, z.hasChanges)
    undo.redo()
    print(trip.count)
    step { z.delete(trip) }
    print(try z.fetchCount(FetchDescriptor<Trip>()), trip.isDeleted)
    undo.undo()
    print(try z.fetchCount(FetchDescriptor<Trip>()), trip.isDeleted)
    z.undoManager = nil
    try z.save()
}

print("== observed")
nonisolated(unsafe) var fired = 0
withObservationTracking { _ = b.stops.count; _ = b.title } onChange: { fired += 1 }
let more = Stop("more")
x.insert(more)
more.trip = b
print("the inverse", fired, b.stops.count, b.hasChanges)
withObservationTracking { _ = b.title } onChange: { fired += 10 }
b.title = "z"
print("a value", fired)
try x.save()

print("== alive")
weak var weakly: ModelContext?
let kept = try { () -> Trip in let z = context(); weakly = z; return try z.fetch(FetchDescriptor<Trip>(sortBy: [SortDescriptor(\.count)]))[0] }()
print(weakly == nil, kept.modelContext == nil, kept.title, kept.stops.count)

print("== what a store can't be asked")
do { _ = try x.fetch(FetchDescriptor<Trip>(predicate: #Predicate { $0.count / 2 == 1 })) } catch { print(error) }
try? FileManager.default.removeItem(at: folder)
