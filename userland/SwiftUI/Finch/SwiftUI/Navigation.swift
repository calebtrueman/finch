// SPDX-License-Identifier: MIT OR Apache-2.0
//
// NavigationStack, NavigationPath, NavigationLink, navigationDestination,
// NavigationSplitView and NavigationView, to Apple's interface, as Apple's work on macOS:
// a stack shows its root or the page on top of it, with a back button in the window's
// toolbar; links push values (shown by the destination registered for their type) or
// views; a split view puts its sidebar, content and detail side by side, links in the
// sidebar replacing what the detail column shows. Pages under the top one stay (covered),
// so they keep their state; only the top page's title and toolbar items are the window's.

import AppKit
import SwiftUICore

// MARK: - NavigationPath

@available(OpenSwiftUI_v4_0, *)
public struct NavigationPath {
    var elements: [AnyHashable]

    public var count: Int { elements.count }
    public var isEmpty: Bool { elements.isEmpty }

    public init() {
        elements = []
    }

    public init<S>(_ elements: S) where S: Sequence, S.Element: Hashable {
        self.elements = elements.map(AnyHashable.init)
    }

    public init<S>(_ elements: S) where S: Sequence, S.Element: Decodable, S.Element: Encodable, S.Element: Hashable {
        self.elements = elements.map(AnyHashable.init)
    }

    public init(_ codable: CodableRepresentation) {
        elements = codable.elements
    }

    public mutating func append<V>(_ value: V) where V: Hashable {
        elements.append(AnyHashable(value))
    }

    public mutating func append<V>(_ value: V) where V: Decodable, V: Encodable, V: Hashable {
        elements.append(AnyHashable(value))
    }

    public mutating func removeLast(_ k: Int = 1) {
        elements.removeLast(k)
    }

    /// The path as data, when every element is Codable: each element's type name and JSON.
    public var codable: CodableRepresentation? {
        var encoded: [AnyHashable] = []
        for element in elements {
            guard element.base is any Codable else { return nil }
            encoded.append(element)
        }
        return CodableRepresentation(elements: encoded)
    }

    public struct CodableRepresentation: Codable {
        var elements: [AnyHashable]

        init(elements: [AnyHashable]) {
            self.elements = elements
        }

        public init(from decoder: any Decoder) throws {
            var container = try decoder.unkeyedContainer()
            var elements: [AnyHashable] = []
            while !container.isAtEnd {
                let name = try container.decode(String.self)
                let json = try container.decode(String.self)
                guard let type = _typeByName(name) as? any (Decodable & Hashable).Type else {
                    throw DecodingError.dataCorruptedError(in: container, debugDescription: "no type \(name)")
                }
                elements.append(AnyHashable(try JSONDecoder().decode(type, from: Data(json.utf8))))
            }
            self.elements = elements
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.unkeyedContainer()
            for element in elements {
                guard let value = element.base as? any Encodable else { continue }
                try container.encode(_typeName(type(of: element.base), qualified: true))
                try container.encode(String(decoding: try JSONEncoder().encode(value), as: UTF8.self))
            }
        }
    }
}

@available(*, unavailable) extension NavigationPath: Sendable {}

@available(OpenSwiftUI_v4_0, *)
extension NavigationPath: Equatable {
    public static func == (lhs: NavigationPath, rhs: NavigationPath) -> Bool {
        lhs.elements == rhs.elements
    }
}

@available(OpenSwiftUI_v4_0, *)
extension NavigationPath.CodableRepresentation: Equatable {
    public static func == (lhs: NavigationPath.CodableRepresentation, rhs: NavigationPath.CodableRepresentation) -> Bool {
        lhs.elements == rhs.elements
    }
}

// MARK: - The navigator

/// The destinations registered in a stack (or split view) for the types of values pushed.
final class _FinchDestinations {
    var views: [ObjectIdentifier: (Any) -> AnyView] = [:]
}

/// What links and destinations in a stack act on.
struct _FinchNavigator {
    var push: (AnyHashable) -> Void
    var pushView: (AnyView) -> Void
    var pop: () -> Void
    var destinations: _FinchDestinations
}

private struct _FinchNavigatorKey: EnvironmentKey {
    static var defaultValue: _FinchNavigator? { nil }
}

private struct _FinchNavigationCoveredKey: EnvironmentKey {
    static var defaultValue: Bool { false }
}

extension EnvironmentValues {
    var _finchNavigator: _FinchNavigator? {
        get { self[_FinchNavigatorKey.self] }
        set { self[_FinchNavigatorKey.self] = newValue }
    }

