// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Group boxes (and their styles), tab views and tab items, colour pickers, help buttons and
// LabeledContent's title initializers, to Apple's interface. A group box is its label over
// its content in a rounded, tinted box; a tab view is a row of tabs (each child's tabItem
// label) over the selected child; a colour picker is an NSColorWell; a help button is
// AppKit's round help button, which opens the help book at its anchor.

public import AppKit
import OpenAttributeGraphShims
@_spi(ForOpenSwiftUIOnly)
import SwiftUICore

// MARK: - GroupBox

@available(OpenSwiftUI_v2_0, *)
@MainActor
@preconcurrency
public protocol GroupBoxStyle {
    associatedtype Body: View
    @ViewBuilder
    func makeBody(configuration: Self.Configuration) -> Self.Body
    typealias Configuration = GroupBoxStyleConfiguration
}

@available(OpenSwiftUI_v2_0, *)
public struct GroupBoxStyleConfiguration {
    @MainActor
    @preconcurrency
    public struct Label: ViewAlias {
        public typealias Body = Never
        nonisolated init() {}
    }

    @MainActor
    @preconcurrency
    public struct Content: ViewAlias {
        public typealias Body = Never
        nonisolated init() {}
    }

    public let label: GroupBoxStyleConfiguration.Label
    public let content: GroupBoxStyleConfiguration.Content

    init() {
        label = Label()
        content = Content()
    }
}

@available(*, unavailable) extension GroupBoxStyleConfiguration: Sendable {}
@available(*, unavailable) extension GroupBoxStyleConfiguration.Label: Sendable {}
@available(*, unavailable) extension GroupBoxStyleConfiguration.Content: Sendable {}

/// The box AppKit draws (NSBox's): the label above, the content inset in a rounded,
/// lightly tinted box.
struct _FinchDefaultGroupBoxStyle: GroupBoxStyle {
    @Environment(\._finchLabelLook) private var look

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            configuration.label
                .font(.system(size: 11))
                .accessibilityAddTraits(.isHeader)
                .padding(.leading, 10)
            VStack { configuration.content }
                .environment(\._finchLabelLook, .none)
                .padding(look == .grouped ? 0 : 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.03)))
        }
    }
}

struct _FinchAnyGroupBoxStyle {
    let body: (GroupBoxStyleConfiguration) -> AnyView
    init<S: GroupBoxStyle>(_ style: S) {
        body = { AnyView(_FinchStyleView(style: style, configuration: $0) { $0.makeBody(configuration: $1) }) }
    }
}

private struct _FinchGroupBoxStyleKey: EnvironmentKey {
    static var defaultValue: _FinchAnyGroupBoxStyle? { nil }
}

extension EnvironmentValues {
    var _finchGroupBoxStyle: _FinchAnyGroupBoxStyle? {
        get { self[_FinchGroupBoxStyleKey.self] }
        set { self[_FinchGroupBoxStyleKey.self] = newValue }
    }
}

@available(OpenSwiftUI_v1_0, *)
public struct GroupBox<Label, Content>: View where Label: View, Content: View {
    var label: Label
    var content: Content
    @Environment(\._finchGroupBoxStyle) private var style

    @available(OpenSwiftUI_v1_0, *)
    public init(@ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) {
        self.init(label: label(), content: content)
    }

    public init(label: Label, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    @MainActor
    @preconcurrency
    public var body: some View {
        let configuration = GroupBoxStyleConfiguration()
        let styled: AnyView = style?.body(configuration) ?? AnyView(_FinchDefaultGroupBoxStyle().makeBody(configuration: configuration))
        return styled
            .viewAlias(GroupBoxStyleConfiguration.Label.self) { label }
            .viewAlias(GroupBoxStyleConfiguration.Content.self) { content }
            .accessibilityElement(children: .contain)
    }
}

@available(*, unavailable) extension GroupBox: Sendable {}

@available(OpenSwiftUI_v2_0, *)
extension GroupBox where Label == GroupBoxStyleConfiguration.Label, Content == GroupBoxStyleConfiguration.Content {
    nonisolated public init(_ configuration: GroupBoxStyleConfiguration) {
        label = configuration.label
        content = configuration.content
    }
}

@available(OpenSwiftUI_v1_0, *)
extension GroupBox where Label == EmptyView {
    nonisolated public init(@ViewBuilder content: () -> Content) {
        self.init(label: EmptyView(), content: content)
    }
}

@available(OpenSwiftUI_v1_0, *)
extension GroupBox where Label == Text {
    nonisolated public init(_ titleKey: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.init(label: Text(titleKey), content: content)
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, @ViewBuilder content: () -> Content) where S: StringProtocol {
        self.init(label: Text(title), content: content)
    }
}

@available(OpenSwiftUI_v2_0, *)
public struct DefaultGroupBoxStyle: GroupBoxStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        _FinchDefaultGroupBoxStyle().makeBody(configuration: configuration)
    }
}

