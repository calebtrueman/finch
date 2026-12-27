// SPDX-License-Identifier: MIT OR Apache-2.0
// What pasteboards detect, from Swift: patterns, values and metadata of a pasteboard and of
// its items, for text of all sorts, files, other data, several items and none, and the
// errors; compared with Apple's.
import AppKit
import DataDetection
import UniformTypeIdentifiers

typealias Values = NSPasteboard.DetectedValues

let all: [(String, PartialKeyPath<Values>)] = [
  ("web URL", \.probableWebURL), ("search", \.probableWebSearch), ("number", \.number), ("links", \.links), ("phones", \.phoneNumbers),
  ("emails", \.emailAddresses), ("addresses", \.postalAddresses), ("events", \.calendarEvents), ("parcels", \.shipmentTrackingNumbers),
  ("flights", \.flightNumbers), ("money", \.moneyAmounts),
]
let every = Set(all.map { $0.1 })

func names(_ paths: Set<PartialKeyPath<Values>>) -> String {
  "[\(all.filter { paths.contains($0.1) }.map { $0.0 }.joined(separator: ", "))] of \(paths.count)"
}

func show(_ v: Values) -> String {
  var s = "\(names(v.patterns)) \(v.probableWebURL.debugDescription) \(v.probableWebSearch.debugDescription) \(v.number.map { "\($0)" } ?? "-")"
  for l in v.links { s += " link \(l.matchedString) \(l.url)" }
  for p in v.phoneNumbers { s += " phone \(p.matchedString) \(p.phoneNumber) \(p.label ?? "-")" }
  for e in v.emailAddresses { s += " email \(e.matchedString) \(e.emailAddress) \(e.label ?? "-")" }
  for a in v.postalAddresses { s += " address \(a.matchedString) \([a.street, a.city, a.state, a.postalCode, a.country].map { $0 ?? "-" })" }
  for e in v.calendarEvents { s += " event \(e.matchedString) \(e.isAllDay) \(e.startDate?.description ?? "-") \(e.endDate?.description ?? "-")" }
  for p in v.shipmentTrackingNumbers { s += " parcel \(p.matchedString) \(p.carrier) \(p.trackingNumber)" }
  for f in v.flightNumbers { s += " flight \(f.matchedString) \(f.airline) \(f.flightNumber)" }
  for m in v.moneyAmounts { s += " money \(m.matchedString) \(m.currency) \(m.amount)" }
  return s
}

func attempt(_ what: String, _ body: () async throws -> Any) async {
  do { print("  \(what): \(try await body())") } catch let error as NSError {
    let under = error.userInfo[NSUnderlyingErrorKey] as? NSError
    print("  \(what): \(error.domain) \(error.code) \(error.userInfo[NSDebugDescriptionErrorKey] ?? "") under \(under?.domain ?? "-") \(under?.code ?? 0)")
  }
}

