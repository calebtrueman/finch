// SPDX-License-Identifier: MIT OR Apache-2.0
//
// searchable and its placements, suggestions and completions, to Apple's interface. On
// macOS the search field is a toolbar item at the trailing end of the window's toolbar: an
// NSSearchField bound to the text, after the tokens (as capsules, the last one deleted by
// Delete in an empty field). The search is on while the field is being edited; its
// suggestions are then listed in a panel under the field, or, where the app hides that list,
// by the content itself. Scopes are a segmented bar over the content.

public import AppKit
public import Foundation
import OpenAttributeGraphShims
@_spi(ForOpenSwiftUIOnly)
import SwiftUICore

@available(OpenSwiftUI_v3_0, *)
public struct SearchFieldPlacement: Sendable {
    enum Kind: Sendable { case automatic, toolbar, toolbarPrincipal, sidebar, navigationBarDrawer }
    let kind: Kind

    public static let automatic = SearchFieldPlacement(kind: .automatic)
    public static let toolbar = SearchFieldPlacement(kind: .toolbar)
    public static var toolbarPrincipal: SearchFieldPlacement { .init(kind: .toolbarPrincipal) }
    public static var sidebar: SearchFieldPlacement { .init(kind: .sidebar) }
}

@available(macOS 14.1, *)
public struct SearchPresentationToolbarBehavior {
    private enum Kind { case automatic, avoidHidingContent }
    private var kind: Kind

    private init(_ kind: Kind) { self.kind = kind }

    public static var automatic: Self { .init(.automatic) }
    public static var avoidHidingContent: Self { .init(.avoidHidingContent) }
}

/// Which scopes bar shows when.
@available(macOS 13.3, *)
public struct SearchScopeActivation {
    enum Kind { case automatic, onTextEntry, onSearchPresentation }
    var kind: Kind

    public static var automatic: SearchScopeActivation { .init(kind: .automatic) }
    public static var onTextEntry: SearchScopeActivation { .init(kind: .onTextEntry) }
    public static var onSearchPresentation: SearchScopeActivation { .init(kind: .onSearchPresentation) }
}

@available(*, unavailable) extension SearchScopeActivation: Sendable {}

@available(macOS 13.0, *)
public struct SearchSuggestionsPlacement: Equatable, Sendable {
    enum Kind { case menu, content }
    var kind: Kind

    /// A menu, on macOS.
    public static var automatic: SearchSuggestionsPlacement { .init(kind: .menu) }
    public static var menu: SearchSuggestionsPlacement { .init(kind: .menu) }
    public static var content: SearchSuggestionsPlacement { .init(kind: .content) }

    public struct Set: OptionSet, Sendable {
        public typealias Element = SearchSuggestionsPlacement.Set
        public var rawValue: Int

        public static var menu: SearchSuggestionsPlacement.Set { .init(rawValue: 1 << 0) }
        public static var content: SearchSuggestionsPlacement.Set { .init(rawValue: 1 << 1) }

        public init(rawValue: Int) { self.rawValue = rawValue }
    }
}

@available(macOS 14.0, *)
public struct SearchToolbarBehavior: Hashable, Sendable {
    enum Kind { case automatic, minimize }
    var kind: Kind

    public static var automatic: SearchToolbarBehavior { .init(kind: .automatic) }
    public static var minimize: SearchToolbarBehavior { .init(kind: .minimize) }
}

@available(macOS 12.0, *)
@preconcurrency
@MainActor
public struct DismissSearchAction {
    var action: (() -> Void)?

    nonisolated init(action: (() -> Void)?) { self.action = action }

    @MainActor
    @preconcurrency
    public func callAsFunction() { action?() }
}

// MARK: - What modifiers around the searchable view say about it

struct _FinchSearchOptions {
    var suggestions: AnyView?
    var hiddenSuggestions: SearchSuggestionsPlacement.Set = []
    var scopes: AnyView?
    var scopeActivation = SearchScopeActivation.Kind.automatic
    var isFocused: Binding<Bool>?
    var selection: Binding<TextSelection?>?
    var minimizes = false
}

private struct _FinchSearchOptionsKey: EnvironmentKey {
    static var defaultValue: _FinchSearchOptions { .init() }
}

/// The search a view is in.
struct _FinchSearchState {
    var isSearching = false
    var dismiss: (() -> Void)?
    /// Puts a completion (a string, or a token) in the search; nil outside its suggestions.
    var complete: ((Any) -> Void)?
    var placement = SearchSuggestionsPlacement.automatic
}

private struct _FinchSearchStateKey: EnvironmentKey {
    static var defaultValue: _FinchSearchState { .init() }
}