    /// Whether the view is in a page another covers (its title and toolbar aren't the window's).
    var _finchNavigationCovered: Bool {
        get { self[_FinchNavigationCoveredKey.self] }
        set { self[_FinchNavigationCoveredKey.self] = newValue }
    }
}

private struct _FinchNavigationBackButtonHiddenPreferenceKey: PreferenceKey {
    static var defaultValue: Bool? { nil }
    static func reduce(value: inout Bool?, nextValue: () -> Bool?) {
        if let next = nextValue() { value = next }
    }
}

private struct _FinchNavigationBackButtonReporter: ViewModifier {
    var isTop: Bool
    @Environment(\._finchNavigationBackButtonHidden) private var hidden

    func body(content: Content) -> some View {
        content.preference(key: _FinchNavigationBackButtonHiddenPreferenceKey.self, value: isTop ? hidden : nil)
    }
}

/// A stack's path, read and changed: its own state or the app's binding.
struct _FinchPathAccess {
    var get: () -> [AnyHashable]
    var append: (AnyHashable) -> Void
    var removeLast: () -> Void
}

private struct _FinchNavigationBackButtonHiddenKey: EnvironmentKey {
    static var defaultValue = false
}

extension EnvironmentValues {
    var _finchNavigationBackButtonHidden: Bool {
        get { self[_FinchNavigationBackButtonHiddenKey.self] }
        set { self[_FinchNavigationBackButtonHiddenKey.self] = newValue }
    }
}

extension View {
    nonisolated public func navigationBarBackButtonHidden(_ hidden: Bool = true) -> some View {
        environment(\._finchNavigationBackButtonHidden, hidden)
    }
}

/// A stack: the root and the pages pushed on it, the top one showing.
struct _FinchNavigationStackView<Root: View>: View {
    var root: Root
    var path: _FinchPathAccess?
    @State private var own: [AnyHashable] = []
    @State private var views: [AnyView] = []
    @State private var destinations = _FinchDestinations()
    @State private var topPageHidesBackButton = false
    @Environment(\._finchNavigationCovered) private var covered

    var body: some View {
        let own = $own, views = $views
        let access = path ?? _FinchPathAccess(get: { own.wrappedValue }, append: { own.wrappedValue.append($0) },
                                              removeLast: { own.wrappedValue.removeLast() })
        let navigator = _FinchNavigator(
            push: access.append,
            pushView: { views.wrappedValue.append($0) },
            pop: {
                if !views.wrappedValue.isEmpty { views.wrappedValue.removeLast() } else if !access.get().isEmpty { access.removeLast() }
            },
            destinations: destinations)
        let pages = access.get().map { value in
            destinations.views[ObjectIdentifier(type(of: value.base))]?(value.base) ?? AnyView(EmptyView())
        } + views.wrappedValue
        return _FinchPages(root: AnyView(root), pages: pages, covered: covered)
            .onPreferenceChange(_FinchNavigationBackButtonHiddenPreferenceKey.self) { hidden in
                topPageHidesBackButton = hidden ?? false
            }
            .environment(\._finchNavigator, navigator)
            .toolbar {
                if !pages.isEmpty && !covered && !topPageHidesBackButton {
                    ToolbarItem(placement: .navigation) {
                        Button { navigator.pop() } label: {
                            Text(verbatim: "\u{2039}").font(.system(size: 22)).frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .help("Back")
                    }
                }
            }
    }
}

/// A root and pages over it, all but the top one covered (hidden, kept).
struct _FinchPages: View {
    var root: AnyView
    var pages: [AnyView]
    var covered: Bool
    var pageAlignment: Alignment = .center

    var body: some View {
        ZStack {
            page(root, top: pages.isEmpty)
            ForEach(pages.indices, id: \._finchPlace) { index in
                page(pages[index], top: index == pages.count - 1)
            }
        }
    }

    private func page(_ view: AnyView, top: Bool) -> some View {
        view
            .modifier(_FinchNavigationBackButtonReporter(isTop: top))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: pageAlignment)
            .opacity(top ? 1 : 0)
            .allowsHitTesting(top)
            .environment(\._finchNavigationCovered, covered || !top)
    }
}

// MARK: - NavigationStack

@available(OpenSwiftUI_v4_0, *)
@MainActor
@preconcurrency
public struct NavigationStack<Data, Root>: View where Root: View {
    var root: Root
    var path: _FinchPathAccess?

    @MainActor
    @preconcurrency
    public init(@ViewBuilder root: () -> Root) where Data == NavigationPath {
        self.root = root()
        self.path = nil
    }

