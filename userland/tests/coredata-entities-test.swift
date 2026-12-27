// SPDX-License-Identifier: MIT OR Apache-2.0
// Core Data's classes with entities made in code: the entity a class is for, accessors of every type
// the subclasses declare, to-many relationships, and what a fetched results controller tells.
import CoreData
import ObjectiveC

print("image:", class_getImageName(NSManagedObjectContext.self).map { String(cString: $0) } ?? "none")

@objc(Thing) class Thing: NSManagedObject {
    @NSManaged var name: String
    @NSManaged var amount: Int
    @NSManaged var small: Int16
    @NSManaged var middle: Int32
    @NSManaged var single: Float
    @NSManaged var double: Double
    @NSManaged var on: Bool
    @NSManaged var when: Date?
    @NSManaged var boxed: NSNumber?
    @NSManaged var parts: Set<Thing>
    @NSManaged var whole: Thing?
    @objc(addPartsObject:) @NSManaged func addToParts(_ part: Thing)
    @objc(removePartsObject:) @NSManaged func removeFromParts(_ part: Thing)
    @objc(addParts:) @NSManaged func addToParts(_ parts: NSSet)
    @objc(removeParts:) @NSManaged func removeFromParts(_ parts: NSSet)
}
@objc(Part) final class Part: Thing { @NSManaged var extra: String }
@objc(Unused) final class Unused: NSManagedObject {}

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

func things() -> NSManagedObjectModel {
    let model = NSManagedObjectModel(), thing = NSEntityDescription(), part = NSEntityDescription()
    let parts = NSRelationshipDescription(), whole = NSRelationshipDescription()
    (thing.name, thing.managedObjectClassName) = ("AThing", "Thing")
    (part.name, part.managedObjectClassName) = ("APart", "Part")
    (parts.name, parts.destinationEntity, parts.inverseRelationship, parts.maxCount, parts.isOptional) = ("parts", thing, whole, 0, true)
    (whole.name, whole.destinationEntity, whole.inverseRelationship, whole.maxCount, whole.isOptional) = ("whole", thing, parts, 1, true)
    thing.properties = [attribute("name", .stringAttributeType), attribute("amount", .integer64AttributeType), attribute("small", .integer16AttributeType),
                        attribute("middle", .integer32AttributeType), attribute("single", .floatAttributeType), attribute("double", .doubleAttributeType),
                        attribute("on", .booleanAttributeType), attribute("when", .dateAttributeType), attribute("boxed", .integer32AttributeType), parts, whole]
    part.properties = [attribute("extra", .stringAttributeType)]
    thing.subentities = [part]
    model.entities = [thing, part]
    return model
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

func classes() throws {
    func name(_ type: NSManagedObject.Type) -> String {
        // (nil where nothing names the class, which Swift doesn't expect)
        (type.perform(NSSelectorFromString("entity"))?.takeUnretainedValue() as? NSEntityDescription)?.name ?? "nil"
    }
    print("no model", name(Thing.self), name(NSManagedObject.self))
    let first = things()
    print("model", name(Thing.self))
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: first)
    print("coordinator", name(Thing.self), name(Part.self), name(Unused.self), Thing.fetchRequest().entityName ?? "-")
    try coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
    let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    context.persistentStoreCoordinator = coordinator
    let thing = Thing(context: context), part = Part(context: context)
    (thing.name, thing.amount, thing.small, thing.middle, thing.single, thing.double) = ("a", 3, -4, -70000, 0.5, 1.25)
    (thing.on, thing.when, thing.boxed) = (true, Date(timeIntervalSince1970: 0), 4)
    (part.name, part.extra, part.amount) = ("p", "e", -1)
    print("values", thing.name, thing.amount, thing.small, thing.middle, thing.single, thing.double, thing.on, thing.when!, thing.boxed!, part.name, part.extra, part.amount)
    print("keys", thing.value(forKey: "small")!, thing.value(forKey: "on")!, thing.changedValues().keys.sorted())
    thing.addToParts(part)
    print("added", thing.parts.count, part.whole === thing)
    thing.removeFromParts(part)
    print("removed", thing.parts.count, part.whole == nil)
    part.whole = thing
    thing.addToParts([Thing(context: context), Thing(context: context)] as NSSet)
    print("more", thing.parts.count)
    thing.removeFromParts([part] as NSSet)
    print("fewer", thing.parts.count, part.whole == nil)
    try context.save()
    print("fetched", try context.fetch(Thing.fetchRequest()).count, try context.fetch(Part.fetchRequest()).map { String(describing: type(of: $0)) })
    let second = NSPersistentStoreCoordinator(managedObjectModel: things())
    print("two models", name(Thing.self), second.persistentStores.count)
    let other = Thing(context: context)
    other.name = "o"
    print("the context's", other.name, other.entity === first.entitiesByName["AThing"]!)
}