@available(OpenSwiftUI_v2_0, *)
extension GroupBoxStyle where Self == DefaultGroupBoxStyle {
    public static var automatic: DefaultGroupBoxStyle { .init() }
}

@available(OpenSwiftUI_v2_0, *)
extension View {
    nonisolated public func groupBoxStyle<S>(_ style: S) -> some View where S: GroupBoxStyle {
        environment(\._finchGroupBoxStyle, _FinchAnyGroupBoxStyle(style))
    }
}

// MARK: - TabView

/// A child's tabItem label.
struct _FinchTabItemTraitKey: _ViewTraitKey {
    static var defaultValue: AnyView? { nil }
}

@available(OpenSwiftUI_v1_0, *)
extension View {
    nonisolated public func tabItem<V>(@ViewBuilder _ label: () -> V) -> some View where V: View {
        _trait(_FinchTabItemTraitKey.self, AnyView(label()))
    }
}

@available(OpenSwiftUI_v1_0, *)
public struct TabView<SelectionValue, Content>: View where SelectionValue: Hashable, Content: View {
    var selection: Binding<SelectionValue>?
    var content: Content

    public init(selection: Binding<SelectionValue>?, @ViewBuilder content: () -> Content) {
        self.selection = selection
        self.content = content()
    }

    @MainActor
    @preconcurrency
    public var body: some View {
        _VariadicView.Tree(_FinchTabViewRoot<SelectionValue>(selection: selection)) {
            content
        }
    }
}

@available(*, unavailable) extension TabView: Sendable {}

@available(OpenSwiftUI_v1_0, *)
extension TabView where SelectionValue == Int {
    nonisolated public init(@ViewBuilder content: () -> Content) {
        self.init(selection: nil, content: content)
    }
}

/// The tabs over the selected child, or in a sidebar beside it. Without a selection binding,
/// the view keeps its own (the first tab to begin with).
struct _FinchTabViewRoot<Value: Hashable>: _VariadicView_UnaryViewRoot {
    var selection: Binding<Value>?

    func body(children: _VariadicView.Children) -> some View {
        _FinchTabs(children: children, selection: selection)
    }
}

private struct _FinchTabs<Value: Hashable>: View {
    var children: _VariadicView.Children
    var selection: Binding<Value>?
    @Environment(\._finchTabViewParts) private var parts

    // (a view's own binding property is what updates it)
    var body: some View { _FinchTabsLayout(children: children, selection: selection, parts: parts, customization: parts.customization) }
}

private struct _FinchTabsLayout<Value: Hashable>: View {
    var children: _VariadicView.Children
    var selection: Binding<Value>?
    var parts: _FinchTabViewParts
    var customization: Binding<TabViewCustomization>?
    @State private var ownID: [AnyHashable]?
    @Environment(\._finchTabViewLook) private var look

    private struct Entry: Identifiable {
        var index: Int
        var id: [AnyHashable]
        var options: _FinchTabOptions
        /// The section to head, at its first tab.
        var heading: _FinchTabOptions.Section?
    }

    /// The tabs shown, in order: those hidden by a modifier or the person left out, a section's
    /// in the person's order, and a search tab last.
    private var entries: [Entry] {
        let customization = customization?.wrappedValue
        func isHidden(_ options: _FinchTabOptions) -> Bool {
            if options.isHidden { return true }
            var visibility = options.id.map { customization?[tab: $0].sidebarVisibility ?? .automatic } ?? .automatic
            if visibility == .automatic { visibility = options.defaultVisibility }
            return visibility == .hidden
        }
        var all = _FinchDistinct.places(in: children).map { place in
            Entry(index: place.index, id: place.id, options: _FinchTabOptions(of: children[place.index]))
        }.filter { entry in !isHidden(entry.options) && !(entry.options.section.map { isHidden($0.options) } ?? false) }
        for (start, entry) in all.enumerated() where start == 0 || all[start - 1].options.section?.token != entry.options.section?.token {
            guard let section = entry.options.section else { continue }
            var end = start
            while end < all.count, all[end].options.section?.token == section.token { end += 1 }
            if let order = section.options.id.flatMap({ customization?[section: $0].tabOrder }), !order.isEmpty {
                let place = { (entry: Entry) in entry.options.id.flatMap { order.firstIndex(of: $0) } ?? Int.max }
                all[start ..< end] = ArraySlice(all[start ..< end].enumerated()
                    .sorted { (place($0.element), $0.offset) < (place($1.element), $1.offset) }.map(\.element))
            }
            all[start].heading = section
        }
        return all.filter { $0.options.role != .search } + all.filter { $0.options.role == .search }
    }