    @MainActor
    @preconcurrency
    public init(path: Binding<NavigationPath>, @ViewBuilder root: () -> Root) where Data == NavigationPath {
        self.root = root()
        self.path = _FinchPathAccess(get: { path.wrappedValue.elements }, append: { path.wrappedValue.elements.append($0) },
                                     removeLast: { path.wrappedValue.elements.removeLast() })
    }

    @MainActor
    @preconcurrency
    public init(path: Binding<Data>, @ViewBuilder root: () -> Root)
        where Data: MutableCollection, Data: RandomAccessCollection, Data: RangeReplaceableCollection, Data.Element: Hashable {
        self.root = root()
        self.path = _FinchPathAccess(
            get: { path.wrappedValue.map(AnyHashable.init) },
            append: { value in
                if let element = value.base as? Data.Element { path.wrappedValue.append(element) }
            },
            removeLast: { path.wrappedValue.removeLast() })
    }

    @MainActor
    @preconcurrency
    public var body: some View {
        _FinchNavigationStackView(root: root, path: path)
    }
}

@available(*, unavailable) extension NavigationStack: Sendable {}

// MARK: - navigationDestination

/// Registers a destination with the stack around it, for values of a type. (An AppKit view,
/// so it's updated whenever the view it's behind is.)
struct _FinchDestinationRegistrar<D: Hashable, C: View>: NSViewRepresentable {
    var destination: (D) -> C

    final class RegistrarView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> RegistrarView { RegistrarView() }

    func updateNSView(_ view: RegistrarView, context: Context) {
        let destination = destination
        context.environment._finchNavigator?.destinations.views[ObjectIdentifier(D.self)] = {
            AnyView(destination($0 as! D))
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: RegistrarView, context: Context) -> CGSize? { .zero }
}

/// Pushes a view while a binding is set, and clears it when popped. (An AppKit view, so it's
/// updated whenever the view it's behind is.)
struct _FinchPresentedDestination<V: View>: NSViewRepresentable {
    var isPresented: Binding<Bool>
    var destination: V

    final class Coordinator {
        var pushed = false
    }

    final class PresenterView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PresenterView { PresenterView() }

    func updateNSView(_ view: PresenterView, context: Context) {
        let coordinator = context.coordinator, isPresented = isPresented
        guard let navigator = context.environment._finchNavigator else { return }
        // after this update: pushing changes the stack's state
        if isPresented.wrappedValue, !coordinator.pushed {
            coordinator.pushed = true
            let page = AnyView(destination.onDisappear {
                coordinator.pushed = false
                if isPresented.wrappedValue { isPresented.wrappedValue = false }
            })
            DispatchQueue.main.async { navigator.pushView(page) }
        } else if !isPresented.wrappedValue, coordinator.pushed {
            coordinator.pushed = false
            DispatchQueue.main.async { navigator.pop() }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PresenterView, context: Context) -> CGSize? { .zero }
}

@available(OpenSwiftUI_v4_0, *)
extension View {
    nonisolated public func navigationDestination<D, C>(for data: D.Type, @ViewBuilder destination: @escaping (D) -> C) -> some View
        where D: Hashable, C: View {
        background(_FinchDestinationRegistrar(destination: destination))
    }

    nonisolated public func navigationDestination<V>(isPresented: Binding<Bool>, @ViewBuilder destination: () -> V) -> some View
        where V: View {
        background(_FinchPresentedDestination(isPresented: isPresented, destination: destination()))
    }

    nonisolated public func navigationDestination<D, C>(item: Binding<D?>, @ViewBuilder destination: @escaping (D) -> C) -> some View
        where D: Hashable, C: View {
        let isPresented = Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
        return background(_FinchPresentedDestination(isPresented: isPresented,
                                                     destination: item.wrappedValue.map { AnyView(destination($0)) } ?? AnyView(EmptyView())))
    }
}

// MARK: - NavigationLink

@available(OpenSwiftUI_v1_0, *)
@MainActor
@preconcurrency
public struct NavigationLink<Label, Destination>: View where Label: View, Destination: View {
    enum Target {
        case value(AnyHashable?)
        case view(Destination, isActive: Binding<Bool>?)
    }

    var label: Label
    var target: Target

    nonisolated init(label: Label, target: Target) {
        self.label = label
        self.target = target
    }

    public init(destination: Destination, @ViewBuilder label: () -> Label) {
        self.init(label: label(), target: .view(destination, isActive: nil))
    }

    public init(destination: Destination, isActive: Binding<Bool>, @ViewBuilder label: () -> Label) {
        self.init(label: label(), target: .view(destination, isActive: isActive))
    }