extension EnvironmentValues {
    var _finchSearchOptions: _FinchSearchOptions {
        get { self[_FinchSearchOptionsKey.self] }
        set { self[_FinchSearchOptionsKey.self] = newValue }
    }

    var _finchSearch: _FinchSearchState {
        get { self[_FinchSearchStateKey.self] }
        set { self[_FinchSearchStateKey.self] = newValue }
    }
}

@available(macOS 12.0, *)
extension EnvironmentValues {
    /// Whether the search around the view is on.
    public var isSearching: Bool { _finchSearch.isSearching }

    /// Ends the search around the view, clearing it.
    public var dismissSearch: DismissSearchAction { DismissSearchAction(action: _finchSearch.dismiss) }

    @available(macOS 13.0, *)
    public var searchSuggestionsPlacement: SearchSuggestionsPlacement { _finchSearch.placement }
}

// MARK: - The field

/// A search's tokens, whatever their type.
struct _FinchSearchTokens {
    var views: () -> [AnyView] = { [] }
    var removeLast: () -> Void = {}
    var removeAll: () -> Void = {}
    /// Adds a token, if it is of the search's type.
    var append: (Any) -> Void = { _ in }
    /// The suggested tokens, as views that complete the search.
    var suggested: () -> [(view: AnyView, token: Any)] = { [] }

    init() {}

    init<C, T: View>(_ tokens: Binding<C>, suggested: Binding<C>? = nil, token: @escaping (C.Element) -> T)
        where C: RandomAccessCollection, C: RangeReplaceableCollection, C.Element: Identifiable {
        views = { tokens.wrappedValue.map { AnyView(token($0)) } }
        removeAll = { if !tokens.wrappedValue.isEmpty { tokens.wrappedValue = C() } }
        removeLast = { if !tokens.wrappedValue.isEmpty { tokens.wrappedValue = C(tokens.wrappedValue.dropLast()) } }
        append = { if let token = $0 as? C.Element { tokens.wrappedValue.append(token) } }
        if let suggested {
            self.suggested = { suggested.wrappedValue.map { (AnyView(token($0)), $0) } }
        }
    }

    init<C, T: View>(editable tokens: Binding<C>, token: @escaping (Binding<C.Element>) -> T)
        where C: RandomAccessCollection, C: RangeReplaceableCollection, C.Element: Identifiable {
        self.init(tokens) { element in
            token(Binding(get: { tokens.wrappedValue.first { $0.id == element.id } ?? element }, set: { new in
                if let index = tokens.wrappedValue.firstIndex(where: { $0.id == element.id }) {
                    tokens.wrappedValue.replaceSubrange(index ..< tokens.wrappedValue.index(after: index), with: CollectionOfOne(new))
                }
            }))
        }
    }
}

