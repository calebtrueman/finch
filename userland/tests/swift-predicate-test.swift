// SPDX-License-Identifier: MIT OR Apache-2.0
// Swift predicates and expressions as archives and as NSPredicate/NSExpression
// (docs/design/FOUNDATION.md, "Swift predicates"): the archived JSON, what comes
// back from it, the allow lists of PredicateCodableConfiguration and their errors,
// and the Objective-C predicate each conversion makes. Run against Apple's
// Foundation and Finch's; the output must be the same.
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
func show(_ label: String, _ value: Any?) { print("\(label): \(value.map { "\($0)" } ?? "nil")") }

struct Item: Codable, PredicateCodableKeyPathProviding {
    var name = "n"
    var count = 1
    var ratio = 0.5
    var tags: [String] = []
    var note: String?
    var map: [String: Int] = [:]
    var child = Leaf()
    static var predicateCodableKeyPaths: [String: PartialKeyPath<Item> & Sendable] {
        ["Item.name": \.name, "Item.count": \.count, "Item.ratio": \.ratio, "Item.tags": \.tags,
         "Item.note": \.note, "Item.map": \.map, "Item.child": \.child]
    }
}
struct Leaf: Codable, PredicateCodableKeyPathProviding {
    var depth = 3
    static var predicateCodableKeyPaths: [String: PartialKeyPath<Leaf> & Sendable] { ["Leaf.depth": \.depth] }
}

final class Thing: NSObject {
    @objc var name: String
    @objc var count: Int
    @objc var tags: [String]
    @objc var note: String?
    @objc var when: Date
    @objc var inner: Thing?
    var hidden = 1
    override var description: String { "Thing(\(name))" }
    init(name: String, count: Int, tags: [String], note: String? = nil, inner: Thing? = nil) {
        self.name = name; self.count = count; self.tags = tags; self.note = note; self.inner = inner
        when = Date(timeIntervalSinceReferenceDate: Double(count))
    }
}

let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys]