    var body: some View {
        let entries = entries
        let selected = entries.first { entry in
            if let selection { tag(entry) == selection.wrappedValue } else { entry.id == ownID }
        } ?? entries.first { $0.id == ownID } ?? entries.first
        switch look {
        case .bar:
            VStack(spacing: 0) {
                bar(entries, selected).padding(.vertical, 6).frame(maxWidth: .infinity)
                page(selected)
            }
        case .grouped:
            page(selected).padding(.top, 12)
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.1)))
                .padding(.top, 12)
                .overlay(alignment: .top) { bar(entries, selected).background(.background, in: RoundedRectangle(cornerRadius: 6)) }
        case .sidebar:
            HStack(spacing: 0) {
                sidebar(entries, selected).frame(width: 200).background(parts.toolbar)
                Divider()
                page(selected)
            }
            .environment(\._finchTabBarPlacement, .sidebar)
        }
    }

    private func tag(_ entry: Entry) -> Value? {
        entry.options.tag?.base as? Value ?? _finchTag(of: children[entry.index], as: Value.self)
    }

    @ViewBuilder
    private func page(_ entry: Entry?) -> some View {
        if let entry {
            // (each tab's page is its own view, with its own state)
            ZStack { ForEach([entry]) { children[$0.index] } }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func bar(_ entries: [Entry], _ selected: Entry?) -> some View {
        HStack(spacing: 2) {
            ForEach(entries) { button($0, isSelected: $0.id == selected?.id) }
        }
    }

    private func sidebar(_ entries: [Entry], _ selected: Entry?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    parts.header
                    ForEach(entries) { entry in
                        if let heading = entry.heading {
                            HStack {
                                labelled(heading.header, heading.options).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                                Spacer(minLength: 0)
                                heading.options.actions
                            }
                            .padding(.top, 10)
                        }
                        button(entry, isSelected: entry.id == selected?.id, fills: true)
                    }
                    parts.footer
                }
                .padding(8)
            }
            parts.bottomBar.padding(8)
        }
    }

    private func labelled(_ label: AnyView, _ options: _FinchTabOptions) -> AnyView {
        options.label.reduce(label) { $1($0) }
    }

    private func button(_ entry: Entry, isSelected: Bool, fills: Bool = false) -> some View {
        _FinchTabButton(isSelected: isSelected, fills: fills) {
            HStack(spacing: 6) {
                entry.options.item ?? AnyView(Text("Tab \(entry.index + 1)"))
                if fills { Spacer(minLength: 0) }
                if let badge = entry.options.badge { _FinchBadgeView(badge: badge) }
            }
        } action: {
            ownID = entry.id
            if let selection, let value = tag(entry) { selection.wrappedValue = value }
        }
        .disabled(entry.options.isDisabled)
        .modifier(_FinchTabLabelModifiers(options: entry.options))
    }
}

private struct _FinchTabLabelModifiers: ViewModifier {
    var options: _FinchTabOptions

    func body(content: Content) -> some View {
        options.label.reduce(AnyView(content)) { $1($0) }
    }
}

struct _FinchTabButton<Label: View>: View {
    var isSelected: Bool
    var fills = false
    @ViewBuilder var label: () -> Label
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            label()
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .frame(maxWidth: fills ? .infinity : nil)
                .contentShape(Rectangle())
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
                )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - ColorPicker

/// An NSColorWell, its colour bound to the picker's selection.
struct _FinchColorWell: NSViewRepresentable {
    var color: NSColor
    var supportsOpacity: Bool
    var changed: (NSColor) -> Void

    func makeNSView(context: Context) -> NSColorWell {
        let well = NSColorWell(frame: NSRect(x: 0, y: 0, width: 48, height: 24))
        well.target = context.coordinator
        well.action = #selector(Coordinator.changed(_:))
        return well
    }

    func updateNSView(_ well: NSColorWell, context: Context) {
        context.coordinator.parent = self
        if well.color != color { well.color = color }
        well.supportsAlpha = supportsOpacity
        let size = _finchControlSize(context.environment.controlSize)
        if well.controlSize != size { well.controlSize = size }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject {
        var parent: _FinchColorWell
        init(_ parent: _FinchColorWell) { self.parent = parent }
        @objc func changed(_ sender: NSColorWell) { parent.changed(sender.color) }
    }
}

@available(OpenSwiftUI_v2_0, *)
public struct ColorPicker<Label>: View where Label: View {
    var color: Binding<NSColor>
    var supportsOpacity: Bool
    var label: Label

