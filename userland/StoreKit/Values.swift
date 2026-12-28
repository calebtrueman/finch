// SPDX-License-Identifier: MIT OR Apache-2.0
// StoreKit's values: products, transactions and subscriptions, and what each of them is called.
//
// A Transaction, RenewalInfo, AppTransaction or Product comes only from a store's signed answer.
// Finch has no store, so nothing here makes one: there is deliberately no way in from JSON.
@_exported import StoreKit
import CryptoKit
import Foundation

// MARK: - What the store's JSON holds

@usableFromInline
internal enum BackingValue: Equatable, Hashable, Sendable {
    case string(String)
    case number(Double)
    case bigInt(Int64)
    case bool(Bool)
    case array([BackingValue])
    case dictionary([String: BackingValue])
    case `nil`

    public subscript(key: String) -> BackingValue {
        get { if case .dictionary(let all) = self { all[key] ?? .nil } else { .nil } }
        set {
            guard case .dictionary(var all) = self else { return }
            all[key] = newValue
            self = .dictionary(all)
        }
    }
    public subscript(index: Int) -> BackingValue {
        get { if case .array(let all) = self, all.indices.contains(index) { all[index] } else { .nil } }
        set {
            guard case .array(var all) = self, all.indices.contains(index) else { return }
            all[index] = newValue
            self = .array(all)
        }
    }

    @usableFromInline
    internal init(foundation value: Any) throws {
        switch value {
        case let value as BackingValue: self = value
        case let value as String: self = .string(value)
        case let value as NSNumber where CFGetTypeID(value) == CFBooleanGetTypeID(): self = .bool(value.boolValue)
        case let value as NSNumber: self = CFNumberIsFloatType(value) ? .number(value.doubleValue) : .bigInt(value.int64Value)
        case let value as [Any]: self = .array(try value.map(BackingValue.init(foundation:)))
        case let value as [String: Any]: self = .dictionary(try value.mapValues(BackingValue.init(foundation:)))
        case is NSNull: self = .nil
        default: throw EncodingError.invalidValue(value, .init(codingPath: [], debugDescription: "Not a JSON value"))
        }
    }
    @usableFromInline
    internal init<T>(_ value: T) where T: BinaryInteger { self = .bigInt(Int64(value)) }

    @usableFromInline
    internal var foundation: Any {
        switch self {
        case .string(let value): value
        case .number(let value): value
        case .bigInt(let value): value
        case .bool(let value): value
        case .array(let all): all.map(\.foundation)
        case .dictionary(let all): all.mapValues(\.foundation)
        case .nil: NSNull()
        }
    }
    @usableFromInline
    internal var xpcAllowed: NSObject? { foundation as? NSObject }
    @usableFromInline
    internal var type: any Any.Type {
        switch self {
        case .string: String.self
        case .number: Double.self
        case .bigInt: Int64.self
        case .bool: Bool.self
        case .array: [BackingValue].self
        case .dictionary: [String: BackingValue].self
        case .nil: Never?.self
        }
    }
    @usableFromInline
    internal var isNil: Bool { self == .nil }

    @usableFromInline
    internal func value<T>(atKeyPath path: String..., sentinel: @autoclosure () -> T, transform: (BackingValue) -> T?) -> T {
        transform(path.reduce(self) { $0[$1] }) ?? sentinel()
    }

    internal var json: Data { (try? JSONEncoder().encode(self)) ?? Data() }
}

extension BackingValue: Decodable {
    public init(from decoder: any Decoder) throws {
        let one = try decoder.singleValueContainer()
        if one.decodeNil() { self = .nil
        } else if let value = try? one.decode(Bool.self) { self = .bool(value)
        } else if let value = try? one.decode(Int64.self) { self = .bigInt(value)
        } else if let value = try? one.decode(Double.self) { self = .number(value)
        } else if let value = try? one.decode(String.self) { self = .string(value)
        } else if let value = try? one.decode([BackingValue].self) { self = .array(value)
        } else { self = .dictionary(try one.decode([String: BackingValue].self)) }
    }
}
extension BackingValue: Encodable {
    @usableFromInline
    internal func encode(to encoder: any Encoder) throws {
        var one = encoder.singleValueContainer()
        switch self {
        case .string(let value): try one.encode(value)
        case .number(let value): try one.encode(value)
        case .bigInt(let value): try one.encode(value)
        case .bool(let value): try one.encode(value)
        case .array(let value): try one.encode(value)
        case .dictionary(let value): try one.encode(value)
        case .nil: try one.encodeNil()
        }
    }
}
extension BackingValue: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        switch self {
        case .string(let value): value
        case .dictionary, .array: debugDescription
        case .nil: "nil"
        default: "\(foundation)"
        }
    }
    public var debugDescription: String {
        switch self {
        case .string(let value): String(reflecting: value)
        case .array(let all): String(reflecting: all)
        case .dictionary(let all): String(reflecting: all)
        default: description
        }
    }
}

