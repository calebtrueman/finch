// SPDX-License-Identifier: MIT OR Apache-2.0
//
// DisclosureGroup, ControlGroup, ContentUnavailableView, scrollIndicators and
// contentMargins, to Apple's interface, drawn as on macOS: a disclosure group is its label
// after a disclosure triangle, its content indented under it while expanded; a control group
// is its controls side by side in one bordered strip; a content-unavailable view is its
// label (large), description and actions centered in the space it has.

import AppKit
import SwiftUICore

// MARK: - DisclosureGroup

@available(OpenSwiftUI_v2_0, *)
@MainActor
@preconcurrency
public struct DisclosureGroup<Label, Content>: View where Label: View, Content: View {
    var label: Label
    var content: () -> Content
    var isExpanded: Binding<Bool>?
    @State private var expanded = false
    @Environment(\._finchDisclosureGroupStyles) private var styles

    public init(@ViewBuilder content: @escaping () -> Content, @ViewBuilder label: () -> Label) {
        self.label = label()
        self.content = content
        self.isExpanded = nil
    }

    public init(isExpanded: Binding<Bool>, @ViewBuilder content: @escaping () -> Content, @ViewBuilder label: () -> Label) {
        self.label = label()
        self.content = content
        self.isExpanded = isExpanded
    }

    @MainActor
    @preconcurrency
    public var body: some View {
        let open = isExpanded ?? $expanded
        let configuration = DisclosureGroupStyleConfiguration(isExpanded: open)
        let style = styles.last ?? _FinchAnyDisclosureGroupStyle(AutomaticDisclosureGroupStyle())
        return style.makeBody(configuration)
            .environment(\._finchDisclosureGroupStyles, Array(styles.dropLast()))
            .viewAlias(DisclosureGroupStyleConfiguration.Label.self) { label }
            .viewAlias(DisclosureGroupStyleConfiguration.Content.self) { content() }
    }
}

@available(*, unavailable) extension DisclosureGroup: Sendable {}

@available(OpenSwiftUI_v2_0, *)
extension DisclosureGroup where Label == Text {
    nonisolated public init(_ titleKey: LocalizedStringKey, @ViewBuilder content: @escaping () -> Content) {
        self.init(content: content) { Text(titleKey) }
    }

    nonisolated public init(_ titleKey: LocalizedStringKey, isExpanded: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) {
        self.init(isExpanded: isExpanded, content: content) { Text(titleKey) }
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ label: S, @ViewBuilder content: @escaping () -> Content) where S: StringProtocol {
        self.init(content: content) { Text(label) }
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ label: S, isExpanded: Binding<Bool>, @ViewBuilder content: @escaping () -> Content)
        where S: StringProtocol {
        self.init(isExpanded: isExpanded, content: content) { Text(label) }
    }
}

// MARK: - ControlGroup

@available(OpenSwiftUI_v3_0, *)
@MainActor
@preconcurrency
public struct ControlGroup<Content>: View where Content: View {
    var content: Content
    @Environment(\._finchControlGroupStyles) private var styles

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    @MainActor
    @preconcurrency
    public var body: some View {
        let parts = (content as? _FinchLabeledControlGroupContent)
        let configuration = ControlGroupStyleConfiguration(hasLabel: parts != nil)
        let style = styles.last ?? _FinchAnyControlGroupStyle(AutomaticControlGroupStyle())
        return style.makeBody(configuration)
            .environment(\._finchControlGroupStyles, Array(styles.dropLast()))
            .viewAlias(ControlGroupStyleConfiguration.Content.self) {
                parts?._finchContent ?? AnyView(content)
            }
            .viewAlias(ControlGroupStyleConfiguration.Label.self) {
                parts?._finchLabel ?? AnyView(EmptyView())
            }
    }
}

@available(*, unavailable) extension ControlGroup: Sendable {}

