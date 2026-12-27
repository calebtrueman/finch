// SPDX-License-Identifier: MIT OR Apache-2.0
//
// AttributedTextSelection, to Apple's interface: the selected places of an attributed string,
// with the attributes typed text gets, and edits of a string that keep a selection in place.
// Indices that aren't of the text (it was edited without the selection) select its end.

public import Foundation
public import SwiftUICore

@available(macOS 26.0, *)
public struct AttributedTextSelection: Equatable, Sendable {
    @frozen
    public enum Indices: Equatable, Sendable {
        case insertionPoint(AttributedString.Index)
        case ranges(RangeSet<AttributedString.Index>)
    }

    enum TypingAttributes: Equatable {
        /// Those of the text beside the selection.
        case implicit
        case explicit(AttributeContainer)
    }

    /// Nil for the end of whatever text it is of.
    var lastIndices: Indices?
    var typingAttributes = TypingAttributes.implicit
    var affinity = TextSelectionAffinity.automatic

    public init() {}
}

@available(macOS 26.0, *)
extension AttributedTextSelection {
    public init(insertionPoint: AttributedString.Index, typingAttributes: AttributeContainer? = nil) {
        lastIndices = .insertionPoint(insertionPoint)
        if let typingAttributes { self.typingAttributes = .explicit(typingAttributes) }
    }

    public init(ranges: RangeSet<AttributedString.Index>) { lastIndices = .ranges(ranges) }

    public init(range: Range<AttributedString.Index>) {
        lastIndices = range.isEmpty ? .insertionPoint(range.lowerBound) : .ranges(RangeSet(range))
    }

    public func indices(in text: AttributedString) -> AttributedTextSelection.Indices {
        switch lastIndices {
        case let .insertionPoint(index)? where index.isValid(within: text): .insertionPoint(index)
        case let .ranges(ranges)? where ranges.isValid(within: text): .ranges(ranges)
        default: .insertionPoint(text.endIndex)
        }
    }

    public func affinity(in text: AttributedString) -> TextSelectionAffinity { affinity }

    /// What typed text gets: the attributes asked for, or those of the first selected
    /// character, or of the one before the insertion point.
    public func typingAttributes(in text: AttributedString) -> AttributeContainer {
        if case let .explicit(attributes) = typingAttributes { return attributes }
        guard text.startIndex < text.endIndex else { return AttributeContainer() }
        let place: AttributedString.Index
        switch indices(in: text) {
        case let .insertionPoint(index):
            place = index == text.startIndex ? index : text.index(beforeCharacter: index)
        case let .ranges(ranges):
            place = ranges.ranges.first?.lowerBound ?? text.index(beforeCharacter: text.endIndex)
        }
        return text.runs[place].attributes
    }

    /// The attributes of each run selected.
    public func attributes(in text: AttributedString) -> AttributedTextSelection.Attributes<AttributedString> {
        switch indices(in: text) {
        case .insertionPoint: Attributes(containers: [typingAttributes(in: text)])
        case let .ranges(ranges): Attributes(containers: ranges.ranges.flatMap { text[$0].runs.map(\.attributes) })
        }
    }

    public struct Attributes<Text>: Sequence {
        var containers: [AttributeContainer]

        public func makeIterator() -> some IteratorProtocol<AttributeContainer> { containers.makeIterator() }

        public subscript<K>(type: KeyPath<AttributeDynamicLookup, K>) -> some Sequence<K.Value?>
            where K: AttributedStringKey, K.Value: Sendable { self[K.self] }

        /// One attribute's values, each once for the runs beside each other that have it.
        public subscript<K>(type: K.Type) -> some Sequence<K.Value?> where K: AttributedStringKey, K.Value: Sendable {
            containers.reduce(into: [K.Value?]()) { values, container in
                let value = container[K.self]
                if values.isEmpty || values[values.count - 1] != value { values.append(value) }
            }
        }
    }
}

@available(macOS 26.0, *) extension AttributedTextSelection.Attributes: Sendable {}