/// The search field: an NSSearchField whose text is the binding's.
struct _FinchSearchField: NSViewRepresentable {
    var text: Binding<String>
    var prompt: String
    var isSearching: Binding<Bool>
    var options: _FinchSearchOptions
    var tokens: _FinchSearchTokens
    /// The list under the field, nil for none.
    var suggestions: AnyView?
    /// The search's submit actions, for Return.
    var submit: () -> Void

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField(frame: NSRect(x: 0, y: 0, width: 180, height: 22))
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed(_:))
        field.delegate = context.coordinator
        field.sendsSearchStringImmediately = true
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if field.stringValue != text.wrappedValue { field.stringValue = text.wrappedValue }
        field.placeholderString = prompt.isEmpty ? "Search" : prompt
        coordinator.follow(field)
        coordinator.showSuggestions(under: field)
    }

    static func dismantleNSView(_ field: NSSearchField, coordinator: Coordinator) { coordinator.closeSuggestions() }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: _FinchSearchField
        private var wasSearching = false, wasFocused = false
        private var panel: NSPanel?
        private var controller: NSHostingController<AnyView>?

        init(_ parent: _FinchSearchField) { self.parent = parent }

        @objc func changed(_ sender: NSSearchField) {
            if parent.text.wrappedValue != sender.stringValue { parent.text.wrappedValue = sender.stringValue }
        }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { changed(field) }
        }

        func controlTextDidBeginEditing(_ notification: Notification) { setSearching(true) }

        func controlTextDidEndEditing(_ notification: Notification) {
            closeSuggestions()
            wasFocused = false
            if parent.options.isFocused?.wrappedValue == true { parent.options.isFocused?.wrappedValue = false }
            // a search with something in it goes on
            if parent.text.wrappedValue.isEmpty, parent.tokens.views().isEmpty { setSearching(false) }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.deleteBackward(_:)), textView.string.isEmpty, !parent.tokens.views().isEmpty {
                parent.tokens.removeLast()
                return true
            }
            if selector == #selector(NSResponder.insertNewline(_:)) {
                closeSuggestions()
                parent.submit()
                return true
            }
            if selector == #selector(NSResponder.cancelOperation(_:)) {
                parent.text.wrappedValue = ""
                parent.tokens.removeAll()
                control.window?.makeFirstResponder(nil)
                setSearching(false)
                return true
            }
            return false
        }

        private func setSearching(_ searching: Bool) {
            wasSearching = searching
            if parent.isSearching.wrappedValue != searching { parent.isSearching.wrappedValue = searching }
        }

        /// The keyboard goes to the field, and away from it, as the bindings change.
        func follow(_ field: NSSearchField) {
            let searching = parent.isSearching.wrappedValue, focused = parent.options.isFocused?.wrappedValue ?? false
            let begins = searching && !wasSearching || focused && !wasFocused
            let ends = !searching && wasSearching || !focused && wasFocused
            wasSearching = searching
            wasFocused = focused
            guard begins || ends else { return }
            DispatchQueue.main.async { [weak field] in
                guard let field, let window = field.window else { return }
                if begins, field.currentEditor() == nil {
                    window.makeFirstResponder(field)
                } else if ends, field.currentEditor() != nil {
                    window.makeFirstResponder(nil)
                }
            }
        }

        func showSuggestions(under field: NSSearchField) {
            guard let list = parent.suggestions, field.currentEditor() != nil, let window = field.window, window.isVisible else {
                closeSuggestions()
                return
            }
            let controller = controller ?? NSHostingController(rootView: list)
            controller.rootView = list
            let size = controller.host.sizeThatFits(_ProposedSize(width: nil, height: nil))
            guard size.height > 1 else {
                closeSuggestions()
                return
            }
            let panel = panel ?? NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            if panel.contentViewController == nil {
                panel.contentViewController = controller
                panel.hasShadow = true
            }
            let below = window.convertToScreen(field.convert(field.bounds, to: nil))
            let width = max(size.width, below.width), height = min(size.height, 400)
            panel.setFrame(NSRect(x: below.minX, y: below.minY - height - 4, width: width, height: height), display: true)
            if self.panel == nil { window.addChildWindow(panel, ordered: .above) }
            self.panel = panel
            self.controller = controller
        }

        func closeSuggestions() {
            guard let panel else { return }
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            self.panel = nil
            controller = nil
        }
    }
}

/// The content with a search field in its window's toolbar.
struct _FinchSearchable<Content: View>: View {
    var content: Content
    var text: Binding<String>
    var prompt: Text?
    var isPresented: Binding<Bool>?
    var tokens: _FinchSearchTokens
    var suggestions: AnyView?
    @State private var searching = false
    @Environment(\._finchSearchOptions) private var options
    @Environment(\.self) private var environment

    private var isSearching: Binding<Bool> { isPresented ?? $searching }

    private func complete(_ completion: Any) {
        if let string = completion as? String {
            text.wrappedValue = string
        } else {
            text.wrappedValue = ""
            tokens.append(completion)
        }
    }

    private func state(_ placement: SearchSuggestionsPlacement, completes: Bool) -> _FinchSearchState {
        var state = _FinchSearchState()
        state.isSearching = isSearching.wrappedValue
        state.dismiss = {
            text.wrappedValue = ""
            tokens.removeAll()
            isSearching.wrappedValue = false
        }
        if completes { state.complete = { complete($0) } }
        state.placement = placement
        return state
    }

    private var list: AnyView? {
        let own = options.suggestions ?? suggestions, suggested = tokens.suggested()
        guard isSearching.wrappedValue, !options.hiddenSuggestions.contains(.menu), own != nil || !suggested.isEmpty else { return nil }
        return AnyView(VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(suggested.indices), id: \.self) { index in
                suggested[index].view.contentShape(Rectangle()).onTapGesture { complete(suggested[index].token) }
            }
            own
        }
        .padding(8)
        .frame(minWidth: 180, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
        .environment(\._finchSearch, state(.menu, completes: true)))
    }

    private var showsScopes: Bool {
        guard options.scopes != nil, isSearching.wrappedValue else { return false }
        return options.scopeActivation == .onSearchPresentation || !text.wrappedValue.isEmpty || !tokens.views().isEmpty
    }

    var body: some View {
        let tokenViews = tokens.views()
        VStack(spacing: 0) {
            if showsScopes, let scopes = options.scopes { scopes.padding(6) }
            content.environment(\._finchSearch, state(.automatic, completes: false)).environment(\._finchSearchText, text.wrappedValue)
        }
        // the options are for this search, not for one inside
        .environment(\._finchSearchOptions, _FinchSearchOptions())
        .toolbar {
            ToolbarItem(placement: .automatic) {
                HStack(spacing: 3) {
                    ForEach(Array(tokenViews.indices), id: \.self) { index in
                        tokenViews[index].lineLimit(1).padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.25), in: Capsule())
                    }
                    _FinchSearchField(text: text, prompt: prompt?._resolveText(in: environment) ?? "", isSearching: isSearching,
                                      options: options, tokens: tokens, suggestions: list,
                                      submit: { environment._finchSubmit(.search) })
                        .frame(width: options.minimizes && !isSearching.wrappedValue ? 100 : 180)
                }
            }
        }
    }
}

