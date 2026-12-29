// SPDX-License-Identifier: MIT OR Apache-2.0
// Core Data's files: who is told when something wrote to a store, in this process and in another,
// and what replacing, destroying and moving a store leaves for those that have it open and for
// those that open it afterwards, external data included.
import CoreData
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let isChild = CommandLine.arguments.count > 2
let files = FileManager.default
let directory = isChild ? URL(fileURLWithPath: CommandLine.arguments[1]) : files.temporaryDirectory.appendingPathComponent("finch-coredata-files-\(getpid())")

let model: NSManagedObjectModel = {
    let number = NSAttributeDescription(), blob = NSAttributeDescription(), entity = NSEntityDescription(), model = NSManagedObjectModel()
    (number.name, number.attributeType) = ("number", .integer64AttributeType)
    (blob.name, blob.attributeType, blob.isOptional, blob.allowsExternalBinaryDataStorage) = ("blob", .binaryDataAttributeType, true, true)
    (entity.name, entity.properties) = ("Item", [number, blob])
    model.entities = [entity]
    return model
}()

func url(_ name: String) -> URL { directory.appendingPathComponent(name) }

func open(_ name: String, _ options: [String: Bool] = [:]) -> NSPersistentStoreCoordinator {
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    _ = try! coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: url(name), options: options)
    return coordinator
}

func context(_ coordinator: NSPersistentStoreCoordinator) -> NSManagedObjectContext {
    let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    context.persistentStoreCoordinator = coordinator
    return context
}

func add(_ number: Int, to context: NSManagedObjectContext, isBig: Bool = false) {
    let item = NSManagedObject(entity: model.entitiesByName["Item"]!, insertInto: context)
    item.setValue(number, forKey: "number")
    if isBig { item.setValue(Data(count: 300_000), forKey: "blob") }
    try! context.save()
}

if isChild {
    add(1, to: context(open(CommandLine.arguments[2], [NSPersistentHistoryTrackingKey: true, NSPersistentStoreRemoteChangeNotificationPostOptionKey: true])))
    Thread.sleep(forTimeInterval: 0.3)
    exit(0)
}

var info = Dl_info()
dladdr(unsafeBitCast(NSManagedObjectContext.self as AnyClass, to: UnsafeRawPointer.self), &info)
print("image: \(String(cString: info.dli_fname))")
try files.createDirectory(at: directory, withIntermediateDirectories: true)

// MARK: Who is told

nonisolated(unsafe) var told: Set<String> = []
nonisolated(unsafe) var watched: [NSPersistentStoreCoordinator] = []
let lock = NSLock()

func watch(_ coordinator: NSPersistentStoreCoordinator, _ name: String) {
    watched.append(coordinator)
    NotificationCenter.default.addObserver(forName: .NSPersistentStoreRemoteChange, object: coordinator, queue: nil) { note in
        let hasToken = note.userInfo?[NSPersistentHistoryTokenKey] != nil
        lock.withLock { _ = told.insert("\(name), \(hasToken ? "a token" : "no token"), \(Thread.isMainThread ? "main" : "another") thread") }
    }
}

func step(_ name: String, _ change: () throws -> Void) rethrows {
    try change()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.7))
    lock.withLock {
        print("  \(name):", told.sorted())
        told = []
    }
}

