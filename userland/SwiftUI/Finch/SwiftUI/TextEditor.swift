// SPDX-License-Identifier: MIT OR Apache-2.0
//
// TextEditor, backed by an AppKit text view so selection, typing, and scrolling use the
// system's normal text editing behavior.

import AppKit
import UIFoundation_Private
public import Foundation
public import SwiftUICore

@available(OpenSwiftUI_v4_0, *)
@MainActor
@preconcurrency
public struct TextEditor: View {
    private var text: _FinchEditedText
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\._finchTextEditorStyle) private var style
    @Environment(\._finchTextFormatting) private var formatting

    public init(text: Binding<String>) {
        self.text = .plain(text, selection: nil)
    }

    @available(macOS 15.0, *)
    public init(text: Binding<String>, selection: Binding<TextSelection?>) {
        self.text = .plain(text, selection: selection)
    }

    @available(macOS 26.0, *)
    public init(text: Binding<AttributedString>, selection: Binding<AttributedTextSelection>? = nil) {
        self.text = .attributed(_FinchAttributedText(text: text, selection: selection))
    }

    public var body: some View {
        style.makeStyledBody(TextEditorStyleConfiguration(editor: _FinchTextEditor(text: text, formatting: formatting, isEnabled: isEnabled)))
    }
}

// MARK: - Styles

/// The editor, for a style to draw something around.
@available(macOS 14.0, *)
public struct TextEditorStyleConfiguration {
    var editor: _FinchTextEditor
}

@available(*, unavailable) extension TextEditorStyleConfiguration: Sendable {}

@available(macOS 14.0, *)
@preconcurrency
@MainActor
public protocol TextEditorStyle {
    associatedtype Body: View
    @ViewBuilder @MainActor @preconcurrency func makeBody(configuration: Self.Configuration) -> Self.Body
    typealias Configuration = TextEditorStyleConfiguration
}

@available(macOS 14.0, *)
@MainActor
@preconcurrency
public struct AutomaticTextEditorStyle: TextEditorStyle {
    @MainActor
    @preconcurrency
    public func makeBody(configuration: AutomaticTextEditorStyle.Configuration) -> AutomaticTextEditorStyle.Body {
        Body(configuration: configuration)
    }

    @MainActor @preconcurrency public init() {}

    @MainActor
    @preconcurrency
    public struct Body: View {
        var configuration: TextEditorStyleConfiguration
        @MainActor @preconcurrency public var body: some View { configuration.editor }
    }
}

@available(macOS 14.0, *)
public struct PlainTextEditorStyle: TextEditorStyle {
    @MainActor
    @preconcurrency
    public func makeBody(configuration: PlainTextEditorStyle.Configuration) -> some View { configuration.editor }

    public init() {}
}

@available(macOS 14.0, *)
extension TextEditorStyle where Self == AutomaticTextEditorStyle {
    @MainActor @preconcurrency public static var automatic: AutomaticTextEditorStyle { .init() }
}

@available(macOS 14.0, *)
extension TextEditorStyle where Self == PlainTextEditorStyle {
    @MainActor @preconcurrency public static var plain: PlainTextEditorStyle { .init() }
}

extension TextEditorStyle {
    func makeStyledBody(_ configuration: TextEditorStyleConfiguration) -> AnyView { AnyView(makeBody(configuration: configuration)) }
}

private struct _FinchTextEditorStyleKey: EnvironmentKey {
    static var defaultValue: any TextEditorStyle { MainActor.assumeIsolated { AutomaticTextEditorStyle() } }
}

extension EnvironmentValues {
    var _finchTextEditorStyle: any TextEditorStyle {
        get { self[_FinchTextEditorStyleKey.self] }
        set { self[_FinchTextEditorStyleKey.self] = newValue }
    }
}

@available(macOS 14.0, *)
extension View {
    nonisolated public func textEditorStyle(_ style: some TextEditorStyle) -> some View { environment(\._finchTextEditorStyle, style) }
}

/// What an editor edits, and where its selection is kept.
enum _FinchEditedText {
    case plain(Binding<String>, selection: Binding<TextSelection?>?)
    case attributed(any _FinchAttributedEditing)