extension BinaryInteger {
    @usableFromInline
    internal init?(_ value: BackingValue) {
        switch value {
        case .bigInt(let value): self.init(exactly: value)
        case .number(let value): self.init(exactly: value)
        case .string(let value): if let value = Int64(value) { self.init(exactly: value) } else { return nil }
        default: return nil
        }
    }
}
extension BinaryFloatingPoint {
    @usableFromInline
    internal init?(_ value: BackingValue) {
        switch value {
        case .bigInt(let value): self.init(value)
        case .number(let value): self.init(value)
        default: return nil
        }
    }
}
extension Date {
    /// (the store counts in thousandths of a second)
    @usableFromInline
    internal init?(_ value: BackingValue) {
        guard let thousandths = Double(value) else { return nil }
        self.init(timeIntervalSince1970: thousandths / 1000)
    }
}
extension Data {
    @usableFromInline
    internal init?(_ value: BackingValue) {
        guard case .string(let text) = value else { return nil }
        self.init(base64Encoded: text)
    }
}
extension String {
    @usableFromInline
    internal init?(_ value: BackingValue) {
        guard case .string(let text) = value else { return nil }
        self = text
    }
}
extension Decimal {
    @usableFromInline
    internal init?(_ value: BackingValue) {
        switch value {
        case .bigInt(let value): self.init(value)
        case .number(let value): self.init(value)
        case .string(let value): self.init(string: value, locale: Locale(identifier: "en_US_POSIX"))
        default: return nil
        }
    }
}
extension Bool {
    @usableFromInline
    internal init?(_ value: BackingValue) {
        guard case .bool(let truth) = value else { return nil }
        self = truth
    }
}
extension UUID {
    @usableFromInline
    internal init?(_ value: BackingValue) {
        guard case .string(let text) = value else { return nil }
        self.init(uuidString: text)
    }
}
extension Array where Element == BackingValue {
    @usableFromInline
    internal init?(_ value: BackingValue) {
        guard case .array(let all) = value else { return nil }
        self = all
    }
}
extension Dictionary where Key == String, Value == BackingValue {
    @usableFromInline
    internal init?(_ value: BackingValue) {
        guard case .dictionary(let all) = value else { return nil }
        self = all
    }
}
extension AppStore.Environment {
    @usableFromInline
    internal init?(_ value: BackingValue) { if let text = String(value) { self.init(rawValue: text) } else { return nil } }
}
extension Transaction.Reason {
    @usableFromInline
    internal init?(_ value: BackingValue) { if let text = String(value) { self.init(rawValue: text) } else { return nil } }
}
extension Transaction.Offer.PaymentMode {
    @usableFromInline
    internal init?(_ value: BackingValue) { if let text = String(value) { self.init(rawValue: text) } else { return nil } }
}
extension Locale.Currency {
    @usableFromInline
    internal init?(_ value: BackingValue) { if let text = String(value) { self.init(text) } else { return nil } }
}
extension Product.SubscriptionPeriod {
    @usableFromInline
    internal init?(_ value: BackingValue) {
        guard let text = String(value), let period = try? Self(from8601String: text) else { return nil }
        self = period
    }
}
extension BackingValue {
    @usableFromInline
    internal init?(_ value: BackingValue) { self = value }
}

/// What came signed: a compact JWS, three base64url parts.
internal struct Signed: Hashable, Sendable {
    let jws: String
    let signature: P256.Signing.ECDSASignature

    static func == (a: Self, b: Self) -> Bool { a.jws == b.jws }
    func hash(into hasher: inout Hasher) { hasher.combine(jws) }

    func part(_ index: Int) -> Data {
        let parts = jws.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.indices.contains(index) else { return Data() }
        var text = parts[index].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        return Data(base64Encoded: text) ?? Data()
    }
    var covers: Data { Data(jws.prefix(upTo: jws.lastIndex(of: ".") ?? jws.endIndex).utf8) }
}

// MARK: - Whether it can be trusted

/// Nothing is verified for the asking: only a value that was found good is `verified`, and
/// Finch never finds one so.
@frozen public enum VerificationResult<SignedType> {
    case unverified(SignedType, VerificationResult<SignedType>.VerificationError)
    case verified(SignedType)

    public var payloadValue: SignedType {
        get throws {
            switch self {
            case .verified(let value): return value
            case .unverified(_, let error): throw error
            }
        }
    }
    public var unsafePayloadValue: SignedType {
        switch self {
        case .verified(let value), .unverified(let value, _): value
        }
    }
}
extension VerificationResult {
    public enum VerificationError: Error, Equatable, Hashable {
        case revokedCertificate
        case invalidCertificateChain
        case invalidDeviceVerification
        case invalidEncoding
        case invalidSignature
        case missingRequiredProperties
    }
}
extension VerificationResult: Equatable where SignedType: Equatable {}
extension VerificationResult: Hashable where SignedType: Hashable {}
extension VerificationResult: Sendable where SignedType: Sendable {}
extension VerificationResult: CustomDebugStringConvertible where SignedType: CustomDebugStringConvertible {
    public var debugDescription: String {
        switch self {
        case .verified(let value): value.debugDescription
        case .unverified(let value, let error): "\(error): \(value.debugDescription)"
        }
    }
}