    public init<V>(destination: Destination, tag: V, selection: Binding<V?>, @ViewBuilder label: () -> Label) where V: Hashable {
        let isActive = Binding(get: { selection.wrappedValue == tag }, set: { selection.wrappedValue = $0 ? tag : nil })
        self.init(label: label(), target: .view(destination, isActive: isActive))
    }

    @MainActor
    @preconcurrency
    public var body: some View {
        _FinchNavigationLinkButton(label: AnyView(label), push: { navigator in
            switch target {
            case let .value(value):
                if let value { navigator?.push(value) }
            case let .view(destination, isActive):
                isActive?.wrappedValue = true
                navigator?.pushView(AnyView(destination.onDisappear { isActive?.wrappedValue = false }))
            }
        })
    }
}

@available(*, unavailable) extension NavigationLink: Sendable {}

/// A link: its label, as a button that pushes (as a row's content, in a list).
struct _FinchNavigationLinkButton: View {
    var label: AnyView
    var push: (_FinchNavigator?) -> Void
    @Environment(\._finchNavigator) private var navigator

    var body: some View {
        let navigator = navigator
        Button { push(navigator) } label: {
            label.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

@available(OpenSwiftUI_v4_0, *)
extension NavigationLink where Destination == Never {
    nonisolated public init<P>(value: P?, @ViewBuilder label: () -> Label) where P: Hashable {
        self.init(label: label(), target: .value(value.map(AnyHashable.init)))
    }

    nonisolated public init<P>(_ titleKey: LocalizedStringKey, value: P?) where Label == Text, P: Hashable {
        self.init(label: Text(titleKey), target: .value(value.map(AnyHashable.init)))
    }

    @_disfavoredOverload
    nonisolated public init<S, P>(_ title: S, value: P?) where Label == Text, S: StringProtocol, P: Hashable {
        self.init(label: Text(title), target: .value(value.map(AnyHashable.init)))
    }

    nonisolated public init<P>(value: P?, @ViewBuilder label: () -> Label) where P: Decodable, P: Encodable, P: Hashable {
        self.init(label: label(), target: .value(value.map(AnyHashable.init)))
    }

    nonisolated public init<P>(_ titleKey: LocalizedStringKey, value: P?) where Label == Text, P: Decodable, P: Encodable, P: Hashable {
        self.init(label: Text(titleKey), target: .value(value.map(AnyHashable.init)))
    }

    @_disfavoredOverload
    nonisolated public init<S, P>(_ title: S, value: P?) where Label == Text, S: StringProtocol, P: Decodable, P: Encodable, P: Hashable {
        self.init(label: Text(title), target: .value(value.map(AnyHashable.init)))
    }
}

@available(OpenSwiftUI_v1_0, *)
extension NavigationLink where Label == Text {
    nonisolated public init(_ titleKey: LocalizedStringKey, destination: Destination) {
        self.init(label: Text(titleKey), target: .view(destination, isActive: nil))
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, destination: Destination) where S: StringProtocol {
        self.init(label: Text(title), target: .view(destination, isActive: nil))
    }

    nonisolated public init(_ titleKey: LocalizedStringKey, destination: Destination, isActive: Binding<Bool>) {
        self.init(label: Text(titleKey), target: .view(destination, isActive: isActive))
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, destination: Destination, isActive: Binding<Bool>) where S: StringProtocol {
        self.init(label: Text(title), target: .view(destination, isActive: isActive))
    }

    nonisolated public init<V>(_ titleKey: LocalizedStringKey, destination: Destination, tag: V, selection: Binding<V?>)
        where V: Hashable {
        let isActive = Binding(get: { selection.wrappedValue == tag }, set: { selection.wrappedValue = $0 ? tag : nil })
        self.init(label: Text(titleKey), target: .view(destination, isActive: isActive))
    }

    @_disfavoredOverload
    nonisolated public init<S, V>(_ title: S, destination: Destination, tag: V, selection: Binding<V?>)
        where S: StringProtocol, V: Hashable {
        let isActive = Binding(get: { selection.wrappedValue == tag }, set: { selection.wrappedValue = $0 ? tag : nil })
        self.init(label: Text(title), target: .view(destination, isActive: isActive))
    }
}

// MARK: - NavigationSplitView

@available(OpenSwiftUI_v4_0, *)
public struct NavigationSplitViewVisibility: Equatable, Codable, Sendable {
    enum Kind: String, Codable {
        case detailOnly, doubleColumn, all, automatic
    }

    var kind: Kind

    public static var detailOnly: NavigationSplitViewVisibility { .init(kind: .detailOnly) }
    public static var doubleColumn: NavigationSplitViewVisibility { .init(kind: .doubleColumn) }
    public static var all: NavigationSplitViewVisibility { .init(kind: .all) }
    public static var automatic: NavigationSplitViewVisibility { .init(kind: .automatic) }

    public static func == (lhs: NavigationSplitViewVisibility, rhs: NavigationSplitViewVisibility) -> Bool {
        lhs.kind == rhs.kind
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(kind)
    }

    public init(from decoder: any Decoder) throws {
        kind = try decoder.singleValueContainer().decode(Kind.self)
    }

    init(kind: Kind) {
        self.kind = kind
    }
}

@available(OpenSwiftUI_v5_0, *)
public struct NavigationSplitViewColumn: Hashable, Sendable {
    enum Kind { case sidebar, content, detail }
    var kind: Kind

    public static var sidebar: NavigationSplitViewColumn { .init(kind: .sidebar) }
    public static var content: NavigationSplitViewColumn { .init(kind: .content) }
    public static var detail: NavigationSplitViewColumn { .init(kind: .detail) }

    public static func == (a: NavigationSplitViewColumn, b: NavigationSplitViewColumn) -> Bool {
        a.kind == b.kind
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(kind)
    }
}

@available(OpenSwiftUI_v4_0, *)
@MainActor
@preconcurrency
public struct NavigationSplitView<Sidebar, Content, Detail>: View where Sidebar: View, Content: View, Detail: View {
    var sidebar: Sidebar
    var content: Content
    var detail: Detail
    var columnVisibility: Binding<NavigationSplitViewVisibility>?

    nonisolated init(sidebar: Sidebar, content: Content, detail: Detail, columnVisibility: Binding<NavigationSplitViewVisibility>?) {
        self.sidebar = sidebar
        self.content = content
        self.detail = detail
        self.columnVisibility = columnVisibility
    }

    public init(@ViewBuilder sidebar: () -> Sidebar, @ViewBuilder content: () -> Content, @ViewBuilder detail: () -> Detail) {
        self.init(sidebar: sidebar(), content: content(), detail: detail(), columnVisibility: nil)
    }

    public init(columnVisibility: Binding<NavigationSplitViewVisibility>, @ViewBuilder sidebar: () -> Sidebar,
                @ViewBuilder content: () -> Content, @ViewBuilder detail: () -> Detail) {
        self.init(sidebar: sidebar(), content: content(), detail: detail(), columnVisibility: columnVisibility)
    }

    public init(@ViewBuilder sidebar: () -> Sidebar, @ViewBuilder detail: () -> Detail) where Content == EmptyView {
        self.init(sidebar: sidebar(), content: EmptyView(), detail: detail(), columnVisibility: nil)
    }

    public init(columnVisibility: Binding<NavigationSplitViewVisibility>, @ViewBuilder sidebar: () -> Sidebar,
                @ViewBuilder detail: () -> Detail) where Content == EmptyView {
        self.init(sidebar: sidebar(), content: EmptyView(), detail: detail(), columnVisibility: columnVisibility)
    }

    @MainActor
    @preconcurrency
    public var body: some View {
        _FinchSplitView(sidebar: AnyView(sidebar), content: Content.self == EmptyView.self ? nil : AnyView(content),
                        detail: AnyView(detail), columnVisibility: columnVisibility)
    }
}

@available(*, unavailable) extension NavigationSplitView: Sendable {}

@available(OpenSwiftUI_v5_0, *)
extension NavigationSplitView {
    nonisolated public init(preferredCompactColumn: Binding<NavigationSplitViewColumn>, @ViewBuilder sidebar: () -> Sidebar,
                            @ViewBuilder content: () -> Content, @ViewBuilder detail: () -> Detail) {
        self.init(sidebar: sidebar(), content: content(), detail: detail(), columnVisibility: nil)
    }

    nonisolated public init(columnVisibility: Binding<NavigationSplitViewVisibility>,
                            preferredCompactColumn: Binding<NavigationSplitViewColumn>, @ViewBuilder sidebar: () -> Sidebar,
                            @ViewBuilder content: () -> Content, @ViewBuilder detail: () -> Detail) {
        self.init(sidebar: sidebar(), content: content(), detail: detail(), columnVisibility: columnVisibility)
    }

    nonisolated public init(preferredCompactColumn: Binding<NavigationSplitViewColumn>, @ViewBuilder sidebar: () -> Sidebar,
                            @ViewBuilder detail: () -> Detail) where Content == EmptyView {
        self.init(sidebar: sidebar(), content: EmptyView(), detail: detail(), columnVisibility: nil)
    }

    nonisolated public init(columnVisibility: Binding<NavigationSplitViewVisibility>,
                            preferredCompactColumn: Binding<NavigationSplitViewColumn>, @ViewBuilder sidebar: () -> Sidebar,
                            @ViewBuilder detail: () -> Detail) where Content == EmptyView {
        self.init(sidebar: sidebar(), content: EmptyView(), detail: detail(), columnVisibility: columnVisibility)
    }
}

/// A column's width, as `navigationSplitViewColumnWidth` gives it.
struct _FinchColumnWidth: Equatable {
    var min: CGFloat?
    var ideal: CGFloat
    var max: CGFloat?
}

/// The height of the title bar its window runs content under (its content view's top safe
/// area), whatever safe area the SwiftUI around it ignores.
struct _FinchTitleInsetReader: NSViewRepresentable {
    var inset: Binding<CGFloat>

    final class ReaderView: NSView {
        var report: ((CGFloat) -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                for name in [NSWindow.didResizeNotification, _FinchWindows.styleDidChangeNotification] {
                    NotificationCenter.default.addObserver(self, selector: #selector(windowChanged), name: name,
                                                           object: window)
                }
            }
            send()
        }
        @objc func windowChanged() { send() }
        override func layout() {
            super.layout()
            send()
        }
        func send() {
            guard let top = window?.contentView?.safeAreaInsets.top else { return }
            if ProcessInfo.processInfo.environment["FINCH_DUMP_VIEWS"] == "1" {
                FileHandle.standardError.write(Data("FINCH_DUMP_VIEWS split view title inset \(top)\n".utf8))
            }
            let report = report
            DispatchQueue.main.async { report?(top) }
        }
    }

    func makeNSView(context: Context) -> ReaderView { ReaderView() }

    func updateNSView(_ view: ReaderView, context: Context) {
        let inset = inset
        view.report = { if inset.wrappedValue != $0 { inset.wrappedValue = $0 } }
        view.send()
    }
}

/// A floating sidebar changes the detail's safe area, but a flexible detail can keep the
/// same minimum size. Grow the window by the inset only when its own minimum did not make it
/// grow already; undo that extra width when the sidebar closes.
struct _FinchSplitWindowSizeReader: NSViewRepresentable {
    var showsSidebar: Bool
    var sidebarInset: CGFloat
    @Binding var contentWidth: CGFloat?

    final class ReaderView: NSView {
        private var desiredVisibility = false
        private var desiredInset: CGFloat = 0
        private var appliedVisibility = false
        private var lastInset: CGFloat = 0
        private var pendingWidth: CGFloat?
        private var requiredWidth: CGFloat?
        private var resizeObserver: NSObjectProtocol?
        var widthChanged: ((CGFloat) -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let resizeObserver {
                NotificationCenter.default.removeObserver(resizeObserver)
                self.resizeObserver = nil
            }
            guard let window else { return }
            resizeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResizeNotification, object: window, queue: .main
            ) { [weak self] _ in
                self?.reportWindowWidth()
            }
            DispatchQueue.main.async { [weak self] in
                self?.adjustWindowSize()
                self?.reportWindowWidth()
            }
        }

        deinit {
            if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
        }

        func reportWindowWidth() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window,
                      let width = window.contentView?.bounds.width, width > 0 else { return }
                guard self.requiredWidth.map({ width + 0.5 >= $0 }) ?? true else { return }
                if let pendingWidth = self.pendingWidth {
                    let reached = self.desiredVisibility ? width + 0.5 >= pendingWidth : width <= pendingWidth + 0.5
                    if reached {
                        self.pendingWidth = nil
                        if !self.desiredVisibility { self.requiredWidth = nil }
                    }
                }
                self.widthChanged?(width)
            }
        }

