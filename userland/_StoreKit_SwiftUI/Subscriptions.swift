// SPDX-License-Identifier: MIT OR Apache-2.0
// What a subscription store is described with: groups of options, control styles, labels.
//
// Options are products, and there are none (docs/design/STOREKIT.md): SubscriptionStoreView never
// gets as far as laying them out, so groups and sections keep nothing. The control styles do draw
// the options of a configuration.
import StoreKit
import SwiftUI

// MARK: - Content

@preconcurrency @MainActor public protocol StoreContent {
    associatedtype Body: StoreContent
    @StoreContentBuilder var body: Body { get }
    associatedtype _IdentifiedView: View
    var _identifiedContent: IdentifiedStoreContent<_IdentifiedView> { get }
}
public struct IdentifiedStoreContent<IdentifiedView> where IdentifiedView: View {
    internal let view: IdentifiedView
}
extension StoreContent {
    public var _identifiedContent: IdentifiedStoreContent<some View> { IdentifiedStoreContent(view: EmptyView()) }
}
extension Never: StoreContent {}
extension Optional: StoreContent where Wrapped: StoreContent {
    public typealias Body = Never
    public var body: Never { return fatalError("no body") }
    public var _identifiedContent: IdentifiedStoreContent<some View> { IdentifiedStoreContent(view: map { $0._identifiedContent.view }) }
}
extension _ConditionalContent: StoreContent where TrueContent: StoreContent, FalseContent: StoreContent {
    public typealias Body = Never
    public var body: Never { return fatalError("no body") }
    public var _identifiedContent: IdentifiedStoreContent<some View> { IdentifiedStoreContent(view: either) }
    @ViewBuilder private var either: some View {
        switch storage {
        case let .trueContent(content): content._identifiedContent.view
        case let .falseContent(content): content._identifiedContent.view
        }
    }
}
@MainActor @preconcurrency public struct TupleStoreContent<each Content>: StoreContent where repeat each Content: StoreContent {
    nonisolated(unsafe) internal let content: (repeat each Content)
    public typealias Body = Never
    public typealias _IdentifiedView = TupleView<(repeat (each Content)._IdentifiedView)>
    public var body: Never { return fatalError("no body") }
    public var _identifiedContent: IdentifiedStoreContent<TupleView<(repeat (each Content)._IdentifiedView)>> {
        IdentifiedStoreContent(view: TupleView((repeat (each content)._identifiedContent.view)))
    }
    nonisolated internal init(_ content: repeat each Content) { self.content = (repeat each content) }
}
/// What has no more to say: which content it was doesn't matter.
internal struct NoStoreContent: StoreContent {
    typealias Body = Never
    var body: Never { return fatalError("no body") }
    nonisolated init() {}
}
@resultBuilder public struct StoreContentBuilder {
    public static func buildBlock<each Content>(_ content: repeat each Content) -> TupleStoreContent<repeat each Content>
    where repeat each Content: StoreContent { TupleStoreContent(repeat each content) }
    public static func buildExpression<Content>(_ content: Content) -> some StoreContent where Content: StoreContent { content }
    public static func buildIf<Content>(_ section: Content?) -> Content? where Content: StoreContent { section }
    public static func buildEither<TrueContent, FalseContent>(first: TrueContent) -> _ConditionalContent<TrueContent, FalseContent>
    where TrueContent: StoreContent, FalseContent: StoreContent { _ConditionalContent(_storage: .trueContent(first)) }
    public static func buildEither<TrueContent, FalseContent>(second: FalseContent) -> _ConditionalContent<TrueContent, FalseContent>
    where TrueContent: StoreContent, FalseContent: StoreContent { _ConditionalContent(_storage: .falseContent(second)) }
    public static func buildLimitedAvailability(_ content: any StoreContent) -> some StoreContent { NoStoreContent() }
}

@MainActor @preconcurrency public struct AutomaticSubscriptionOptionGroupLabel: View {
    public var body: some View { Text("Subscriptions") }
}
@MainActor @preconcurrency public struct AutomaticSubscriptionStoreMarketingContent: View {
    nonisolated internal init() {}
    public var body: some View {
        Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? ProcessInfo.processInfo.processName).font(.largeTitle)
    }
}

