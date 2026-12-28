// SPDX-License-Identifier: MIT OR Apache-2.0
// The store, as a Mac that isn't signed in to one sees it. Nothing here reaches a server. What asks
// for something fails, what lists things is empty, what waits for news waits, and no purchase,
// receipt or entitlement is ever reported.
import AppKit
import CryptoKit
import Foundation

// MARK: - Errors

public enum StoreKitError: Error, Sendable {
    case unknown
    case userCancelled
    case networkError(URLError)
    case systemError(any Error)
    case notAvailableInStorefront
    case notEntitled
    case unsupported

    /// What a request to the store ends in.
    internal static var noStore: StoreKitError { .networkError(URLError(.cannotConnectToHost)) }
}
extension StoreKitError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .unknown, .notEntitled, .unsupported: "Unable to Complete Request"
        case .userCancelled: "Request Canceled"
        case .networkError(let error): error.localizedDescription
        case .systemError(let error): error.localizedDescription
        case .notAvailableInStorefront: "Item Unavailable"
        }
    }
    public var failureReason: String? {
        switch self {
        case .unknown, .unsupported: "Something went wrong."
        case .userCancelled: "This request was canceled."
        case .networkError(let error): (error as NSError).localizedFailureReason
        case .systemError(let error): (error as NSError).localizedFailureReason
        case .notAvailableInStorefront: "This item is unavailable in your country or region."
        case .notEntitled: "The app is not entitled to complete this request."
        }
    }
    public var recoverySuggestion: String? {
        switch self {
        case .unknown, .userCancelled: "Try again."
        case .networkError(let error): (error as NSError).localizedRecoverySuggestion
        case .systemError(let error): (error as NSError).localizedRecoverySuggestion
        case .notAvailableInStorefront, .notEntitled, .unsupported: nil
        }
    }
}
public struct InvalidRequestError: Error {
    public let code: Int64
    public let message: String
}
extension Product.PurchaseError: LocalizedError {
    public var errorDescription: String? { self == .productUnavailable ? "Item Unavailable" : "Unable to Complete Purchase" }
    public var failureReason: String? {
        switch self {
        case .invalidQuantity: "This quantity is invalid."
        case .productUnavailable: "This item is currently unavailable."
        case .purchaseNotAllowed: "Purchases are currently not allowed on this device."
        case .ineligibleForOffer: "You’re not eligible for this offer."
        case .invalidOfferIdentifier, .invalidOfferPrice: "This offer is not available."
        case .invalidOfferSignature: "This offer could not be verified."
        case .missingOfferParameters: "This offer could not be applied."
        }
    }
    public var recoverySuggestion: String? {
        switch self {
        case .invalidQuantity: "Select a different quantity and try again."
        case .productUnavailable: "Contact the developer for more information."
        case .purchaseNotAllowed: nil
        case .ineligibleForOffer: "Try again without the offer."
        default: "Try again without the offer or contact the developer."
        }
    }
}
extension Transaction.RefundRequestError: LocalizedError {
    public var errorDescription: String? { "Unable to Request Refund" }
    public var failureReason: String? {
        self == .failed ? "Something went wrong." : "A refund for this purchase has already been requested."
    }
    public var recoverySuggestion: String? { self == .failed ? "Try again." : nil }
}
extension VerificationResult.VerificationError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .revokedCertificate: "Certificate Revoked"
        case .invalidCertificateChain: "Certificate Chain Invalid"
        case .invalidDeviceVerification: "Information Invalid for Device"
        case .invalidEncoding: "Unable to Read Information"
        case .invalidSignature: "Information Invalid"
        case .missingRequiredProperties: "Required Properties Missing"
        }
    }
    public var failureReason: String? {
        switch self {
        case .revokedCertificate: "This information is signed with a revoked certificate."
        case .invalidCertificateChain: "The certificate used to sign this information is invalid."
        case .invalidDeviceVerification: "This information can't be used with this device."
        case .invalidEncoding: "This information is in an invalid format."
        case .invalidSignature: "The integrity of the information cannot be verified."
        case .missingRequiredProperties: "The integrity of the information can't be verified due to required properties missing."
        }
    }
    public var recoverySuggestion: String? { self == .revokedCertificate ? "Try again." : nil }
}

// MARK: - Lists, which are empty, and news, which doesn't come

/// Waits until the task that asks is cancelled.
private func waitForNews() async {
    let (never, _) = AsyncStream<Never>.makeStream()
    for await _ in never {}
}

