// SPDX-License-Identifier: MIT OR Apache-2.0
// SwiftData's schemas: what is made of models' properties, options, relationships, indexes and
// composites, as descriptions, as JSON and as the managed object model in a store, with the
// configurations, identifiers, options and errors that go with them.

import CoreData
import Foundation
import SwiftData

setvbuf(stdout, nil, _IOLBF, 0)
var image = Dl_info()
dladdr(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "$s9SwiftData14ModelContainerCMa"), &image)
print(image.dli_fname.map { String(cString: $0) } ?? "?")

enum Kind: String, Codable { case a, b }
enum Level: Int, Codable { case low, high }
enum Rich: Codable, Hashable { case x(Int), y }
enum Bare: Codable { case p, q }
struct Place: Codable, Hashable { var city: String; var lat: Double; var zip: String? }
struct Out: Codable, Hashable { var place: Place; var list: [Int]; var other: Place? }

@Model final class Tag {
    @Attribute(.unique) var name: String
    var trips: [Trip] = []
    init(_ name: String) { self.name = name }
}

@Model final class Trip {
    #Index<Trip>([\.title], [\.title, \.start])
    #Unique<Trip>([\.title, \.start])
    var title: String
    var start: Date
    var count: Int
    var small: Int16 = 3
    var float: Float = 1.5
    var ok = true
    var uid = UUID()
    var link: URL?
    var data: Data?
    var kind: Kind = Kind.a
    var level: Level? = Level.high
    var place: Place?
    var home = Place(city: "h", lat: 1, zip: nil)
    var words: [String] = ["x", "y"]
    var price: Decimal = 1.25
    @Attribute(.externalStorage) var big: Data?
    @Attribute(.ephemeral) var gone = 4
    @Transient var scratch = 5
    @Attribute(originalName: "oldName") var renamed = "r"
    @Relationship(deleteRule: .cascade, inverse: \Stop.trip) var stops: [Stop] = []
    @Relationship(inverse: \Tag.trips) var tags: [Tag] = []
    var friend: Trip?
    init(_ title: String, _ start: Double, _ count: Int) { self.title = title; self.start = Date(timeIntervalSinceReferenceDate: start); self.count = count }
}

@Model final class Stop {
    var name: String
    var trip: Trip?
    init(_ name: String) { self.name = name }
}

@Model class Base {
    var name = "n"
    init(name: String) { self.name = name }
}

@available(macOS 26, *) @Model final class Sub: Base {
    var extra = 1
    init(extra: Int) { self.extra = extra; super.init(name: "sub") }
}

@Model final class Odd {
    var places: [Place] = []
    var out: Out?
    var rich: Rich = Rich.y
    var bare: Bare = Bare.p
    var ints: [Int] = [1]
    var set: Set<String> = []
    var dictionary: [String: Int] = [:]
    var optionals: [String]?
    var u8: UInt8 = 1
    var i8: Int8 = 1
    var u: UInt64 = 2
    var dates: [Date] = []
    @Attribute(.transformable(by: "NSSecureUnarchiveFromData")) var transformed: NSArray?
    init() {}
}

@Model final class T {
    @Attribute(.unique, .spotlight, .allowsCloudEncryption, .preserveValueOnDeletion, .externalStorage, .ephemeral, originalName: "o", hashModifier: "h") var a: String = "x"
    var n = 0
    init() {}
}

@Model final class R {
    var name = ""
    @Relationship(deleteRule: .deny, minimumModelCount: 1, maximumModelCount: 3, originalName: "z", hashModifier: "hh") var t: [T] = []
    init() {}
}

// two to many, neither of which says that it is the other's
@Model final class Left { var name = ""; var rights: [Right] = []; init() {} }
@Model final class Right { var name = ""; var lefts: [Left] = []; init() {} }

