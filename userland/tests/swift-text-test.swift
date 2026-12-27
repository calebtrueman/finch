// SPDX-License-Identifier: MIT OR Apache-2.0
// finch-swift-text-test: localization values' coding, inflection calls, Markdown into
// attributed strings, presentation intents and parsing options as their Objective-C
// classes, and WebSocket messages with completion handlers. For the diff between Apple's
// Foundation and Finch's.
import Foundation

/// Without the program's folder and the sandbox's token for it.
func tidy(_ s: String) -> String {
    s.replacingOccurrences(of: #","sandboxExtensionToken":"[^"]*""#, with: "", options: .regularExpression)
        .replacingOccurrences(of: Bundle.main.bundleURL.absoluteString, with: "MAIN")
}
func json<T: Encodable>(_ v: T) -> String {
    let e = JSONEncoder()
    e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    do { return String(decoding: try e.encode(v), as: UTF8.self) } catch { return "\(error)" }
}

func value(_ what: String, _ v: String.LocalizationValue) {
    let s = json(v)
    print(what, tidy(s))
    do {
        let b = try JSONDecoder().decode(String.LocalizationValue.self, from: Data(s.utf8))
        print("  equal", b == v, String(localized: b), "|", String(localized: v))
    } catch { print("  back", type(of: error)) }
}
value("plain", "Hello")
value("percent", "100%")
value("string", "Hello \("Bob")")
value("numbers", "\(3) \(UInt(4)) \(2.5) \(Float(1.5)) \(Int8(-3)) \(UInt64(9))")
value("specifier", "\(3, specifier: "%03lld") \(2.5, specifier: "%.2f")")
value("placeholder", "\(placeholder: .int) \(placeholder: .object, specifier: "%2$@") \(placeholder: .double)")
value("format", "\(1234.5, format: .number.locale(Locale(identifier: "de_DE")))")
value("object", "\(NSString("obj"))")
value("resource", "\(LocalizedStringResource("k", defaultValue: "dflt \(2)", locale: Locale(identifier: "en_US")))")
value("attributed", "\(AttributedString("att"))")
value("date", "\(Date(timeIntervalSince1970: 0), format: .iso8601)")
let named: String.LocalizationValue = "a \(1) b \("x")"
print(named == "a \(1) b \("x")", named == "a \(2) b \("x")", named == "a \("1") b \("x")")
for s in ["{}", "\"x\"", "{\"key\":\"x\"}", "{\"key\":\"%lld\",\"arguments\":[]}"] {
    do { print(s, try JSONDecoder().decode(String.LocalizationValue.self, from: Data(s.utf8))) }
    catch let e as DecodingError { print(s, "\(e)".prefix(40)) } catch { print(s, error) }
}
let resource = LocalizedStringResource("key", defaultValue: "value \(5)", table: "T", locale: Locale(identifier: "en_US"), bundle: .main, comment: "c")
print(tidy(json(resource)))

// Inflection: text that asks for none is left alone.
let plain = AttributedString("three apple")
print(plain.inflected() == plain, plain.inflected(locale: Locale(identifier: "en_US")) == plain,
      plain.inflected(locale: Locale(identifier: "en_US"), userTermOfAddress: nil, inflectionConcepts: []) == plain)
var marked = AttributedString("x")
marked.foregroundTest = 1
print(marked.inflected() == marked, AttributedString().inflected() == AttributedString())
extension AttributedString { var foregroundTest: Int { get { 0 } set { self.link = URL(string: "a:b") } } }

// Markdown.
func runs(_ s: NSAttributedString) {
    s.enumerateAttributes(in: NSRange(location: 0, length: s.length)) { a, r, _ in
        print("  \(r.location)+\(r.length) \"\((s.string as NSString).substring(with: r))\"", a.keys.map(\.rawValue).sorted())
    }
}
let markdown = "# Title\n\nSome **bold** and [link](page) `code`\n\n- one\n- two"
do { runs(try NSAttributedString(markdown: markdown)) } catch { print(error) }
do { runs(try NSAttributedString(markdown: Data(markdown.utf8), options: .init(interpretedSyntax: .inlineOnly), baseURL: URL(string: "https://e.com/"))) } catch { print(error) }
let file = FileManager.default.temporaryDirectory.appendingPathComponent("finch-swift-text-\(getpid()).md")
try! Data("a *b*".utf8).write(to: file)
do { runs(try NSAttributedString(contentsOf: file, options: .init(interpretedSyntax: .full), baseURL: nil)) } catch { print(error) }
try! FileManager.default.removeItem(at: file)
do { runs(try NSAttributedString(contentsOf: file, options: .init(), baseURL: nil)) } catch { print((error as NSError).domain, (error as NSError).code) }

typealias Options = AttributedString.MarkdownParsingOptions
var options = Options(allowsExtendedAttributes: true, interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible, languageCode: "fr")
options.appliesSourcePositionAttributes = true
let no = options._bridgeToObjectiveC()
print(type(of: no), no.allowsExtendedAttributes, no.interpretedSyntax.rawValue, no.failurePolicy.rawValue, no.languageCode as Any, no.appliesSourcePositionAttributes)
let round = Options._unconditionallyBridgeFromObjectiveC(no)
print(round.allowsExtendedAttributes, round.interpretedSyntax, round.failurePolicy, round.languageCode as Any, round.appliesSourcePositionAttributes)
let none = Options()._bridgeToObjectiveC()
print(none.allowsExtendedAttributes, none.interpretedSyntax.rawValue, none.failurePolicy.rawValue, none.languageCode as Any)
let position = AttributedString.MarkdownSourcePosition(startLine: 1, startColumn: 2, endLine: 3, endColumn: 4)
let np = position._bridgeToObjectiveC()
print(np.startLine, np.startColumn, np.endLine, np.endColumn, AttributedString.MarkdownSourcePosition._unconditionallyBridgeFromObjectiveC(np) == position)

// Presentation intents.
let kinds: [PresentationIntent.Kind] = [.paragraph, .header(level: 2), .orderedList, .unorderedList, .listItem(ordinal: 3), .codeBlock(languageHint: "swift"), .codeBlock(languageHint: nil),
    .blockQuote, .thematicBreak, .table(columns: [.init(alignment: .left), .init(alignment: .right), .init(alignment: .center)]), .tableHeaderRow, .tableRow(rowIndex: 4), .tableCell(columnIndex: 5)]
for (i, k) in kinds.enumerated() {
    let p = PresentationIntent(k, identity: i + 1, parent: PresentationIntent(.blockQuote, identity: 99))
    let n = p._bridgeToObjectiveC()
    print(n.intentKind.rawValue, n.identity, n.parent?.identity as Any, n.ordinal, n.headerLevel, n.languageHint as Any, n.columnAlignments ?? [], n.column, n.row, n.columnCount,
          PresentationIntent._unconditionallyBridgeFromObjectiveC(n) == p)
}
var asked = AttributedString("p")
asked.presentationIntent = PresentationIntent(.paragraph, identity: 1)
let ns = NSAttributedString(asked)
print(type(of: ns.attribute(.presentationIntentAttributeName, at: 0, effectiveRange: nil)!), AttributedString(ns).presentationIntent == asked.presentationIntent)

// WebSocket messages: a socket that can't connect says so to both handlers.
let session = URLSession(configuration: .ephemeral)
let task = session.webSocketTask(with: URL(string: "ws://127.0.0.1:1/")!)
let done = DispatchGroup()
done.enter()
task.send(.string("x")) { e in print("send", (e as NSError?).map { "\($0.domain) \($0.code)" } ?? "none"); done.leave() }
_ = { task.resume() }()
print(done.wait(timeout: .now() + 10) == .success)
done.enter()
task.receive { r in
    switch r { case .success(let m): print(m); case .failure(let e): print("receive", (e as NSError).domain, (e as NSError).code) }
    done.leave()
}
print(done.wait(timeout: .now() + 10) == .success)
let messages: [URLSessionWebSocketTask.Message] = [.data(Data([1])), .string("s")]
print(messages)