extension Transaction {
    public struct Transactions: AsyncSequence, Sendable {
        public typealias Element = VerificationResult<Transaction>
        internal let waits: Bool
        public struct AsyncIterator: AsyncIteratorProtocol {
            internal let waits: Bool
            public mutating func next() async -> VerificationResult<Transaction>? {
                if waits { await waitForNews() }
                return nil
            }
        }
        public func makeAsyncIterator() -> AsyncIterator { AsyncIterator(waits: waits) }
    }
    public static var all: Transactions { Transactions(waits: false) }
    public static var currentEntitlements: Transactions { Transactions(waits: false) }
    public static var unfinished: Transactions { Transactions(waits: false) }
    public static var updates: Transactions { Transactions(waits: true) }
    public static func all(for productID: String) -> Transactions { all }
    public static func currentEntitlements(for productID: String) -> Transactions { currentEntitlements }
    public static func currentEntitlement(for productID: String) async -> VerificationResult<Transaction>? { nil }
    public static func latest(for productID: String) async -> VerificationResult<Transaction>? { nil }

    public var subscriptionStatus: Product.SubscriptionInfo.Status? {
        get async {
            guard let subscriptionGroupID else { return nil }
            return try? await Product.SubscriptionInfo.status(for: subscriptionGroupID).first { $0.transaction.unsafePayloadValue.originalID == originalID }
        }
    }

    public enum RefundRequestError: Error, Equatable, Hashable, Sendable {
        case duplicateRequest
        case failed
    }
    public enum RefundRequestStatus: Equatable, Hashable, Sendable {
        case success
        case userCancelled
    }
    @inlinable public func beginRefundRequest(in controller: NSViewController) async throws -> RefundRequestStatus {
        try await Transaction.beginRefundRequest(for: id, in: controller)
    }
    public static func beginRefundRequest(for transactionID: UInt64, in controller: NSViewController) async throws -> RefundRequestStatus {
        throw RefundRequestError.failed
    }
}

extension AppTransaction {
    /// There is no receipt, so there is nothing to show for one.
    public static var shared: VerificationResult<AppTransaction> { get async throws { throw StoreKitError.noStore } }
    public static func refresh() async throws -> VerificationResult<AppTransaction> { throw StoreKitError.noStore }
}

extension Product.SubscriptionInfo {
    public static func isEligibleForIntroOffer(for groupID: String) async -> Bool { false }
    @inlinable public var status: [Status] { get async throws { try await Self.status(for: subscriptionGroupID) } }
    public static func status(for groupID: String) async throws -> [Status] { [] }
    public static func status(transactionID: UInt64) async throws -> Status? { nil }
}
extension Product.SubscriptionInfo.Status {
    public struct Statuses: AsyncSequence, Sendable {
        public typealias Element = Product.SubscriptionInfo.Status
        public struct AsyncIterator: AsyncIteratorProtocol {
            public mutating func next() async -> Element? {
                await waitForNews()
                return nil
            }
        }
        public func makeAsyncIterator() -> AsyncIterator { AsyncIterator() }
    }
    public static var updates: Statuses { Statuses() }
    public static var all: AsyncStream<(groupID: String, statuses: [Product.SubscriptionInfo.Status])> { AsyncStream { $0.finish() } }
}

extension Storefront {
    public struct Storefronts: AsyncSequence, Sendable {
        public typealias Element = Storefront
        public struct AsyncIterator: AsyncIteratorProtocol {
            public mutating func next() async -> Storefront? {
                await waitForNews()
                return nil
            }
        }
        public func makeAsyncIterator() -> AsyncIterator { AsyncIterator() }
    }
    public static var current: Storefront? { get async { nil } }
    public static var updates: Storefronts { Storefronts() }
}

public struct PurchaseIntent: Equatable, Sendable, Identifiable {
    public let product: Product
    public let offer: Product.SubscriptionOffer?
    public var id: Product.ID { product.id }

    public struct PurchaseIntents: AsyncSequence {
        public typealias Element = PurchaseIntent
        public struct AsyncIterator: AsyncIteratorProtocol {
            public mutating func next() async -> Element? {
                await waitForNews()
                return nil
            }
        }
        public func makeAsyncIterator() -> AsyncIterator { AsyncIterator() }
    }
    public static var intents: PurchaseIntents { PurchaseIntents() }
}

// MARK: - Buying, which isn't allowed