let coder = JSONEncoder()
coder.outputFormatting = [.sortedKeys]
func json(_ value: some Encodable) -> String { (try? coder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "?" }
/// JSON with the properties, which are sets, in order.
func ordered(_ value: Any) -> Any {
    if let list = value as? [Any] {
        let all = list.map(ordered)
        guard all.first is [String: Any] else { return all }
        return all.sorted { "\(($0 as? [String: Any])?["name"] ?? "")" < "\(($1 as? [String: Any])?["name"] ?? "")" }
    }
    return (value as? [String: Any])?.mapValues(ordered) ?? value
}
func pretty(_ value: some Encodable) -> String {
    let object = ordered(try! JSONSerialization.jsonObject(with: JSONEncoder().encode(value)))
    return String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self)
}

print("== schemas")
for types in [[Trip.self, Stop.self, Tag.self], [Odd.self, Base.self, Sub.self], [T.self, R.self], [Left.self, Right.self]] as [[any PersistentModel.Type]] {
    let schema = Schema(types)
    print(schema.debugDescription.replacingOccurrences(of: "[0-9A-F]{8}-[0-9A-F-]{27}", with: "UUID", options: .regularExpression))
    print(pretty(schema))
    let back = try JSONDecoder().decode(Schema.self, from: JSONEncoder().encode(schema))
    print("decoded", back == schema, back.entities.map(\.name), Schema(types) == schema, Schema(types).hashValue == schema.hashValue)
}

print("== parts")
let schema = Schema([T.self, R.self])
let entity = Schema.Entity("E", properties: Schema.Attribute(name: "p", valueType: Int.self, defaultValue: 3), Schema.Attribute(name: "q", options: [.unique], valueType: String?.self))
print(entity.debugDescription, entity.storedProperties.count, entity.properties.count, entity.uniquenessConstraints, entity.attributesByName.keys.sorted())
print(Schema(entity, version: .init(2, 0, 0)).debugDescription)
let relationship = schema.entitiesByName["R"]!.relationshipsByName["t"]!
print(relationship.isToOneRelationship, relationship.minimumModelCount as Any, relationship.maximumModelCount as Any, relationship.originalName, relationship.isUnique, relationship.isTransient, relationship.isOptional, relationship.valueType, relationship.keypath as Any)
let attribute = schema.entitiesByName["T"]!.attributesByName["a"]!
print(attribute.isUnique, attribute.isTransient, attribute.isTransformable, attribute.originalName, attribute.isOptional, attribute.defaultValue as Any)
let index = Schema.Index<T>([\.a]), unique = Schema.Unique<T>([\.a, \.n])
print(Schema.Index<T>([\.a], [\.a, \.n]).debugDescription, unique.debugDescription, index.name, index.valueType, unique.name, unique.isUnique, index.isUnique, index.originalName, index.isAttribute, index.isRelationship)
print(json(index), json(unique))
for option in [.unique, .spotlight, .allowsCloudEncryption, .preserveValueOnDeletion, .externalStorage, .ephemeral, .transformable(by: "X"), .transformable(by: ValueTransformer.self)] as [Schema.Attribute.Option] {
    print("option", option.debugDescription, json(option))
}
print(Schema.Relationship.Option.unique.debugDescription, json(Schema.Relationship.Option.unique))
print(Schema.Version(1, 2, 3), Schema.Version(1, 2, 3) < Schema.Version(1, 3, 0), json(Schema.Version(1, 2, 3)), Schema.entityName(for: T.self))

print("== identifiers")
let seven = try PersistentIdentifier.identifier(for: "store", entityName: "T", primaryKey: "7"), eight = try PersistentIdentifier.identifier(for: "store", entityName: "T", primaryKey: 8)
print(json(seven), seven.entityName, seven.storeIdentifier as Any, seven < eight)
print(json(eight), eight)
print(try JSONDecoder().decode(PersistentIdentifier.self, from: JSONEncoder().encode(eight)) == eight)