@available(macOS 26.0, *)
extension AttributedString {
    fileprivate func index(beforeCharacter index: Index) -> Index { characters.index(before: index) }

    /// Edits the text, and moves the selection with the characters it is of.
    public mutating func transform<E>(updating selection: inout AttributedTextSelection,
                                      body: (inout AttributedString) throws(E) -> Void) throws(E) where E: Error {
        switch selection.indices(in: self) {
        case let .insertionPoint(index):
            let moved = try transform(updating: index ..< index, body: body)
            guard let moved else { return selection = AttributedTextSelection() }
            selection.lastIndices = .insertionPoint(moved.lowerBound)
        case let .ranges(ranges) where ranges.isEmpty:
            try body(&self)
        case let .ranges(ranges):
            let moved = try transform(updating: Array(ranges.ranges), body: body)
            guard let moved else { return selection = AttributedTextSelection() }
            let kept = moved.filter { !$0.isEmpty }
            if kept.isEmpty, let first = moved.first {
                selection.lastIndices = .insertionPoint(first.lowerBound)
            } else {
                selection.lastIndices = .ranges(RangeSet(kept))
            }
        }
    }

    public subscript(selection: AttributedTextSelection) -> DiscontiguousAttributedSubstring {
        switch selection.indices(in: self) {
        case .insertionPoint: self[RangeSet<Index>()]
        case let .ranges(ranges): self[ranges]
        }
    }

    /// Changes the attributes of the text selected, or those typed at the insertion point.
    public mutating func transformAttributes<E>(in selection: inout AttributedTextSelection,
                                                body: (inout AttributeContainer) throws(E) -> Void) throws(E) where E: Error {
        guard case let .ranges(ranges) = selection.indices(in: self) else {
            var attributes = selection.typingAttributes(in: self)
            try body(&attributes)
            selection.typingAttributes = .explicit(attributes)
            return
        }
        // each range gets one set of attributes, changed from its first character's
        var changes: [(Range<Index>, AttributeContainer)] = []
        for range in ranges.ranges {
            var attributes = runs[range.lowerBound].attributes
            try body(&attributes)
            changes.append((range, attributes))
        }
        transform(updating: &selection) { text in
            for (range, attributes) in changes { text[range].setAttributes(attributes) }
        }
    }

    public mutating func replaceSelection(_ selection: inout AttributedTextSelection, withCharacters newContent: some Collection<Character>) {
        replaceSelection(&selection, with: AttributedString(String(newContent), attributes: selection.typingAttributes(in: self)))
    }

    /// Puts the content in place of the first range selected, and takes the others out.
    public mutating func replaceSelection(_ selection: inout AttributedTextSelection, with newContent: some AttributedStringProtocol) {
        let content = AttributedString(newContent[newContent.startIndex ..< newContent.endIndex]), length = content.characters.count
        let place: Int, isInsertion: Bool
        switch selection.indices(in: self) {
        case let .insertionPoint(index):
            isInsertion = true
            place = characters.distance(from: startIndex, to: index)
            insert(content, at: index)
        case let .ranges(ranges):
            let ranges = Array(ranges.ranges)
            isInsertion = ranges.isEmpty
            place = characters.distance(from: startIndex, to: ranges.first?.lowerBound ?? endIndex)
            // from the end, so that the places before stay
            let places = ranges.map { (characters.distance(from: startIndex, to: $0.lowerBound), characters[$0].count) }
            for (offset, count) in places.reversed() {
                let start = characters.index(startIndex, offsetBy: offset)
                removeSubrange(start ..< characters.index(start, offsetBy: count))
            }
            insert(content, at: characters.index(startIndex, offsetBy: place))
        }
        let start = characters.index(startIndex, offsetBy: place), end = characters.index(start, offsetBy: length)
        selection = isInsertion || length == 0 ? AttributedTextSelection(insertionPoint: end) : AttributedTextSelection(range: start ..< end)
    }
}