extension Product {
    public enum PurchaseResult: Sendable {
        case success(VerificationResult<Transaction>)
        case userCancelled
        case pending
    }
    public enum PurchaseError: Error, Equatable, Hashable {
        case invalidQuantity
        case productUnavailable
        case purchaseNotAllowed
        case ineligibleForOffer
        case invalidOfferIdentifier
        case invalidOfferPrice
        case invalidOfferSignature
        case missingOfferParameters
    }
    @MainActor public func purchase(options: Set<PurchaseOption> = []) async throws -> PurchaseResult { throw PurchaseError.purchaseNotAllowed }
    public func purchase(confirmIn window: NSWindow, options: Set<PurchaseOption> = []) async throws -> PurchaseResult {
        throw PurchaseError.purchaseNotAllowed
    }
    /// The store can't say what these are.
    public static func products<Identifiers>(for identifiers: Identifiers) async throws -> [Product]
    where Identifiers: Collection, Identifiers.Element == String {
        throw StoreKitError.noStore
    }
    @inlinable public var latestTransaction: VerificationResult<Transaction>? { get async { await Transaction.latest(for: id) } }
    @inlinable public var currentEntitlement: VerificationResult<Transaction>? { get async { await Transaction.currentEntitlement(for: id) } }
    @inlinable public var currentEntitlements: Transaction.Transactions { Transaction.currentEntitlements(for: id) }
}
extension AdvancedCommerceProduct {
    public init(id: ID) async throws { throw StoreKitError.noStore }
    public func purchase(compactJWS: String, confirmIn window: NSWindow, options: Set<PurchaseOption> = []) async throws -> PurchaseResult {
        throw Product.PurchaseError.purchaseNotAllowed
    }
    @inlinable public var latestTransaction: VerificationResult<Transaction>? { get async { await Transaction.latest(for: id) } }
    public var allTransactions: Transaction.Transactions { Transaction.all(for: id) }
    public var currentEntitlements: Transaction.Transactions { Transaction.currentEntitlements(for: id) }
}

/// Printed as part of a promotional offer.
private struct PromotionalOfferSignatureMetadata {
    let offerID, keyID: String
    let nonce: UUID
    let signature: Data
    let timestamp: Int
}

extension Product {
    /// A key and what goes with it. Options are the same when their keys are, so that a set holds one of each.
    public struct PurchaseOption: Equatable, Hashable, Sendable, CustomDebugStringConvertible {
        fileprivate let key: String
        fileprivate let value: BackingValue?

        public static func == (a: Self, b: Self) -> Bool { a.key == b.key }
        public func hash(into hasher: inout Hasher) { hasher.combine(key) }
        public var debugDescription: String { "\"\(key)\"" + (value.map { ": \($0)" } ?? "") }

        public static func appAccountToken(_ token: UUID) -> Self { custom(key: "appAccountToken", value: "\"\(token.uuidString.lowercased())\"") }
        @usableFromInline
        internal static func custom(key: String, value: BackingValue) -> Self { Self(key: key, value: value) }
        public static func custom(key: String, value: String) -> Self { Self(key: key, value: .string(value)) }
        public static func custom(key: String, value: Double) -> Self { Self(key: key, value: .number(value)) }
        public static func custom(key: String, value: Bool) -> Self { Self(key: key, value: .bool(value)) }
        public static func custom(key: String, value: Data) -> Self { Self(key: key, value: .string(value.base64EncodedString())) }
        /// (never asked: no purchase gets as far as a change of store)
        @preconcurrency public static func onStorefrontChange(shouldContinuePurchase: @escaping @Sendable (Storefront) -> Bool) -> Self {
            Self(key: "onStorefrontChange", value: nil)
        }
        public static func promotionalOffer(offerID: String, keyID: String, nonce: UUID, signature: Data, timestamp: Int) -> Self {
            let metadata = PromotionalOfferSignatureMetadata(offerID: offerID, keyID: keyID, nonce: nonce, signature: signature, timestamp: timestamp)
            return Self(key: "promotionalOffer", value: .dictionary([
                "offerID": .string(offerID), "keyID": .string(keyID), "nonce": .string(nonce.uuidString.lowercased()),
                "signature": .string("\(metadata)"), "timestamp": .number(Double(timestamp)),
            ]))
        }
        public static func promotionalOffer(offerID: String, signature: SubscriptionOffer.Signature) -> Self {
            promotionalOffer(offerID: offerID, keyID: signature.keyID, nonce: signature.nonce, signature: signature.signature, timestamp: signature.timestamp)
        }
        public static func promotionalOffer(_ offerID: String, compactJWS: String) -> [Self] {
            [custom(key: "adHocOfferId", value: offerID), custom(key: "adHocSignature", value: Data(compactJWS.utf8))]
        }
        public static func quantity(_ quantity: Int) -> Self { Self(key: "quantity", value: BackingValue(quantity)) }
        public static func simulatesAskToBuyInSandbox(_ simulateAskToBuy: Bool) -> Self {
            custom(key: "simulatesAskToBuyInSandbox", value: simulateAskToBuy)
        }
        public static func winBackOffer(_ offer: SubscriptionOffer) -> Self { custom(key: "winBackOffer", value: offer.id ?? "") }
        public static func introductoryOfferEligibility(compactJWS: String) -> Self {
            custom(key: "introOfferEligibilityParam", value: compactJWS)
        }
    }
}
extension AdvancedCommerceProduct {
    public struct PurchaseOption: Equatable, Hashable, Sendable, CustomDebugStringConvertible {
        fileprivate let option: Product.PurchaseOption
        public static func onStorefrontChange(shouldContinuePurchase: @escaping @Sendable (Storefront) -> Bool) -> Self {
            Self(option: .onStorefrontChange(shouldContinuePurchase: shouldContinuePurchase))
        }
        public var debugDescription: String { option.debugDescription }
    }
}

