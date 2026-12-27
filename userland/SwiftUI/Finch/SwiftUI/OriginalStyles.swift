// SPDX-License-Identifier: MIT OR Apache-2.0
//
// The styles of SwiftUI's first navigation views and menu buttons, to Apple's interface.
// A Mac's navigation views are columns in every style.

import OpenAttributeGraphShims
@_spi(ForOpenSwiftUIOnly)
public import SwiftUICore

/// A view a style is given to arrange.
private protocol _FinchStyledPart: View, UnaryView, PrimitiveView where Body == Never {
    var view: AnyView { get }
}

extension _FinchStyledPart {
    nonisolated static func makePart(_ view: _GraphValue<Self>, _ inputs: _ViewInputs) -> _ViewOutputs {
        AnyView._makeView(view: _GraphValue(_FinchPartView(part: view.value)), inputs: inputs)
    }
}

private struct _FinchPartView<Part: _FinchStyledPart>: Rule {
    @Attribute var part: Part
    var value: AnyView { part.view }
}

// MARK: - Navigation views

@available(macOS 10.15, *)
public struct _NavigationViewStyleConfiguration {
    @MainActor
    @preconcurrency
    public struct Content: _FinchStyledPart {
        nonisolated(unsafe) var view: AnyView
        public typealias Body = Never
        nonisolated public static func _makeView(view: _GraphValue<Content>, inputs: _ViewInputs) -> _ViewOutputs { makePart(view, inputs) }
    }

    public let content: _NavigationViewStyleConfiguration.Content
}

@available(*, unavailable) extension _NavigationViewStyleConfiguration.Content: Sendable {}
@available(*, unavailable) extension _NavigationViewStyleConfiguration: Sendable {}

@available(macOS 10.15, *)
public protocol NavigationViewStyle {
    associatedtype _Body: View
    @ViewBuilder func _body(configuration: _NavigationViewStyleConfiguration) -> Self._Body
    associatedtype _Body2: View = EmptyView
    @ViewBuilder func _columnBasedBody(configuration: _NavigationViewStyleConfiguration) -> Self._Body2
}

@available(macOS 10.15, *)
extension NavigationViewStyle {
    /// For the styles that leave it out, whose _Body2 is EmptyView.
    public func _columnBasedBody(configuration: _NavigationViewStyleConfiguration) -> Self._Body2 { EmptyView() as! Self._Body2 }
}

@available(macOS 10.15, *)
public struct DefaultNavigationViewStyle: NavigationViewStyle {
    public init() {}
    public func _body(configuration: _NavigationViewStyleConfiguration) -> some View { configuration.content }
    public func _columnBasedBody(configuration: _NavigationViewStyleConfiguration) -> some View { configuration.content }
}

@available(*, unavailable) extension DefaultNavigationViewStyle: Sendable {}

@available(macOS 10.15, *)
public struct DoubleColumnNavigationViewStyle: NavigationViewStyle {
    public init() {}
    public func _body(configuration: _NavigationViewStyleConfiguration) -> some View { configuration.content }
    public func _columnBasedBody(configuration: _NavigationViewStyleConfiguration) -> some View { configuration.content }
}

@available(*, unavailable) extension DoubleColumnNavigationViewStyle: Sendable {}

@available(macOS 12.0, *)
public struct ColumnNavigationViewStyle: NavigationViewStyle {
    @usableFromInline internal init() {}
    public func _body(configuration: _NavigationViewStyleConfiguration) -> some View { configuration.content }
    public func _columnBasedBody(configuration: _NavigationViewStyleConfiguration) -> some View { configuration.content }
}

@available(*, unavailable) extension ColumnNavigationViewStyle: Sendable {}

@available(macOS 10.15, *)
extension NavigationViewStyle where Self == DefaultNavigationViewStyle {
    public static var automatic: DefaultNavigationViewStyle { .init() }
}

@available(macOS 12.0, *)
extension NavigationViewStyle where Self == ColumnNavigationViewStyle {
    public static var columns: ColumnNavigationViewStyle { .init() }
}

