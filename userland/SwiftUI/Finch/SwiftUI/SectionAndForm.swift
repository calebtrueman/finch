// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Section, Form and form styles, to Apple's interface.
//
// A section is a header, content and footer, as several views: in a stack they follow each
// other; in a container that asks for sections (a list, a grouped form) the header and footer
// carry the section traits, so the container can draw them as such (upstream's groupViewList
// does this, as Apple's sections do). A collapsed section leaves its content out.
//
// A form draws its content as the form style in force makes it: columns (the macOS default)
// one row after another, grouped each section's rows in a box under its header.

import AppKit
import OpenAttributeGraphShims
@_spi(ForOpenSwiftUIOnly)
import SwiftUICore

// MARK: - Section

@available(OpenSwiftUI_v1_0, *)
public struct Section<Parent, Content, Footer> {
    var header: Parent
    var content: Content
    var footer: Footer
    var isExpanded: Binding<Bool>?

    init(header: Parent, content: Content, footer: Footer, isExpanded: Binding<Bool>?) {
        self.header = header
        self.content = content
        self.footer = footer
        self.isExpanded = isExpanded
    }
}

@available(*, unavailable)
extension Section: Sendable {}

/// A section's content, or none while it is collapsed.
private struct SectionContent<Parent, Content, Footer>: Rule {
    @Attribute var section: Section<Parent, Content, Footer>

    var value: Content? {
        section.isExpanded?.wrappedValue == false ? nil : section.content
    }
}

/// The header, a heading for assistive apps.
private struct SectionHeader<Parent: View, Content, Footer>: Rule {
    @Attribute var section: Section<Parent, Content, Footer>

    var value: ModifiedContent<Parent, AccessibilityAttachmentModifier> {
        section.header.accessibilityAddTraits(.isHeader)
    }
}

@available(OpenSwiftUI_v1_0, *)
extension Section: View, PrimitiveView where Parent: View, Content: View, Footer: View {
    public typealias Body = Never

    nonisolated public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        .multiView(inputs: inputs) { _, inputs in
            _makeViewList(view: view, inputs: _ViewListInputs(inputs.base))
        }
    }

    nonisolated public static func _makeViewList(view: _GraphValue<Self>, inputs: _ViewListInputs) -> _ViewListOutputs {
        let content = _GraphValue(SectionContent(section: view.value))
        let header = _GraphValue(SectionHeader(section: view.value))
        return .groupViewList(parent: header, footer: view[\.footer].value, inputs: inputs) { _, inputs in
            Content?._makeViewList(view: content, inputs: inputs)
        }
    }

    nonisolated public static func _viewListCount(inputs: _ViewListCountInputs) -> Int? {
        _ViewListOutputs.groupViewListCount(inputs: inputs, contentType: Content?.self, headerType: Parent.self,
                                            footerType: Footer.self)
    }
}

@available(OpenSwiftUI_v1_0, *)
extension Section where Parent: View, Content: View, Footer: View {
    public init(header: Parent, footer: Footer, @ViewBuilder content: () -> Content) {
        self.init(header: header, content: content(), footer: footer, isExpanded: nil)
    }

    @available(OpenSwiftUI_v7_0, *)
    @usableFromInline
    static func create(isExpanded: Binding<Bool>? = nil, content: Content, header: Parent, footer: Footer) -> Section {
        Section(header: header, content: content, footer: footer, isExpanded: isExpanded)
    }

    /// Sections can't be collapsed by default from macOS 14 (this was for earlier ones).
    public func collapsible(_ collapsible: Bool) -> some View {
        self
    }
}

@available(OpenSwiftUI_v1_0, *)
extension Section where Parent == EmptyView, Content: View, Footer: View {
    public init(footer: Footer, @ViewBuilder content: () -> Content) {
        self.init(header: EmptyView(), content: content(), footer: footer, isExpanded: nil)
    }
}

@available(OpenSwiftUI_v1_0, *)
extension Section where Parent: View, Content: View, Footer == EmptyView {
    public init(header: Parent, @ViewBuilder content: () -> Content) {
        self.init(header: header, content: content(), footer: EmptyView(), isExpanded: nil)
    }

    @available(OpenSwiftUI_v5_0, *)
    public init(isExpanded: Binding<Bool>, @ViewBuilder content: () -> Content, @ViewBuilder header: () -> Parent) {
        self.init(header: header(), content: content(), footer: EmptyView(), isExpanded: isExpanded)
    }
}

@available(OpenSwiftUI_v1_0, *)
extension Section where Parent == EmptyView, Content: View, Footer == EmptyView {
    public init(@ViewBuilder content: () -> Content) {
        self.init(header: EmptyView(), content: content(), footer: EmptyView(), isExpanded: nil)
    }
}

@available(OpenSwiftUI_v3_0, *)
extension Section where Parent == Text, Content: View, Footer == EmptyView {
    public init(_ titleKey: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.init(header: Text(titleKey), content: content(), footer: EmptyView(), isExpanded: nil)
    }

