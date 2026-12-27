// SPDX-License-Identifier: MIT OR Apache-2.0
import Foundation
import Darwin

/// Who follows the default time zone: calendars and formatters, but not the system's and local ones.
func timeZones() {
    let system = TimeZone.current
    func name(_ zone: TimeZone?) -> String { zone == nil ? "none" : zone!.identifier == system.identifier ? "the system's" : zone!.identifier }
    func show(_ what: String) {
        print("time zones, \(what): current", name(.current), "updating", name(.autoupdatingCurrent), "default", name(NSTimeZone.default),
              "local", name(NSTimeZone.local), "system", name(NSTimeZone.system), "calendars", name(Calendar.current.timeZone),
              name(Calendar.autoupdatingCurrent.timeZone), name(Calendar(identifier: .gregorian).timeZone),
              name((NSCalendar.current as NSCalendar).timeZone), "formatter", name(DateFormatter().timeZone),
              "Core Foundation", name(CFTimeZoneCopyDefault() as TimeZone), name(CFTimeZoneCopySystem() as TimeZone))
    }
    let held = Calendar.current, updating = Calendar.autoupdatingCurrent
    show("at first")
    NSTimeZone.default = TimeZone(identifier: "Asia/Tokyo")!
    show("a default")
    print("time zones, held:", name(held.timeZone), name(updating.timeZone))
    NSTimeZone.resetSystemTimeZone()
    show("the system's read again")
    CFTimeZoneSetDefault(CFTimeZoneCreateWithName(nil, "Asia/Dubai" as CFString, true))
    show("a default by Core Foundation")
    setenv("TZ", "America/Lima", 1)
    show("another TZ")
    NSTimeZone.resetSystemTimeZone()
    show("another TZ, read")
    unsetenv("TZ")
    NSTimeZone.resetSystemTimeZone()
    NSTimeZone.default = TimeZone.current
    show("as it was")
}

@main
struct FoundationOverlayTest {
    static func main() throws {
        print("Foundation Swift overlay")
        let path = NSTemporaryDirectory() + "finch-foundation-overlay-\(getpid())"
        FileManager.default.createFile(atPath: path, contents: Data())
        defer { try? FileManager.default.removeItem(atPath: path) }

        let handle = FileHandle(forUpdatingAtPath: path)!
        try handle.write(contentsOf: Data("finch".utf8))
        let end = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        let first = try handle.read(upToCount: 2)!
        let rest = try handle.readToEnd()!
        handle.closeFile()
        print("file handle \(end) \(String(data: first, encoding: .utf8)!) \(String(data: rest, encoding: .utf8)!)")

        let cache = URLCache(memoryCapacity: 1234, diskCapacity: 5678, directory: nil)
        print("cache \(cache.memoryCapacity) \(cache.diskCapacity)")
        print("file scheme \(NSURLFileScheme)")

        let markdown = try NSAttributedString(markdown: "**bold**")
        print("markdown \(markdown.string) \(markdown.length) \(markdown.attributes(at: 0, effectiveRange: nil).count)")

        // inline-only Markdown keeps every space and newline, and starts no blocks
        for source in ["Hello ", "a  \nb", "x\n\n", " \n ", "`c` ", "a\\ ", "a\\\nb", "`a\nb`", "**a \nb** c", "# a\n- b\n\n> c",
                       "http://a.b/c\nd", "_a_ b", "*(x)* ", "[l](http://a.b) \n", "x\r\ny ", "~~a~~ \n~~b~~", "a \"q\" ", "&amp; "] {
            for syntax in [AttributedString.MarkdownParsingOptions.InterpretedSyntax.inlineOnlyPreservingWhitespace, .inlineOnly] {
                let text = try AttributedString(markdown: source, options: .init(interpretedSyntax: syntax))
                print("inline", source.debugDescription, text.runs.map { run in
                    "\(String(text[run.range].characters).debugDescription) \(run.inlinePresentationIntent?.rawValue ?? 0) \(run.link?.absoluteString ?? "-")"
                })
            }
        }
        for source in ["x \n ", "a \n\n b ", "`c` ", "é  "] {
            let text = try AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnly, appliesSourcePositionAttributes: true))
            print("positions", source.debugDescription, text.runs.map { run in
                run.markdownSourcePosition.map { "\($0.startLine).\($0.startColumn)-\($0.endLine).\($0.endColumn)" } ?? "-"
            })
        }
        print("localized", String(localized: "Hello ").debugDescription)

        for path in [IndexPath(), [4], [1, 0], [1, 2, 3]] {
            let object = path as NSIndexPath
            print("index path", object.length, (0..<object.length).map(object.index(atPosition:)), object as IndexPath == path)
        }

        timeZones()

        let archive = try NSKeyedArchiver.archivedData(
            withRootObject: [NSString(string: "red"), NSString(string: "blue")],
            requiringSecureCoding: true
        )
        let unarchiver = try NSKeyedUnarchiver(forReadingFrom: archive)
        unarchiver.requiresSecureCoding = true
        let decoded = unarchiver.decodeArrayOfObjects(ofClass: NSString.self, forKey: NSKeyedArchiveRootObjectKey) ?? []
        unarchiver.finishDecoding()
        print("decoded \(decoded.map { $0 as String }.joined(separator: ","))")
    }
}
