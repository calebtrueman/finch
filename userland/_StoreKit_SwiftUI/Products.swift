// SPDX-License-Identifier: MIT OR Apache-2.0
// Product and store views, and the modifiers that ask the App Store something.
//
// There is no store (docs/design/STOREKIT.md). Tasks tell of loading and then of the failure, a
// presentation ends as soon as it is asked for with StoreKit's error, and nothing is put up in the
// store's name. A purchase ends as StoreKit's does: refused.
@_exported import StoreKit
import SwiftUI

// MARK: - States of tasks

public enum EntitlementTaskState<Value> {
    case loading
    case failure(any Error)
    case success(Value)
}
extension EntitlementTaskState: Sendable where Value: Sendable {}
extension EntitlementTaskState {
    public var value: Value? { if case let .success(value) = self { return value } else { return nil } }
    public func map<NewValue>(_ transform: (Value) throws -> NewValue) rethrows -> EntitlementTaskState<NewValue> {
        try flatMap { .success(try transform($0)) }
    }
    public func map<NewValue>(_ transform: (Value) async throws -> NewValue) async rethrows -> EntitlementTaskState<NewValue> {
        try await flatMap { .success(try await transform($0)) }
    }
    public func flatMap<NewValue>(_ transform: (Value) throws -> EntitlementTaskState<NewValue>) rethrows -> EntitlementTaskState<NewValue> {
        switch self {
        case .loading: return .loading
        case let .failure(error): return .failure(error)
        case let .success(value): return try transform(value)
        }
    }
    public func flatMap<NewValue>(_ transform: (Value) async throws -> EntitlementTaskState<NewValue>) async rethrows -> EntitlementTaskState<NewValue> {
        switch self {
        case .loading: return .loading
        case let .failure(error): return .failure(error)
        case let .success(value): return try await transform(value)
        }
    }
}
extension EntitlementTaskState where Value == VerificationResult<StoreKit.Transaction>? {
    public var transaction: VerificationResult<StoreKit.Transaction>? { value ?? nil }
}
extension Product {
    public enum TaskState: Sendable {
        case loading
        case unavailable
        case failure(any Error)
        case success(Product)
    }
    public enum CollectionTaskState: Sendable {
        case loading
        case failure(any Error)
        case success([Product], unavailable: [Product.ID])
    }
    public struct SubscriptionRelationship: OptionSet, Hashable {
        public var rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let current = SubscriptionRelationship(rawValue: 1)
        public static let downgrade = SubscriptionRelationship(rawValue: 2)
        public static let crossgrade = SubscriptionRelationship(rawValue: 4)
        public static let upgrade = SubscriptionRelationship(rawValue: 8)
        public static let all: SubscriptionRelationship = [.current, .downgrade, .crossgrade, .upgrade]
    }
}
extension Product.TaskState {
    public var product: Product? { if case let .success(product) = self { return product } else { return nil } }
}
extension Product.CollectionTaskState {
    public var products: [Product]? { if case let .success(products, _) = self { return products } else { return nil } }
}
public enum ProductIconPhase {
    case success(Image)
    case failure(any Error)
    case unavailable
    case loading
}
extension ProductIconPhase {
    public var promotionalIcon: Image? { if case let .success(image) = self { return image } else { return nil } }
    public var error: (any Error)? { if case let .failure(error) = self { return error } else { return nil } }
}

private func load(_ identifiers: [Product.ID]) async -> Product.CollectionTaskState {
    do {
        let found = try await Product.products(for: identifiers)
        return .success(found, unavailable: identifiers.filter { id in !found.contains { $0.id == id } })
    } catch { return .failure(error) }
}
private func load(_ identifier: Product.ID) async -> Product.TaskState {
    switch await load([identifier]) {
    case .loading: return .loading
    case let .failure(error): return .failure(error)
    case let .success(found, _): return found.first.map { .success($0) } ?? .unavailable
    }
}