extension VerificationResult where SignedType == AppTransaction {
    public var jwsRepresentation: String { unsafePayloadValue.signed.jws }
    public var headerData: Data { unsafePayloadValue.signed.part(0) }
    public var payloadData: Data { unsafePayloadValue.signed.part(1) }
    public var signatureData: Data { unsafePayloadValue.signed.part(2) }
    public var signature: P256.Signing.ECDSASignature { unsafePayloadValue.signed.signature }
    public var signedData: Data { unsafePayloadValue.signed.covers }
    public var signedDate: Date { unsafePayloadValue.signedDate }
    public var deviceVerification: Data { unsafePayloadValue.deviceVerification }
    public var deviceVerificationNonce: UUID { unsafePayloadValue.deviceVerificationNonce }
}
extension VerificationResult where SignedType == Transaction {
    public var jwsRepresentation: String { unsafePayloadValue.signed.jws }
    public var headerData: Data { unsafePayloadValue.signed.part(0) }
    public var payloadData: Data { unsafePayloadValue.signed.part(1) }
    public var signatureData: Data { unsafePayloadValue.signed.part(2) }
    public var signature: P256.Signing.ECDSASignature { unsafePayloadValue.signed.signature }
    public var signedData: Data { unsafePayloadValue.signed.covers }
    public var signedDate: Date { unsafePayloadValue.signedDate }
    public var deviceVerification: Data { unsafePayloadValue.deviceVerification }
    public var deviceVerificationNonce: UUID { unsafePayloadValue.deviceVerificationNonce }
}
extension VerificationResult where SignedType == Product.SubscriptionInfo.RenewalInfo {
    public var jwsRepresentation: String { unsafePayloadValue.signed.jws }
    public var headerData: Data { unsafePayloadValue.signed.part(0) }
    public var payloadData: Data { unsafePayloadValue.signed.part(1) }
    public var signatureData: Data { unsafePayloadValue.signed.part(2) }
    public var signature: P256.Signing.ECDSASignature { unsafePayloadValue.signed.signature }
    public var signedData: Data { unsafePayloadValue.signed.covers }
    public var signedDate: Date { unsafePayloadValue.signedDate }
    public var deviceVerification: Data { unsafePayloadValue.deviceVerification }
    public var deviceVerificationNonce: UUID { unsafePayloadValue.deviceVerificationNonce }
}

// MARK: - Transactions

public struct Transaction: Identifiable, Sendable {
    public struct Reason: RawRepresentable, Equatable, Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public static let purchase = Reason(rawValue: "PURCHASE")
        public static let renewal = Reason(rawValue: "RENEWAL")
    }
    public struct RevocationReason: RawRepresentable, Equatable, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let developerIssue = RevocationReason(rawValue: 1)
        public static let other = RevocationReason(rawValue: 0)
    }
    public struct RevocationType: RawRepresentable, Equatable, Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public static let familyRevocation = RevocationType(rawValue: "FAMILY_REVOKE")
        public static let fullRefund = RevocationType(rawValue: "REFUND_FULL")
        public static let proratedRefund = RevocationType(rawValue: "REFUND_PRORATED")
    }
    public struct OfferType: RawRepresentable, Equatable, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let introductory = OfferType(rawValue: 1)
        public static let promotional = OfferType(rawValue: 2)
        public static let code = OfferType(rawValue: 3)
        public static var winBack: OfferType { OfferType(rawValue: 4) }
    }
    public struct OwnershipType: RawRepresentable, Equatable, Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public static let purchased = OwnershipType(rawValue: "PURCHASED")
        public static let familyShared = OwnershipType(rawValue: "FAMILY_SHARED")
    }
    public struct Offer: Equatable, Hashable, Sendable {
        public struct PaymentMode: RawRepresentable, Equatable, Hashable, Sendable {
            public let rawValue: String
            public init(rawValue: String) { self.rawValue = rawValue }
            public static let freeTrial = PaymentMode(rawValue: "FREE_TRIAL")
            public static let payAsYouGo = PaymentMode(rawValue: "PAY_AS_YOU_GO")
            public static let payUpFront = PaymentMode(rawValue: "PAY_UP_FRONT")
            public static var oneTime: PaymentMode { PaymentMode(rawValue: "ONE_TIME") }
        }
        public let id: String?
        public let type: OfferType
        public let paymentMode: PaymentMode?
        public let period: Product.SubscriptionPeriod?
    }

    internal let signed: Signed
    @usableFromInline
    internal let backing: BackingValue
    public var jsonRepresentation: Data { backing.json }
    public let id: UInt64
    public let originalID: UInt64
    public let webOrderLineItemID: String?
    public let productID: String
    public let subscriptionGroupID: String?
    public let appBundleID: String
    public let purchaseDate: Date
    public let originalPurchaseDate: Date
    public let expirationDate: Date?
    public let purchasedQuantity: Int
    public let isUpgraded: Bool
    public let offer: Offer?
    public var offerType: OfferType? { offer?.type }
    public var offerID: String? { offer?.id }
    public var offerPaymentModeStringRepresentation: String? { offer?.paymentMode?.rawValue }
    public var offerPeriodStringRepresentation: String? { String(backing["offerPeriod"]) }
    public let revocationDate: Date?
    public let revocationReason: RevocationReason?
    public let revocationType: RevocationType?
    public var revocationTypeStringRepresentation: String? { revocationType?.rawValue }
    public var revocationPercentage: Decimal? { Decimal(backing["revocationPercentage"]).map { $0 / 1000 } }
    public let productType: Product.ProductType
    public let appAccountToken: UUID?
    public let environment: AppStore.Environment
    public var environmentStringRepresentation: String { environment.rawValue }
    public let reason: Reason
    public var reasonStringRepresentation: String { reason.rawValue }
    public let storefront: Storefront
    public var storefrontCountryCode: String { storefront.countryCode }
    @usableFromInline
    internal let priceStorage: Decimal?
    public var price: Decimal? { priceStorage }
    @usableFromInline
    internal let currencyStorage: Locale.Currency?
    public var currency: Locale.Currency? { currencyStorage }
    public var currencyCode: String? { currencyStorage?.identifier }
    @usableFromInline
    internal let appTransactionIDStorage: String
    public var appTransactionID: String { appTransactionIDStorage }
    public let deviceVerification: Data
    public let deviceVerificationNonce: UUID
    public let ownershipType: OwnershipType
    public let signedDate: Date
    public let advancedCommerceInfo: AdvancedCommerceInfo?
    public func finish() async {}
}
extension Transaction: Equatable, Hashable {
    public static func == (lhs: Transaction, rhs: Transaction) -> Bool { lhs.backing == rhs.backing }
    public func hash(into hasher: inout Hasher) { hasher.combine(backing) }
}
extension Transaction: CustomDebugStringConvertible {
    @inlinable public var debugDescription: String { backing.debugDescription }
}