    @_disfavoredOverload
    public init<S>(_ title: S, @ViewBuilder content: () -> Content) where S: StringProtocol {
        self.init(header: Text(title), content: content(), footer: EmptyView(), isExpanded: nil)
    }

    @available(OpenSwiftUI_v5_0, *)
    public init(_ titleKey: LocalizedStringKey, isExpanded: Binding<Bool>, @ViewBuilder content: () -> Content) {
        self.init(header: Text(titleKey), content: content(), footer: EmptyView(), isExpanded: isExpanded)
    }

    @available(OpenSwiftUI_v5_0, *)
    @_disfavoredOverload
    public init<S>(_ title: S, isExpanded: Binding<Bool>, @ViewBuilder content: () -> Content) where S: StringProtocol {
        self.init(header: Text(title), content: content(), footer: EmptyView(), isExpanded: isExpanded)
    }
}

/// A child of a sectioned container: a section header, footer, or a row.
enum _FinchSectionPart {
    case header, footer, row

    init(_ child: _VariadicView.Children.Element) {
        if child[IsSectionHeaderTraitKey.self] {
            self = .header
        } else if child[IsSectionFooterTraitKey.self] {
            self = .footer
        } else {
            self = .row
        }
    }
}

/// The view list options of a container that draws sections.
let _finchSectionedViewListOptions = Int(_ViewListInputs.Options.requiresNonEmptyGroupParent.rawValue)

// MARK: - Form styles

@available(OpenSwiftUI_v4_0, *)
@MainActor
@preconcurrency
public protocol FormStyle {
    associatedtype Body: View
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
    typealias Configuration = FormStyleConfiguration
}

@available(OpenSwiftUI_v4_0, *)
public struct FormStyleConfiguration {
    public struct Content: ViewAlias {
        public typealias Body = Never
        package init() {}
    }

    public let content: FormStyleConfiguration.Content

    init() {
        content = Content()
    }
}

@available(*, unavailable) extension FormStyleConfiguration: Sendable {}
@available(*, unavailable) extension FormStyleConfiguration.Content: Sendable {}

/// A form style as the form applies it.
struct _FinchAnyFormStyle: @unchecked Sendable {
    let body: (FormStyleConfiguration) -> AnyView

    @MainActor
    init<S: FormStyle>(_ style: S) {
        body = { configuration in
            AnyView(_FinchStyleView(style: style, configuration: configuration) { style, configuration in
                MainActor.assumeIsolated { AnyView(style.makeBody(configuration: configuration)) }
            })
        }
    }
}

private struct _FinchFormStylesKey: EnvironmentKey {
    static var defaultValue: [_FinchAnyFormStyle] { [] }
}

/// The distances asked for with `formInsets`, an edge without one being as the style has it.
struct _FinchFormInsets {
    var top: CGFloat?, leading: CGFloat?, bottom: CGFloat?, trailing: CGFloat?

    init(_ edges: Edge.Set = [], _ insets: EdgeInsets = .init()) {
        if edges.contains(.top) { top = insets.top }
        if edges.contains(.leading) { leading = insets.leading }
        if edges.contains(.bottom) { bottom = insets.bottom }
        if edges.contains(.trailing) { trailing = insets.trailing }
    }

    func resolved(_ all: CGFloat) -> EdgeInsets {
        EdgeInsets(top: top ?? all, leading: leading ?? all, bottom: bottom ?? all, trailing: trailing ?? all)
    }
}

private struct _FinchFormInsetsKey: EnvironmentKey {
    static var defaultValue: _FinchFormInsets { .init() }
}

extension EnvironmentValues {
    var _finchFormInsets: _FinchFormInsets {
        get { self[_FinchFormInsetsKey.self] }
        set { self[_FinchFormInsetsKey.self] = newValue }
    }

    /// The form styles in force, innermost last.
    var _finchFormStyles: [_FinchAnyFormStyle] {
        get { self[_FinchFormStylesKey.self] }
        set { self[_FinchFormStylesKey.self] = newValue }
    }
}

@available(OpenSwiftUI_v4_0, *)
extension View {
    nonisolated public func formStyle<S>(_ style: S) -> some View where S: FormStyle {
        let box = MainActor.assumeIsolated { _FinchAnyFormStyle(style) }
        return transformEnvironment(\._finchFormStyles) { $0.append(box) }
    }
}

@available(OpenSwiftUI_v4_0, *)
public struct ColumnsFormStyle: FormStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        _FinchFormColumns { configuration.content }.environment(\._finchLabelLook, .columns)
    }
}

@available(OpenSwiftUI_v4_0, *)
public struct GroupedFormStyle: FormStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        // (around the content too: a section's only view keeps the environment the content has)
        Group(sections: configuration.content.environment(\._finchLabelLook, .grouped)) { _FinchGroupedForm(sections: $0) }
    }
}

