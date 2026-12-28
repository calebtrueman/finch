// SPDX-License-Identifier: MIT OR Apache-2.0
// DataDetection: the match types and options, and what is found in text, of every kind but
// payment identifiers: where, how it is shown, what it holds, in strings, substrings and
// text beyond ASCII; compared with Apple's. A parcel's page is only said to be there: Apple's
// is on a server of Apple's, Finch's is the carrier's own. Apple's finds phone numbers only when some kind besides links and
// email addresses is asked for too, so payments are; Finch's doesn't need it.
import DataDetection
import Foundation
import ObjectiveC

/// (the VM's console drops some bytes of what isn't ASCII)
func ascii(_ text: some StringProtocol) -> String { text.unicodeScalars.map { $0.escaped(asASCII: true) }.joined() }

func report(_ text: some StringProtocol, _ types: DataDetector.MatchType = [.link, .emailAddress, .phoneNumber, .paymentIdentifier]) async {
  print("== \(ascii(text))")
  for await match in text.dataDetectorMatches(types) {
    let place = match.range.map { r in
      "\(ascii(String(text)[r])) at \(String(text).utf16.distance(from: String(text).startIndex, to: r.lowerBound))"
    } ?? "nowhere"
    print("  \(place), \(match.preferredHighlightStyle)")
    print("    \(match.details)")
  }
}

@main struct Test {
  static func main() async {
    // Which money "$" is depends on the region: the same one everywhere.
    if CommandLine.arguments.count == 1 {
      let words: [String] = [CommandLine.arguments[0], "-AppleLocale", "en_US"]
      var arguments: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) }
      arguments.append(nil)
      execv(Bundle.main.executablePath!, &arguments)
      fatalError("not started again")
    }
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

    print("== other kinds")
    var dated = DataDetector.Options()
    dated.documentDate = Date(timeIntervalSince1970: 1_800_000_000)
    dated.documentTimeZone = TimeZone(identifier: "America/New_York")
    for text in [
      "Lunch March 5, 2031 at 3pm", "2031-03-05", "March 5-7, 2031", "tomorrow", "Friday at noon", "Mon Jan 6 2020 10:00 AM", "from 3 to 5 pm",
      "1 Infinite Loop, Cupertino, CA 95014", "Send it to 350 5th Ave, New York, NY 10118 please", "Cupertino, CA 95014",
      "AA 100 lands late", "flight UA 1234", "DL0400",
      "$5", "costs $1,234.56 now", "5 USD", "€20", "£3.50", "20 euros", "$5k", "$2 million", "$5 USD", "-5$", "$5m", "0 dollars", "$5 - $10",
      "1Z999AA10123456784", "9400 1118 9922 3333 4444 55", "fedex 123456789012", "UPS T1234567890", "123456789012", "441234567890", "phone: 123456789012",
      "5 km", "10in", "72 degrees", "5 oz", "3 m", "60 mph", "two cups", "one mile", "two degrees", "eleven miles", "100 sq ft", "1/2 cup", "0 km",
      "Pay $20 for 1Z999AA10123456784 by March 5, 2031 or call 415-555-0100, www.a.com",
    ] {
      print("== \(text)")
      for await match in text.dataDetectorMatches(.all, options: dated) {
        let place = match.range.map { "\(text[$0])" } ?? "nowhere"
        if case .shipmentTrackingNumber(let n) = match.details {
          print("  \(place), \(match.preferredHighlightStyle), \(n.carrier) \(n.trackingNumber) \(n.trackingURL != nil)")
        } else if case .measurement(let m) = match.details {
          print("  \(place), \(match.preferredHighlightStyle), \(m.value) \(m.possibleDimensions.map { "\(type(of: $0)) \($0.symbol)" })")
        } else {
          print("  \(place), \(match.preferredHighlightStyle)\n    \(match.details)")
        }
      }
    }
  }
}