/// A suggestion that completes the search when clicked.
struct _FinchSearchCompletion: ViewModifier {
    var completion: Any
    @Environment(\._finchSearch) private var search

    func body(content: Content) -> some View {
        if let complete = search.complete {
            content.contentShape(Rectangle()).onTapGesture { complete(completion) }
        } else {
            content
        }
    }
}

extension View {
    nonisolated func _finchSearchable(text: Binding<String>, prompt: Text?, isPresented: Binding<Bool>? = nil,
                                      tokens: _FinchSearchTokens = .init(), suggestions: AnyView? = nil) -> some View {
        _FinchSearchable(content: self, text: text, prompt: prompt, isPresented: isPresented, tokens: tokens, suggestions: suggestions)
    }
}

@available(macOS 12.0, *)
extension View {
    nonisolated public func searchable(text: Binding<String>, placement: SearchFieldPlacement = .automatic, prompt: Text? = nil) -> some View {
        _finchSearchable(text: text, prompt: prompt)
    }

    nonisolated public func searchable(text: Binding<String>, placement: SearchFieldPlacement = .automatic, prompt: LocalizedStringKey) -> some View {
        _finchSearchable(text: text, prompt: Text(prompt))
    }

    @_disfavoredOverload
    nonisolated public func searchable<S>(text: Binding<String>, placement: SearchFieldPlacement = .automatic, prompt: S) -> some View where S: StringProtocol {
        _finchSearchable(text: text, prompt: Text(prompt))
    }

    @_disfavoredOverload
    nonisolated public func searchable(text: Binding<String>, placement: SearchFieldPlacement = .automatic, prompt: LocalizedStringResource) -> some View {
        _finchSearchable(text: text, prompt: Text(prompt))
    }

    nonisolated public func searchable(text: Binding<String>, isPresented: Binding<Bool>, placement: SearchFieldPlacement = .automatic, prompt: Text? = nil) -> some View {
        _finchSearchable(text: text, prompt: prompt, isPresented: isPresented)
    }

    nonisolated public func searchable(text: Binding<String>, isPresented: Binding<Bool>, placement: SearchFieldPlacement = .automatic, prompt: LocalizedStringKey) -> some View {
        _finchSearchable(text: text, prompt: Text(prompt), isPresented: isPresented)
    }

    @_disfavoredOverload
    nonisolated public func searchable<S>(text: Binding<String>, isPresented: Binding<Bool>, placement: SearchFieldPlacement = .automatic, prompt: S) -> some View where S: StringProtocol {
        _finchSearchable(text: text, prompt: Text(prompt), isPresented: isPresented)
    }

    @_disfavoredOverload
    nonisolated public func searchable(text: Binding<String>, isPresented: Binding<Bool>, placement: SearchFieldPlacement = .automatic, prompt: LocalizedStringResource) -> some View {
        _finchSearchable(text: text, prompt: Text(prompt), isPresented: isPresented)
    }

    nonisolated public func searchable<S>(text: Binding<String>, placement: SearchFieldPlacement = .automatic, prompt: Text? = nil, @ViewBuilder suggestions: () -> S) -> some View where S: View {
        _finchSearchable(text: text, prompt: prompt, suggestions: AnyView(suggestions()))
    }

    nonisolated public func searchable<S>(text: Binding<String>, placement: SearchFieldPlacement = .automatic, prompt: LocalizedStringKey, @ViewBuilder suggestions: () -> S) -> some View where S: View {
        _finchSearchable(text: text, prompt: Text(prompt), suggestions: AnyView(suggestions()))
    }

    @_disfavoredOverload
    nonisolated public func searchable<V, S>(text: Binding<String>, placement: SearchFieldPlacement = .automatic, prompt: S, @ViewBuilder suggestions: () -> V) -> some View where V: View, S: StringProtocol {
        _finchSearchable(text: text, prompt: Text(prompt), suggestions: AnyView(suggestions()))
    }