extension Transaction {
    public struct AdvancedCommerceInfo: Equatable, Hashable, Sendable {
        public struct Item: Equatable, Hashable, Sendable {
            public struct Details: Equatable, Hashable, Sendable {
                public let sku: String
                public let displayName: String
                public let description: String
                public let offer: Offer?
                public let price: Decimal
            }
            public let details: Details
            public let refunds: [Refund]?
            public let revocationDate: Date?
        }
        public struct Offer: Equatable, Hashable, Sendable {
            public struct Reason: Equatable, Hashable, RawRepresentable, Sendable {
                public let rawValue: String
                public init(rawValue: String) { self.rawValue = rawValue }
                public static let acquisition = Reason(rawValue: "ACQUISITION")
                public static let retention = Reason(rawValue: "RETENTION")
                public static let winBack = Reason(rawValue: "WIN_BACK")
            }
            public let price: Decimal
            public let period: Product.SubscriptionPeriod
            public let periodCount: Int
            public let reason: Reason
        }
        public struct Refund: Equatable, Hashable, Sendable {
            public struct Reason: Equatable, Hashable, RawRepresentable, Sendable {
                public let rawValue: String
                public init(rawValue: String) { self.rawValue = rawValue }
                public static let legal = Reason(rawValue: "LEGAL")
                public static let modifyItems = Reason(rawValue: "MODIFY_ITEMS_REFUND")
                public static let unintended = Reason(rawValue: "UNINTENDED_PURCHASE")
                public static let unfulfilled = Reason(rawValue: "FULFILLMENT_ISSUE")
                public static let unsatisfied = Reason(rawValue: "UNSATISFIED_WITH_PURCHASE")
                public static let other = Reason(rawValue: "OTHER")
            }
            public struct RefundType: Equatable, Hashable, RawRepresentable, Sendable {
                public let rawValue: String
                public init(rawValue: String) { self.rawValue = rawValue }
                public static let custom = RefundType(rawValue: "CUSTOM")
                public static let proRated = RefundType(rawValue: "PRORATED")
                public static let full = RefundType(rawValue: "FULL")
            }
            public let reason: Reason
            public let type: RefundType
            public let date: Date
            public let amount: Decimal
        }
        public let requestReferenceID: String
        public let estimatedTax: Decimal
        public let taxRate: Decimal
        public let taxCode: String
        public let taxExclusivePrice: Decimal
        public let description: String?
        public let displayName: String?
        public let period: Product.SubscriptionPeriod?
        public let items: [Item]
    }
}

public struct AppTransaction: Sendable {
    internal let signed: Signed
    @usableFromInline
    internal let backing: BackingValue
    public var jsonRepresentation: Data { backing.json }
    public let appID: UInt64?
    @usableFromInline
    internal let appTransactionIDStorage: String
    public var appTransactionID: String { appTransactionIDStorage }
    public let appVersion: String
    public let appVersionID: UInt64?
    public let bundleID: String
    public let environment: AppStore.Environment
    public let originalAppVersion: String
    public let originalPurchaseDate: Date
    public let originalPlatform: AppStore.Platform
    public var originalPlatformStringRepresentation: String { originalPlatform.rawValue }
    public let preorderDate: Date?
    public let deviceVerification: Data
    public let deviceVerificationNonce: UUID
    public let signedDate: Date
}
extension AppTransaction: Equatable, Hashable {
    public static func == (lhs: AppTransaction, rhs: AppTransaction) -> Bool { lhs.backing == rhs.backing }
    public func hash(into hasher: inout Hasher) { hasher.combine(backing) }
}
extension AppTransaction: CustomDebugStringConvertible {
    @inlinable public var debugDescription: String { backing.debugDescription }
}