@MainActor @preconcurrency public struct SubscriptionOptionGroup<Content, Label, MarketingContent>: StoreContent
where Content: StoreContent, Label: View, MarketingContent: View {
    public init(isIncluded: @escaping (Product) -> Bool, @ViewBuilder label: () -> Label, @ViewBuilder marketingContent: () -> MarketingContent)
    where Content == Never {}
    public init(@StoreContentBuilder content: () -> Content, @ViewBuilder label: () -> Label, @ViewBuilder marketingContent: () -> MarketingContent) {}
    public typealias Body = Never
    public var body: Never { return fatalError("no body") }
    public var _identifiedContent: IdentifiedStoreContent<some View> { IdentifiedStoreContent(view: EmptyView()) }
}
extension SubscriptionOptionGroup where MarketingContent == AutomaticSubscriptionStoreMarketingContent {
    public init(isIncluded: @escaping (Product) -> Bool, @ViewBuilder label: () -> Label) where Content == Never {}
    public init(@StoreContentBuilder content: () -> Content, @ViewBuilder label: () -> Label) {}
}
extension SubscriptionOptionGroup where Label == AutomaticSubscriptionOptionGroupLabel {
    public init(isIncluded: @escaping (Product) -> Bool, @ViewBuilder marketingContent: () -> MarketingContent) where Content == Never {}
    public init(@StoreContentBuilder content: () -> Content, @ViewBuilder marketingContent: () -> MarketingContent) {}
}
extension SubscriptionOptionGroup where Label == AutomaticSubscriptionOptionGroupLabel, MarketingContent == AutomaticSubscriptionStoreMarketingContent {
    public init(isIncluded: @escaping (Product) -> Bool) where Content == Never {}
    public init(@StoreContentBuilder content: () -> Content) {}
}
extension SubscriptionOptionGroup where Label == Text {
    public init(_ label: LocalizedStringKey, isIncluded: @escaping (Product) -> Bool, @ViewBuilder marketingContent: () -> MarketingContent)
    where Content == Never {}
    @_disfavoredOverload
    public init(_ label: some StringProtocol, isIncluded: @escaping (Product) -> Bool, @ViewBuilder marketingContent: () -> MarketingContent)
    where Content == Never {}
    public init(_ label: LocalizedStringKey, @StoreContentBuilder content: () -> Content, @ViewBuilder marketingContent: () -> MarketingContent) {}
    @_disfavoredOverload
    public init(_ label: some StringProtocol, @StoreContentBuilder content: () -> Content, @ViewBuilder marketingContent: () -> MarketingContent) {}
}
extension SubscriptionOptionGroup where Label == Text, MarketingContent == AutomaticSubscriptionStoreMarketingContent {
    public init(_ label: LocalizedStringKey, isIncluded: @escaping (Product) -> Bool) where Content == Never {}
    @_disfavoredOverload
    public init(_ label: some StringProtocol, isIncluded: @escaping (Product) -> Bool) where Content == Never {}
    public init(_ label: LocalizedStringKey, @StoreContentBuilder content: () -> Content) {}
    @_disfavoredOverload
    public init(_ label: some StringProtocol, @StoreContentBuilder content: () -> Content) {}
}
@MainActor @preconcurrency public struct SubscriptionOptionGroupSet<GroupID, Label, MarketingContent>: StoreContent
where GroupID: Hashable, Label: View, MarketingContent: View {
    public init(idType: GroupID.Type = GroupID.self, groupedBy transform: @escaping (Product) -> GroupID,
                @ViewBuilder label: @escaping (GroupID) -> Label, @ViewBuilder marketingContent: @escaping (GroupID) -> MarketingContent) {}
    public init(idType: GroupID.Type = GroupID.self, groupedBy transform: @escaping (Product) -> GroupID,
                @ViewBuilder label: @escaping (GroupID) -> Label) where MarketingContent == AutomaticSubscriptionStoreMarketingContent {}
    public typealias Body = Never
    public var body: Never { return fatalError("no body") }
    public var _identifiedContent: IdentifiedStoreContent<some View> { IdentifiedStoreContent(view: EmptyView()) }
}
@MainActor @preconcurrency public struct SubscriptionPeriodGroupSet<Label, MarketingContent>: StoreContent where Label: View, MarketingContent: View {
    public init(@ViewBuilder marketingContent: @escaping (Product.SubscriptionPeriod?) -> MarketingContent,
                @ViewBuilder label: @escaping (Product.SubscriptionPeriod?) -> Label) {}
    public init(@ViewBuilder marketingContent: @escaping (Product.SubscriptionPeriod?) -> MarketingContent)
    where Label == AutomaticSubscriptionOptionGroupLabel {}
    public init() where Label == AutomaticSubscriptionOptionGroupLabel, MarketingContent == AutomaticSubscriptionStoreMarketingContent {}
    public var body: some StoreContent { NoStoreContent() }
}
@MainActor @preconcurrency public struct SubscriptionOptionSection<Header, Content, Footer>: StoreContent
where Header: View, Content: StoreContent, Footer: View {
    public typealias Body = Never
    public var body: Never { return fatalError("no body") }
    public var _identifiedContent: IdentifiedStoreContent<some View> { IdentifiedStoreContent(view: EmptyView()) }
}
extension SubscriptionOptionSection where Content == Never {
    public init(isIncluded: @escaping (Product) -> Bool, @ViewBuilder header: () -> Header = EmptyView.init,
                @ViewBuilder footer: () -> Footer = EmptyView.init) {}
}
extension SubscriptionOptionSection where Header == Text, Content == Never {
    public init(_ title: LocalizedStringKey, isIncluded: @escaping (Product) -> Bool, @ViewBuilder footer: () -> Footer = EmptyView.init) {}
    @_disfavoredOverload
    public init(_ title: some StringProtocol, isIncluded: @escaping (Product) -> Bool, @ViewBuilder footer: () -> Footer = EmptyView.init) {}
}
@MainActor @preconcurrency public struct SubscriptionStoreContentView<Content>: View where Content: StoreContent {
    nonisolated(unsafe) internal let content: Content
    nonisolated internal init(_ content: Content) { self.content = content }
    public var body: some View { content._identifiedContent.view }
}