    nonisolated public func searchable<C, T>(text: Binding<String>, tokens: Binding<C>, placement: SearchFieldPlacement = .automatic, prompt: Text? = nil, @ViewBuilder token: @escaping (C.Element) -> T) -> some View where C: RandomAccessCollection, C: RangeReplaceableCollection, T: View, C.Element: Identifiable {
        _finchSearchable(text: text, prompt: prompt, tokens: .init(tokens, token: token))
    }

    nonisolated public func searchable<C, T>(text: Binding<String>, tokens: Binding<C>, placement: SearchFieldPlacement = .automatic, prompt: LocalizedStringKey, @ViewBuilder token: @escaping (C.Element) -> T) -> some View where C: RandomAccessCollection, C: RangeReplaceableCollection, T: View, C.Element: Identifiable {
        _finchSearchable(text: text, prompt: Text(prompt), tokens: .init(tokens, token: token))
    }

    @_disfavoredOverload
    nonisolated public func searchable<C, T, S>(text: Binding<String>, tokens: Binding<C>, placement: SearchFieldPlacement = .automatic, prompt: S, @ViewBuilder token: @escaping (C.Element) -> T) -> some View where C: RandomAccessCollection, C: RangeReplaceableCollection, T: View, C.Element: Identifiable, S: StringProtocol {
        _finchSearchable(text: text, prompt: Text(prompt), tokens: .init(tokens, token: token))
    }

    @_disfavoredOverload
    nonisolated public func searchable<C, T>(text: Binding<String>, tokens: Binding<C>, placement: SearchFieldPlacement = .automatic, prompt: LocalizedStringResource, @ViewBuilder token: @escaping (C.Element) -> T) -> some View where C: RandomAccessCollection, C: RangeReplaceableCollection, T: View, C.Element: Identifiable {
        _finchSearchable(text: text, prompt: Text(prompt), tokens: .init(tokens, token: token))
    }

    nonisolated public func searchable<C, T>(text: Binding<String>, tokens: Binding<C>, isPresented: Binding<Bool>, placement: SearchFieldPlacement = .automatic, prompt: Text? = nil, @ViewBuilder token: @escaping (C.Element) -> T) -> some View where C: RandomAccessCollection, C: RangeReplaceableCollection, T: View, C.Element: Identifiable {
        _finchSearchable(text: text, prompt: prompt, isPresented: isPresented, tokens: .init(tokens, token: token))
    }

    nonisolated public func searchable<C, T>(text: Binding<String>, tokens: Binding<C>, isPresented: Binding<Bool>, placement: SearchFieldPlacement = .automatic, prompt: LocalizedStringKey, @ViewBuilder token: @escaping (C.Element) -> T) -> some View where C: RandomAccessCollection, C: RangeReplaceableCollection, T: View, C.Element: Identifiable {
        _finchSearchable(text: text, prompt: Text(prompt), isPresented: isPresented, tokens: .init(tokens, token: token))
    }

    @_disfavoredOverload
    nonisolated public func searchable<C, T, S>(text: Binding<String>, tokens: Binding<C>, isPresented: Binding<Bool>, placement: SearchFieldPlacement = .automatic, prompt: S, @ViewBuilder token: @escaping (C.Element) -> T) -> some View where C: RandomAccessCollection, C: RangeReplaceableCollection, T: View, C.Element: Identifiable, S: StringProtocol {
        _finchSearchable(text: text, prompt: Text(prompt), isPresented: isPresented, tokens: .init(tokens, token: token))
    }

    @_disfavoredOverload
    nonisolated public func searchable<C, T>(text: Binding<String>, tokens: Binding<C>, isPresented: Binding<Bool>, placement: SearchFieldPlacement = .automatic, prompt: LocalizedStringResource, @ViewBuilder token: @escaping (C.Element) -> T) -> some View where C: RandomAccessCollection, C: RangeReplaceableCollection, T: View, C.Element: Identifiable {
        _finchSearchable(text: text, prompt: Text(prompt), isPresented: isPresented, tokens: .init(tokens, token: token))
    }

    nonisolated public func searchable<C, T>(text: Binding<String>, tokens: Binding<C>, suggestedTokens: Binding<C>, placement: SearchFieldPlacement = .automatic, prompt: Text? = nil, @ViewBuilder token: @escaping (C.Element) -> T) -> some View where C: MutableCollection, C: RandomAccessCollection, C: RangeReplaceableCollection, T: View, C.Element: Identifiable {
        _finchSearchable(text: text, prompt: prompt, tokens: .init(tokens, suggested: suggestedTokens, token: token))
    }

