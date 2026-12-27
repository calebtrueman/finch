// SPDX-License-Identifier: MIT OR Apache-2.0
// DataDetection: the match types and options, and the links, email addresses and phone
// numbers found in text: where, how they are shown, what they hold, in strings, substrings
// and text beyond ASCII; compared with Apple's. The text has only those three kinds, as
// Finch finds no others. Apple's finds phone numbers only when some kind besides links and
// email addresses is asked for too, so payments are; Finch's doesn't need it.
import DataDetection
import Foundation
import ObjectiveC

func report(_ text: some StringProtocol, _ types: DataDetector.MatchType = [.link, .emailAddress, .phoneNumber, .paymentIdentifier]) async {
  print("== \(String(text).debugDescription)")
  for await match in text.dataDetectorMatches(types) {
    let place = match.range.map { r in
      "\(String(text)[r]) at \(String(text).utf16.distance(from: String(text).startIndex, to: r.lowerBound))"
    } ?? "nowhere"
    print("  \(place), \(match.preferredHighlightStyle)")
    print("    \(match.details)")
  }
}

@main struct Test {
  static func main() async {
    print(String(cString: class_getImageName(DDMatch.self)!))
    typealias T = DataDetector.MatchType
    for (name, type) in [
      ("link", T.link), ("email", .emailAddress), ("phone", .phoneNumber), ("postal", .postalAddress), ("calendar", .calendarEvent),
      ("money", .moneyAmount), ("measurement", .measurement), ("flight", .flightNumber), ("shipment", .shipmentTrackingNumber),
      ("payment", .paymentIdentifier), ("all", .all),
    ] { print(name, type.rawValue, T.all.contains(type)) }
    print(T.link, T(rawValue: 3) == [.link, .phoneNumber])
    var options = DataDetector.Options()
    dump(options)
    options.documentDate = Date(timeIntervalSince1970: 0)
    options.documentTimeZone = TimeZone(identifier: "UTC")
    options.documentLanguageCode = .french
    options.documentRegion = .canada
    print(options)
    typealias Style = DataDetector.Match.HighlightStyle
    print(Style.hidden == .hidden, Style.url == .regular, Style.regular)
    for name in [
      "DDMatch", "DDMatchLink", "DDMatchPhoneNumber", "DDMatchEmailAddress", "DDMatchPostalAddress", "DDMatchCalendarEvent",
      "DDMatchShipmentTrackingNumber", "DDMatchFlightNumber", "DDMatchMoneyAmount",
    ] { print(name, class_getSuperclass(NSClassFromString(name)).map { "\($0)" } ?? "missing") }

    await report("Visit https://example.com/a?b=c or www.apple.com or apple.com/x")
    await report("mail john@example.com, work: jane.doe@work.org or mailto:x@y.com")
    await report("call (408) 555-1212 or +1 408 555 1212 home: 415-555-0100 tel:408-555-1212")
    await report("ftp://a.b/c file:///tmp/x x-custom://foo")
    await report("www.a.com:80/x http://user:pw@h.com/ <http://a.com> http://localhost:8080/x")
    await report("a@b.co.uk. first.last+tag@sub.example.com! a.b@c user@localhost")
    await report("MAILTO:a@b.com A.COM http://a.com/?q=1&b=2#f")
    await report("foo.com,bar.org news.com's example.md 192.168.0.1")
    await report("nothing here at all")
    await report("")
    await report("é😀 a@b.com and https://x.com/é")
    await report("skip www.a.com then www.b.com".dropFirst(5))
    await report("a@b.com www.c.com 415-555-0100", .link)
    await report("a@b.com www.c.com 415-555-0100", .emailAddress)
    await report("a@b.com www.c.com 415-555-0100", [.phoneNumber, .paymentIdentifier])
    await report("a@b.com www.c.com 415-555-0100", [])

    for label in [
      "home", "Home", "WORK", "mobile", "cell", "cellular", "fax", "home fax", "work fax", "phone", "tel", "telephone", "office", "main",
      "other", "pager", "iphone", "email", "school", "m", "h", "w", "c", "p", "t", "f", "o", "direct", "toll free", "mobile phone",
      "home phone", "cell phone", "office fax",
    ] {
      for text in ["zz \(label): 415-555-0100", "zz \(label) 415-555-0100"] {
        for await match in text.dataDetectorMatches([.phoneNumber, .paymentIdentifier]) {
          if case .phoneNumber(let p) = match.details { print("\(text): \(p.label ?? "no label")") }
        }
      }
    }
    for label in ["home", "work", "office", "other", "email", "e-mail", "mobile", "school", "personal"] {
      for await match in "zz \(label): a@b.com".dataDetectorMatches(.emailAddress) {
        if case .emailAddress(let e) = match.details { print("\(label): \(e.label ?? "no label")") }
      }
    }
  }
}