// MARK: - Where the controls are

public struct SubscriptionStoreControlPlacementKey: Hashable, Sendable {
    /* (as macOS's: what is automatic for one style isn't for another) */
    internal enum Place: Hashable { case automatic(String), scrollView, bottomBar, buttonsInBottomBar }
    internal let place: Place
    public static var scrollView: Self { Self(place: .scrollView) }
    public static var bottomBar: Self { Self(place: .bottomBar) }
    public static var buttonsInBottomBar: Self { Self(place: .buttonsInBottomBar) }
    internal static func automatic(_ style: String) -> Self { Self(place: .automatic(style)) }
    internal var isAutomatic: Bool { if case .automatic = place { true } else { false } }
}
public protocol SubscriptionStoreControlPlacement: RawRepresentable where RawValue == SubscriptionStoreControlPlacementKey {
    static var automatic: Self { get }
}
public struct AutomaticSubscriptionStoreControlPlacement: SubscriptionStoreControlPlacement {
    private let key: SubscriptionStoreControlPlacementKey
    public var rawValue: SubscriptionStoreControlPlacementKey { key }
    public init(rawValue: SubscriptionStoreControlPlacementKey) { key = rawValue }
    public static var automatic: Self { Self(rawValue: .automatic("")) }
    public static var scrollView: Self { Self(rawValue: .scrollView) }
    public static var bottomBar: Self { Self(rawValue: .bottomBar) }
    public static var buttonsInBottomBar: Self { Self(rawValue: .buttonsInBottomBar) }
}

// MARK: - Control styles