    nonisolated public func searchable<C, T>(text: Binding<String>, tokens: Binding<C>, suggestedTokens: Binding<C>, placement: SearchFieldPlacement = .automatic, prompt: LocalizedStringKey, @ViewBuilder token: @escaping (C.Element) -> T) -> some View where C: MutableCollection, C: RandomAccessCollection, C: RangeReplaceableCollection, T: View, C.Element: Identifiable {
        _finchSearchable(text: text, prompt: Text(prompt), tokens: .init(tokens, suggested: suggestedTokens, token: token))
    }

    @_disfavoredOverload
    nonisolated public func searchable<C, T, S>(text: Binding<String>, tokens: Binding<C>, suggestedTokens: Binding<C>, placement: SearchFieldPlacement = .automatic, prompt: S, @ViewBuilder token: @escaping (C.Element) -> T) -> some View where C: MutableCollection, C: RandomAccessCollection, C: RangeReplaceableCollection, T: View, C.Element: Identifiable, S: StringProtocol {
        _finchSearchable(text: text, prompt: Text(prompt), tokens: .init(tokens, suggested: suggestedTokens, token: token))
    }

    @_disfavoredOverload
    nonisolated public func searchable<C, T>(text: Binding<String>, tokens: Binding<C>, suggestedTokens: Binding<C>, placement: SearchFieldPlacement = .automatic, prompt: LocalizedStringResource, @ViewBuilder token: @escaping (C.Element) -> T) -> some View where C: MutableCollection, C: RandomAccessCollection, C: RangeReplaceableCollection, T: View, C.Element: Identifiable {
        _finchSearchable(text: text, prompt: Text(prompt), tokens: .init(tokens, suggested: suggestedTokens, token: token))
    }

    nonisolated public func searchable<C, T>(text: Binding<String>, tokens: Binding<C>, suggestedTokens: Binding<C>, isPresented: Binding<Bool>, placement: SearchFieldPlacement = .automatic, prompt: Text? = nil, @ViewBuilder token: @escaping (C.Element) -> T) -> some View where C: RandomAccessCollection, C: RangeReplaceableCollection, T: View, C.Element: Identifiable {
        _finchSearchable(text: text, prompt: prompt, isPresented: isPresented, tokens: .init(tokens, suggested: suggestedTokens, token: token))
    }

    nonisolated public func searchable<C, T>(text: Binding<String>, tokens: Binding<C>, suggestedTokens: Binding<C>, isPresented: Binding<Bool>, placement: SearchFieldPlacement = .automatic, prompt: LocalizedStringKey, @ViewBuilder token: @escaping (C.Element) -> T) -> some View where C: RandomAccessCollection, C: RangeReplaceableCollection, T: View, C.Element: Identifiable {
        _finchSearchable(text: text, prompt: Text(prompt), isPresented: isPresented, tokens: .init(tokens, suggested: suggestedTokens, token: token))
    }

    @_disfavoredOverload
    nonisolated public func searchable<C, T>(text: Binding<String>, tokens: Binding<C>, suggestedTokens: Binding<C>, isPresented: Binding<Bool>, placement: SearchFieldPlacement = .automatic, prompt: LocalizedStringResource, @ViewBuilder token: @escaping (C.Element) -> T) -> some View where C: RandomAccessCollection, C: RangeReplaceableCollection, T: View, C.Element: Identifiable {
        _finchSearchable(text: text, prompt: Text(prompt), isPresented: isPresented, tokens: .init(tokens, suggested: suggestedTokens, token: token))
    }

    @_disfavoredOverload
    nonisolated public func searchable<C, T, S>(text: Binding<String>, tokens: Binding<C>, suggestedTokens: Binding<C>, isPresented: Binding<Bool>, placement: SearchFieldPlacement = .automatic, prompt: S, @ViewBuilder token: @escaping (C.Element) -> T) -> some View where C: MutableCollection, C: RandomAccessCollection, C: RangeReplaceableCollection, T: View, C.Element: Identifiable, S: StringProtocol {
        _finchSearchable(text: text, prompt: Text(prompt), isPresented: isPresented, tokens: .init(tokens, suggested: suggestedTokens, token: token))
    }

    nonisolated public func searchable<C>(text: Binding<String>, editableTokens: Binding<C>, placement: SearchFieldPlacement = .automatic, prompt: Text? = nil, @ViewBuilder token: @escaping (Binding<C.Element>) -> some View) -> some View where C: RandomAccessCollection, C: RangeReplaceableCollection, C.Element: Identifiable {
        _finchSearchable(text: text, prompt: prompt, tokens: .init(editable: editableTokens, token: token))
    }