extension View {
    nonisolated public func storeProductTask(for id: Product.ID, priority: TaskPriority = .medium,
                                             action: @escaping (Product.TaskState) async -> ()) -> some View {
        task(id: id, priority: priority) {
            await action(.loading)
            await action(load(id))
        }
    }
    nonisolated public func storeProductsTask(for ids: some Collection<Product.ID> & Sendable & Equatable, priority: TaskPriority = .medium,
                                              action: @escaping (Product.CollectionTaskState) async -> ()) -> some View {
        task(id: Array(ids), priority: priority) {
            await action(.loading)
            await action(load(Array(ids)))
        }
    }
    /// (StoreKit knows without a store that nothing was bought: there is no entitlement)
    nonisolated public func currentEntitlementTask(for productID: String, priority: TaskPriority = .medium,
                                                   action: @escaping (EntitlementTaskState<VerificationResult<StoreKit.Transaction>?>) async -> ()) -> some View {
        task(id: productID, priority: priority) {
            await action(.loading)
            await action(.success(await StoreKit.Transaction.currentEntitlement(for: productID)))
        }
    }
    nonisolated public func subscriptionStatusTask(for groupID: String, priority: TaskPriority = .medium,
                                                   action: @escaping (EntitlementTaskState<[Product.SubscriptionInfo.Status]>) async -> ()) -> some View {
        task(id: groupID, priority: priority) {
            await action(.loading)
            do { await action(.success(try await Product.SubscriptionInfo.status(for: groupID))) } catch { await action(.failure(error)) }
        }
    }
}

// MARK: - What the store would put up

/// Ends a presentation as soon as it is asked for.
private struct EndedPresentation: ViewModifier {
    @Binding var isPresented: Bool
    let ended: @MainActor () async -> Void
    func body(content: Content) -> some View {
        content.task(id: isPresented) {
            guard isPresented else { return }
            isPresented = false
            /* (the change starts this task anew, which must not stop the app's handler) */
            Task { @MainActor in await ended() }
        }
    }
}
extension View {
    @preconcurrency nonisolated public func refundRequestSheet(for transactionID: StoreKit.Transaction.ID, isPresented: Binding<Bool>,
        onDismiss: (@MainActor (Result<StoreKit.Transaction.RefundRequestStatus, StoreKit.Transaction.RefundRequestError>) -> ())? = nil) -> some View {
        modifier(EndedPresentation(isPresented: isPresented) { onDismiss?(.failure(.failed)) })
    }
    nonisolated public func offerCodeRedemption(isPresented: Binding<Bool>,
                                                onCompletion: @escaping @MainActor (Result<Void, any Error>) -> Void = { _ in }) -> some View {
        modifier(EndedPresentation(isPresented: isPresented) { onCompletion(.failure(noStore)) })
    }
    @available(macOS 26.2, *)
    nonisolated public func appStoreMerchandising(isPresented: Binding<Bool>, kind: AppStoreMerchandisingKind,
        onDismiss: ((Result<AppStoreMerchandisingKind.PresentationResult, any Error>) async -> ())? = nil) -> some View {
        modifier(EndedPresentation(isPresented: isPresented) { await onDismiss?(.failure(noStore)) })
    }
}
internal var noStore: StoreKitError { .networkError(URLError(.cannotConnectToHost)) }

// MARK: - Purchases

public struct PurchaseAction {
    @MainActor public func callAsFunction(_ product: Product, options: Set<Product.PurchaseOption> = []) async throws -> Product.PurchaseResult {
        try await product.purchase(options: options)
    }
}
extension PurchaseAction {
    @MainActor public func callAsFunction(_ advancedCommerceProduct: AdvancedCommerceProduct, compactJWS: String,
                                          options: Set<AdvancedCommerceProduct.PurchaseOption> = []) async throws -> AdvancedCommerceProduct.PurchaseResult {
        throw Product.PurchaseError.purchaseNotAllowed
    }
}
/// Nothing is asked: there is no store to review in.
@MainActor public struct RequestReviewAction {
    nonisolated internal init() {}
    @MainActor public func callAsFunction() {}
}

internal struct Purchases: EnvironmentKey {
    var start: ((Product) async -> ())?
    var options: ((Product) async -> Set<Product.PurchaseOption>)?
    var completion: ((Product, Result<Product.PurchaseResult, any Error>) async -> ())?
    static var defaultValue: Purchases { Purchases() }