        func update(showsSidebar: Bool, inset: CGFloat) {
            desiredVisibility = showsSidebar
            desiredInset = inset
            adjustWindowSize()
        }

        private func adjustWindowSize() {
            let previous = appliedVisibility ? lastInset : 0
            let next = desiredVisibility ? desiredInset : 0
            let change = next - previous
            guard let window else {
                return
            }
            guard abs(change) > 0.5 else {
                appliedVisibility = desiredVisibility
                lastInset = desiredInset
                reportWindowWidth()
                return
            }

            let widthBeforeLayout = window.contentRect(forFrameRect: window.frame).width
            window.contentView?.layoutSubtreeIfNeeded()
            let widthAfterLayout = window.contentRect(forFrameRect: window.frame).width
            // A content-size window may already have grown to the new minimum. Keep
            // that size; only add the safe-area width if the window stayed unchanged.
            if abs(widthAfterLayout - widthBeforeLayout) < 0.5 {
                let size = window.contentRect(forFrameRect: window.frame).size
                if size.width > 0, size.height > 0 {
                    let targetWidth = max(1, size.width + change)
                    pendingWidth = targetWidth
                    requiredWidth = desiredVisibility ? targetWidth : nil
                    DispatchQueue.main.async { [weak self] in self?.widthChanged?(targetWidth) }
                    window.setContentSize(NSSize(width: targetWidth, height: size.height))
                }
            }
            keepWindowOnScreen(window)
            appliedVisibility = desiredVisibility
            lastInset = desiredInset
            reportWindowWidth()
        }