    nonisolated public func searchable<C>(text: Binding<String>, editableTokens: Binding<C>, placement: SearchFieldPlacement = .automatic, prompt: LocalizedStringKey, @ViewBuilder token: @escaping (Binding<C.Element>) -> some View) -> some View where C: RandomAccessCollection, C: RangeReplaceableCollection, C.Element: Identifiable {
        _finchSearchable(text: text, prompt: Text(prompt), tokens: .init(editable: editableTokens, token: token))
    }

    @_disfavoredOverload
    nonisolated public func searchable<C>(text: Binding<String>, editableTokens: Binding<C>, placement: SearchFieldPlacement = .automatic, prompt: some StringProtocol, @ViewBuilder token: @escaping (Binding<C.Element>) -> some View) -> some View where C: RandomAccessCollection, C: RangeReplaceableCollection, C.Element: Identifiable {
        _finchSearchable(text: text, prompt: Text(prompt), tokens: .init(editable: editableTokens, token: token))
    }

    @_disfavoredOverload
    nonisolated public func searchable<C>(text: Binding<String>, editableTokens: Binding<C>, placement: SearchFieldPlacement = .automatic, prompt: LocalizedStringResource, @ViewBuilder token: @escaping (Binding<C.Element>) -> some View) -> some View where C: RandomAccessCollection, C: RangeReplaceableCollection, C.Element: Identifiable {
        _finchSearchable(text: text, prompt: Text(prompt), tokens: .init(editable: editableTokens, token: token))
    }

    nonisolated public func searchable<C>(text: Binding<String>, editableTokens: Binding<C>, isPresented: Binding<Bool>, placement: SearchFieldPlacement = .automatic, prompt: Text? = nil, @ViewBuilder token: @escaping (Binding<C.Element>) -> some View) -> some View where C: RandomAccessCollection, C: RangeReplaceableCollection, C.Element: Identifiable {
        _finchSearchable(text: text, prompt: prompt, isPresented: isPresented, tokens: .init(editable: editableTokens, token: token))
    }

    nonisolated public func searchable<C>(text: Binding<String>, editableTokens: Binding<C>, isPresented: Binding<Bool>, placement: SearchFieldPlacement = .automatic, prompt: LocalizedStringKey, @ViewBuilder token: @escaping (Binding<C.Element>) -> some View) -> some View where C: RandomAccessCollection, C: RangeReplaceableCollection, C.Element: Identifiable {
        _finchSearchable(text: text, prompt: Text(prompt), isPresented: isPresented, tokens: .init(editable: editableTokens, token: token))
    }

    @_disfavoredOverload
    nonisolated public func searchable<C>(text: Binding<String>, editableTokens: Binding<C>, isPresented: Binding<Bool>, placement: SearchFieldPlacement = .automatic, prompt: some StringProtocol, @ViewBuilder token: @escaping (Binding<C.Element>) -> some View) -> some View where C: RandomAccessCollection, C: RangeReplaceableCollection, C.Element: Identifiable {
        _finchSearchable(text: text, prompt: Text(prompt), isPresented: isPresented, tokens: .init(editable: editableTokens, token: token))
    }

    @_disfavoredOverload
    nonisolated public func searchable<C>(text: Binding<String>, editableTokens: Binding<C>, isPresented: Binding<Bool>, placement: SearchFieldPlacement = .automatic, prompt: LocalizedStringResource, @ViewBuilder token: @escaping (Binding<C.Element>) -> some View) -> some View where C: RandomAccessCollection, C: RangeReplaceableCollection, C.Element: Identifiable {
        _finchSearchable(text: text, prompt: Text(prompt), isPresented: isPresented, tokens: .init(editable: editableTokens, token: token))
    }

    nonisolated public func searchSuggestions<S>(@ViewBuilder _ suggestions: () -> S) -> some View where S: View {
        let suggestions = AnyView(suggestions())
        return transformEnvironment(\._finchSearchOptions) { $0.suggestions = suggestions }
    }

    nonisolated public func searchSuggestions(_ visibility: Visibility, for placements: SearchSuggestionsPlacement.Set) -> some View {
        transformEnvironment(\._finchSearchOptions) {
            if visibility == .hidden { $0.hiddenSuggestions.formUnion(placements) } else { $0.hiddenSuggestions.subtract(placements) }
        }
    }

    nonisolated public func searchCompletion(_ completion: String) -> some View {
        modifier(_FinchSearchCompletion(completion: completion))
    }

    nonisolated public func searchCompletion<T>(_ token: T) -> some View where T: Identifiable {
        modifier(_FinchSearchCompletion(completion: token))
    }

