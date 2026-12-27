// SPDX-License-Identifier: MIT OR Apache-2.0
// AttributedString.MarkdownSourcePosition: Apple's Foundation declares it
// beside its Markdown parser (not part of swift-foundation). Finch's has the
// public API of Apple's (the SDK's Foundation.swiftinterface) and the offsets
// swift-foundation's NSRange(_:in:) reads.

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension AttributedString {
    public struct MarkdownSourcePosition: Hashable, Codable, Sendable {
        public let startLine: Int
        public let startColumn: Int
        public let endLine: Int
        public let endColumn: Int

        /// Offsets of a position in the Markdown source, when the parser
        /// recorded them.
        internal struct Offsets: Hashable, Sendable {
            var utf8: Int
            var utf16: Int
            var utf8NextCodePoint: Int
            var utf16CurrentCodePointLength: Int
        }
        internal var startOffsets: Offsets? { nil }
        internal var endOffsets: Offsets? { nil }

        public init(startLine: Int, startColumn: Int, endLine: Int, endColumn: Int) {
            self.startLine = startLine
            self.startColumn = startColumn
            self.endLine = endLine
            self.endColumn = endColumn
        }

        private enum CodingKeys: String, CodingKey {
            case startLine, startColumn, endLine, endColumn
        }

        /// The offsets of the (1-based, inclusive) line and UTF-8 column
        /// bounds within `text`.
        internal func calculateOffsets<S: StringProtocol>(within text: S) -> (start: Offsets, end: Offsets)? {
            func offsets(line: Int, column: Int) -> Offsets? {
                var currentLine = 1
                var utf8 = 0
                var utf16 = 0
                var lineStartUTF8 = 0
                for scalar in text.unicodeScalars {
                    if currentLine == line && utf8 - lineStartUTF8 + 1 >= column {
                        break
                    }
                    let u8 = UTF8.width(scalar)
                    utf8 += u8
                    utf16 += UTF16.width(scalar)
                    if scalar == "\n" {
                        currentLine += 1
                        lineStartUTF8 = utf8
                    }
                }
                guard currentLine == line else { return nil }
                // The code point containing the column, and where the next one starts.
                var next = utf8
                var length = 0
                var seen = 0
                for scalar in text.unicodeScalars {
                    let u8 = UTF8.width(scalar)
                    if seen + u8 > utf8 {
                        next = seen + u8
                        length = UTF16.width(scalar)
                        break
                    }
                    seen += u8
                }
                return Offsets(utf8: utf8, utf16: utf16, utf8NextCodePoint: next,
                               utf16CurrentCodePointLength: length)
            }
            guard let start = offsets(line: startLine, column: startColumn),
                  let end = offsets(line: endLine, column: endColumn) else { return nil }
            return (start, end)
        }
    }
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension AttributedString.MarkdownSourcePosition: _ObjectiveCBridgeable {
    public func _bridgeToObjectiveC() -> __NSAttributedStringMarkdownSourcePosition {
        __NSAttributedStringMarkdownSourcePosition(startLine: startLine, startColumn: startColumn, endLine: endLine, endColumn: endColumn)
    }
    public static func _forceBridgeFromObjectiveC(_ source: __NSAttributedStringMarkdownSourcePosition, result: inout AttributedString.MarkdownSourcePosition?) {
        result = .init(startLine: source.startLine, startColumn: source.startColumn, endLine: source.endLine, endColumn: source.endColumn)
    }
    public static func _conditionallyBridgeFromObjectiveC(_ source: __NSAttributedStringMarkdownSourcePosition, result: inout AttributedString.MarkdownSourcePosition?) -> Bool {
        _forceBridgeFromObjectiveC(source, result: &result)
        return result != nil
    }
    public static func _unconditionallyBridgeFromObjectiveC(_ source: __NSAttributedStringMarkdownSourcePosition?) -> AttributedString.MarkdownSourcePosition {
        var result: AttributedString.MarkdownSourcePosition?
        _forceBridgeFromObjectiveC(source!, result: &result)
        return result!
    }
}

@available(macOS 12, iOS 15, tvOS 15, watchOS 8, *)
extension AttributedString.MarkdownParsingOptions: _ObjectiveCBridgeable {
    @_semantics("convertToObjectiveC") public func _bridgeToObjectiveC() -> __NSAttributedStringMarkdownParsingOptions {
        let o = __NSAttributedStringMarkdownParsingOptions()
        o.allowsExtendedAttributes = allowsExtendedAttributes
        o.interpretedSyntax = .init(rawValue: interpretedSyntax._finchRawValue)!
        o.failurePolicy = .init(rawValue: failurePolicy == .throwError ? 0 : 1)!
        o.languageCode = languageCode
        o.appliesSourcePositionAttributes = appliesSourcePositionAttributes
        return o
    }
    public static func _forceBridgeFromObjectiveC(_ source: __NSAttributedStringMarkdownParsingOptions, result: inout AttributedString.MarkdownParsingOptions?) {
        var o = AttributedString.MarkdownParsingOptions()
        o.allowsExtendedAttributes = source.allowsExtendedAttributes
        o.interpretedSyntax = source.interpretedSyntax == .inlineOnly ? .inlineOnly
            : source.interpretedSyntax == .inlineOnlyPreservingWhitespace ? .inlineOnlyPreservingWhitespace : .full
        o.failurePolicy = source.failurePolicy.rawValue == 0 ? .throwError : .returnPartiallyParsedIfPossible
        o.languageCode = source.languageCode
        o.appliesSourcePositionAttributes = source.appliesSourcePositionAttributes
        result = o
    }
    public static func _conditionallyBridgeFromObjectiveC(_ source: __NSAttributedStringMarkdownParsingOptions, result: inout AttributedString.MarkdownParsingOptions?) -> Bool {
        _forceBridgeFromObjectiveC(source, result: &result)
        return result != nil
    }
    public static func _unconditionallyBridgeFromObjectiveC(_ source: __NSAttributedStringMarkdownParsingOptions?) -> AttributedString.MarkdownParsingOptions {
        var result: AttributedString.MarkdownParsingOptions?
        _forceBridgeFromObjectiveC(source!, result: &result)
        return result!
    }
}

@available(macOS 12, iOS 15, tvOS 15, watchOS 8, *)
extension AttributedString.MarkdownParsingOptions.InterpretedSyntax {
    fileprivate var _finchRawValue: Int {
        switch self {
        case .full: return 0
        case .inlineOnly: return 1
        case .inlineOnlyPreservingWhitespace: return 2
        @unknown default: return 0
        }
    }
}

@available(macOS 12, iOS 15, tvOS 15, watchOS 8, *)
extension NSAttributedString {
    public convenience init(contentsOf url: URL, options: AttributedString.MarkdownParsingOptions = .init(), baseURL: URL? = nil) throws {
        try self.init(__contentsOfMarkdownFileAt: url, options: options._bridgeToObjectiveC(), baseURL: baseURL)
    }
    public convenience init(markdown: Data, options: AttributedString.MarkdownParsingOptions = .init(), baseURL: URL? = nil) throws {
        try self.init(__markdown: markdown, options: options._bridgeToObjectiveC(), baseURL: baseURL)
    }
}
