// SPDX-License-Identifier: MIT OR Apache-2.0
// SwiftData's stores as files: every kind of value and relationship written by one SwiftData and
// read by the other, then moved to later versions of the schema, by a plan and without one.
//
//   finch-swiftdata-migration-test write|read STORE

import Foundation
import SwiftData

setvbuf(stdout, nil, _IOLBF, 0)
var image = Dl_info()
dladdr(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "$s9SwiftData14ModelContainerCMa"), &image)
print(image.dli_fname.map { String(cString: $0) } ?? "?")
guard CommandLine.arguments.count > 2 else { exit(2) }

struct Place: Codable, Hashable { var city: String; var lat: Double; var zip: String? }
struct Spot: Codable, Hashable { var a: Int; var b: String }
struct Outer: Codable, Hashable { var spot: Spot; var list: [Int] }
enum Kind: String, Codable { case a, b }
enum Level: Int, Codable { case low, high }
enum Rich: Codable, Hashable { case x(Int), y }
enum Bare: Codable { case p, q }

enum V1: VersionedSchema {
    static var versionIdentifier: Schema.Version { .init(1, 0, 0) }
    static var models: [any PersistentModel.Type] { [Trip.self, Stop.self, Tag.self, Values.self, Base.self, Sub.self] }
    @Model final class Trip {
        var title: String
        var days: Int
        @Relationship(deleteRule: .cascade, inverse: \Stop.trip) var stops: [Stop] = []
        @Relationship(inverse: \Tag.trips) var tags: [Tag] = []
        init(_ title: String, _ days: Int) { self.title = title; self.days = days }
    }
    @Model final class Stop { var place: String; var trip: Trip?; init(_ place: String) { self.place = place } }
    @Model final class Tag { var name: String; var trips: [Trip] = []; init(_ name: String) { self.name = name } }
    @Model class Base { var name = "n"; init(name: String) { self.name = name } }
    @available(macOS 26, *) @Model final class Sub: Base { var extra = 1; init(extra: Int) { self.extra = extra; super.init(name: "sub") } }
    @Model final class Values {
        @Attribute(.unique) var number: Int
        var small: Int8 = -8
        var short: Int16 = -16
        var long: Int64 = Int64.min
        var u8: UInt8 = 200
        var u16: UInt16 = 65000
        var u32: UInt32 = 4_000_000_000
        var u64: UInt64 = 7
        var float: Float = 1.5
        var double = 2.25
        var decimal: Decimal = 3.75
        var ok = true
        var text = "é€🙂"
        var none: String?
        var date = Date(timeIntervalSinceReferenceDate: 1234.5)
        var id2 = UUID(uuidString: "00112233-4455-6677-8899-AABBCCDDEEFF")!
        var link: URL? = URL(string: "https://finch.example/a?b=c")
        var data: Data? = Data([1, 2, 3])
        @Attribute(.externalStorage) var big: Data?
        var kind = Kind.a
        var level: Level? = Level.high
        var rich: Rich = Rich.y
        var bare: Bare = Bare.p
        var place: Place?
        var home = Place(city: "h", lat: 1, zip: nil)
        var outer: Outer?
        var places: [Place] = []
        var words: [String] = ["x"]
        var optionals: [String]?
        var set: Set<Int> = [4]
        var dictionary: [String: Int] = [:]
        var dates: [Date] = []
        init(_ number: Int) { self.number = number }
    }
}

enum V2: VersionedSchema {
    static var versionIdentifier: Schema.Version { .init(2, 0, 0) }
    static var models: [any PersistentModel.Type] { [Trip.self, Stop.self, Tag.self] }
    @Model final class Trip {
        @Attribute(originalName: "title") var name: String
        var days: Int
        var note: String?
        var rating = 3
        @Relationship(deleteRule: .cascade, inverse: \Stop.trip) var stops: [Stop] = []
        @Relationship(inverse: \Tag.trips) var tags: [Tag] = []
        init(_ name: String, _ days: Int) { self.name = name; self.days = days }
    }
    @Model final class Stop { var place: String; var trip: Trip?; init(_ place: String) { self.place = place } }
    @Model final class Tag { var name: String; var trips: [Trip] = []; init(_ name: String) { self.name = name } }
}

enum V3: VersionedSchema {
    static var versionIdentifier: Schema.Version { .init(3, 0, 0) }
    static var models: [any PersistentModel.Type] { [Trip.self, Stop.self, Tag.self] }
    @Model final class Trip {
        @Attribute(.unique, originalName: "title") var name: String
        var days: Int
        var note: String?
        var rating = 3
        @Relationship(deleteRule: .cascade, inverse: \Stop.trip) var stops: [Stop] = []
        @Relationship(inverse: \Tag.trips) var tags: [Tag] = []
        init(_ name: String, _ days: Int) { self.name = name; self.days = days }
    }
    @Model final class Stop { var place: String; var trip: Trip?; init(_ place: String) { self.place = place } }
    @Model final class Tag { var name: String; var trips: [Trip] = []; init(_ name: String) { self.name = name } }
}

enum Plan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [V1.self, V2.self, V3.self] }
    static var stages: [MigrationStage] {
        [.lightweight(fromVersion: V1.self, toVersion: V2.self),
         .custom(fromVersion: V2.self, toVersion: V3.self, willMigrate: { context in
             let trips = try context.fetch(FetchDescriptor<V2.Trip>(sortBy: [SortDescriptor(\.days)]))
             print("will", trips.map { "\($0.name) \($0.days) \($0.rating) \($0.note as Any)" })
             var seen = Set<String>()
             for trip in trips {
                 if !seen.insert(trip.name).inserted { trip.name += " again" }
                 trip.note = "n\(trip.days)"
             }
             try context.save()
         }, didMigrate: { context in
             let trips = try context.fetch(FetchDescriptor<V3.Trip>(sortBy: [SortDescriptor(\.name)]))
             print("did", trips.map { "\($0.name) \($0.note ?? "-") \($0.stops.map(\.place).sorted()) \($0.tags.map(\.name).sorted())" })
             for trip in trips { trip.rating = trip.days * 2 }
             try context.save()
         })]
    }
}