    @MainActor var string: String {
        switch self {
        case let .plain(text, _): text.wrappedValue
        case let .attributed(text): String(text.value.characters)
        }
    }
}

/// An attributed text's binding, and its selection's, which came in a later macOS.
protocol _FinchAttributedEditing {
    @MainActor var value: AttributedString { get }
    /// The selection as the binding has it.
    @MainActor var selected: [NSRange]? { get }
    @MainActor func select(_ ranges: [NSRange])
    /// Makes an edit of the text's characters, whose others keep the attributes they have (but
    /// for what a formatting definition makes of them). Returns the text as edited.
    @MainActor func edit(to new: String, formatting: _FinchTextFormatting?) -> AttributedString
}

@available(macOS 26.0, *)
private struct _FinchAttributedText: _FinchAttributedEditing {
    var text: Binding<AttributedString>
    var selection: Binding<AttributedTextSelection>?

    var value: AttributedString { text.wrappedValue }

    var selected: [NSRange]? {
        guard let selection else { return nil }
        let value = value
        return switch selection.wrappedValue.indices(in: value) {
        case let .insertionPoint(index): [NSRange(index ..< index, in: value)]
        case let .ranges(set): set.ranges.map { NSRange($0, in: value) }
        }
    }

    func select(_ ranges: [NSRange]) {
        guard let selection else { return }
        let value = value, ranges = ranges.compactMap { Range($0, in: value) }
        guard let first = ranges.first else { return }
        let new = ranges.count > 1 ? AttributedTextSelection(ranges: RangeSet(ranges)) : AttributedTextSelection(range: first)
        if selection.wrappedValue.indices(in: value) != new.indices(in: value) { selection.wrappedValue = new }
    }

    func edit(to new: String, formatting: _FinchTextFormatting?) -> AttributedString {
        var value = value
        let old = Array(value.characters), new = Array(new)
        let shared = min(old.count, new.count)
        var start = 0, end = 0
        while start < shared, old[start] == new[start] { start += 1 }
        while end < shared - start, old[old.count - 1 - end] == new[new.count - 1 - end] { end += 1 }
        let from = value.characters.index(value.startIndex, offsetBy: start)
        let place = from ..< value.characters.index(from, offsetBy: old.count - start - end)
        var attributes = AttributedTextSelection(range: place).typingAttributes(in: value)
        if case let .explicit(asked)? = selection?.wrappedValue.typingAttributes { attributes = asked }
        if let formatting { attributes = formatting.limited(attributes) }
        value.replaceSubrange(place, with: AttributedString(String(new[start ..< new.count - end]), attributes: attributes))
        if let formatting { value = formatting.kept(value) }
        text.wrappedValue = value
        return value
    }
}

@MainActor
struct _FinchTextEditor: NSViewRepresentable {
    var text: _FinchEditedText
    var formatting: _FinchTextFormatting?
    var isEnabled: Bool

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: _FinchEditedText
        var formatting: _FinchTextFormatting?
        var isUpdating = false
        /// The attributed text as last shown.
        var shown: AttributedString?

        init(text: _FinchEditedText, formatting: _FinchTextFormatting?) {
            self.text = text
            self.formatting = formatting
        }

        func textDidChange(_ notification: Notification) {
            guard !isUpdating, let view = notification.object as? NSTextView else { return }
            switch text {
            case let .plain(text, _): text.wrappedValue = view.string
            case let .attributed(text): shown = text.edit(to: view.string, formatting: formatting)
            }
            report(view)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isUpdating, let view = notification.object as? NSTextView, view.string == text.string else { return }
            report(view)
        }