/// What a fetched results controller, which the requests are made of, tells its delegate.
final class Listener: NSObject, NSFetchedResultsControllerDelegate {
    var events: [String] = []

    func controllerWillChangeContent(_ controller: NSFetchedResultsController<any NSFetchRequestResult>) { events.append("will") }
    func controllerDidChangeContent(_ controller: NSFetchedResultsController<any NSFetchRequestResult>) { events.append("did") }
    func controller(_ controller: NSFetchedResultsController<any NSFetchRequestResult>, didChange object: Any, at old: IndexPath?,
                    for type: NSFetchedResultsChangeType, newIndexPath new: IndexPath?) {
        func path(_ path: IndexPath?) -> String { path.map { "\($0[0]).\($0[1])" } ?? "-" }
        events.append("\((object as! Item).name) \(["", "insert", "delete", "move", "update"][Int(type.rawValue)]) \(path(old)) \(path(new))")
    }
    func controller(_ controller: NSFetchedResultsController<any NSFetchRequestResult>, didChange section: any NSFetchedResultsSectionInfo,
                    atSectionIndex index: Int, for type: NSFetchedResultsChangeType) {
        events.append("section \(section.name) \(type == .insert ? "insert" : "delete") \(index)")
    }
}

@MainActor func controllers() {
    print("controller")
    let context = context([("pear", "b", 3), ("apple", "a", 1), ("fig", "b", 2), ("cherry", "a", 5)]), listener = Listener()
    let request = NSFetchRequest<Item>(entityName: "Item")
    request.sortDescriptors = [NSSortDescriptor(key: "kind", ascending: true), NSSortDescriptor(key: "name", ascending: true)]
    request.predicate = NSPredicate(format: "amount < 6")
    let controller = NSFetchedResultsController(fetchRequest: request, managedObjectContext: context, sectionNameKeyPath: "kind", cacheName: nil)
    controller.delegate = listener
    func say(_ name: String) {
        context.processPendingChanges()
        // (moves and updates are told in no particular order)
        let sections = (controller.sections ?? []).map { "\($0.name) \($0.numberOfObjects) \($0.indexTitle ?? "-")" }
        print("  \(name): \(listener.events.first ?? "-") \(listener.events.dropFirst().dropLast().sorted()) \(listener.events.last ?? "-"), \(sections)")
        listener.events = []
    }
    print("  before", controller.fetchedObjects == nil, controller.sections == nil)
    try! controller.performFetch()
    say("fetched")
    let all = controller.fetchedObjects!
    print("  paths", all.map { controller.indexPath(forObject: $0)!.description }, controller.object(at: IndexPath(indexes: [1, 0])).name)
    add(("date", "c", 4), to: context)
    say("a new section")
    add(("banana", "a", 4), to: context)
    say("inserted")
    all[0].amount = 2
    say("updated")
    all[1].name = "aaa"
    say("moved")
    all[1].kind = "b"
    say("to another section")
    all[2].amount = 9
    say("no longer matches")
    all[2].amount = 2
    say("matches again")
    context.delete(all[0])
    context.delete(controller.fetchedObjects!.first { $0.name == "banana" }!)
    say("section gone")
    try! context.save()
    say("saved")
    all[3].amount = 3
    say("the same value")
    context.rollback()
    say("nothing to roll back")
    all[3].amount = 1
    add(("kiwi", "b", 1), to: context)
    context.processPendingChanges()
    listener.events = []
    context.rollback()
    listener.events = [] // (one or two notifications)
    say("rolled back")
    context.refresh(all[3], mergeChanges: true)
    say("refreshed")
    request.sortDescriptors = [NSSortDescriptor(key: "amount", ascending: true)]
    add(("lime", "a", 3), to: context)
    add(("lemon", "b", 4), to: context)
    add(("melon", "a", 5), to: context)
    context.processPendingChanges()
    let unsorted = NSFetchRequest<Item>(entityName: "Item")
    unsorted.sortDescriptors = []
    let loose = NSFetchedResultsController(fetchRequest: unsorted, managedObjectContext: context, sectionNameKeyPath: nil, cacheName: nil)
    listener.events = []
    controller.delegate = nil
    loose.delegate = listener
    try! loose.performFetch()
    let lime = loose.fetchedObjects!.first { $0.name == "lime" }!
    lime.name = "limes"
    context.processPendingChanges()
    print("  unsorted", loose.fetchedObjects!.count, loose.sections!.map { "\($0.name) \($0.numberOfObjects) \($0.indexTitle ?? "-")" }, listener.events.map { $0.hasPrefix("limes update") })
    lime.name = "lime"
    context.processPendingChanges()
    let unordered = NSFetchedResultsController(fetchRequest: request, managedObjectContext: context, sectionNameKeyPath: "kind", cacheName: nil)
    do { try unordered.performFetch(); print("  out of order", unordered.sections!.count, unordered.fetchedObjects!.count) } catch { print("  out of order threw", (error as NSError).domain, (error as NSError).code) }
}