// MARK: - Products

public struct Product: Identifiable, Sendable {
    public struct ProductType: RawRepresentable, Equatable, Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public static let consumable = ProductType(rawValue: "Consumable")
        public static let nonConsumable = ProductType(rawValue: "Non-Consumable")
        public static let nonRenewable = ProductType(rawValue: "Non-Renewing Subscription")
        public static let autoRenewable = ProductType(rawValue: "Auto-Renewable Subscription")
    }
    @usableFromInline
    internal let backing: BackingValue
    public var jsonRepresentation: Data { backing.json }
    public let id: String
    public let type: ProductType
    public let displayName: String
    public let description: String
    public let price: Decimal
    public let displayPrice: String
    public let isFamilyShareable: Bool
    public let subscription: SubscriptionInfo?
    @usableFromInline
    internal let priceLocaleStorage: Locale
}
extension Product: Equatable, Hashable {
    @inlinable public static func == (lhs: Product, rhs: Product) -> Bool { lhs.backing == rhs.backing }
    @inlinable public func hash(into hasher: inout Hasher) { hasher.combine(backing) }
}
extension Product: CustomDebugStringConvertible {
    @inlinable public var debugDescription: String { backing.debugDescription }
}
extension Product {
    @usableFromInline
    internal var priceLocaleInternal: Locale { priceLocaleStorage }
    public var priceFormatStyle: Decimal.FormatStyle.Currency {
        Decimal.FormatStyle.Currency(code: priceLocaleStorage.currency?.identifier ?? "", locale: priceLocaleStorage)
    }
    public var subscriptionPeriodFormatStyle: Date.ComponentsFormatStyle {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = priceLocaleStorage
        return Date.ComponentsFormatStyle(style: .spellOut, locale: priceLocaleStorage, calendar: calendar)
    }
    public var subscriptionPeriodUnitFormatStyle: SubscriptionPeriod.Unit.FormatStyle { .init(locale: priceLocaleStorage) }
}

public typealias SubscriptionInfo = Product.SubscriptionInfo
public typealias SubscriptionPeriod = Product.SubscriptionPeriod
public typealias SubscriptionRenewalState = Product.SubscriptionInfo.RenewalState
public typealias SubscriptionStatus = Product.SubscriptionInfo.Status
public typealias SubscriptionRenewalInfo = Product.SubscriptionInfo.RenewalInfo

extension Product {
    public struct SubscriptionOffer: Equatable, Hashable, Sendable {
        public struct OfferType: RawRepresentable, Equatable, Hashable, Sendable {
            public let rawValue: String
            public init(rawValue: String) { self.rawValue = rawValue }
            public static let introductory = OfferType(rawValue: "IntroOffer")
            public static let promotional = OfferType(rawValue: "AdhocOffer")
            public static let winBack = OfferType(rawValue: "Winback")
        }
        public struct PaymentMode: RawRepresentable, Equatable, Hashable, Sendable {
            public let rawValue: String
            public init(rawValue: String) { self.rawValue = rawValue }
            public static let payAsYouGo = PaymentMode(rawValue: "PayAsYouGo")
            public static let payUpFront = PaymentMode(rawValue: "PayUpFront")
            public static let freeTrial = PaymentMode(rawValue: "FreeTrial")
        }
        public let id: String?
        public let type: OfferType
        public let price: Decimal
        public let displayPrice: String
        public let period: SubscriptionPeriod
        public let periodCount: Int
        public let paymentMode: PaymentMode

        public struct Signature: Equatable, Hashable, Sendable {
            public var keyID: String
            public var nonce: UUID
            public var timestamp: Int
            public var signature: Data
            public init(keyID: String, nonce: UUID, timestamp: Int, signature: Data) {
                self.keyID = keyID
                self.nonce = nonce
                self.timestamp = timestamp
                self.signature = signature
            }
        }
    }

    public struct SubscriptionInfo: Equatable, Hashable, Sendable {
        public let introductoryOffer: SubscriptionOffer?
        public let promotionalOffers: [SubscriptionOffer]
        public let winBackOffers: [SubscriptionOffer]
        public let subscriptionGroupID: String
        public let subscriptionPeriod: SubscriptionPeriod
        @usableFromInline
        internal let backing: BackingValue
        @usableFromInline
        internal let groupLevelStorage: Int
        @usableFromInline
        internal let groupDisplayNameStorage: String
        public var groupLevel: Int { groupLevelStorage }
        public var groupDisplayName: String { groupDisplayNameStorage }
        @inlinable public var isEligibleForIntroOffer: Bool {
            get async { await Self.isEligibleForIntroOffer(for: subscriptionGroupID) }
        }
    }
}