    @MainActor func purchase(_ product: Product) async {
        await start?(product)
        let result: Result<Product.PurchaseResult, any Error>
        do { result = .success(try await product.purchase(options: await options?(product) ?? [])) } catch { result = .failure(error) }
        await completion?(product, result)
    }
}
extension EnvironmentValues {
    public var purchase: PurchaseAction { PurchaseAction() }
    public var requestReview: RequestReviewAction { RequestReviewAction() }
    internal var purchases: Purchases {
        get { self[Purchases.self] }
        set { self[Purchases.self] = newValue }
    }
}
extension View {
    nonisolated public func onInAppPurchaseStart(perform action: ((Product) async -> ())?) -> some View {
        transformEnvironment(\.purchases) { $0.start = action }
    }
    nonisolated public func inAppPurchaseOptions(_ options: ((Product) async -> Set<Product.PurchaseOption>)?) -> some View {
        transformEnvironment(\.purchases) { $0.options = options }
    }
    nonisolated public func onInAppPurchaseCompletion(perform action: ((Product, Result<Product.PurchaseResult, any Error>) async -> ())?) -> some View {
        transformEnvironment(\.purchases) { $0.completion = action }
    }
}

// MARK: - One product

@preconcurrency @MainActor public protocol ProductViewStyle {
    typealias Configuration = ProductViewStyleConfiguration
    associatedtype Body: View
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
}
public struct ProductViewStyleConfiguration {
    @MainActor @preconcurrency public struct Icon: View {
        internal let content: AnyView
        public var body: some View { content }
    }
    public let state: Product.TaskState
    public let icon: Icon
    public let hasCurrentEntitlement: Bool
    public let descriptionVisibility: Visibility
    internal let purchases: Purchases
    public var product: Product? { state.product }
    /// Refused, as every purchase is; onInAppPurchaseCompletion's handler is told.
    public func purchase() {
        guard let product else { return }
        let purchases = purchases
        Task { @MainActor in await purchases.purchase(product) }
    }
}
/// What a product's view says, by its state.
private struct ProductText: View {
    let configuration: ProductViewStyleConfiguration
    let title: Font
    var body: some View {
        switch configuration.state {
        case .loading: ProgressView().controlSize(.small)
        case .unavailable, .failure: Text("Item Unavailable").font(title).foregroundStyle(.secondary)
        case let .success(product):
            Text(product.displayName).font(title)
            if configuration.descriptionVisibility != .hidden { Text(product.description).foregroundStyle(.secondary) }
        }
    }
}
private struct ProductButton: View {
    let configuration: ProductViewStyleConfiguration
    var body: some View {
        if let product = configuration.product { Button(product.displayPrice, action: configuration.purchase) }
    }
}
@MainActor @preconcurrency public struct AutomaticProductViewStyle: ProductViewStyle {
    nonisolated public init() {}
    public func makeBody(configuration: Configuration) -> some View { RegularProductViewStyle().makeBody(configuration: configuration) }
}
@MainActor @preconcurrency public struct RegularProductViewStyle: ProductViewStyle {
    nonisolated public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.icon.frame(maxWidth: 64, maxHeight: 64)
            VStack(alignment: .leading, spacing: 4) {
                ProductText(configuration: configuration, title: .headline)
                ProductButton(configuration: configuration)
            }
        }
    }
}
@MainActor @preconcurrency public struct CompactProductViewStyle: ProductViewStyle {
    nonisolated public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.frame(maxWidth: 32, maxHeight: 32)
            VStack(alignment: .leading, spacing: 2) { ProductText(configuration: configuration, title: .body) }
            Spacer()
            ProductButton(configuration: configuration)
        }
    }
}
@MainActor @preconcurrency public struct LargeProductViewStyle: ProductViewStyle {
    nonisolated public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 12) {
            configuration.icon.frame(maxWidth: 160, maxHeight: 160)
            ProductText(configuration: configuration, title: .title2)
            ProductButton(configuration: configuration)
        }
    }
}
extension ProductViewStyle where Self == AutomaticProductViewStyle { public static var automatic: Self { Self() } }
extension ProductViewStyle where Self == RegularProductViewStyle { public static var regular: Self { Self() } }
extension ProductViewStyle where Self == CompactProductViewStyle { public static var compact: Self { Self() } }
extension ProductViewStyle where Self == LargeProductViewStyle { public static var large: Self { Self() } }