/// The keys a run numbers for itself (variables) are renumbered in order of appearance.
func renumber(_ text: String) -> String {
    var seen: [String: String] = [:]
    return text.replacing(#/("(?:variable|key)":\[?)(\d+)((?:,\d+)*)/#) { match in
        let ids = (String(match.2) + String(match.3)).split(separator: ",").map { id -> String in
            let key = String(id)
            if seen[key] == nil { seen[key] = "v\(seen.count)" }
            return seen[key]!
        }
        return String(match.1) + ids.joined(separator: ",")
    }.replacing(#/\{"key":(\d+)\}/#) { match in "{\"key\":\(seen[String(match.1)] ?? "?")}" }
}

func text(_ error: any Error) -> String {
    if let error = error as? DecodingError {
        switch error {
        case .dataCorrupted(let c): return "dataCorrupted \(c.codingPath.map(\.stringValue)) \(c.debugDescription)"
        case .typeMismatch(let t, let c): return "typeMismatch \(t) \(c.codingPath.map(\.stringValue))"
        case .valueNotFound(let t, let c): return "valueNotFound \(t) \(c.codingPath.map(\.stringValue))"
        case .keyNotFound(let k, let c): return "keyNotFound \(k.stringValue) \(c.codingPath.map(\.stringValue))"
        @unknown default: return "?"
        }
    }
    if let error = error as? EncodingError, case .invalidValue(let value, let c) = error {
        return "invalidValue \(value) \(c.codingPath.map(\.stringValue)) \(c.debugDescription)"
    }
    return "\(type(of: error)) \(error)"
}
/// Sorted, since the order of an allow list's own description isn't defined.
func sorted(_ configuration: PredicateCodableConfiguration) -> [String] {
    configuration.debugDescription.components(separatedBy: ", ").map {
        var entry = $0
        for part in ["PredicateCodableConfiguration(allowedTypes: [", "allowedKeyPaths: ["] {
            entry = entry.replacingOccurrences(of: part, with: "")
        }
        while entry.hasSuffix("]") || entry.hasSuffix("])") { entry.removeLast() }
        // (a computed property's key path is described by its getter's name, if the library kept it)
        return entry.replacing(#/\\(String|Substring)\.(<.*>|\w+) \(/#) { "\\\($0.1) property (" }
    }.sorted()
}

var standard = PredicateCodableConfiguration.standardConfiguration
standard.allowKeyPathsForPropertiesProvided(by: Item.self, recursive: true)

func trip(_ label: String, _ predicate: Predicate<Item>, _ items: [Item],
          _ configuration: PredicateCodableConfiguration = standard) {
    do {
        let data = try encoder.encode(predicate, configuration: configuration)
        print("\(label): \(renumber(String(decoding: data, as: UTF8.self)))")
        let back = try JSONDecoder().decode(Predicate<Item>.self, from: data, configuration: configuration)
        print("  \(try items.map { try back.evaluate($0) }) \(try items.map { try predicate.evaluate($0) })")
        print("  \(type(of: back.expression))")
    } catch { print("\(label): \(text(error))") }
}

print("== standard configuration")
for line in sorted(.standardConfiguration) { print("  \(line)") }
print("== archives")
let items = [Item(), Item(name: "finch", count: 7, ratio: 2.5, tags: ["a", "bird"], note: "x", map: ["k": 3], child: Leaf(depth: 9)),
             Item(name: "", count: -2, ratio: .nan, tags: ["", "zz"], map: ["k": -1])]
let same = ComparisonResult.orderedSame, ascending = ComparisonResult.orderedAscending
let limit = 5, word = "in"
trip("true", #Predicate<Item> { _ in true }, items)
trip("equal", #Predicate<Item> { $0.name == "finch" }, items)
trip("not equal", #Predicate<Item> { $0.count != limit }, items)
trip("comparison", #Predicate<Item> { $0.count > limit && $0.ratio <= 2.5 }, items)
trip("or not", #Predicate<Item> { !($0.count < limit) || $0.name.isEmpty }, items)
trip("arithmetic", #Predicate<Item> { $0.count * 2 + 1 - $0.child.depth > 0 }, items)
trip("division", #Predicate<Item> { $0.ratio / 2 > 1 && $0.count / 2 == 3 && $0.count % 2 == 1 }, items)
trip("minus", #Predicate<Item> { -$0.count == 2 }, items)
trip("contains", #Predicate<Item> { $0.name.contains(word) }, items)
trip("starts", #Predicate<Item> { $0.name.starts(with: "fi") }, items)
trip("tags", #Predicate<Item> { $0.tags.contains("bird") }, items)
trip("contains where", #Predicate<Item> { $0.tags.contains { $0.count > 2 } }, items)
trip("all satisfy", #Predicate<Item> { $0.tags.allSatisfy { !$0.isEmpty } }, items)
trip("filter", #Predicate<Item> { $0.tags.filter { $0.isEmpty }.count == 1 }, items)
trip("range", #Predicate<Item> { (1...7).contains($0.count) }, items)
trip("open range", #Predicate<Item> { (1..<7).contains($0.count) }, items)
trip("range of variables", #Predicate<Item> { ($0.child.depth ..< 9).contains($0.count) }, items)
trip("dictionary", #Predicate<Item> { $0.map["k"] == 3 }, items)
trip("default", #Predicate<Item> { $0.map["z", default: 4] == 4 }, items)
trip("subscript", #Predicate<Item> { $0.tags.count == 2 && $0.tags[1] == "bird" }, items)
trip("nil", #Predicate<Item> { $0.note == nil }, items)
trip("coalesce", #Predicate<Item> { ($0.note ?? "none") == "none" }, items)
trip("flat map", #Predicate<Item> { $0.note?.isEmpty == false }, items)
trip("if let", #Predicate<Item> { if let note = $0.note { note == "x" } else { false } }, items)
trip("conditional", #Predicate<Item> { $0.count > 0 ? $0.name == "n" : true }, items)
trip("max", #Predicate<Item> { $0.tags.max() == "zz" }, items)
trip("compare", #Predicate<Item> { $0.name.localizedStandardContains("FIN") }, items)
trip("case", #Predicate<Item> { $0.name.caseInsensitiveCompare("FINCH") == same }, items)
let pattern = #/f.n/#
trip("regex", #Predicate<Item> { $0.name.contains(pattern) }, items)
trip("is", #Predicate<Item> { ($0.count as Any) is Int }, items)

let sub = #Predicate<Item> { $0.count > 3 }
trip("nested", #Predicate<Item> { sub.evaluate($0) && $0.name == "finch" }, items)

print("== two inputs, and none")
do {
    let two = #Predicate<Item, Int> { $0.count == $1 }
    let data = try encoder.encode(two, configuration: standard)
    print(renumber(String(decoding: data, as: UTF8.self)))
    let back = try JSONDecoder().decode(Predicate<Item, Int>.self, from: data, configuration: standard)
    print(try back.evaluate(items[1], 7), try back.evaluate(items[1], 8))
    let plain = #Predicate<Int> { $0 > 2 }
    let plainData = try encoder.encode(plain)
    print(renumber(String(decoding: plainData, as: UTF8.self)))
    print(try JSONDecoder().decode(Predicate<Int>.self, from: plainData).evaluate(3))
    print(try JSONDecoder().decode(Predicate<Item>.self, from: plainData))
} catch { print(text(error)) }

print("== expressions")
do {
    let length = #Expression<String, Int> { $0.count * 2 }
    let data = try encoder.encode(length)
    print(renumber(String(decoding: data, as: UTF8.self)))
    print(try JSONDecoder().decode(Expression<String, Int>.self, from: data).evaluate("four"))
    do { _ = try JSONDecoder().decode(Expression<String, Bool>.self, from: data) } catch { print(text(error)) }
    do { _ = try JSONDecoder().decode(Expression<Int, Int>.self, from: data) } catch { print(text(error)) }
    let configured = #Expression<Item, Double> { $0.ratio + 1 }
    let more = try encoder.encode(configured, configuration: standard)
    print(renumber(String(decoding: more, as: UTF8.self)))
    print(try JSONDecoder().decode(Expression<Item, Double>.self, from: more, configuration: standard).evaluate(Item()))
} catch { print(text(error)) }

print("== refusals")
trip("no key paths", #Predicate<Item> { $0.name == "x" }, items, .standardConfiguration)
trip("no types", #Predicate<Item> { $0.name == "x" }, items, PredicateCodableConfiguration())
var fewer = standard
fewer.disallowKeyPath(\Item.name)
trip("one key path less", #Predicate<Item> { $0.name == "x" }, items, fewer)
trip("another", #Predicate<Item> { $0.count == 1 }, items, fewer)
fewer = standard; fewer.disallowKeyPathsForPropertiesProvided(by: Item.self)
show("key paths left", sorted(fewer).filter { $0.contains("Item") || $0.contains("Leaf") })
fewer = standard; fewer.disallowKeyPathsForPropertiesProvided(by: Item.self, recursive: true)
show("recursively", sorted(fewer).filter { $0.contains("Item") || $0.contains("Leaf") })
fewer = standard; fewer.disallowType(String.self)
trip("no String", #Predicate<Item> { $0.name == "x" }, items, fewer)
fewer = standard; fewer.disallowPartialType([String].self)
trip("no Array", #Predicate<Item> { $0.tags == ["x"] }, items, fewer)
struct Private: Codable, Equatable { var a = 1 }
let captured = Private()
trip("type not allowed", #Predicate<Item> { _ in captured == captured }, items)
for json in ["[]", "{}", "[{}]", #"[{"variable":[1],"expression":[],"structure":"Nope"}]"#,
             #"[{"variable":[1],"expression":[],"structure":"Swift.Int"}]"#,
             #"[{"variable":[1],"expression":[],"structure":{"identifier":"Swift.Dictionary","args":["Swift.Int"]}}]"#,
             #"[{"variable":[1],"expression":[],"structure":{"identifier":"PredicateExpressions.Negation","args":["Swift.Int"]}}]"#,
             #"[{"variable":[1],"expression":[],"structure":{"identifier":"PredicateExpressions.Negation","args":["Swift.Int","Swift.Int"]}}]"#,
             #"[{"variable":[],"expression":true,"structure":{"identifier":"PredicateExpressions.Value","args":["Swift.Bool"]}}]"#] {
    do {
        let predicate = try JSONDecoder().decode(Predicate<Int>.self, from: Data(json.utf8))
        print("\(json): \(try predicate.evaluate(1))")
    } catch { print("\(json): \(text(error))") }
}

print("== allow lists")
var list = PredicateCodableConfiguration()
show("empty", list.debugDescription)
struct Pair<A, B> { var a: A; var b: B; struct Inner { var c = 0 }; struct Deep<C> { var c: C } }
class Box<T> { var t: T; init(_ t: T) { self.t = t } }
class SubBox: Box<Int> { init() { super.init(1) } }
struct Pack<each T> { var values: (repeat each T) }
enum Choice<T> { case one(T), none }
extension Choice: Codable where T: Codable {}
extension Choice: Equatable where T: Equatable {}
extension Choice: Sendable where T: Sendable {}
func allow(_ label: String, _ change: (inout PredicateCodableConfiguration) -> Void) {
    var list = PredicateCodableConfiguration()
    change(&list)
    print("\(label): \(sorted(list))")
}
allow("type") { $0.allowType(Pair<Int, String>.self) }
allow("named") { $0.allowType(Pair<Int, String>.self, identifier: "P") }
allow("renamed") { $0.allowType(Int.self, identifier: "P"); $0.allowType(Int.self, identifier: "Q") }
allow("twice") { $0.allowType(Int.self); $0.allowType(Int.self) }
allow("partial") { $0.allowPartialType(Pair<Int, String>.self, identifier: "P") }
allow("partial of a plain type") { $0.allowPartialType(Int.self, identifier: "I") }
allow("partial of a nested type") { $0.allowPartialType(Pair<Int, String>.Inner.self, identifier: "I") }
allow("partial of a nested generic") { $0.allowPartialType(Pair<Int, String>.Deep<Int>.self, identifier: "I") }
allow("partial of a class") { $0.allowPartialType(Box<Int>.self, identifier: "I") }
allow("partial of its subclass") { $0.allowPartialType(SubBox.self, identifier: "I") }
allow("partial of a pack") { $0.allowPartialType(Pack<Int, String>.self, identifier: "I") }
allow("partial of an enum") { $0.allowPartialType(Choice<Int>.self, identifier: "I") }
allow("partial of a tuple") { $0.allowPartialType((Int, Int).self, identifier: "I") }
allow("partial of a function") { $0.allowPartialType((() -> Void).self, identifier: "I") }
allow("partial of a metatype") { $0.allowPartialType(Int.Type.self, identifier: "I") }
allow("partial of an existential") { $0.allowPartialType((any Equatable).self, identifier: "I") }
allow("partial renamed") { $0.allowPartialType([Int].self, identifier: "A"); $0.allowPartialType([String].self, identifier: "B") }
allow("type then its partial disallowed") { $0.allowType([Int].self); $0.allowType(Int.self); $0.disallowPartialType([String].self) }
allow("partial disallowed") { $0.allowPartialType([Int].self, identifier: "A"); $0.disallowPartialType([String].self) }
allow("partial disallowed by a type") { $0.allowPartialType([Int].self, identifier: "A"); $0.disallowType([String].self) }
allow("plain partial disallowed") { $0.allowType(Int.self); $0.disallowPartialType(Int.self) }
allow("key path") { $0.allowKeyPath(\Item.name, identifier: "n") }
allow("key path renamed") { $0.allowKeyPath(\Item.name, identifier: "n"); $0.allowKeyPath(\Item.name, identifier: "m") }
allow("key path disallowed") { $0.allowKeyPath(\Item.name, identifier: "n"); $0.disallowKeyPath(\Item.name) }
allow("provided") { $0.allowKeyPathsForPropertiesProvided(by: Item.self) }
allow("merged") { $0.allowType(Int.self); var other = PredicateCodableConfiguration(); other.allowPartialType([Int].self, identifier: "A")
    other.allowKeyPath(\Item.name, identifier: "n"); $0.allow(other) }

print("== partial types rebuilt")
func rebuild<T: Codable & Equatable & Sendable>(_ label: String, _ value: T, _ change: (inout PredicateCodableConfiguration) -> Void) {
    var list = PredicateCodableConfiguration.standardConfiguration
    change(&list)
    let predicate = Predicate<Int> { _ in
        PredicateExpressions.build_Equal(lhs: PredicateExpressions.build_Arg(value), rhs: PredicateExpressions.build_Arg(value)) }
    do {
        let data = try encoder.encode(predicate, configuration: list)
        print("\(label): \(renumber(String(decoding: data, as: UTF8.self)))")
        let back = try JSONDecoder().decode(Predicate<Int>.self, from: data, configuration: list)
        print("  \(type(of: back.expression)) \(try back.evaluate(1))")
    } catch { print("\(label): \(text(error))") }
}
struct Two<A: Hashable & Codable & Sendable, B: Collection & Codable & Equatable & Sendable>: Codable, Equatable, Sendable
    where B.Element: Codable & Equatable & Sendable { var a: A; var b: B; struct In: Codable, Equatable, Sendable { var a: A } }
rebuild("dictionary", ["a": [1, 2]]) { _ in }
rebuild("set", Set([1])) { _ in }
rebuild("optional of optional", Optional(Optional(3))) { _ in }
rebuild("constrained", Two(a: "x", b: [1.5])) { $0.allowPartialType(Two<Int, [Int]>.self, identifier: "Two") }
rebuild("nested", Two<String, [Int]>.In(a: "x")) { $0.allowPartialType(Two<Int, [Int]>.In.self, identifier: "In") }
rebuild("choice", Choice.one(4)) { $0.allowPartialType(Choice<Bool>.self, identifier: "Choice") }

rebuild("a plain type as partial", 2.5) { $0.disallowType(Double.self); $0.allowPartialType(Double.self, identifier: "D") }

print("== containers")
struct Holder: Codable {
    enum CodingKeys: CodingKey { case a, b, c }
    func encode(to encoder: any Encoder) throws {
        var keyed = encoder.container(keyedBy: CodingKeys.self)
        let variable = PredicateExpressions.Variable<Int>()
        let expression = PredicateExpressions.build_Comparison(lhs: variable, rhs: PredicateExpressions.build_Arg(3), op: .greaterThan)
        let sum = PredicateExpressions.build_Arithmetic(lhs: variable, rhs: PredicateExpressions.build_Arg(3), op: .add)
        try keyed.encodePredicateExpression(expression, forKey: .a, variable: variable, predicateConfiguration: .standardConfiguration)
        try keyed.encodePredicateExpressionIfPresent(Optional<PredicateExpressions.Value<Bool>>.none, forKey: .b, variable: variable, predicateConfiguration: .standardConfiguration)
        var list = keyed.nestedUnkeyedContainer(forKey: .c)
        try list.encodePredicateExpression(sum, variable: variable, predicateConfiguration: .standardConfiguration)
        try list.encodePredicateExpressionIfPresent(Optional<PredicateExpressions.Value<Bool>>.none, variable: variable, predicateConfiguration: .standardConfiguration)
        try list.encodePredicateExpressionIfPresent(expression, variable: variable, predicateConfiguration: .standardConfiguration)
    }
    init() {}
    init(from decoder: any Decoder) throws {
        var keyed = try decoder.container(keyedBy: CodingKeys.self)
        let a = try keyed.decodePredicateExpression(forKey: .a, input: Int.self, predicateConfiguration: .standardConfiguration)
        print("  a", type(of: a.expression), type(of: a.variable))
        let b = try keyed.decodePredicateExpressionIfPresent(forKey: .b, input: Int.self, predicateConfiguration: .standardConfiguration)
        print("  b", b == nil)
        var list = try keyed.nestedUnkeyedContainer(forKey: .c)
        let c = try list.decodePredicateExpression(input: Int.self, output: Int.self, predicateConfiguration: .standardConfiguration)
        print("  c", type(of: c.expression))
        print("  null", try list.decodePredicateExpressionIfPresent(input: Int.self, predicateConfiguration: .standardConfiguration) == nil)
        print("  d", try list.decodePredicateExpressionIfPresent(input: Int.self, output: Bool.self, predicateConfiguration: .standardConfiguration).map { "\(type(of: $0.expression))" } ?? "nil")
        do { print(try list.decodePredicateExpressionIfPresent(input: Int.self, predicateConfiguration: .standardConfiguration) == nil) } catch { print("  end", text(error)) }
        do { _ = try keyed.decodePredicateExpression(forKey: .b, input: Int.self, predicateConfiguration: .standardConfiguration) } catch { print("  missing", text(error)) }
    }
}
do {
    let data = try encoder.encode(Holder())
    print(renumber(String(decoding: data, as: UTF8.self)))
    _ = try JSONDecoder().decode(Holder.self, from: data)
} catch { print(text(error)) }

print("== property list")
do {
    let plist = PropertyListEncoder(); plist.outputFormat = .xml
    let data = try plist.encode(#Predicate<String> { $0.isEmpty })
    print(try PropertyListDecoder().decode(Predicate<String>.self, from: data).evaluate(""))
} catch { print(text(error)) }

print("== NSPredicate")
let inner = Thing(name: "in", count: 2, tags: [])
let things = [Thing(name: "finch", count: 7, tags: ["a", "bird"], note: "x", inner: inner), Thing(name: "", count: -2, tags: ["", "zz"]),
              Thing(name: "Finch \u{e9}", count: 3, tags: ["b"])]
func convert(_ label: String, _ predicate: Predicate<Thing>, evaluated: Bool = true, described: Bool = true) {
    guard let converted = NSPredicate(predicate) else { print("\(label): nil"); return }
    guard evaluated else { print("\(label): \(type(of: converted)) \(described ? converted.predicateFormat : "")"); return }
    print("\(label): \(type(of: converted)) \(converted.predicateFormat) \(things.map { converted.evaluate(with: $0) })")
}
let day = Date(timeIntervalSinceReferenceDate: 5), id = UUID(uuidString: "6BA7B810-9DAD-11D1-80B4-00C04FD430C8")!
convert("true", #Predicate<Thing> { _ in true })
convert("false", #Predicate<Thing> { _ in false })
convert("equal", #Predicate<Thing> { $0.name == "finch" })
convert("not equal", #Predicate<Thing> { $0.count != 7 })
convert("and", #Predicate<Thing> { $0.count > 2 && $0.count <= 7 })
convert("or not", #Predicate<Thing> { !($0.count < 2) || $0.count >= 9 })
convert("arithmetic", #Predicate<Thing> { ($0.count + 1) * 2 - 1 > 9 })
convert("minus", #Predicate<Thing> { -$0.count == 2 })
convert("int division", #Predicate<Thing> { $0.count / 2 == 3 })
convert("date", #Predicate<Thing> { $0.when > day })
convert("contains", #Predicate<Thing> { $0.name.contains("in") })
convert("starts", #Predicate<Thing> { $0.name.starts(with: "fi") })
convert("empty", #Predicate<Thing> { $0.name.isEmpty })
convert("length", #Predicate<Thing> { $0.name.count == 5 })
convert("tags", #Predicate<Thing> { $0.tags.contains("bird") })
convert("tags empty", #Predicate<Thing> { $0.tags.isEmpty })
convert("tags count", #Predicate<Thing> { $0.tags.count == 2 })
// (Apple's function for these takes one argument too few: describing or evaluating it traps)
convert("tags first", #Predicate<Thing> { $0.tags.first == "a" }, evaluated: false, described: false)
convert("tags last", #Predicate<Thing> { $0.tags.last == "zz" }, evaluated: false, described: false)
convert("tags at", #Predicate<Thing> { $0.tags[0] == "b" })
convert("contains where", #Predicate<Thing> { $0.tags.contains { $0.count > 2 } })
convert("contains itself", #Predicate<Thing> { thing in thing.tags.contains { $0 == thing.name } })
convert("all satisfy", #Predicate<Thing> { $0.tags.allSatisfy { !$0.isEmpty } })
convert("filter", #Predicate<Thing> { $0.tags.filter { $0.isEmpty }.count == 1 })
convert("max", #Predicate<Thing> { $0.tags.max() == "zz" })
convert("min", #Predicate<Thing> { $0.tags.min() == "a" })
convert("closed range", #Predicate<Thing> { (1...7).contains($0.count) })
// (a range of integers becomes a list of them, which BETWEEN refuses when evaluated)
convert("range", #Predicate<Thing> { (1..<7).contains($0.count) }, evaluated: false)
let half = 1..<7, whole = 1...7, through = ...3, up = ..<3
// (converting a captured 3... never ends in Apple's Foundation, which lists its elements)
convert("captured range", #Predicate<Thing> { half.contains($0.count) }, evaluated: false)
convert("captured closed range", #Predicate<Thing> { whole.contains($0.count) }, evaluated: false)
convert("captured through", #Predicate<Thing> { through.contains($0.count) })
convert("captured up to", #Predicate<Thing> { up.contains($0.count) })
convert("nil", #Predicate<Thing> { $0.note == nil })
convert("coalesce", #Predicate<Thing> { ($0.note ?? "none") == "none" })
convert("flat map", #Predicate<Thing> { $0.note?.isEmpty == false })
convert("nested key path", #Predicate<Thing> { $0.inner?.name == "in" })
convert("conditional", #Predicate<Thing> { $0.count > 0 ? $0.name == "finch" : true })
convert("localized contains", #Predicate<Thing> { $0.name.localizedStandardContains("E") })
convert("case compare", #Predicate<Thing> { $0.name.caseInsensitiveCompare("FINCH") == same })
convert("localized compare", #Predicate<Thing> { $0.name.localizedCompare("g") == ascending })
convert("regex", #Predicate<Thing> { $0.name.contains(pattern) })
convert("constants", #Predicate<Thing> { _ in id == id && day == day })
let words = ["finch", "b"]
convert("in captured", #Predicate<Thing> { words.contains($0.name) })
let many = #Predicate<Thing> { $0.count > 2 }
convert("nested predicate", #Predicate<Thing> { many.evaluate($0) && $0.name != "" })
convert("not Objective-C", #Predicate<Thing> { $0.hidden == 1 })
convert("cast", #Predicate<Thing> { ($0.name as Any) is String })

print("== NSExpression")
func convert<O>(_ label: String, _ expression: Expression<Thing, O>) {
    guard let converted = NSExpression(expression) else { print("\(label): nil"); return }
    print("\(label): \(type(of: converted)) \(converted.expressionType.rawValue) \(converted) \(things.map { converted.expressionValue(with: $0, context: nil).map { "\($0)" } ?? "nil" })")
}
convert("name", #Expression<Thing, String> { $0.name })
convert("self", #Expression<Thing, Thing> { $0 })
convert("sum", #Expression<Thing, Int> { $0.count + 1 })
convert("test", #Expression<Thing, Bool> { $0.count > 3 })
convert("half", #Expression<Thing, Double> { _ in 3.0 / 2 })
convert("note", #Expression<Thing, String?> { $0.note })
convert("filtered", #Expression<Thing, [String]> { $0.tags.filter { $0 != "a" } })
convert("count", #Expression<Thing, Int> { $0.tags.count })
convert("hidden", #Expression<Thing, Int> { $0.hidden })