extension Product.SubscriptionInfo {
    public struct RenewalState: RawRepresentable, Equatable, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let subscribed = RenewalState(rawValue: 1)
        public static let expired = RenewalState(rawValue: 2)
        public static let inBillingRetryPeriod = RenewalState(rawValue: 3)
        public static let inGracePeriod = RenewalState(rawValue: 4)
        public static let revoked = RenewalState(rawValue: 5)
    }
    public struct RenewalInfo: Sendable {
        public struct ExpirationReason: RawRepresentable, Equatable, Hashable, Sendable {
            public let rawValue: Int
            public init(rawValue: Int) { self.rawValue = rawValue }
            public static let autoRenewDisabled = ExpirationReason(rawValue: 1)
            public static let billingError = ExpirationReason(rawValue: 2)
            public static let didNotConsentToPriceIncrease = ExpirationReason(rawValue: 3)
            public static let productUnavailable = ExpirationReason(rawValue: 4)
            public static let unknown = ExpirationReason(rawValue: 5)
        }
        @frozen public enum PriceIncreaseStatus: Equatable, Hashable, Sendable {
            case noIncreasePending
            case pending
            case agreed
        }
        internal let signed: Signed
        @usableFromInline
        internal let backing: BackingValue
        public var jsonRepresentation: Data { backing.json }
        public let originalTransactionID: UInt64
        public let currentProductID: String
        public let willAutoRenew: Bool
        public let autoRenewPreference: String?
        public let expirationReason: ExpirationReason?
        public let priceIncreaseStatus: PriceIncreaseStatus
        public let isInBillingRetry: Bool
        public let gracePeriodExpirationDate: Date?
        public let offer: Transaction.Offer?
        public var offerID: String? { offer?.id }
        public var offerType: Transaction.OfferType? { offer?.type }
        public var offerPaymentModeStringRepresentation: String? { offer?.paymentMode?.rawValue }
        public var offerPeriodStringRepresentation: String? { String(backing["offerPeriod"]) }
        public let environment: AppStore.Environment
        public var environmentStringRepresentation: String { environment.rawValue }
        @usableFromInline
        internal let recentSubscriptionStartDateStorage: Date
        public var recentSubscriptionStartDate: Date { recentSubscriptionStartDateStorage }
        @usableFromInline
        internal let renewalDateStorage: Date?
        public var renewalDate: Date? { renewalDateStorage }
        @usableFromInline
        internal let renewalPriceStorage: Decimal?
        public var renewalPrice: Decimal? { renewalPriceStorage }
        @usableFromInline
        internal let currencyStorage: Locale.Currency?
        public var currency: Locale.Currency? { currencyStorage }
        public var currencyCode: String? { currencyStorage?.identifier }
        public let eligibleWinBackOfferIDs: [String]
        public let deviceVerification: Data
        public let deviceVerificationNonce: UUID
        public let signedDate: Date
        public let advancedCommerceInfo: AdvancedCommerceInfo?
        @usableFromInline
        internal let appAccountTokenStorage: UUID?
        public var appAccountToken: UUID? { appAccountTokenStorage }
        @usableFromInline
        internal let appTransactionIDStorage: String
        public var appTransactionID: String { appTransactionIDStorage }
    }
    public struct Status: Equatable, Hashable, Sendable {
        public let state: RenewalState
        public let transaction: VerificationResult<Transaction>
        public let renewalInfo: VerificationResult<RenewalInfo>
    }
}
extension Product.SubscriptionInfo.RenewalInfo: Equatable, Hashable {
    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.backing == rhs.backing }
    public func hash(into hasher: inout Hasher) { hasher.combine(backing) }
}
extension Product.SubscriptionInfo.RenewalInfo: CustomDebugStringConvertible {
    @inlinable public var debugDescription: String { backing.debugDescription }
}
extension Product.SubscriptionInfo.RenewalInfo {
    public struct AdvancedCommerceInfo: Equatable, Hashable, Sendable {
        public struct Item: Equatable, Hashable, Sendable {
            public typealias Details = Transaction.AdvancedCommerceInfo.Item.Details
            public struct PriceIncreaseInfo: Equatable, Hashable, Sendable {
                public struct Status: RawRepresentable, Equatable, Hashable, Sendable {
                    public let rawValue: String
                    public init(rawValue: String) { self.rawValue = rawValue }
                    public static let pending = Status(rawValue: "PENDING")
                    public static let accepted = Status(rawValue: "ACCEPTED")
                    public static let scheduled = Status(rawValue: "SCHEDULED")
                }
                public let status: Status
                public let price: Decimal
                public let dependentSKUs: [String]
            }
            public let details: Details
            public let priceIncreaseInfo: PriceIncreaseInfo?
        }
        public let consistencyToken: String
        public let requestReferenceID: String
        public let taxCode: String
        public let description: String
        public let displayName: String
        public let period: Product.SubscriptionPeriod
        public let items: [Item]
    }
}

public struct AdvancedCommerceProduct: Identifiable, Sendable {
    public typealias ProductType = Product.ProductType
    public typealias PurchaseResult = Product.PurchaseResult
    public typealias ID = String
    @usableFromInline
    internal let backing: BackingValue
    public let id: ID
    public let type: ProductType
}
extension AdvancedCommerceProduct: Equatable, Hashable {
    @inlinable public static func == (lhs: Self, rhs: Self) -> Bool { lhs.backing == rhs.backing }
    @inlinable public func hash(into hasher: inout Hasher) { hasher.combine(backing) }
}
extension AdvancedCommerceProduct: CustomDebugStringConvertible {
    @inlinable public var debugDescription: String { backing.debugDescription }
}