internal struct ProductLook: EnvironmentKey {
    var style: @MainActor (ProductViewStyleConfiguration) -> AnyView = { AnyView(AutomaticProductViewStyle().makeBody(configuration: $0)) }
    var description = Visibility.automatic
    var hasBorder = false
    static var defaultValue: ProductLook { ProductLook() }
}
extension EnvironmentValues {
    internal var productLook: ProductLook {
        get { self[ProductLook.self] }
        set { self[ProductLook.self] = newValue }
    }
}
extension View {
    nonisolated public func productViewStyle(_ style: some ProductViewStyle) -> some View {
        transformEnvironment(\.productLook) { look in look.style = { AnyView(style.makeBody(configuration: $0)) } }
    }
    nonisolated public func productIconBorder() -> some View { transformEnvironment(\.productLook) { $0.hasBorder = true } }
    @usableFromInline
    nonisolated internal func _productDescriptionHidden(_ hidden: Bool = true) -> some View { _productDescription(hidden ? .hidden : .automatic) }
    @usableFromInline
    nonisolated internal func _productDescription(_ visibility: Visibility) -> some View {
        transformEnvironment(\.productLook) { $0.description = visibility }
    }
    @_alwaysEmitIntoClient nonisolated public func productDescription(_ visibility: Visibility) -> some View { _productDescription(visibility) }
}

@MainActor @preconcurrency public struct AutomaticProductPlaceholderIcon: View {
    nonisolated internal init() {}
    public var body: some View { RoundedRectangle(cornerRadius: 8).fill(.quaternary).aspectRatio(1, contentMode: .fit) }
}
@MainActor @preconcurrency public struct ProductView<Icon, PlaceholderIcon>: View where Icon: View, PlaceholderIcon: View {
    internal enum Source { case id(Product.ID), product(Product), configuration(ProductViewStyleConfiguration) }
    nonisolated(unsafe) internal let source: Source
    nonisolated(unsafe) internal let icon: (ProductIconPhase) -> Icon
    nonisolated(unsafe) internal let placeholder: PlaceholderIcon
    @State private var loaded = Product.TaskState.loading
    @Environment(\.productLook) private var look
    @Environment(\.purchases) private var purchases

    nonisolated private init(_ source: Source, _ icon: @escaping (ProductIconPhase) -> Icon, _ placeholder: PlaceholderIcon) {
        (self.source, self.icon, self.placeholder) = (source, icon, placeholder)
    }
    nonisolated public init(id productID: Product.ID, @ViewBuilder icon: @escaping (ProductIconPhase) -> Icon,
                            @ViewBuilder placeholderIcon: () -> PlaceholderIcon) {
        self.init(.id(productID), icon, placeholderIcon())
    }
    /* (there are no promotional icons: the app's own is always the one) */
    nonisolated public init(id productID: Product.ID, prefersPromotionalIcon: Bool = false, @ViewBuilder icon: () -> Icon,
                            @ViewBuilder placeholderIcon: () -> PlaceholderIcon) {
        let icon = icon()
        self.init(.id(productID), { _ in icon }, placeholderIcon())
    }
    nonisolated public init(id productID: Product.ID, prefersPromotionalIcon: Bool = false, @ViewBuilder icon: () -> Icon)
    where PlaceholderIcon == AutomaticProductPlaceholderIcon {
        let icon = icon()
        self.init(.id(productID), { _ in icon }, AutomaticProductPlaceholderIcon())
    }
    nonisolated public init(id productID: Product.ID, prefersPromotionalIcon: Bool = false) where Icon == EmptyView, PlaceholderIcon == EmptyView {
        self.init(.id(productID), { _ in EmptyView() }, EmptyView())
    }
    nonisolated public init(_ product: Product, @ViewBuilder icon: @escaping (ProductIconPhase) -> Icon) where PlaceholderIcon == EmptyView {
        self.init(.product(product), icon, EmptyView())
    }
    nonisolated public init(_ product: Product, prefersPromotionalIcon: Bool = false, @ViewBuilder icon: () -> Icon) where PlaceholderIcon == EmptyView {
        let icon = icon()
        self.init(.product(product), { _ in icon }, EmptyView())
    }
    nonisolated public init(_ product: Product, prefersPromotionalIcon: Bool = true) where Icon == EmptyView, PlaceholderIcon == EmptyView {
        self.init(.product(product), { _ in EmptyView() }, EmptyView())
    }
    nonisolated public init(_ configuration: ProductViewStyleConfiguration)
    where Icon == ProductViewStyleConfiguration.Icon, PlaceholderIcon == ProductViewStyleConfiguration.Icon {
        self.init(.configuration(configuration), { _ in configuration.icon }, configuration.icon)
    }