@available(OpenSwiftUI_v4_0, *)
public struct AutomaticFormStyle: FormStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        ColumnsFormStyle().makeBody(configuration: configuration)
    }
}

@available(*, unavailable) extension ColumnsFormStyle: Sendable {}
@available(*, unavailable) extension GroupedFormStyle: Sendable {}
@available(*, unavailable) extension AutomaticFormStyle: Sendable {}

extension FormStyle where Self == AutomaticFormStyle {
    public static var automatic: AutomaticFormStyle { .init() }
}

extension FormStyle where Self == ColumnsFormStyle {
    public static var columns: ColumnsFormStyle { .init() }
}

extension FormStyle where Self == GroupedFormStyle {
    public static var grouped: GroupedFormStyle { .init() }
}

/// A grouped form's sections, one under another in a scroll view: each a header over a box of its
/// rows, with its footer and its actions under that.
private struct _FinchGroupedForm: View {
    var sections: SectionCollection
    @Environment(\._finchScrollContentBackground) private var contentBackground

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\._finchFormInsets) private var insets
    /// The boxes of a form in a wide window are no wider.
    private static let widest: CGFloat = 704

    private var background: Color { colorScheme == .dark ? Color(white: 0.157) : .white }
    private var tint: Color { colorScheme == .dark ? .white : .black }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(sections.indices, id: \._finchPlace) { index in
                    section(sections[index]).padding(.top, index == 0 ? 0 : space(before: index))
                }
            }
            .frame(maxWidth: Self.widest)
            .padding(insets.resolved(20))
            .frame(maxWidth: .infinity)
            .environment(\._finchLabelLook, .grouped)
        }
        .background(contentBackground == .hidden ? nil : background)
    }

    /// Boxes are close together, headers and footers farther from what isn't theirs.
    private func space(before index: Int) -> CGFloat {
        sections[index].header.isEmpty && sections[index - 1].footer.isEmpty ? 10 : 30
    }

    private func section(_ section: SectionConfiguration) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if !section.header.isEmpty {
                VStack(alignment: .leading, spacing: 0) { section.header }.font(.headline).padding(.horizontal, 10)
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(section.content) { row in
                    if row.id != section.content.first?.id {
                        Rectangle().fill(tint.opacity(0.047)).frame(height: 1).padding(.horizontal, 10)
                    }
                    row.frame(maxWidth: .infinity, minHeight: 16, alignment: .leading).padding(10)
                }
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tint.opacity(0.03)))
            if !section.footer.isEmpty || section.actions.content != nil {
                HStack(alignment: .bottom, spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) { section.footer }
                        .font(.subheadline).foregroundStyle(Color.secondary)
                        .padding(.leading, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 10) { section.actions.content }
                }
            }
        }
    }
}

// MARK: - Section actions

/// The actions of the sections in a view, which a container that shows them finds with the section.
struct _FinchSectionActionsKey: _ViewTraitKey {
    static var defaultValue: AnyView? { nil }
}

@available(OpenSwiftUI_v6_0, *)
extension View {
    nonisolated public func sectionActions<Content>(@ViewBuilder content: () -> Content) -> some View where Content: View {
        _trait(_FinchSectionActionsKey.self, AnyView(content()))
    }
}

@available(OpenSwiftUI_v6_0, *)
extension SectionConfiguration {
    /// The views given to `sectionActions(content:)`, or none.
    public var actions: SectionConfiguration.Actions {
        Actions(content: containerValues.base[_FinchSectionActionsKey.self])
    }

    @MainActor
    @preconcurrency
    public struct Actions: View {
        nonisolated let content: AnyView?

        nonisolated init(content: AnyView?) { self.content = content }

        @MainActor
        @preconcurrency
        public var body: some View { content }
    }
}

@available(OpenSwiftUI_v6_0, *)
extension SectionConfiguration.Actions: @unchecked Sendable {}

// MARK: - Form

@available(OpenSwiftUI_v1_0, *)
@MainActor
@preconcurrency
public struct Form<Content>: View where Content: View {
    var content: Content

    nonisolated public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    @MainActor
    @preconcurrency
    public var body: some View {
        _FinchStyledForm(content: content)
    }
}

@available(*, unavailable)
extension Form: Sendable {}

@available(OpenSwiftUI_v4_0, *)
extension Form where Content == FormStyleConfiguration.Content {
    /// The form a style is styling, as the styles outside it make it.
    nonisolated public init(_ configuration: FormStyleConfiguration) {
        content = configuration.content
    }
}

/// A form as its innermost style makes it, with the styles outside that one in force.
struct _FinchStyledForm<Content: View>: View {
    var content: Content
    @Environment(\._finchFormStyles) private var styles

    var body: some View {
        let style = styles.last ?? _FinchAnyFormStyle(AutomaticFormStyle())
        style.body(FormStyleConfiguration())
            .environment(\._finchFormStyles, Array(styles.dropLast()))
            .viewAlias(FormStyleConfiguration.Content.self) { content }
    }
}