@preconcurrency @MainActor public protocol SubscriptionStoreControlStyle {
    associatedtype Body: View
    associatedtype Placement: SubscriptionStoreControlPlacement = AutomaticSubscriptionStoreControlPlacement
    typealias Configuration = SubscriptionStoreControlStyleConfiguration
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
}
public struct SubscriptionStoreControlStyleConfiguration {
    @MainActor @preconcurrency public struct Icon: View {
        @usableFromInline
        internal var icon: AnyView
        public var body: some View { icon }
    }
    public struct Section: Identifiable {
        public struct ID: Hashable { internal let index: Int }
        @MainActor @preconcurrency public struct Header: View {
            internal let content: AnyView
            public var body: some View { content }
        }
        @MainActor @preconcurrency public struct Footer: View {
            internal let content: AnyView
            public var body: some View { content }
        }
        public var id: ID
        public var header: Header?
        public var options: [Option]
        public var footer: Footer?
    }
    @dynamicMemberLookup public struct Option {
        internal let product: Product
        internal let offer: Product.SubscriptionOffer?
        internal let ownIcon: Icon?
        public var subscription: Product { _read { yield product } }
        public var activeOffer: Product.SubscriptionOffer? { _read { yield offer } }
        public var icon: Icon? { ownIcon }
        /// Refused, as every purchase is.
        public func subscribe() {
            let product = product
            Task { @MainActor in _ = try? await product.purchase() }
        }
        public subscript<T>(dynamicMember keyPath: KeyPath<Product, T>) -> T { product[keyPath: keyPath] }
        public subscript<T>(dynamicMember keyPath: KeyPath<Product.SubscriptionInfo, T>) -> T? { product.subscription?[keyPath: keyPath] }
        public subscript<T>(dynamicMember keyPath: KeyPath<Product.SubscriptionInfo, T?>) -> T? { product.subscription?[keyPath: keyPath] }
    }
    @dynamicMemberLookup public struct PickerOption {
        internal let option: Option
        public var subscription: Product { _read { yield option.product } }
        public let isSelected: Bool
        public var icon: Icon? { option.icon }
        public var activeOffer: Product.SubscriptionOffer? { _read { yield option.offer } }
        public subscript<T>(dynamicMember keyPath: KeyPath<Product, T>) -> T { option.product[keyPath: keyPath] }
        public subscript<T>(dynamicMember keyPath: KeyPath<Product.SubscriptionInfo, T>) -> T? { option[dynamicMember: keyPath] }
        public subscript<T>(dynamicMember keyPath: KeyPath<Product.SubscriptionInfo, T?>) -> T? { option[dynamicMember: keyPath] }
    }
    internal let description: Visibility, group: String, renews: Product?, allSections: [Section]
    public var descriptionVisibility: Visibility { description }
    public var groupDisplayName: String { group }
    public var autoRenewPreference: Product? { renews }
    public var sections: [Section] { allSections }
    public var options: [Option] { sections.flatMap(\.options) }
    public var allOptions: [Product] { options.map(\.product) }
}
extension SubscriptionStoreControlStyleConfiguration.Option: Identifiable, Hashable {
    public var id: Product.ID { product.id }
    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.product == rhs.product && lhs.offer == rhs.offer }
    public func hash(into hasher: inout Hasher) {
        hasher.combine(product)
        hasher.combine(offer)
    }
}
extension SubscriptionStoreControlStyleConfiguration.PickerOption: Identifiable, Hashable {
    public var id: Product.ID { option.id }
    public static func == (a: Self, b: Self) -> Bool { a.option == b.option && a.isSelected == b.isSelected }
    public func hash(into hasher: inout Hasher) {
        hasher.combine(option)
        hasher.combine(isSelected)
    }
}

/// The options one under the other, each with its button.
internal struct OptionButtons: View {
    let configuration: SubscriptionStoreControlStyleConfiguration
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(configuration.sections) { section in
                section.header
                ForEach(section.options) { SubscriptionStoreButton($0) }
                section.footer
            }
        }
    }
}
/// The options to choose from, and one button for the chosen one.
internal struct OptionPicker: View {
    let configuration: SubscriptionStoreControlStyleConfiguration
    var body: some View {
        SubscriptionStorePicker(configuration, pickerOptionContent: { SubscriptionStorePickerOption($0) }, confirmation: { SubscriptionStoreButton($0) })
    }
}