    public var body: some View {
        switch source {
        case let .id(id): styled(loaded).storeProductTask(for: id) { loaded = $0 }
        case let .product(product): styled(.success(product))
        case let .configuration(configuration): look.style(configuration)
        }
    }
    private func styled(_ state: Product.TaskState) -> AnyView {
        let shown = if case .success = state { AnyView(icon(.unavailable)) } else { AnyView(placeholder) }
        return look.style(.init(state: state, icon: .init(content: look.hasBorder ? AnyView(shown.border(.separator)) : shown),
                                hasCurrentEntitlement: false, descriptionVisibility: look.description, purchases: purchases))
    }
}

// MARK: - Stores

public struct StoreButtonKind {
    internal enum Kind { case restorePurchases, cancellation, redeemCode, signIn, policies }
    internal let kind: Kind
    public static var restorePurchases: Self { Self(kind: .restorePurchases) }
    public static var cancellation: Self { Self(kind: .cancellation) }
    public static var redeemCode: Self { Self(kind: .redeemCode) }
    public static var signIn: Self { Self(kind: .signIn) }
    public static var policies: Self { Self(kind: .policies) }
}
public struct SubscriptionStorePolicyKind: Hashable {
    internal enum Policy { case terms, privacy }
    internal let policy: Policy
    public static var termsOfService: Self { Self(policy: .terms) }
    public static var privacyPolicy: Self { Self(policy: .privacy) }
}
/// The buttons under a store that don't need the store: the app's sign-in, its policies and closing.
internal struct StoreButtons: EnvironmentKey {
    var visibility: [StoreButtonKind.Kind: Visibility] = [:]
    var signIn: (() -> ())?
    var links: [SubscriptionStorePolicyKind: URL] = [:]
    var pages: [SubscriptionStorePolicyKind: AnyView] = [:]
    var policyStyle: AnyShapeStyle?
    static var defaultValue: StoreButtons { StoreButtons() }
}
extension EnvironmentValues {
    internal var storeButtons: StoreButtons {
        get { self[StoreButtons.self] }
        set { self[StoreButtons.self] = newValue }
    }
}
extension View {
    nonisolated public func storeButton(_ visibility: Visibility, for buttonKinds: StoreButtonKind...) -> some View {
        transformEnvironment(\.storeButtons) { buttons in buttonKinds.forEach { buttons.visibility[$0.kind] = visibility } }
    }
    nonisolated public func subscriptionStoreSignInAction(_ action: (() -> ())?) -> some View {
        transformEnvironment(\.storeButtons) { $0.signIn = action }
    }
    nonisolated public func subscriptionStorePolicyDestination(url: URL, for button: SubscriptionStorePolicyKind) -> some View {
        transformEnvironment(\.storeButtons) { ($0.links[button], $0.pages[button]) = (url, nil) }
    }
    nonisolated public func subscriptionStorePolicyDestination(for button: SubscriptionStorePolicyKind, @ViewBuilder destination: () -> some View) -> some View {
        let page = AnyView(destination())
        return transformEnvironment(\.storeButtons) { ($0.links[button], $0.pages[button]) = (nil, page) }
    }
    nonisolated public func subscriptionStorePolicyForegroundStyle(_ style: some ShapeStyle) -> some View {
        transformEnvironment(\.storeButtons) { $0.policyStyle = AnyShapeStyle(style) }
    }
    nonisolated public func subscriptionStorePolicyForegroundStyle(_ primary: some ShapeStyle, _ secondary: some ShapeStyle) -> some View {
        subscriptionStorePolicyForegroundStyle(primary)
    }
}
private struct PolicyButton: View {
    let title: LocalizedStringKey
    let link: URL?
    let page: AnyView?
    @State private var isShown = false
    @Environment(\.openURL) private var openURL
    var body: some View {
        if link != nil || page != nil {
            Button(title) { if let link { openURL(link) } else { isShown = true } }
                .buttonStyle(.plain)
                .popover(isPresented: $isShown) { page }
        }
    }
}
private struct StoreFooter: View {
    @Environment(\.storeButtons) private var buttons
    @Environment(\.dismiss) private var dismiss
    private func shows(_ kind: StoreButtonKind.Kind) -> Bool { buttons.visibility[kind] == .visible }
    var body: some View {
        HStack {
            if shows(.cancellation) { Button("Cancel") { dismiss() } }
            if let signIn = buttons.signIn, buttons.visibility[.signIn] != .hidden { Button("Sign In", action: signIn) }
        }
        if shows(.policies) {
            HStack {
                PolicyButton(title: "Terms of Service", link: buttons.links[.termsOfService], page: buttons.pages[.termsOfService])
                PolicyButton(title: "Privacy Policy", link: buttons.links[.privacyPolicy], page: buttons.pages[.privacyPolicy])
            }.font(.caption).foregroundStyle(buttons.policyStyle ?? AnyShapeStyle(.secondary))
        }
    }
}
private struct StoreUnavailable: View {
    var body: some View {
        VStack(spacing: 4) {
            Text("Store Unavailable").font(.headline)
            Text("There is no App Store to connect to.").foregroundStyle(.secondary)
        }.multilineTextAlignment(.center)
    }
}