let url = URL(fileURLWithPath: CommandLine.arguments[2]), files = ["", "-wal", "-shm"]
func open(_ version: any VersionedSchema.Type, _ plan: (any SchemaMigrationPlan.Type)? = nil, at url: URL) throws -> ModelContext {
    let context = ModelContext(try ModelContainer(for: Schema(versionedSchema: version), migrationPlan: plan, configurations: ModelConfiguration(url: url)))
    context.autosaveEnabled = false
    return context
}

if CommandLine.arguments[1] == "write" {
    let support = url.deletingLastPathComponent().appendingPathComponent(".\(url.deletingPathExtension().lastPathComponent)_SUPPORT")
    for file in files { try? FileManager.default.removeItem(atPath: url.path + file) }
    try? FileManager.default.removeItem(at: support)
    let context = try open(V1.self, at: url), g = V1.Tag("g"), h = V1.Tag("h")
    context.author = "writer"
    for (name, days) in [("a", 1), ("a", 2), ("b", 3)] {
        let trip = V1.Trip(name, days)
        context.insert(trip)
        trip.stops = (0..<days).map { V1.Stop("\(name)\(days)\($0)") }
        trip.tags = days == 2 ? [g] : [g, h]
    }
    let full = V1.Values(1), plain = V1.Values(2)
    (full.kind, full.level, full.rich, full.bare) = (.b, .low, .x(7), .q)
    full.place = Place(city: "P", lat: 2, zip: "z")
    full.outer = Outer(spot: Spot(a: 3, b: "o"), list: [4, 5])
    full.places = [Place(city: "k", lat: 1, zip: nil), Place(city: "l", lat: 2, zip: "y")]
    (full.words, full.optionals, full.set, full.dictionary) = (["a", "b"], ["o"], [1], ["k": 1])
    full.dates = [Date(timeIntervalSinceReferenceDate: 1)]
    full.big = Data(repeating: 7, count: 300_000)
    full.none = "some"
    (plain.level, plain.link, plain.data) = (nil, nil, nil)
    context.insert(full); context.insert(plain)
    context.insert(V1.Base(name: "base")); context.insert(V1.Sub(extra: 5))
    try context.save()
}

print("== as written")
do {
    let context = try open(V1.self, at: url)
    print(try context.fetch(FetchDescriptor<V1.Trip>(sortBy: [SortDescriptor(\.days)])).map { "\($0.title) \($0.days) \($0.stops.map(\.place).sorted()) \($0.tags.map(\.name).sorted())" })
    print(try context.fetch(FetchDescriptor<V1.Tag>(sortBy: [SortDescriptor(\.name)])).map { "\($0.name) \($0.trips.map(\.days).sorted())" })
    print(try context.fetch(FetchDescriptor<V1.Base>(sortBy: [SortDescriptor(\.name)])).map { "\(type(of: $0)) \($0.name) \(($0 as? V1.Sub)?.extra ?? 0)" })
    for v in try context.fetch(FetchDescriptor<V1.Values>(sortBy: [SortDescriptor(\.number)])) {
        print(v.number, v.small, v.short, v.long, v.u8, v.u16, v.u32, v.u64, v.float, v.double, v.decimal, v.ok, v.text, v.none as Any, v.date.timeIntervalSinceReferenceDate, v.id2, v.link as Any, v.data?.count as Any, v.big?.count as Any)
        print("  ", v.kind, v.level as Any, v.rich, v.bare, v.place as Any, v.home, v.outer as Any, v.places, v.words, v.optionals as Any, v.set, v.dictionary, v.dates.map(\.timeIntervalSinceReferenceDate))
    }
    let history = try context.fetchHistory(HistoryDescriptor<DefaultHistoryTransaction>())
    print(history.map { "\($0.author ?? "-") \($0.changes.count)" })
}

// (copies are moved on: the store is the other's to read as well)
for (name, version, plan) in [("without a plan", V2.self, nil), ("by the plan", V3.self, Plan.self)] as [(String, any VersionedSchema.Type, (any SchemaMigrationPlan.Type)?)] {
    print("== \(name)")
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("swiftdata-migration-\(getpid())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let copy = folder.appendingPathComponent("copy.store")
    for file in files where FileManager.default.fileExists(atPath: url.path + file) { try FileManager.default.copyItem(atPath: url.path + file, toPath: copy.path + file) }
    do {
        for _ in 0..<2 { // (the second time there is nothing to do)
            let context = try open(version, plan, at: copy)
            if plan == nil {
                print(try context.fetch(FetchDescriptor<V2.Trip>(sortBy: [SortDescriptor(\.days)])).map { "\($0.name) \($0.days) \($0.note ?? "-") \($0.rating) \($0.stops.map(\.place).sorted()) \($0.tags.map(\.name).sorted())" })
            } else {
                print(try context.fetch(FetchDescriptor<V3.Trip>(sortBy: [SortDescriptor(\.days)])).map { "\($0.name) \($0.days) \($0.note ?? "-") \($0.rating) \($0.stops.map(\.place).sorted()) \($0.tags.map(\.name).sorted())" })
                print(try context.fetchCount(FetchDescriptor<V3.Stop>()), try context.fetchCount(FetchDescriptor<V3.Tag>()))
            }
        }
    } catch { print("failed", error) }
    try? FileManager.default.removeItem(at: folder)
}