/// A limit and an offset are the first fetch's; what matches later joins what is there.
@MainActor func limits(_ limit: Int, _ offset: Int) {
    let context = context((1...8).map { ("item \($0 * 10)", $0 == 3 ? "off" : "on", $0 * 10) })
    let request = NSFetchRequest<Item>(entityName: "Item")
    request.sortDescriptors = [NSSortDescriptor(key: "amount", ascending: true)]
    let all = Dictionary(uniqueKeysWithValues: try! context.fetch(request).map { ($0.amount, $0) })
    request.predicate = NSPredicate(format: "kind == 'on'")
    request.fetchLimit = limit
    request.fetchOffset = offset
    let controller = NSFetchedResultsController(fetchRequest: request, managedObjectContext: context, sectionNameKeyPath: nil, cacheName: nil)
    let listener = Listener()
    controller.delegate = listener
    try! controller.performFetch()
    func say(_ what: String) {
        context.processPendingChanges()
        print("  limit \(limit) offset \(offset), \(what):", controller.fetchedObjects!.map(\.amount), listener.events)
        listener.events = []
    }
    say("fetched")
    for amount in [1, 25, 100, 45] {
        add(("item \(amount)", "on", amount), to: context)
        say("\(amount) inserted")
    }
    context.delete(all[10]!)
    say("10 deleted")
    all[20]!.kind = "off"
    say("20 doesn't match")
    all[30]!.kind = "on"
    say("30 matches")
    all[70]!.amount = 5
    say("70 became 5")
    all[30]!.amount = 200
    say("30 became 200")
    all[60]!.amount = 61
    say("60 became 61")
    try! context.save()
    say("saved")
    try! controller.performFetch()
    say("fetched again")
}

try classes()
MainActor.assumeIsolated {
    controllers()
    limits(3, 0)
    limits(3, 2)
    limits(0, 2)
}