        private func keepWindowOnScreen(_ window: NSWindow) {
            guard let screen = window.screen ?? NSScreen.main else { return }
            let visible = screen.visibleFrame
            guard !visible.isEmpty else { return }
            let frame = window.frame
            let x = frame.width <= visible.width
                ? min(max(frame.minX, visible.minX), visible.maxX - frame.width)
                : visible.minX
            if abs(frame.minX - x) > 0.5 {
                window.setFrameOrigin(NSPoint(x: x, y: frame.minY))
            }
        }
    }

    func makeNSView(context: Context) -> ReaderView { ReaderView() }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.widthChanged = { width in
            if abs((contentWidth ?? 0) - width) > 0.5 { contentWidth = width }
        }
        view.update(showsSidebar: showsSidebar, inset: sidebarInset)
    }
}

struct _FinchColumnWidthKey: PreferenceKey {
    static var defaultValue: _FinchColumnWidth? { nil }

    static func reduce(value: inout _FinchColumnWidth?, nextValue: () -> _FinchColumnWidth?) {
        value = value ?? nextValue()
    }
}

/// The split view. With two columns, as macOS 26's: the sidebar floats over the detail
/// column, which runs the full width with the sidebar's width (and a gap of 8) as its
/// leading safe area. With a content column, the columns sit side by side with a divider.
/// Values pushed in the sidebar or content columns replace the detail pages; the detail is
/// a stack.
struct _FinchSplitView: View {
    var sidebar: AnyView
    var content: AnyView?
    var detail: AnyView
    var columnVisibility: Binding<NavigationSplitViewVisibility>?
    @State private var sidebarWidth: _FinchColumnWidth?
    @State private var contentWidth: _FinchColumnWidth?
    @State private var pages: [AnyHashable] = []
    @State private var views: [AnyView] = []
    @State private var destinations = _FinchDestinations()
    @State private var titleInset: CGFloat = 0
    @State private var windowContentWidth: CGFloat?