public struct Storefront: Identifiable, Sendable {
    public let countryCode: String
    public let id: String
    @usableFromInline
    internal let localeStorage: Locale
    public var currency: Locale.Currency? { localeStorage.currency }
    @usableFromInline
    internal init(iso3ACountryCode countryCode: String, id: String, locale: Locale) {
        self.countryCode = countryCode
        self.id = id
        localeStorage = locale
    }
}

// MARK: - Subscription periods

extension Product {
    public struct SubscriptionPeriod: Equatable, Hashable, Sendable {
        public enum Unit: Equatable, Hashable, Sendable {
            case day
            case week
            case month
            case year
        }
        public let unit: Unit
        public let value: Int

        /// "P1W", "P3M": one number and one unit.
        @usableFromInline
        internal init(from8601String text: String) throws {
            let units: [Character: Unit] = ["D": .day, "W": .week, "M": .month, "Y": .year]
            guard text.first == "P", let unit = text.last.flatMap({ units[$0] }), let value = Int(text.dropFirst().dropLast()) else {
                throw StoreKitError.unknown
            }
            self.init(unit: unit, value: value)
        }
        @usableFromInline
        internal init(unit: Unit, value: Int) {
            self.unit = unit
            self.value = value
        }
    }
}
extension Product.SubscriptionPeriod: CustomDebugStringConvertible {
    public var debugDescription: String { "\(value) \(unit.debugDescription)\(value == 1 ? "" : "s")" }
}
extension Product.SubscriptionPeriod.Unit: CustomDebugStringConvertible {
    public var debugDescription: String { FormatStyle.names["en"]![index] }
    public var localizedDescription: String { debugDescription }
}
extension Product.SubscriptionPeriod.Unit: Comparable {
    fileprivate var index: Int { switch self { case .day: 0; case .week: 1; case .month: 2; case .year: 3 } }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.index < rhs.index }

    @usableFromInline
    internal var dynamicCalendarComponent: Calendar.Component {
        switch self { case .day: .day; case .week: .weekOfYear; case .month: .month; case .year: .year }
    }
    @usableFromInline
    internal var calendarComponent: Calendar.Component { dynamicCalendarComponent }
}
extension DateComponents {
    public init(subscriptionPeriod period: Product.SubscriptionPeriod) {
        self.init()
        switch period.unit {
        case .day: day = period.value
        case .week: weekOfMonth = period.value
        case .month: month = period.value
        case .year: year = period.value
        }
    }
}
extension Product.SubscriptionPeriod {
    public func dateRange(referenceDate: Date = .now) -> Range<Date> {
        referenceDate..<Calendar(identifier: .gregorian).date(byAdding: unit.calendarComponent, value: value, to: referenceDate)!
    }
    public func formatted<S>(_ format: S, referenceDate: Date = .now) -> S.FormatOutput where S: FormatStyle, S.FormatInput == Range<Date> {
        format.format(dateRange(referenceDate: referenceDate))
    }
    public func formatted<S>(_ format: S, referenceDate: Date = .now) -> S.FormatOutput where S: FormatStyle, S.FormatInput == Duration {
        let range = dateRange(referenceDate: referenceDate)
        return format.format(.seconds(range.upperBound.timeIntervalSince(range.lowerBound)))
    }
    public static var weekly: Self { Self(unit: .week, value: 1) }
    public static var monthly: Self { Self(unit: .month, value: 1) }
    public static var yearly: Self { Self(unit: .year, value: 1) }
    public static var everyThreeDays: Self { Self(unit: .day, value: 3) }
    public static var everyTwoWeeks: Self { Self(unit: .week, value: 2) }
    public static var everyTwoMonths: Self { Self(unit: .month, value: 2) }
    public static var everyThreeMonths: Self { Self(unit: .month, value: 3) }
    public static var everySixMonths: Self { Self(unit: .month, value: 6) }
}
extension Product.SubscriptionPeriod.Unit {
    public struct FormatStyle: Foundation.FormatStyle {
        fileprivate static let names = [
            "en": ["Day", "Week", "Month", "Year"], "fr": ["Jour", "Semaine", "Mois", "Année"], "de": ["Tag", "Woche", "Monat", "Jahr"],
            "es": ["Día", "Semana", "Mes", "Año"], "it": ["Giorno", "Settimana", "Mese", "Anno"], "pt": ["Dia", "Semana", "Mês", "Ano"],
            "nl": ["Dag", "Week", "Maand", "Jaar"], "sv": ["Dag", "Vecka", "Månad", "År"], "da": ["Dag", "Uge", "Måned", "År"],
            "nb": ["Dag", "Uke", "Måned", "År"], "no": ["Dag", "Uke", "Måned", "År"], "fi": ["Päivä", "Viikko", "Kuukausi", "Vuosi"],
            "pl": ["Dzień", "Tydzień", "Miesiąc", "Rok"], "ru": ["День", "Неделя", "Месяц", "Год"],
            "uk": ["День", "Тиждень", "Місяць", "Рік"], "cs": ["Den", "Týden", "Měsíc", "Rok"], "sk": ["Deň", "Týždeň", "Mesiac", "Rok"],
            "hu": ["Nap", "Hét", "Hónap", "Év"], "ro": ["Zi", "Săptămână", "Lună", "An"], "hr": ["Dan", "Tjedan", "Mjesec", "Godina"],
            "el": ["Ημέρα", "Εβδομάδα", "Μήνας", "Έτος"], "tr": ["Gün", "Hafta", "Ay", "Yıl"], "he": ["יום", "שבוע", "חודש", "שנה"],
            "ar": ["يوم", "أسبوع", "شهر", "سنة"], "hi": ["दिन", "सप्ताह", "महीना", "वर्ष"], "th": ["วัน", "สัปดาห์", "เดือน", "ปี"],
            "vi": ["Ngày", "Tuần", "Tháng", "Năm"], "id": ["Hari", "Minggu", "Bulan", "Tahun"], "ms": ["Hari", "Minggu", "Bulan", "Tahun"],
            "ja": ["日", "週", "月", "年"], "ko": ["일", "주", "월", "년"], "zh-Hans": ["日", "周", "月", "年"],
            "zh-Hant": ["天", "週", "月", "年"], "ca": ["Dia", "Setmana", "Mes", "Any"],
        ]
        internal var locale: Locale

