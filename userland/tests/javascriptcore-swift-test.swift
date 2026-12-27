// SPDX-License-Identifier: MIT OR Apache-2.0
//
// finch-javascriptcore-swift-test: JavaScriptCore as Swift apps use it, run against Apple's
// framework and Finch's to compare (tools/host-tests.sh): closures, exported Swift classes,
// optional results, collections, C calls and promises met by async code.

import Foundation
import JavaScriptCore

@objc protocol CounterExports: JSExport {
    var count: Int { get set }
    var label: String { get }
    func increment(by amount: Int) -> Int
    func describe(_ values: [String: Any]) -> String
    static func create(_ start: Int) -> Counter
}

@objc final class Counter: NSObject, CounterExports {
    dynamic var count: Int
    dynamic var label: String { "counter \(count)" }
    init(count: Int) { self.count = count }
    func increment(by amount: Int) -> Int {
        count += amount
        return count
    }
    func describe(_ values: [String: Any]) -> String {
        values.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
    }
    static func create(_ start: Int) -> Counter { Counter(count: start) }
}

@main
struct Test {
    static func main() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        var info = Dl_info()
        dladdr(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "JSEvaluateScript"), &info)
        print(String(cString: info.dli_fname))

        let context = JSContext()!
        context.exceptionHandler = { _, error in print("exception: \(error?.toString() ?? "none")") }

        print("evaluate", context.evaluateScript("6 * 7")!.toInt32(), context.evaluateScript("[1, 'a', null]")!.toArray()!)
        print("undefined", context.evaluateScript("undefined")!.isUndefined, context.objectForKeyedSubscript("nothing")!.isUndefined)

        let shout: @convention(block) (String, Int) -> String = { $0.uppercased() + String(repeating: "!", count: $1) }
        context.setObject(shout, forKeyedSubscript: "shout" as NSString)
        print("closure", context.evaluateScript("shout('hey', 3)")!)
        let sum: @convention(block) ([Double]) -> Double = { $0.reduce(0, +) }
        context.setObject(sum, forKeyedSubscript: "sum" as NSString)
        print("array closure", context.evaluateScript("sum([1, 2.5, 3])")!.toDouble())

        context.setObject(Counter.self, forKeyedSubscript: "Counter" as NSString)
        let counter = Counter(count: 5)
        context.setObject(counter, forKeyedSubscript: "counter" as NSString)
        for script in ["counter.count", "counter.incrementBy(4)", "counter.count = 20; counter.label", "counter.describe({b: 1, a: 'x'})",
                       "Counter.create(3).label", "Object.keys(Object.getPrototypeOf(counter)).join()", "counter.incrementBy", "counter.missing()"] {
            print(script, "->", context.evaluateScript(script)!)
        }
        print("native", counter.count, (context.objectForKeyedSubscript("counter")?.toObject() as? Counter) === counter)

        let dictionary = context.evaluateScript("({name: 'n', list: [1, 2], on: true, when: new Date(0)})")!.toDictionary()!
        print("dictionary", dictionary["name"] as? String ?? "-", dictionary["list"] as? [Int] ?? [], dictionary["on"] as? Bool ?? false,
              (dictionary["when"] as? Date)?.timeIntervalSince1970 ?? -1)
        let point = JSValue(point: CGPoint(x: 1, y: 2), in: context)!.toPoint()
        print("point", point.x, point.y, JSValue(newErrorFromMessage: "oops", in: context)!)
        print("call", context.evaluateScript("(a, b) => a + b")!.call(withArguments: [1, "z"])!)
        print("construct", context.objectForKeyedSubscript("Array")!.construct(withArguments: [3])!.forProperty("length")!)

        // Encoding by way of JSON, as many apps do.
        struct Item: Codable { var id: Int; var tags: [String] }
        let json = String(decoding: try! JSONEncoder().encode([Item(id: 1, tags: ["a", "b"])]), as: UTF8.self)
        context.setObject(json, forKeyedSubscript: "json" as NSString)
        let back = context.evaluateScript("JSON.stringify(JSON.parse(json).map(i => ({id: i.id + 1, tags: i.tags.concat('c')})))")!.toString()!
        print("codable", (try? JSONDecoder().decode([Item].self, from: Data(back.utf8)))?.first?.tags ?? [])

        // A promise, met by a continuation.
        let answer: String = await withCheckedContinuation { continuation in
            let done: @convention(block) (JSValue) -> Void = { continuation.resume(returning: $0.toString()) }
            context.evaluateScript("(async () => { await null; return 'resolved' })()")!
                .invokeMethod("then", withArguments: [JSValue(object: done, in: context)!])
        }
        print("await", answer)

        // The C API through the same context.
        let source = JSStringCreateWithUTF8CString("({}).x.y")
        defer { JSStringRelease(source) }
        var exception: JSValueRef?
        let value = JSEvaluateScript(context.jsGlobalContextRef, source, nil, nil, 1, &exception)
        print("C", value == nil, JSValue(jsValueRef: exception, in: context)!)

        await withTaskGroup(of: Int32.self) { group in
            for i in 0..<16 { group.addTask { JSContext()!.evaluateScript("let s = 0; for (let i = 0; i <= \(i); i++) s += i; s")!.toInt32() } }
            var total: Int32 = 0
            for await part in group { total += part }
            print("tasks", total)
        }
    }
}