@available(macOS 10.15, *)
extension View {
    /// Every style of a Mac's is the columns NavigationView makes.
    nonisolated public func navigationViewStyle<S>(_ style: S) -> some View where S: NavigationViewStyle { self }
}

// MARK: - Menu buttons

@available(macOS 10.15, *)
public struct _MenuButtonStyleConfiguration {
    @MainActor
    @preconcurrency
    public struct Label: _FinchStyledPart {
        nonisolated(unsafe) var view: AnyView
        public typealias Body = Never
        nonisolated public static func _makeView(view: _GraphValue<Label>, inputs: _ViewInputs) -> _ViewOutputs { makePart(view, inputs) }
    }

    @MainActor
    @preconcurrency
    public struct Content: _FinchStyledPart {
        nonisolated(unsafe) var view: AnyView
        public typealias Body = Never
        nonisolated public static func _makeView(view: _GraphValue<Content>, inputs: _ViewInputs) -> _ViewOutputs { makePart(view, inputs) }
    }

    public var label: _MenuButtonStyleConfiguration.Label
    public var content: _MenuButtonStyleConfiguration.Content

    public init() {
        label = Label(view: AnyView(EmptyView()))
        content = Content(view: AnyView(EmptyView()))
    }

    var menu: some View {
        let content = content.view, label = label.view
        return Menu(content: { content }, label: { label })
    }
}

@available(*, unavailable) extension _MenuButtonStyleConfiguration.Label: Sendable {}
@available(*, unavailable) extension _MenuButtonStyleConfiguration.Content: Sendable {}
@available(*, unavailable) extension _MenuButtonStyleConfiguration: Sendable {}

@available(macOS 10.15, *)
public protocol MenuButtonStyle {
    associatedtype _Body: View
    @ViewBuilder func _body(configuration: Self._Configuration) -> Self._Body
    typealias _Configuration = _MenuButtonStyleConfiguration
}

@available(macOS 10.15, *)
public struct DefaultMenuButtonStyle: MenuButtonStyle {
    public init() {}
    public func _body(configuration: DefaultMenuButtonStyle._Configuration) -> some View { configuration.menu }
}

@available(*, unavailable) extension DefaultMenuButtonStyle: Sendable {}

@available(macOS 10.15, *)
public struct PullDownMenuButtonStyle: MenuButtonStyle {
    public init() {}
    public func _body(configuration: PullDownMenuButtonStyle._Configuration) -> some View { configuration.menu }
}

@available(*, unavailable) extension PullDownMenuButtonStyle: Sendable {}

@available(macOS 10.15, *)
public struct _TexturedPullDownMenuButtonStyle: MenuButtonStyle {
    public init() {}
    public func _body(configuration: _TexturedPullDownMenuButtonStyle._Configuration) -> some View { configuration.menu }
}

@available(*, unavailable) extension _TexturedPullDownMenuButtonStyle: Sendable {}

@available(macOS 10.15, *)
public struct BorderlessPullDownMenuButtonStyle: MenuButtonStyle {
    public init() {}
    public func _body(configuration: BorderlessPullDownMenuButtonStyle._Configuration) -> some View {
        configuration.menu.menuStyle(BorderlessButtonMenuStyle())
    }
}

@available(*, unavailable) extension BorderlessPullDownMenuButtonStyle: Sendable {}

@available(macOS 10.15, *)
public struct BorderlessButtonMenuButtonStyle: MenuButtonStyle {
    public init() {}
    public func _body(configuration: BorderlessButtonMenuButtonStyle._Configuration) -> some View {
        configuration.menu.menuStyle(BorderlessButtonMenuStyle())
    }
}

@available(*, unavailable) extension BorderlessButtonMenuButtonStyle: Sendable {}

@available(macOS 10.15, *)
extension View {
    nonisolated public func menuButtonStyle<S>(_ style: S) -> some View where S: MenuButtonStyle {
        environment(\._finchMenuStyleBordered, !(style is BorderlessPullDownMenuButtonStyle || style is BorderlessButtonMenuButtonStyle))
    }
}