        internal init(locale: Locale) { self.locale = locale }
        public func format(_ value: Product.SubscriptionPeriod.Unit) -> String {
            let language = locale.language
            var name = language.languageCode?.identifier ?? "en"
            if name == "zh" { name = language.script == .hanTraditional ? "zh-Hant" : "zh-Hans" }
            return (Self.names[name] ?? Self.names["en"]!)[value.index]
        }
        public func locale(_ locale: Locale) -> Self { Self(locale: locale) }
        public func encode(to encoder: any Encoder) throws {
            var one = encoder.singleValueContainer()
            try one.encode(locale)
        }
        public init(from decoder: any Decoder) throws { locale = try decoder.singleValueContainer().decode(Locale.self) }
    }
    public func formatted<S>(_ format: S) -> S.FormatOutput where S: Foundation.FormatStyle, S.FormatInput == Product.SubscriptionPeriod.Unit {
        format.format(self)
    }
}

// MARK: - What things are called

extension Product.ProductType {
    public var localizedDescription: String {
        switch self {
        case .consumable: "Consumable product"
        case .nonConsumable: "Non-consumable product"
        case .nonRenewable: "Non-renewing subscription"
        case .autoRenewable: "Auto-renewable subscription"
        default: ""
        }
    }
}
extension Product.SubscriptionInfo.RenewalState {
    public var localizedDescription: String {
        switch self {
        case .subscribed: "Currently subscribed"
        case .expired: "Subscription expired"
        case .inBillingRetryPeriod: "Billing retry period"
        case .inGracePeriod: "Billing grace period"
        case .revoked: "Access revoked"
        default: ""
        }
    }
}
extension Product.SubscriptionInfo.RenewalInfo.ExpirationReason {
    public var localizedDescription: String {
        switch self {
        case .autoRenewDisabled: "Auto-renew disabled"
        case .billingError: "Subscription billing error"
        case .didNotConsentToPriceIncrease: "Did not consent to subscription price increase"
        case .productUnavailable: "Subscription not available"
        case .unknown: "Unknown"
        default: ""
        }
    }
}
extension Product.SubscriptionInfo.RenewalInfo.PriceIncreaseStatus {
    public var localizedDescription: String {
        switch self {
        case .noIncreasePending: "No price increase pending"
        case .pending: "Price increase pending"
        case .agreed: "Price increase accepted"
        }
    }
}
extension Product.SubscriptionOffer.OfferType {
    public var localizedDescription: String {
        switch self {
        case .introductory: "Introductory offer"
        case .promotional: "Promotional offer"
        case .winBack: "Win-back offer"
        default: ""
        }
    }
}
extension Transaction.OfferType {
    public var localizedDescription: String {
        switch self {
        case .introductory: "Introductory offer"
        case .promotional: "Promotional offer"
        case .code: "Offer code"
        case .winBack: "Win-back offer"
        default: ""
        }
    }
}
extension Product.SubscriptionOffer.PaymentMode {
    public var localizedDescription: String {
        switch self {
        case .payAsYouGo: "Pay as you go"
        case .payUpFront: "Pay up front"
        case .freeTrial: "Free trial"
        default: ""
        }
    }
}
extension Transaction.RevocationReason {
    public var localizedDescription: String {
        switch self {
        case .developerIssue: "Developer issue"
        case .other: "Other"
        default: ""
        }
    }
}
extension Transaction.OwnershipType {
    public var localizedDescription: String {
        switch self {
        case .purchased: "Purchased"
        case .familyShared: "Family shared"
        default: ""
        }
    }
}