@MainActor @preconcurrency public struct StoreView<Icon, PlaceholderIcon>: View where Icon: View, PlaceholderIcon: View {
    internal let identifiers: [Product.ID]
    internal let given: [Product]?
    nonisolated(unsafe) internal let icon: (Product, ProductIconPhase) -> Icon
    nonisolated(unsafe) internal let placeholder: PlaceholderIcon
    @State private var loaded = Product.CollectionTaskState.loading

    nonisolated private init(_ identifiers: [Product.ID], _ given: [Product]?, _ icon: @escaping (Product, ProductIconPhase) -> Icon,
                             _ placeholder: PlaceholderIcon) {
        (self.identifiers, self.given, self.icon, self.placeholder) = (identifiers, given, icon, placeholder)
    }
    nonisolated public init(ids productIDs: some Collection<Product.ID>, @ViewBuilder icon: @escaping (Product, ProductIconPhase) -> Icon,
                            @ViewBuilder placeholderIcon: () -> PlaceholderIcon) {
        self.init(Array(productIDs), nil, icon, placeholderIcon())
    }
    nonisolated public init(ids productIDs: some Collection<Product.ID>, prefersPromotionalIcon: Bool = false,
                            @ViewBuilder icon: @escaping (Product) -> Icon, @ViewBuilder placeholderIcon: () -> PlaceholderIcon) {
        self.init(Array(productIDs), nil, { product, _ in icon(product) }, placeholderIcon())
    }
    nonisolated public init(ids productIDs: some Collection<Product.ID>, prefersPromotionalIcon: Bool = false,
                            @ViewBuilder icon: @escaping (Product) -> Icon) where PlaceholderIcon == AutomaticProductPlaceholderIcon {
        self.init(Array(productIDs), nil, { product, _ in icon(product) }, AutomaticProductPlaceholderIcon())
    }
    nonisolated public init(products: some Collection<Product>, @ViewBuilder icon: @escaping (Product, ProductIconPhase) -> Icon)
    where PlaceholderIcon == EmptyView { self.init(products.map(\.id), Array(products), icon, EmptyView()) }
    nonisolated public init(products: some Collection<Product>, prefersPromotionalIcon: Bool = false, @ViewBuilder icon: @escaping (Product) -> Icon)
    where PlaceholderIcon == EmptyView { self.init(products.map(\.id), Array(products), { product, _ in icon(product) }, EmptyView()) }
    nonisolated public init(ids productIDs: some Collection<Product.ID>, prefersPromotionalIcon: Bool = false)
    where Icon == EmptyView, PlaceholderIcon == EmptyView { self.init(Array(productIDs), nil, { _, _ in EmptyView() }, EmptyView()) }
    nonisolated public init(products: some Collection<Product>, prefersPromotionalIcon: Bool = false)
    where Icon == EmptyView, PlaceholderIcon == EmptyView { self.init(products.map(\.id), Array(products), { _, _ in EmptyView() }, EmptyView()) }