for keepsHistory in [true, false] {
    print(keepsHistory ? "with history" : "without history")
    let file = "told-\(keepsHistory).sqlite"
    let options = [NSPersistentHistoryTrackingKey: keepsHistory, NSPersistentStoreRemoteChangeNotificationPostOptionKey: true]
    let a = open(file, options), b = open(file, options), quiet = open(file, [NSPersistentHistoryTrackingKey: keepsHistory])
    watch(a, "a")
    watch(b, "b")
    watch(quiet, "quiet")
    let request = NSFetchRequest<NSFetchRequestResult>(entityName: "Item"), none = NSFetchRequest<NSFetchRequestResult>(entityName: "Item")
    none.predicate = NSPredicate(format: "number == 99")
    let update = NSBatchUpdateRequest(entityName: "Item")
    update.propertiesToUpdate = ["number": 5]
    step("opened") {}
    step("a saves") { add(1, to: context(a)) }
    step("b saves") { add(1, to: context(b)) }
    step("quiet saves") { add(1, to: context(quiet)) }
    try step("batch insert") { _ = try context(a).execute(NSBatchInsertRequest(entityName: "Item", objects: [["number": 4]])) }
    try step("batch update") { _ = try context(a).execute(update) }
    try step("batch delete of nothing") { _ = try context(a).execute(NSBatchDeleteRequest(fetchRequest: none)) }
    try step("batch delete") { _ = try context(a).execute(NSBatchDeleteRequest(fetchRequest: request)) }
    if keepsHistory {
        try step("another process") {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            child.arguments = [directory.path, file]
            try child.run()
            child.waitUntilExit()
        }
    }
    try step("nothing to save") { try context(a).save() }
}

// MARK: What stores leave

func show(_ name: String) {
    let all = (files.enumerator(atPath: directory.path)!.allObjects as! [String]).filter { !$0.hasPrefix("told") && !$0.hasSuffix("-wal") && !$0.hasSuffix("-shm") && $0 != "none.sqlite" }
    print("  \(name):", all.map { $0.contains("_EXTERNAL_DATA/") ? "external data" : $0 }.sorted())
}

func all(_ context: NSManagedObjectContext) throws -> [String] {
    try context.fetch(NSFetchRequest<NSManagedObject>(entityName: "Item")).map { item in
        "\(item.value(forKey: "number")!)" + ((item.value(forKey: "blob") as? Data).map { "+\($0.count)" } ?? "")
    }.sorted()
}

func attempt(_ name: String, _ change: () throws -> Void) {
    do {
        try change()
        show(name)
    } catch let error as NSError {
        print("  \(name):", error.domain, error.code)
    }
}

print("replaced")
let a = open("a.sqlite"), inA = context(a)
func replace(_ name: String, _ source: String = "a.sqlite") throws {
    try a.replacePersistentStore(at: url(name), withPersistentStoreFrom: url(source), type: .sqlite)
}
add(1, to: inA)
add(2, to: inA, isBig: true)
show("a")
attempt("b by a") { try replace("b.sqlite") }
let b = open("b.sqlite"), inB = context(b)
print(try all(inB), a.persistentStores[0].identifier == b.persistentStores[0].identifier)
add(3, to: inB)
add(4, to: inA)
attempt("b while open") { try replace("b.sqlite") }
print("opened again:", try all(context(open("b.sqlite"))))
try b.remove(b.persistentStores[0])
print("after closing:", try all(context(open("b.sqlite"))))
attempt("c by none") { try replace("c.sqlite", "none.sqlite") }

print("destroyed")
attempt("b") { try a.destroyPersistentStore(at: url("b.sqlite"), type: .sqlite) }
print(try files.attributesOfItem(atPath: url("b.sqlite").path)[.size]!)
print("opened again:", try all(context(open("b.sqlite"))))
attempt("none") { try a.destroyPersistentStore(at: url("none.sqlite"), type: .sqlite) }

print("moved")
let store = a.persistentStores[0], identifier = store.identifier
let one = try inA.fetch(NSFetchRequest<NSManagedObject>(entityName: "Item")).first { $0.value(forKey: "number") as? Int == 1 }!
attempt("d by a") { try replace("d.sqlite") }
print(a.setURL(url("d.sqlite"), for: store), store.url!.lastPathComponent, a.persistentStores == [store], store.identifier == identifier)
inA.refreshAllObjects()
print(one.value(forKey: "number")!)
add(5, to: inA)
print("a's context:", try all(inA))
print("a.sqlite:", try all(context(open("a.sqlite"))))
print("d.sqlite:", try all(context(open("d.sqlite"))))
print(a.setURL(url("new.sqlite"), for: store), store.url!.lastPathComponent, try all(inA))
show("where there was nothing")
try files.removeItem(at: directory)