// MARK: - The App Store itself

public enum AppStore: Sendable {
    public struct Environment: RawRepresentable, Equatable, Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public static let production = Environment(rawValue: "Production")
        public static let sandbox = Environment(rawValue: "Sandbox")
        public static let xcode = Environment(rawValue: "Xcode")
    }
    public struct Platform: RawRepresentable, Equatable, Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public static let iOS = Platform(rawValue: "iOS")
        public static let macOS = Platform(rawValue: "macOS")
        public static let tvOS = Platform(rawValue: "tvOS")
        public static let visionOS = Platform(rawValue: "visionOS")
    }
    public static var canMakePayments: Bool { SKPaymentQueue.canMakePayments() }
    @usableFromInline
    internal static var canMakePaymentsAsyncUsableFromInline: Bool { get async throws { canMakePayments } }
    public static var deviceVerificationID: UUID? { nil }
    public static var ageRatingCode: Int? { get async { nil } }
    public static func sync() async throws { throw StoreKitError.noStore }
    @MainActor public static func requestReview(in controller: NSViewController) {}
    @MainActor public static func presentMerchandising(_ kind: AppStoreMerchandisingKind, from window: NSWindow) async throws
        -> AppStoreMerchandisingKind.PresentationResult { throw StoreKitError.noStore }
    @MainActor public static func presentOfferCodeRedeemSheet(from controller: NSViewController) async throws { throw StoreKitError.noStore }
}
public struct AppStoreMerchandisingKind: Sendable {
    public enum PresentationResult: Sendable {
        case dismissed
        case purchaseCompleted(Product.PurchaseResult)
    }
    internal enum OfferKindValue: Sendable { case subscriptionBundleGroup(groupID: String) }
    internal let value: OfferKindValue
    public static func subscriptionBundle(_ groupID: String) -> AppStoreMerchandisingKind {
        AppStoreMerchandisingKind(value: .subscriptionBundleGroup(groupID: groupID))
    }
}

// MARK: - Buying elsewhere, which only some storefronts offer

public enum ExternalPurchase: Sendable {
    public enum NoticeResult: Hashable, Sendable {
        case cancelled
        case continuedWithExternalPurchaseToken(token: String)
    }
    public static var canPresent: Bool { get async { false } }
    public static func presentNoticeSheet() async throws -> NoticeResult { throw StoreKitError.notAvailableInStorefront }
}
public enum ExternalPurchaseLink: Sendable {
    public static var canOpen: Bool { get async { false } }
    public static var eligibleURLs: [URL]? { get async { nil } }
    public static func open() async throws { throw StoreKitError.notAvailableInStorefront }
    public static func open(url: URL) async throws { throw StoreKitError.notAvailableInStorefront }
}
public enum ExternalPurchaseCustomLink: Sendable {
    public enum NoticeResult: Hashable, Sendable {
        case cancelled
        case continued
    }
    public enum NoticeType: Int, Hashable, Sendable {
        case withinApp
        case browser
    }
    public struct Token: Hashable, Sendable { public let value: String }
    public static var isEligible: Bool { get async { false } }
    public static func showNotice(type: NoticeType) async throws -> NoticeResult { throw StoreKitError.notAvailableInStorefront }
    public static func token(for tokenType: String) async throws -> Token? { throw StoreKitError.noStore }
}