@MainActor @preconcurrency public struct AutomaticSubscriptionStoreControlStyle: SubscriptionStoreControlStyle {
    public struct Placement: SubscriptionStoreControlPlacement {
        private let key: SubscriptionStoreControlPlacementKey
        private init(_ key: SubscriptionStoreControlPlacementKey) { self.key = key }
        public var rawValue: SubscriptionStoreControlPlacementKey { key }
        public init?(rawValue: SubscriptionStoreControlPlacementKey) {
            guard rawValue.isAutomatic else { return nil }
            key = rawValue
        }
        public static var automatic: Self { Self(.automatic("Automatic")) }
    }
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { OptionPicker(configuration: configuration) }
}
@MainActor @preconcurrency public struct ButtonsSubscriptionStoreControlStyle: SubscriptionStoreControlStyle {
    public struct Placement: SubscriptionStoreControlPlacement {
        private let key: SubscriptionStoreControlPlacementKey
        private init(_ key: SubscriptionStoreControlPlacementKey) { self.key = key }
        public var rawValue: SubscriptionStoreControlPlacementKey { key }
        public init?(rawValue: SubscriptionStoreControlPlacementKey) {
            guard [.scrollView, .bottomBar].contains(rawValue) else { return nil }
            key = rawValue
        }
        public static var automatic: Self { Self(.automatic("Buttons")) }
        public static var scrollView: Self { Self(rawValue: .scrollView)! }
        public static var bottomBar: Self { Self(rawValue: .bottomBar)! }
    }
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { OptionButtons(configuration: configuration) }
}
@MainActor @preconcurrency public struct PickerSubscriptionStoreControlStyle: SubscriptionStoreControlStyle {
    public struct Placement: SubscriptionStoreControlPlacement {
        private let key: SubscriptionStoreControlPlacementKey
        private init(_ key: SubscriptionStoreControlPlacementKey) { self.key = key }
        public var rawValue: SubscriptionStoreControlPlacementKey { key }
        public init?(rawValue: SubscriptionStoreControlPlacementKey) {
            guard [.scrollView, .buttonsInBottomBar].contains(rawValue) else { return nil }
            key = rawValue
        }
        public static var automatic: Self { Self(.automatic("Picker")) }
        public static var scrollView: Self { Self(rawValue: .scrollView)! }
        public static var buttonsInBottomBar: Self { Self(rawValue: .buttonsInBottomBar)! }
    }
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { OptionPicker(configuration: configuration) }
}
@MainActor @preconcurrency public struct ProminentPickerSubscriptionStoreControlStyle: SubscriptionStoreControlStyle {
    public typealias Placement = PickerSubscriptionStoreControlStyle.Placement
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { OptionPicker(configuration: configuration) }
}
@MainActor @preconcurrency public struct CompactPickerSubscriptionStoreControlStyle: SubscriptionStoreControlStyle {
    public struct Placement: SubscriptionStoreControlPlacement {
        private let key: SubscriptionStoreControlPlacementKey
        private init(_ key: SubscriptionStoreControlPlacementKey) { self.key = key }
        public var rawValue: SubscriptionStoreControlPlacementKey { key }
        public init?(rawValue: SubscriptionStoreControlPlacementKey) { key = rawValue }
        public static var automatic: Self { Self(.automatic("CompactPicker")) }
        public static var scrollView: Self { Self(rawValue: .scrollView)! }
        public static var bottomBar: Self { Self(rawValue: .bottomBar)! }
        public static var buttonsInBottomBar: Self { Self(rawValue: .buttonsInBottomBar)! }
    }
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { OptionPicker(configuration: configuration) }
}
@MainActor @preconcurrency public struct PagedPickerSubscriptionStoreControlStyle: SubscriptionStoreControlStyle {
    public struct Placement: SubscriptionStoreControlPlacement {
        private let key: SubscriptionStoreControlPlacementKey
        private init(_ key: SubscriptionStoreControlPlacementKey) { self.key = key }
        public var rawValue: SubscriptionStoreControlPlacementKey { key }
        public init?(rawValue: SubscriptionStoreControlPlacementKey) { key = rawValue }
        public static var automatic: Self { Self(.automatic("PagedPicker")) }
        public static var scrollView: Self { Self(rawValue: .scrollView)! }
        public static var bottomBar: Self { Self(rawValue: .bottomBar)! }
        public static var buttonsInBottomBar: Self { Self(rawValue: .buttonsInBottomBar)! }
    }
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { OptionPicker(configuration: configuration) }
}
@MainActor @preconcurrency public struct PagedProminentPickerSubscriptionStoreControlStyle: SubscriptionStoreControlStyle {
    public typealias Placement = PagedPickerSubscriptionStoreControlStyle.Placement
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { OptionPicker(configuration: configuration) }
}
extension SubscriptionStoreControlStyle where Self == AutomaticSubscriptionStoreControlStyle { public static var automatic: Self { Self() } }
extension SubscriptionStoreControlStyle where Self == ButtonsSubscriptionStoreControlStyle { public static var buttons: Self { Self() } }
extension SubscriptionStoreControlStyle where Self == PickerSubscriptionStoreControlStyle { public static var picker: Self { Self() } }
extension SubscriptionStoreControlStyle where Self == ProminentPickerSubscriptionStoreControlStyle { public static var prominentPicker: Self { Self() } }
extension SubscriptionStoreControlStyle where Self == CompactPickerSubscriptionStoreControlStyle { public static var compactPicker: Self { Self() } }
extension SubscriptionStoreControlStyle where Self == PagedPickerSubscriptionStoreControlStyle { public static var pagedPicker: Self { Self() } }
extension SubscriptionStoreControlStyle where Self == PagedProminentPickerSubscriptionStoreControlStyle {
    public static var pagedProminentPicker: Self { Self() }
}