    var body: some View {
        let pagesBinding = $pages, viewsBinding = $views
        // links in the sidebar and content columns show their value alone in the detail column
        let navigator = _FinchNavigator(
            push: { value in
                viewsBinding.wrappedValue = []
                pagesBinding.wrappedValue = [value]
            },
            pushView: { view in
                pagesBinding.wrappedValue = []
                viewsBinding.wrappedValue = [view]
            },
            pop: {
                if !viewsBinding.wrappedValue.isEmpty { viewsBinding.wrappedValue.removeLast() } else if !pagesBinding.wrappedValue.isEmpty {
                    pagesBinding.wrappedValue.removeLast()
                }
            },
            destinations: destinations)
        let visibility = columnVisibility?.wrappedValue ?? .automatic
        let showsSidebar = visibility != .detailOnly
        let showsContent = content != nil && visibility != .detailOnly
        let detailPages = pages.map { value in
            destinations.views[ObjectIdentifier(type(of: value.base))]?(value.base) ?? AnyView(EmptyView())
        } + views
        if content == nil {
            let width = sidebarWidth ?? _FinchColumnWidth(min: 180, ideal: 220, max: 400)
            let sidebarInset = showsSidebar ? width.ideal + 8 : 0
            let pages = _FinchPages(root: detail, pages: detailPages, covered: false,
                                     pageAlignment: showsSidebar ? .leading : .center)
            let detailColumn = _FinchSplitDetailLayout(keepsLeadingEdge: showsSidebar) { pages }
                .padding(.bottom, titleInset)
                ._safeAreaInsets(EdgeInsets(top: 0, leading: sidebarInset, bottom: 0, trailing: 0))
                // (a width the detail gives its own column isn't the sidebar's)
                .transformPreference(_FinchColumnWidthKey.self) { $0 = nil }
            let split = ZStack(alignment: .topLeading) {
                detailColumn
                if showsSidebar {
                    column(sidebar, width: sidebarWidth, default: width)
                        .onPreferenceChange(_FinchColumnWidthKey.self) { sidebarWidth = $0 }
                        .background(Color(nsColor: .underPageBackgroundColor))
                        .environment(\._finchListStyle, SidebarListStyle().appearance)
                }
            }
            .background(_FinchTitleInsetReader(inset: $titleInset))
            if showsSidebar, let windowContentWidth {
                return AnyView(split
                    .frame(minWidth: windowContentWidth, maxWidth: .infinity, alignment: .leading)
                    .background(_FinchSplitWindowSizeReader(showsSidebar: showsSidebar,
                                                            sidebarInset: width.ideal + 8,
                                                            contentWidth: $windowContentWidth))
                    .environment(\._finchNavigator, navigator))
            }
            return AnyView(split
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(_FinchSplitWindowSizeReader(showsSidebar: showsSidebar,
                                                        sidebarInset: width.ideal + 8,
                                                        contentWidth: $windowContentWidth))
                .environment(\._finchNavigator, navigator))
        }
        return AnyView(HStack(spacing: 0) {
            if showsSidebar {
                column(sidebar, width: sidebarWidth, default: _FinchColumnWidth(min: 180, ideal: 220, max: 400))
                    .onPreferenceChange(_FinchColumnWidthKey.self) { sidebarWidth = $0 }
                    .background(Color(nsColor: .underPageBackgroundColor))
                    .environment(\._finchListStyle, SidebarListStyle().appearance)
                Divider()
            }
            if showsContent, let content {
                column(content, width: contentWidth, default: _FinchColumnWidth(min: 200, ideal: 260, max: 500))
                    .onPreferenceChange(_FinchColumnWidthKey.self) { contentWidth = $0 }
                Divider()
            }
            // as Apple's, the split view has no ideal size: a window opens it at its default
            // as Apple's, the detail column runs the title bar's height below its content as
            // well as above it (a Window with Calculator's content is 304 + 2 × 52 tall)
            _FinchSplitDetailLayout {
                _FinchPages(root: detail, pages: detailPages, covered: false)
            }
            .padding(.bottom, titleInset)
        }
        .background(_FinchTitleInsetReader(inset: $titleInset))
        .environment(\._finchNavigator, navigator))
    }