    nonisolated public func searchScopes<V, S>(_ scope: Binding<V>, @ViewBuilder scopes: () -> S) -> some View where V: Hashable, S: View {
        searchScopes(scope, activation: .automatic, scopes)
    }

    nonisolated public func searchScopes<V, S>(_ scope: Binding<V>, activation: SearchScopeActivation,
                                               @ViewBuilder _ scopes: () -> S) -> some View where V: Hashable, S: View {
        let scopes = scopes(), kind = activation.kind
        return transformEnvironment(\._finchSearchOptions) { options in
            MainActor.assumeIsolated {
                options.scopes = AnyView(Picker(selection: scope, label: EmptyView()) { scopes }.pickerStyle(.segmented).labelsHidden())
            }
            options.scopeActivation = kind
        }
    }

    nonisolated public func searchFocused(_ binding: FocusState<Bool>.Binding) -> some View {
        transformEnvironment(\._finchSearchOptions) {
            $0.isFocused = Binding(get: { binding.wrappedValue }, set: { binding.wrappedValue = $0 })
        }
    }

    nonisolated public func searchFocused<V>(_ binding: FocusState<V>.Binding, equals value: V) -> some View where V: Hashable {
        transformEnvironment(\._finchSearchOptions) {
            // no other value says that nothing is focused, unless the state holds an optional
            $0.isFocused = Binding(get: { binding.wrappedValue == value }, set: { focused in
                if focused {
                    binding.wrappedValue = value
                } else if let none = Optional<Any>.none as? V {
                    binding.wrappedValue = none
                }
            })
        }
    }

    nonisolated public func searchSelection(_ selection: Binding<TextSelection?>) -> some View {
        transformEnvironment(\._finchSearchOptions) { $0.selection = selection }
    }

    nonisolated public func searchToolbarBehavior(_ behavior: SearchToolbarBehavior) -> some View {
        transformEnvironment(\._finchSearchOptions) { $0.minimizes = behavior.kind == .minimize }
    }

    /// Finch keeps search in the window toolbar, where it does not cover the page content.
    nonisolated public func searchPresentationToolbarBehavior(_ behavior: SearchPresentationToolbarBehavior) -> some View {
        self
    }
}

// MARK: - Nothing found

@available(macOS 14.0, *)
public struct SearchUnavailableContent {
    @MainActor
    @preconcurrency
    public struct Label: View {
        var text: String?
        @Environment(\._finchSearchText) private var searched

        @MainActor
        @preconcurrency
        public var body: some View {
            let text = text ?? searched
            SwiftUI.Label {
                if text.isEmpty { Text("No Results") } else { Text("No Results for \u{201c}\(text)\u{201d}") }
            } icon: {
                Image(systemName: "magnifyingglass")
            }
        }
    }

    @MainActor
    @preconcurrency
    public struct Description: View {
        @MainActor
        @preconcurrency
        public var body: some View { Text("Check the spelling or try a new search.") }
    }

    @MainActor
    @preconcurrency
    public struct Actions: View {
        @MainActor
        @preconcurrency
        public var body: some View { EmptyView() }
    }
}

@available(*, unavailable) extension SearchUnavailableContent: Sendable {}
@available(*, unavailable) extension SearchUnavailableContent.Label: Sendable {}
@available(*, unavailable) extension SearchUnavailableContent.Description: Sendable {}
@available(*, unavailable) extension SearchUnavailableContent.Actions: Sendable {}

private struct _FinchSearchTextKey: EnvironmentKey {
    static var defaultValue: String { "" }
}

extension EnvironmentValues {
    /// What the search around the view is for.
    var _finchSearchText: String {
        get { self[_FinchSearchTextKey.self] }
        set { self[_FinchSearchTextKey.self] = newValue }
    }
}

@available(macOS 14.0, *)
extension ContentUnavailableView where Label == SearchUnavailableContent.Label, Description == SearchUnavailableContent.Description,
    Actions == SearchUnavailableContent.Actions {
    /// Says that the search around the view found nothing.
    public static var search: ContentUnavailableView<SearchUnavailableContent.Label, SearchUnavailableContent.Description,
        SearchUnavailableContent.Actions> {
        ContentUnavailableView { SearchUnavailableContent.Label() } description: { SearchUnavailableContent.Description() } actions: {
            SearchUnavailableContent.Actions()
        }
    }

    public static func search(text: String) -> ContentUnavailableView<Label, Description, Actions> {
        ContentUnavailableView { SearchUnavailableContent.Label(text: text) } description: { SearchUnavailableContent.Description() } actions: {
            SearchUnavailableContent.Actions()
        }
    }
}