    public var body: some View {
        VStack(spacing: 16) {
            if let given { list(given) } else {
                Group {
                    switch loaded {
                    case .loading: ProgressView()
                    case .failure: StoreUnavailable()
                    case let .success(products, _): list(products)
                    }
                }.storeProductsTask(for: identifiers) { loaded = $0 }
            }
            StoreFooter()
        }.padding()
    }
    private func list(_ products: [Product]) -> some View {
        ForEach(products) { product in ProductView(product) { icon(product, $0) } }
    }
}

@MainActor @preconcurrency public struct SubscriptionStoreView<Content>: View where Content: View {
    nonisolated(unsafe) internal let content: Content
    nonisolated private init(content: Content) { self.content = content }
    nonisolated public init(groupID: String, visibleRelationships: Product.SubscriptionRelationship = .all, @ViewBuilder marketingContent: () -> Content) {
        self.init(content: marketingContent())
    }
    nonisolated public init(productIDs: some Collection<Product.ID>, @ViewBuilder marketingContent: () -> Content) { self.init(content: marketingContent()) }
    nonisolated public init(subscriptions: some Collection<Product>, @ViewBuilder marketingContent: () -> Content) { self.init(content: marketingContent()) }
    nonisolated public init(groupID: String, visibleRelationships: Product.SubscriptionRelationship = .all)
    where Content == AutomaticSubscriptionStoreMarketingContent { self.init(content: Content()) }
    nonisolated public init(productIDs: some Collection<Product.ID>) where Content == AutomaticSubscriptionStoreMarketingContent { self.init(content: Content()) }
    nonisolated public init(subscriptions: some Collection<Product>) where Content == AutomaticSubscriptionStoreMarketingContent { self.init(content: Content()) }
    public var body: some View {
        VStack(spacing: 16) {
            content
            StoreUnavailable()
            StoreFooter()
        }.padding()
    }
}
extension SubscriptionStoreView {
    nonisolated public init<C>(groupID: String, visibleRelationships: Product.SubscriptionRelationship = .all, @StoreContentBuilder content: () -> C)
    where Content == SubscriptionStoreContentView<C>, C: StoreContent { self.init(content: SubscriptionStoreContentView(content())) }
    nonisolated public init<C>(subscriptions: some Collection<Product>, @StoreContentBuilder content: () -> C)
    where Content == SubscriptionStoreContentView<C>, C: StoreContent { self.init(content: SubscriptionStoreContentView(content())) }
    nonisolated public init<C>(productIDs: some Collection<Product.ID>, @StoreContentBuilder content: () -> C)
    where Content == SubscriptionStoreContentView<C>, C: StoreContent { self.init(content: SubscriptionStoreContentView(content())) }
}
extension ContainerBackgroundPlacement {
    public static var subscriptionStore: Self { Self(_finchContainer: "subscriptionStore") }
    /* (one place, as on macOS) */
    public static var subscriptionStoreHeader: Self { subscriptionStore }
    public static var subscriptionStoreFullHeight: Self { Self(_finchContainer: "subscriptionStoreFullHeight") }
}
