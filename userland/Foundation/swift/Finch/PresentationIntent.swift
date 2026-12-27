// SPDX-License-Identifier: MIT OR Apache-2.0
// PresentationIntent (block structure of Markdown-derived text), with the
// API of Apple's Foundation (the SDK's Foundation.swiftinterface). Apple keeps
// it in Foundation's private half; swift-foundation's attribute scopes refer
// to it. Finch's own implementation.

@available(macOS 12, iOS 15, watchOS 8, tvOS 15, *)
public struct PresentationIntent: Hashable, Codable, CustomDebugStringConvertible, Sendable {
    /// Innermost first, as Apple's: components[0] is the block itself and
    /// the rest are its ancestors.
    public var components: [IntentType]

    public var count: Int { components.count }

    public var debugDescription: String {
        "[\(components.map(\.debugDescription).joined(separator: ", "))]"
    }

    public enum Kind: Hashable, Codable, CustomDebugStringConvertible, Sendable {
        case paragraph
        case header(level: Int)
        case orderedList
        case unorderedList
        case listItem(ordinal: Int)
        case codeBlock(languageHint: String?)
        case blockQuote
        case thematicBreak
        case table(columns: [TableColumn])
        case tableHeaderRow
        case tableRow(rowIndex: Int)
        case tableCell(columnIndex: Int)

        public var debugDescription: String {
            switch self {
            case .paragraph: return "paragraph"
            case .header(let level): return "header \(level)"
            case .orderedList: return "orderedList"
            case .unorderedList: return "unorderedList"
            case .listItem(let ordinal): return "listItem \(ordinal)"
            case .codeBlock(let hint): return "codeBlock '\(hint ?? "")'"
            case .blockQuote: return "blockQuote"
            case .thematicBreak: return "thematicBreak"
            case .table(let columns): return "table \(columns.map { $0.alignment.rawValue })"
            case .tableHeaderRow: return "tableHeaderRow"
            case .tableRow(let row): return "tableRow \(row)"
            case .tableCell(let column): return "tableCell \(column)"
            }
        }
    }

    public struct TableColumn: Hashable, Codable, Sendable {
        public enum Alignment: Int, Hashable, Codable, Sendable {
            case left, center, right
        }
        public var alignment: Alignment
        public init(alignment: Alignment) { self.alignment = alignment }
    }

    public struct IntentType: Hashable, Codable, CustomDebugStringConvertible, Sendable {
        public var kind: Kind
        public var identity: Int
        public var debugDescription: String { "\(kind.debugDescription) (id \(identity))" }
    }

    public init(_ kind: Kind, identity: Int, parent: PresentationIntent? = nil) {
        components = [IntentType(kind: kind, identity: identity)] + (parent?.components ?? [])
    }

    public init(types: [IntentType]) {
        components = types
    }

    public var isValid: Bool {
        Set(components.map(\.identity)).count == components.count
    }

    public var indentationLevel: Int {
        components.reduce(0) { level, component in
            switch component.kind {
            case .orderedList, .unorderedList, .blockQuote: return level + 1
            default: return level
            }
        }
    }
}

@available(macOS 12, iOS 15, tvOS 15, watchOS 8, *)
extension PresentationIntent: _ObjectiveCBridgeable {
    public static func _getObjectiveCType() -> Any.Type { __NSPresentationIntent.self }
    @_semantics("convertToObjectiveC") public func _bridgeToObjectiveC() -> __NSPresentationIntent {
        // (the outermost block first, each the parent of the next)
        var intent: __NSPresentationIntent?
        for c in components.reversed() {
            switch c.kind {
            case .paragraph: intent = .paragraphIntent(withIdentity: c.identity, nestedInside: intent)
            case .header(let level): intent = .headerIntent(withIdentity: c.identity, level: level, nestedInside: intent)
            case .orderedList: intent = .orderedListIntent(withIdentity: c.identity, nestedInside: intent)
            case .unorderedList: intent = .unorderedListIntent(withIdentity: c.identity, nestedInside: intent)
            case .listItem(let ordinal): intent = .listItemIntent(withIdentity: c.identity, ordinal: ordinal, nestedInside: intent)
            case .codeBlock(let hint): intent = .codeBlockIntent(withIdentity: c.identity, languageHint: hint, nestedInside: intent)
            case .blockQuote: intent = .blockQuoteIntent(withIdentity: c.identity, nestedInside: intent)
            case .thematicBreak: intent = .thematicBreak(withIdentity: c.identity, nestedInside: intent)
            case .table(let columns):
                intent = .tableIntent(withIdentity: c.identity, columnCount: columns.count,
                                      alignments: columns.map { NSNumber(value: $0.alignment.rawValue) }, nestedInside: intent)
            case .tableHeaderRow: intent = .tableHeaderRowIntent(withIdentity: c.identity, nestedInside: intent)
            case .tableRow(let row): intent = .tableRowIntent(withIdentity: c.identity, row: row, nestedInside: intent)
            case .tableCell(let column): intent = .tableCellIntent(withIdentity: c.identity, column: column, nestedInside: intent)
            }
        }
        guard let intent else { fatalError("Unexpectedly empty intent") }
        return intent
    }
    public static func _forceBridgeFromObjectiveC(_ source: __NSPresentationIntent, result: inout PresentationIntent?) {
        var types: [IntentType] = []
        var next: __NSPresentationIntent? = source
        while let i = next {
            let kind: Kind
            switch i.intentKind {
            case .header: kind = .header(level: i.headerLevel)
            case .orderedList: kind = .orderedList
            case .unorderedList: kind = .unorderedList
            case .listItem: kind = .listItem(ordinal: i.ordinal)
            case .codeBlock: kind = .codeBlock(languageHint: i.languageHint)
            case .blockQuote: kind = .blockQuote
            case .thematicBreak: kind = .thematicBreak
            case .table: kind = .table(columns: (i.columnAlignments ?? []).map { .init(alignment: .init(rawValue: $0.intValue) ?? .left) })
            case .tableHeaderRow: kind = .tableHeaderRow
            case .tableRow: kind = .tableRow(rowIndex: i.row)
            case .tableCell: kind = .tableCell(columnIndex: i.column)
            default: kind = .paragraph
            }
            types.append(IntentType(kind: kind, identity: i.identity))
            next = i.parent
        }
        result = PresentationIntent(types: types)
    }
    public static func _conditionallyBridgeFromObjectiveC(_ source: __NSPresentationIntent, result: inout PresentationIntent?) -> Bool {
        _forceBridgeFromObjectiveC(source, result: &result)
        return result != nil
    }
    public static func _unconditionallyBridgeFromObjectiveC(_ source: __NSPresentationIntent?) -> PresentationIntent {
        var result: PresentationIntent?
        _forceBridgeFromObjectiveC(source!, result: &result)
        return result!
    }
}