// MARK: - The pieces of a control style

extension SubscriptionStoreControlStyle {
    public typealias SubscriptionPicker = SubscriptionStorePicker
    public typealias SubscriptionPickerOption = SubscriptionStorePickerOption
    public typealias SubscribeButton = SubscriptionStoreButton
}
@MainActor @preconcurrency public struct SubscriptionStoreButton: View {
    internal let option: SubscriptionStoreControlStyleConfiguration.Option
    public init(_ option: SubscriptionStoreControlStyleConfiguration.Option) { self.option = option }
    public var body: some View {
        Button(action: option.subscribe) {
            VStack {
                Text(option.product.displayName)
                Text(option.product.displayPrice).font(.caption)
            }
        }
    }
}
@MainActor @preconcurrency public struct AutomaticSubscriptionStorePickerOptionLabel: View {
    internal let option: SubscriptionStoreControlStyleConfiguration.PickerOption
    public var body: some View {
        HStack {
            option.icon
            VStack(alignment: .leading) {
                Text(option.subscription.displayName)
                Text(option.subscription.displayPrice).font(.caption)
            }
            Spacer()
            if option.isSelected { Image(systemName: "checkmark") }
        }
    }
}
/// The chosen option, for the options inside a picker.
internal struct SelectedOption: EnvironmentKey {
    static var defaultValue: Binding<SubscriptionStoreControlStyleConfiguration.Option?>? { nil }
}
extension EnvironmentValues {
    internal var selectedOption: Binding<SubscriptionStoreControlStyleConfiguration.Option?>? {
        get { self[SelectedOption.self] }
        set { self[SelectedOption.self] = newValue }
    }
}
@MainActor @preconcurrency public struct SubscriptionStorePickerOption<Label>: View where Label: View {
    internal let option: SubscriptionStoreControlStyleConfiguration.Option
    internal let label: (SubscriptionStoreControlStyleConfiguration.PickerOption) -> Label
    @Environment(\.selectedOption) private var selection
    public init(_ option: SubscriptionStoreControlStyleConfiguration.Option,
                @ViewBuilder label: @escaping (SubscriptionStoreControlStyleConfiguration.PickerOption) -> Label) {
        self.option = option
        self.label = label
    }
    public init(_ option: SubscriptionStoreControlStyleConfiguration.Option) where Label == AutomaticSubscriptionStorePickerOptionLabel {
        self.init(option) { AutomaticSubscriptionStorePickerOptionLabel(option: $0) }
    }
    public init(_ option: SubscriptionStoreControlStyleConfiguration.PickerOption) where Label == AutomaticSubscriptionStorePickerOptionLabel {
        self.init(option.option)
    }
    public var body: some View {
        Button { selection?.wrappedValue = option } label: {
            label(.init(option: option, isSelected: selection?.wrappedValue == option))
        }.buttonStyle(.plain)
    }
}
@MainActor @preconcurrency public struct SubscriptionStorePicker<PickerContent, ConfirmationContent>: View
where PickerContent: View, ConfirmationContent: View {
    internal typealias Option = SubscriptionStoreControlStyleConfiguration.Option
    internal let given: Binding<Option?>?
    internal let content: (Option?) -> AnyView
    internal let confirmation: (Option) -> ConfirmationContent
    @State private var own: Option?

    public init(@ViewBuilder pickerContent: () -> PickerContent,
                @ViewBuilder confirmation: @escaping (SubscriptionStoreControlStyleConfiguration.Option) -> ConfirmationContent) {
        let picker = AnyView(pickerContent())
        (given, content, self.confirmation) = (nil, { _ in picker }, confirmation)
    }
    public init(selection: Binding<SubscriptionStoreControlStyleConfiguration.Option?>, @ViewBuilder pickerContent: () -> PickerContent,
                @ViewBuilder confirmation: @escaping (SubscriptionStoreControlStyleConfiguration.Option) -> ConfirmationContent) {
        let picker = AnyView(pickerContent())
        (given, content, self.confirmation) = (selection, { _ in picker }, confirmation)
    }
    public init(_ configuration: SubscriptionStoreControlStyleConfiguration,
                @ViewBuilder pickerOptionContent: @escaping (SubscriptionStoreControlStyleConfiguration.PickerOption) -> PickerContent,
                @ViewBuilder confirmation: @escaping (SubscriptionStoreControlStyleConfiguration.Option) -> ConfirmationContent) {
        (given, content, self.confirmation) = (nil, Self.list(configuration, pickerOptionContent), confirmation)
    }
    public init(_ configuration: SubscriptionStoreControlStyleConfiguration, selection: Binding<SubscriptionStoreControlStyleConfiguration.Option?>,
                @ViewBuilder pickerOptionContent: @escaping (SubscriptionStoreControlStyleConfiguration.PickerOption) -> PickerContent,
                @ViewBuilder confirmation: @escaping (SubscriptionStoreControlStyleConfiguration.Option) -> ConfirmationContent) {
        (given, content, self.confirmation) = (selection, Self.list(configuration, pickerOptionContent), confirmation)
    }
    private static func list(_ configuration: SubscriptionStoreControlStyleConfiguration,
                             _ each: @escaping (SubscriptionStoreControlStyleConfiguration.PickerOption) -> PickerContent) -> (Option?) -> AnyView {
        { selected in AnyView(ForEach(configuration.options) { each(.init(option: $0, isSelected: $0 == selected)) }) }
    }
    public var body: some View {
        let selection = given ?? $own
        VStack {
            content(selection.wrappedValue)
            if let option = selection.wrappedValue { confirmation(option) }
        }.environment(\.selectedOption, selection)
    }
}