@main struct Test {
  @MainActor static func main() async {
    print(String(cString: class_getImageName(NSPasteboard.self)!))
    _ = NSApplication.shared
    let board = NSPasteboard(name: .init("finch-detection-\(getpid())"))
    let one: Set<PartialKeyPath<Values>> = [\.links, \.number]

    print("== empty")
    board.clearContents()
    await attempt("patterns") { names(try await board.detectedPatterns(for: every)) }
    await attempt("values") { show(try await board.detectedValues(for: every)) }
    await attempt("no patterns") { show(try await board.detectedValues(for: [])) }
    await attempt("metadata") { try await board.detectedMetadata(for: [\.contentType]).metadataTypes.count }

    for text in [
      "see https://example.com/a and www.apple.com, thanks", "apple.com", "  https://apple.com  ", "john@example.com", "mailto:x@y.com",
      "work: jane@work.org mobile: 408-555-1212", "call 415-555-0100", "415-555-0100", "hello world", "two\nlines", "", "  ", "5 apple.com",
      "1 Infinite Loop, Cupertino, CA 95014", "March 5, 2031 at 3pm", "2031-03-05", "UA 0400", "$1,234.56 and 20 euros", "9400 1118 9922 3333 4444 55",
    ] {
      print("== \(text.debugDescription)")
      board.clearContents()
      board.setString(text, forType: .string)
      await attempt("patterns") { names(try await board.detectedPatterns(for: every)) }
      await attempt("values") { show(try await board.detectedValues(for: every)) }
      let item = board.pasteboardItems![0]
      await attempt("item's patterns") { names(try await item.detectedPatterns(for: one)) }
      await attempt("item's values") { show(try await item.detectedValues(for: one)) }
      await attempt("no patterns") { names(try await board.detectedPatterns(for: [])) }
      await attempt("metadata") { try await board.detectedMetadata(for: [\.contentType]).metadataTypes.count }
    }

    print("== numbers")
    for text in [
      "42", " 1,234.5 ", "-7", "3e4", "1.2.3", ".5", "5.", "-", "1 234", "1,23,4", "(42)", "hello 42", "１２", "٤٢", "+5", "5e", "1E3", "1e400",
      "-1e400", "- 5", "5-", "1,", "1,,2", "\u{a0}5", "\n5", "\t6 a", "NaN", "inf", "-.5", "−5", "12:30", "1/2", "007", "5\n6", "1.234,5", "0x10",
      "12%", "42 km", "100000000000000000000", "1e-3", "1e+3", "1e,3", "--5", ",5", ".", "5..", "1.,2",
    ] {
      board.clearContents()
      board.setString(text, forType: .string)
      await attempt(text.debugDescription) { try await board.detectedValues(for: [\.number]).number.map { "\($0)" } ?? "none" }
    }

    print("== a value printed")
    board.clearContents()
    board.setString("apple.com", forType: .string)
    await attempt("values") { try await board.detectedValues(for: [\.probableWebURL]) }

    print("== other contents")
    func contents(_ what: String, _ fill: () -> Void) async {
      board.clearContents()
      fill()
      await attempt(what) { show(try await board.detectedValues(for: every)) }
      await attempt("  its metadata") {
        let m = try await board.detectedMetadata(for: [\.contentType])
        return "\(m.contentType?.identifier ?? "-") \(m.metadataTypes.count) \(m.metadataTypes.contains(\.contentType))"
      }
      await attempt("  no metadata") { try await board.detectedMetadata(for: []).metadataTypes.count }
    }
    await contents("a picture") { board.setData(Data([1]), forType: .png) }
    await contents("a URL") { board.setString("https://a.b/x", forType: .URL) }
    await contents("HTML") { board.setString("<b>apple.com</b>", forType: .html) }
    await contents("a file") { board.writeObjects([URL(fileURLWithPath: "/etc/hosts") as NSURL]) }
    await contents("a folder") { board.writeObjects([URL(fileURLWithPath: "/usr") as NSURL]) }
    await contents("a missing file") { board.writeObjects([URL(fileURLWithPath: "/nonexistent/x.png") as NSURL]) }
    await contents("three strings") { board.writeObjects(["a.com", "b.com 5", "7"].map { $0 as NSString }) }
    for item in board.pasteboardItems! { await attempt("  item") { show(try await item.detectedValues(for: every)) } }
    await contents("a folder and a string") { board.writeObjects([URL(fileURLWithPath: "/usr") as NSURL, "5" as NSString]) }
    for item in board.pasteboardItems! {
      await attempt("  item") { show(try await item.detectedValues(for: every)) }
      await attempt("  item's metadata") { try await item.detectedMetadata(for: [\.contentType]).contentType?.identifier ?? "-" }
    }

    print("== an item on no pasteboard")
    let item = NSPasteboardItem()
    item.setString("apple.com", forType: .string)
    await attempt("values") { show(try await item.detectedValues(for: every)) }
    await attempt("patterns") { names(try await item.detectedPatterns(for: [])) }
    await attempt("metadata") { try await item.detectedMetadata(for: [\.contentType]).metadataTypes.count }
    board.releaseGlobally()
  }
}