print("== configurations")
for (name, configuration) in [("memory", ModelConfiguration(isStoredInMemoryOnly: true)), ("named", ModelConfiguration("nm")), ("plain", ModelConfiguration()), ("url", ModelConfiguration(url: URL(fileURLWithPath: "/x/y.store"))),
                              ("for", ModelConfiguration(for: T.self)), ("private", ModelConfiguration("p", cloudKitDatabase: .private("db"))), ("group", ModelConfiguration("g", groupContainer: .identifier("group.x")))] {
    print(name, configuration.name, configuration.debugDescription.replacingOccurrences(of: NSHomeDirectory(), with: "HOME"))
}
func attempt(_ name: String, _ make: () throws -> Void) { do { try make(); print(name, "fine") } catch { print(name, error) } }
attempt("a slash in the name") { _ = try ModelContainer(for: Schema([T.self]), configurations: [ModelConfiguration("a/b")]) }
attempt("two in memory") { _ = try ModelContainer(for: Schema([T.self]), configurations: [ModelConfiguration(isStoredInMemoryOnly: true), ModelConfiguration(isStoredInMemoryOnly: true)]) }
attempt("no such folder") { _ = try ModelContainer(for: Schema([T.self]), configurations: [ModelConfiguration(url: URL(fileURLWithPath: "/nowhere/x"))]) }

print("== errors and names")
for error in [.unsupportedPredicate, .backwardMigration, .unknownSchema, .loadIssueModelContainer] as [SwiftDataError] { print(error, error.localizedDescription) }
print(DataStoreError.unsupportedFeature, DataStoreError.invalidPredicate.localizedDescription)
for key in [.queryGeneration, .invalidatedAllIdentifiers, .insertedIdentifiers, .updatedIdentifiers, .deletedIdentifiers] as [ModelContext.NotificationKey] { print(key.rawValue) }
print(ModelContext.willSave.rawValue, ModelContext.didSave.rawValue)

print("== the store's model")
let folder = FileManager.default.temporaryDirectory.appendingPathComponent("swiftdata-schema-\(getpid())")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let url = folder.appendingPathComponent("a.store")
let whole = Schema([Trip.self, Stop.self, Tag.self, Odd.self, Base.self, Sub.self])
_ = try ModelContainer(for: whole, configurations: ModelConfiguration("c", schema: whole, url: url))
func described(_ attribute: NSAttributeDescription) -> String {
    guard let value = attribute.defaultValue, attribute.name != "uid" else { return attribute.defaultValue == nil ? "nil" : "a value" }
    if let data = value as? Data { return String(decoding: data, as: UTF8.self) }
    if let list = value as? NSArray { return "\(list as? [String] ?? [])" }
    // (how an enum without values is told apart from one with them)
    if let parts = value as? [String: Any] { return "\(parts.keys.sorted())" }
    return "\(value)"
}
@available(macOS 26.4, *) func showModel() throws {
    let model = try NSPersistentStoreCoordinator.cachedModelForPersistentStore(at: url)
    print(model.versionIdentifiers)
    for entity in model.entities.sorted(by: { $0.name! < $1.name! }) {
        print(entity.name!, entity.managedObjectClassName!, entity.superentity?.name as Any, entity.uniquenessConstraints, entity.indexes.map { $0.name }.sorted(), entity.versionHash.base64EncodedString())
        for property in entity.properties.sorted(by: { $0.name < $1.name }) {
            if let attribute = property as? NSAttributeDescription {
                print("  ", attribute.name, "\(type(of: attribute))", attribute.attributeType.rawValue, attribute.isOptional, described(attribute), attribute.allowsExternalBinaryDataStorage,
                      attribute.valueTransformerName as Any, attribute.isTransient, attribute.renamingIdentifier as Any, attribute.attributeValueClassName as Any)
            } else if let relationship = property as? NSRelationshipDescription {
                print("  ", relationship.name, "to", relationship.destinationEntity!.name!, relationship.minCount, relationship.maxCount, relationship.deleteRule.rawValue, relationship.inverseRelationship?.name as Any, relationship.isOrdered, relationship.isOptional)
            }
        }
    }
}
if #available(macOS 26.4, *) { try showModel() }
try? FileManager.default.removeItem(at: folder)