        private func report(_ view: NSTextView) {
            switch text {
            case let .plain(_, selection): _FinchTextSelection.report(view, to: selection)
            case let .attributed(text): text.select(view.selectedRanges.map(\.rangeValue))
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: text, formatting: formatting) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false

        let textView = NSTextView(frame: NSRect(origin: .zero, size: scrollView.contentSize))
        textView.isRichText = false
        textView.isEditable = isEnabled
        textView.isSelectable = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: scrollView.contentSize.width,
                                                       height: .greatestFiniteMagnitude)
        textView.textContainerInset = NSSize(width: 5, height: 5)
        textView.drawsBackground = false
        textView.delegate = context.coordinator
        scrollView.documentView = textView
        show(in: textView, context: context)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.text = text
        context.coordinator.formatting = formatting
        guard let textView = scrollView.documentView as? NSTextView else { return }
        textView.isEditable = isEnabled
        textView.isSelectable = true
        show(in: textView, context: context)
    }

    /// The text and the selection as the bindings have them now.
    private func show(in textView: NSTextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.isUpdating = true
        defer { coordinator.isUpdating = false }
        let kept = textView.selectedRange()
        var changed = false
        switch text {
        case let .plain(text, _):
            if textView.string != text.wrappedValue {
                textView.string = text.wrappedValue
                changed = true
            }
        case let .attributed(text):
            let value = text.value
            // attributes the text got while it was edited show too
            if coordinator.shown != value || textView.string != String(value.characters) || textView.textStorage?.length == 0 {
                coordinator.shown = value
                textView.textStorage?.setAttributedString(_finchPlatformText(formatting?.shown(value) ?? value, in: context.environment))
                changed = true
            }
        }
        if changed {
            let length = textView.string.utf16.count, location = min(kept.location, length)
            textView.setSelectedRange(NSRange(location: location, length: min(kept.length, length - location)))
        }
        switch text {
        case let .plain(_, selection):
            if let selection { _FinchTextSelection.apply(selection.wrappedValue, to: textView) }
        case let .attributed(text):
            guard let ranges = text.selected else { return }
            if !ranges.isEmpty, ranges != textView.selectedRanges.map(\.rangeValue) {
                textView.setSelectedRanges(ranges.map { NSValue(range: $0) }, affinity: .downstream, stillSelecting: false)
            }
        }
    }
}

/// SwiftUI's attributes as AppKit draws them.
func _finchPlatformText(_ text: AttributedString, in environment: EnvironmentValues) -> NSAttributedString {
    let result = NSMutableAttributedString()
    func color(_ color: Color) -> NSColor { NSColor(cgColor: color.resolve(in: environment).cgColor) ?? .textColor }
    for run in text.runs {
        var attributes: [NSAttributedString.Key: Any] = [:]
        var font = run.swiftUI.font ?? environment.font ?? .body
        if run.inlinePresentationIntent?.contains(.emphasized) == true { font = font.italic() }
        if run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true { font = font.bold() }
        attributes[.font] = run.appKit.font ?? font.platformFont(in: environment) as NSFont
        attributes[.foregroundColor] = run.appKit.foregroundColor ?? run.swiftUI.foregroundColor.map(color) ??
            (run.link == nil ? NSColor.textColor : NSColor.linkColor)
        if let background = run.appKit.backgroundColor ?? run.swiftUI.backgroundColor.map(color) { attributes[.backgroundColor] = background }
        if let style = run.swiftUI.underlineStyle {
            attributes[.underlineStyle] = style.nsUnderlineStyle.rawValue
            attributes[.underlineColor] = style.color.map(color)
        }
        if let style = run.swiftUI.strikethroughStyle {
            attributes[.strikethroughStyle] = style.nsUnderlineStyle.rawValue
            attributes[.strikethroughColor] = style.color.map(color)
        }
        if let kern = run.swiftUI.kern { attributes[.kern] = kern }
        if let offset = run.swiftUI.baselineOffset { attributes[.baselineOffset] = offset }
        if let link = run.link { attributes[.link] = link }
        if #available(macOS 26.0, *), let alignment = run.swiftUI.alignment {
            let style = NSMutableParagraphStyle()
            style.alignment = switch alignment {
            case .left: .left
            case .center: .center
            case .right: .right
            @unknown default: .natural
            }
            attributes[.paragraphStyle] = style
        }
        result.append(NSAttributedString(string: String(text[run.range].characters), attributes: attributes))
    }
    return result
}