// MARK: - Labels, groups' styles and backgrounds

public struct SubscriptionStoreButtonLabel: Hashable {
    internal enum Lines { case automatic, one, many }
    internal enum Says { case automatic, action, displayName, price }
    internal var lines = Lines.automatic
    internal var says = Says.automatic
    public static var automatic: Self { Self() }
    public static var singleLine: Self { Self(lines: .one) }
    public static var multiline: Self { Self(lines: .many) }
    public static var action: Self { Self(says: .action) }
    public static var displayName: Self { Self(says: .displayName) }
    public static var price: Self { Self(says: .price) }
    public var singleLine: Self { Self(lines: .one, says: says) }
    public var multiline: Self { Self(lines: .many, says: says) }
    public var action: Self { Self(lines: lines, says: .action) }
    public var displayName: Self { Self(lines: lines, says: .displayName) }
    public var price: Self { Self(lines: lines, says: .price) }
}
public struct SubscriptionStoreControlBackground {
    internal enum Kind { case automatic, gradientMaterial }
    internal let kind: Kind
    public static var automatic: Self { Self(kind: .automatic) }
    public static var gradientMaterial: Self { Self(kind: .gradientMaterial) }
}
public protocol SubscriptionOptionGroupStyle {
    func _transformStyle(_ style: inout SubscriptionOptionGroupStyleOutput)
}
public struct SubscriptionOptionGroupStyleOutput {
    internal enum Kind { case automatic, tabs, links }
    internal var kind = Kind.automatic
}
public struct AutomaticSubscriptionOptionGroupStyle: SubscriptionOptionGroupStyle {
    public init() {}
    public func _transformStyle(_ style: inout SubscriptionOptionGroupStyleOutput) { style.kind = .automatic }
}
public struct TabsSubscriptionOptionGroupStyle: SubscriptionOptionGroupStyle {
    public init() {}
    public func _transformStyle(_ style: inout SubscriptionOptionGroupStyleOutput) { style.kind = .tabs }
}
public struct LinksSubscriptionOptionGroupStyle: SubscriptionOptionGroupStyle {
    public init() {}
    public func _transformStyle(_ style: inout SubscriptionOptionGroupStyleOutput) { style.kind = .links }
}
extension SubscriptionOptionGroupStyle where Self == AutomaticSubscriptionOptionGroupStyle { public static var automatic: Self { Self() } }
extension SubscriptionOptionGroupStyle where Self == TabsSubscriptionOptionGroupStyle { public static var tabs: Self { Self() } }
extension SubscriptionOptionGroupStyle where Self == LinksSubscriptionOptionGroupStyle { public static var links: Self { Self() } }