@available(OpenSwiftUI_v4_0, *)
public struct LabeledControlGroupContent<Content, Label>: View where Content: View, Label: View {
    var content: Content
    var label: Label

    @MainActor
    @preconcurrency
    public var body: some View { content }
}

@available(*, unavailable) extension LabeledControlGroupContent: Sendable {}

@available(OpenSwiftUI_v4_0, *)
extension ControlGroup {
    nonisolated public init<C, L>(@ViewBuilder content: () -> C, @ViewBuilder label: () -> L)
        where Content == LabeledControlGroupContent<C, L>, C: View, L: View {
        self.init { LabeledControlGroupContent(content: content(), label: label()) }
    }
}

@available(OpenSwiftUI_v3_0, *)
public struct ControlGroupStyleConfiguration {
    @MainActor
    @preconcurrency
    public struct Content: ViewAlias {
        public typealias Body = Never
        package init() {}
    }

    @MainActor
    @preconcurrency
    public struct Label: ViewAlias {
        public typealias Body = Never
        package init() {}
    }

    public let content = Content()
    public let label = Label()
    let _hasLabel: Bool

    init(hasLabel: Bool = false) {
        self._hasLabel = hasLabel
    }
}

@available(*, unavailable) extension ControlGroupStyleConfiguration: Sendable {}

@available(OpenSwiftUI_v3_0, *)
extension ControlGroup where Content == ControlGroupStyleConfiguration.Content {
    nonisolated public init(_ configuration: ControlGroupStyleConfiguration) {
        self.init { configuration.content }
    }
}

// MARK: - ContentUnavailableView