    public init(selection: Binding<Color>, supportsOpacity: Bool = true, @ViewBuilder label: () -> Label) {
        color = Binding(get: { NSColor(selection.wrappedValue) }, set: { selection.wrappedValue = Color(nsColor: $0) })
        self.supportsOpacity = supportsOpacity
        self.label = label()
    }

    public init(selection: Binding<CGColor>, supportsOpacity: Bool = true, @ViewBuilder label: () -> Label) {
        color = Binding(get: { NSColor(cgColor: selection.wrappedValue) ?? .black }, set: { selection.wrappedValue = $0.cgColor })
        self.supportsOpacity = supportsOpacity
        self.label = label()
    }

    @MainActor
    @preconcurrency
    public var body: some View {
        _FinchLabeled(label) {
            _FinchColorWell(color: color.wrappedValue, supportsOpacity: supportsOpacity) { color.wrappedValue = $0 }
                .modifier(_FinchControlSize(least: nil))
                .alignmentGuide(.firstTextBaseline) { $0.height }
        }
    }
}

@available(*, unavailable) extension ColorPicker: Sendable {}

@available(OpenSwiftUI_v2_0, *)
extension ColorPicker where Label == Text {
    nonisolated public init(_ titleKey: LocalizedStringKey, selection: Binding<Color>, supportsOpacity: Bool = true) {
        self.init(selection: selection, supportsOpacity: supportsOpacity) { Text(titleKey) }
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, selection: Binding<Color>, supportsOpacity: Bool = true) where S: StringProtocol {
        self.init(selection: selection, supportsOpacity: supportsOpacity) { Text(title) }
    }

    nonisolated public init(_ titleKey: LocalizedStringKey, selection: Binding<CGColor>, supportsOpacity: Bool = true) {
        self.init(selection: selection, supportsOpacity: supportsOpacity) { Text(titleKey) }
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, selection: Binding<CGColor>, supportsOpacity: Bool = true) where S: StringProtocol {
        self.init(selection: selection, supportsOpacity: supportsOpacity) { Text(title) }
    }
}

// MARK: - HelpButton

/// AppKit's help button; it opens the app's help book at the anchor.
struct _FinchHelpButton: NSViewRepresentable {
    var anchor: String
    var book: String

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: "", target: context.coordinator, action: #selector(Coordinator.help(_:)))
        button.bezelStyle = .helpButton
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) { context.coordinator.parent = self }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject {
        var parent: _FinchHelpButton
        init(_ parent: _FinchHelpButton) { self.parent = parent }
        @objc func help(_ sender: Any?) {
            NSHelpManager.shared.openHelpAnchor(parent.anchor, inBook: parent.book.isEmpty ? nil : parent.book)
        }
    }
}

public struct HelpButton: View {
    var anchor: String
    var book: String

    public init(anchor: String, book: String) {
        self.anchor = anchor
        self.book = book
    }

    public var body: some View {
        _FinchHelpButton(anchor: anchor, book: book).fixedSize()
    }
}

// MARK: - LabeledContent's title initializers

@available(OpenSwiftUI_v4_0, *)
extension LabeledContent where Label == Text, Content: View {
    nonisolated public init(_ titleKey: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.init(content: content, label: { Text(titleKey) })
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, @ViewBuilder content: () -> Content) where S: StringProtocol {
        self.init(content: content, label: { Text(title) })
    }
}

@available(OpenSwiftUI_v4_0, *)
extension LabeledContent where Label == Text, Content == Text {
    nonisolated public init<S>(_ titleKey: LocalizedStringKey, value: S) where S: StringProtocol {
        self.init(content: { Text(value) }, label: { Text(titleKey) })
    }

    @_disfavoredOverload
    nonisolated public init<S1, S2>(_ title: S1, value: S2) where S1: StringProtocol, S2: StringProtocol {
        self.init(content: { Text(value) }, label: { Text(title) })
    }

    nonisolated public init<F>(_ titleKey: LocalizedStringKey, value: F.FormatInput, format: F)
        where F: FormatStyle, F.FormatInput: Equatable, F.FormatOutput == String {
        self.init(content: { Text(format.format(value)) }, label: { Text(titleKey) })
    }

    nonisolated public init<S, F>(_ title: S, value: F.FormatInput, format: F)
        where S: StringProtocol, F: FormatStyle, F.FormatInput: Equatable, F.FormatOutput == String {
        self.init(content: { Text(format.format(value)) }, label: { Text(title) })
    }
}