// MARK: - How options would look
//
// These say how a store draws its options, or what is offered with them. With no options there is
// nothing for them to change, and the view stays as it is.

extension View {
    nonisolated public func subscriptionStoreControlStyle(_ style: some SubscriptionStoreControlStyle) -> some View { self }
    nonisolated public func subscriptionStoreControlStyle<S>(_ style: S, placement: S.Placement) -> some View where S: SubscriptionStoreControlStyle { self }
    nonisolated public func subscriptionStoreControlIcon(@ViewBuilder icon: @escaping (Product, Product.SubscriptionInfo) -> some View) -> some View { self }
    nonisolated public func subscriptionStoreControlBackground(_ backgroundStyle: some ShapeStyle) -> some View { self }
    nonisolated public func subscriptionStoreControlBackground(_ backgroundStyle: SubscriptionStoreControlBackground) -> some View { self }
    nonisolated public func subscriptionStorePickerItemBackground(_ backgroundStyle: some ShapeStyle) -> some View { self }
    nonisolated public func subscriptionStorePickerItemBackground(_ backgroundStyle: some ShapeStyle, in shape: some Shape) -> some View { self }
    nonisolated public func subscriptionStoreOptionGroupStyle(_ style: some SubscriptionOptionGroupStyle) -> some View { self }
    nonisolated public func subscriptionStoreButtonLabel(_ label: SubscriptionStoreButtonLabel) -> some View { self }
    nonisolated public func preferredSubscriptionOffer(_ offer: @escaping (_ product: Product, _ subscription: Product.SubscriptionInfo,
        _ eligibleOffers: [Product.SubscriptionOffer]) -> Product.SubscriptionOffer?) -> some View { self }
    nonisolated public func subscriptionPromotionalOffer(
        offer: @escaping (_ product: Product, _ subscriptionInfo: Product.SubscriptionInfo) -> Product.SubscriptionOffer?,
        signature: @escaping (_ product: Product, _ subscriptionInfo: Product.SubscriptionInfo, _ promotionalOffer: Product.SubscriptionOffer) async throws
            -> Product.SubscriptionOffer.Signature) -> some View { self }
    nonisolated public func subscriptionPromotionalOffer(
        offer: @escaping (_ product: Product, _ subscriptionInfo: Product.SubscriptionInfo) -> Product.SubscriptionOffer?,
        compactJWS: @escaping (_ product: Product, _ subscriptionInfo: Product.SubscriptionInfo, _ promotionalOffer: Product.SubscriptionOffer) async throws
            -> String) -> some View { self }
    nonisolated public func subscriptionIntroductoryOffer(
        applyOffer: @escaping (_ product: Product, _ subscriptionInfo: Product.SubscriptionInfo) -> Bool,
        compactJWS: @escaping (_ product: Product, _ subscriptionInfo: Product.SubscriptionInfo) async throws -> String) -> some View { self }
}
extension StoreContent {
    nonisolated public func subscriptionStoreControlStyle<S>(_ style: S, placement: S.Placement = .automatic) -> some StoreContent
    where S: SubscriptionStoreControlStyle { self }
    nonisolated public func subscriptionStoreControlBackground(_ backgroundStyle: some ShapeStyle) -> some StoreContent { self }
    nonisolated public func subscriptionStoreControlBackground(_ backgroundStyle: SubscriptionStoreControlBackground) -> some StoreContent { self }
    nonisolated public func subscriptionStorePickerItemBackground(_ backgroundStyle: some ShapeStyle) -> some StoreContent { self }
    nonisolated public func subscriptionStorePickerItemBackground(_ backgroundStyle: some ShapeStyle, in shape: some Shape) -> some StoreContent { self }
    public func subscriptionStoreOptionGroupStyle(_ style: some SubscriptionOptionGroupStyle) -> some StoreContent { self }
    nonisolated public func subscriptionStoreButtonLabel(_ label: SubscriptionStoreButtonLabel) -> some StoreContent { self }
    nonisolated public func storeButton(_ visibility: Visibility, for buttonKinds: StoreButtonKind...) -> some StoreContent { self }
    public func productDescription(_ visibility: Visibility) -> some StoreContent { self }
}