@available(OpenSwiftUI_v5_0, *)
@MainActor
@preconcurrency
public struct ContentUnavailableView<Label, Description, Actions>: View
    where Label: View, Description: View, Actions: View {
    var label: Label
    var description: Description
    var actions: Actions

    public init(@ViewBuilder label: () -> Label, @ViewBuilder description: () -> Description = { EmptyView() },
                @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.label = label()
        self.description = description()
        self.actions = actions()
    }

    @MainActor
    @preconcurrency
    public var body: some View {
        VStack(spacing: 8) {
            label
                .labelStyle(.titleAndIcon)
                .font(.title2.bold())
                .imageScale(.large)
            description
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            actions
                .padding(.top, 4)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@available(*, unavailable) extension ContentUnavailableView: Sendable {}

@available(OpenSwiftUI_v5_0, *)
extension ContentUnavailableView where Label == SwiftUI.Label<Text, Image>, Description == Text?, Actions == EmptyView {
    nonisolated public init(_ title: LocalizedStringKey, image name: String, description: Text? = nil) {
        self.init { SwiftUI.Label(title, image: name) } description: { description }
    }

    nonisolated public init(_ title: LocalizedStringKey, systemImage name: String, description: Text? = nil) {
        self.init { SwiftUI.Label(title, systemImage: name) } description: { description }
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, image name: String, description: Text? = nil) where S: StringProtocol {
        self.init { SwiftUI.Label(title, image: name) } description: { description }
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, systemImage name: String, description: Text? = nil) where S: StringProtocol {
        self.init { SwiftUI.Label(title, systemImage: name) } description: { description }
    }
}

// MARK: - Scroll indicators and content margins

@available(OpenSwiftUI_v4_0, *)
public struct ScrollIndicatorVisibility: Equatable {
    enum Role { case automatic, visible, hidden, never }
    var role: Role

    public static var automatic: ScrollIndicatorVisibility { .init(role: .automatic) }
    public static var visible: ScrollIndicatorVisibility { .init(role: .visible) }
    public static var hidden: ScrollIndicatorVisibility { .init(role: .hidden) }
    public static var never: ScrollIndicatorVisibility { .init(role: .never) }

    var isHidden: Bool { role == .hidden || role == .never }
}

@available(*, unavailable) extension ScrollIndicatorVisibility: Sendable {}

private struct _FinchVerticalScrollIndicatorKey: EnvironmentKey {
    static var defaultValue: ScrollIndicatorVisibility { .automatic }
}

private struct _FinchHorizontalScrollIndicatorKey: EnvironmentKey {
    static var defaultValue: ScrollIndicatorVisibility { .automatic }
}

@available(OpenSwiftUI_v4_0, *)
extension EnvironmentValues {
    public var verticalScrollIndicatorVisibility: ScrollIndicatorVisibility {
        get { self[_FinchVerticalScrollIndicatorKey.self] }
        set { self[_FinchVerticalScrollIndicatorKey.self] = newValue }
    }

    public var horizontalScrollIndicatorVisibility: ScrollIndicatorVisibility {
        get { self[_FinchHorizontalScrollIndicatorKey.self] }
        set { self[_FinchHorizontalScrollIndicatorKey.self] = newValue }
    }

    /// The axes whose scroll indicators are hidden.
    var _finchHiddenScrollIndicators: Axis.Set {
        var hidden: Axis.Set = []
        if verticalScrollIndicatorVisibility.isHidden { hidden.insert(.vertical) }
        if horizontalScrollIndicatorVisibility.isHidden { hidden.insert(.horizontal) }
        return hidden
    }
}

@available(OpenSwiftUI_v4_0, *)
extension View {
    nonisolated public func scrollIndicators(_ visibility: ScrollIndicatorVisibility,
                                             axes: Axis.Set = [.vertical, .horizontal]) -> some View {
        transformEnvironment(\.self) { values in
            if axes.contains(.vertical) { values.verticalScrollIndicatorVisibility = visibility }
            if axes.contains(.horizontal) { values.horizontalScrollIndicatorVisibility = visibility }
        }
    }
}

@available(OpenSwiftUI_v5_0, *)
public struct ContentMarginPlacement {
    enum Kind { case automatic, scrollContent, scrollIndicators }
    var kind: Kind

    public static var automatic: ContentMarginPlacement { .init(kind: .automatic) }
    public static var scrollContent: ContentMarginPlacement { .init(kind: .scrollContent) }
    public static var scrollIndicators: ContentMarginPlacement { .init(kind: .scrollIndicators) }
}

@available(*, unavailable) extension ContentMarginPlacement: Sendable {}

private struct _FinchContentMarginsKey: EnvironmentKey {
    static var defaultValue: EdgeInsets { EdgeInsets() }
}

extension EnvironmentValues {
    /// Margins scroll views put around their content.
    var _finchContentMargins: EdgeInsets {
        get { self[_FinchContentMarginsKey.self] }
        set { self[_FinchContentMarginsKey.self] = newValue }
    }
}

@available(OpenSwiftUI_v5_0, *)
extension View {
    nonisolated public func contentMargins(_ edges: Edge.Set = .all, _ insets: EdgeInsets,
                                           for placement: ContentMarginPlacement = .automatic) -> some View {
        transformEnvironment(\._finchContentMargins) { margins in
            guard placement.kind != .scrollIndicators else { return }
            if edges.contains(.top) { margins.top = insets.top }
            if edges.contains(.leading) { margins.leading = insets.leading }
            if edges.contains(.bottom) { margins.bottom = insets.bottom }
            if edges.contains(.trailing) { margins.trailing = insets.trailing }
        }
    }

    nonisolated public func contentMargins(_ edges: Edge.Set = .all, _ length: CGFloat?,
                                           for placement: ContentMarginPlacement = .automatic) -> some View {
        let l = length ?? 0
        return contentMargins(edges, EdgeInsets(top: l, leading: l, bottom: l, trailing: l), for: placement)
    }

    nonisolated public func contentMargins(_ length: CGFloat, for placement: ContentMarginPlacement = .automatic) -> some View {
        contentMargins(.all, EdgeInsets(top: length, leading: length, bottom: length, trailing: length), for: placement)
    }
}