    /// The detail column fills what it's offered, never less than its content; with no
    /// width offered it takes all there is, with no height its content's.
    struct _FinchSplitDetailLayout: Layout {
        var keepsLeadingEdge = false

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let content = subviews.first?.sizeThatFits(proposal) ?? .zero
            return CGSize(width: proposal.width.map { max($0, content.width) } ?? .infinity,
                          height: proposal.height.map { max($0, content.height) } ?? content.height)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            if keepsLeadingEdge {
                // Keep an oversized detail's leading edge fixed beside a floating sidebar.
                subviews.first?.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: UnitPoint(x: 0, y: 0.5),
                                      proposal: ProposedViewSize(bounds.size))
            } else {
                subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
                                      proposal: ProposedViewSize(bounds.size))
            }
        }
    }

    private func column(_ view: AnyView, width: _FinchColumnWidth?, default fallback: _FinchColumnWidth) -> some View {
        let width = width ?? fallback
        return view.frame(minWidth: width.min ?? width.ideal, idealWidth: width.ideal, maxWidth: width.ideal,
                          maxHeight: .infinity, alignment: .topLeading)
    }
}

@available(OpenSwiftUI_v4_0, *)
extension View {
    nonisolated public func navigationSplitViewColumnWidth(_ width: CGFloat) -> some View {
        preference(key: _FinchColumnWidthKey.self, value: _FinchColumnWidth(min: width, ideal: width, max: width))
    }

    nonisolated public func navigationSplitViewColumnWidth(min: CGFloat? = nil, ideal: CGFloat, max: CGFloat? = nil) -> some View {
        preference(key: _FinchColumnWidthKey.self, value: _FinchColumnWidth(min: min, ideal: ideal, max: max))
    }
}

// MARK: - NavigationView (the original navigation container)

@available(OpenSwiftUI_v1_0, *)
@MainActor
@preconcurrency
public struct NavigationView<Content>: View where Content: View {
    var content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    /// On macOS, the views side by side as columns (the first a sidebar), links showing their
    /// destinations in the last.
    @MainActor
    @preconcurrency
    public var body: some View {
        let views = (content as? _FinchViewSequence)?._finchViews.compactMap { $0 as? any View }.map { AnyView($0) }
            ?? [AnyView(content)]
        if views.count > 1 {
            _FinchSplitView(sidebar: views[0], content: views.count > 2 ? views[1] : nil, detail: views[views.count - 1],
                            columnVisibility: nil)
        } else {
            _FinchNavigationStackView(root: content, path: nil)
        }
    }
}

@available(*, unavailable) extension NavigationView: Sendable {}
