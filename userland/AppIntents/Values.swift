// SPDX-License-Identifier: MIT OR Apache-2.0
//
// The types a parameter's or property's value can have, and the resolvers that turn one into
// another: what Shortcuts passes on is often text where a number or date is wanted.

public import CoreLocation
public import Foundation
import ObjectiveC

public protocol _IntentValue {
    associatedtype ValueType: _IntentValue = Self
    associatedtype UnwrappedType: _IntentValue = Self
    associatedtype Specification: ResolverSpecification
    static var defaultResolverSpecification: Specification { get }
}

public protocol _SequenceIntentValue: _IntentValue {
    associatedtype UnderlyingSequence: Collection
    var sequence: UnderlyingSequence { get }
}

extension _SequenceIntentValue where Self: Collection {
    public var sequence: Self { self }
}

public protocol _IntentValueRepresentable: _IntentValue {
    static var allIntentValueTypes: [any _IntentValue.Type] { get }
    var asIntentValue: any _IntentValue { get }
}

public protocol _SystemIntentValue: DisplayRepresentable, PersistentlyIdentifiable, _IntentValue, Sendable {}

// MARK: - Resolvers

/// Turns a value of one type into a parameter's.
public protocol Resolver: Hashable, Sendable {
    associatedtype Input: _IntentValue
    associatedtype Output: _IntentValue
    /// nil when the input doesn't say one
    func resolve(from input: Input, context: IntentParameterContext<Output>) async throws -> Output?
}

extension Resolver {
    public typealias Context = IntentParameterContext
}

public protocol ResolverSpecification: Hashable, Sendable, Sequence where Element == any Resolver {
    associatedtype Output: _IntentValue
}

/// The resolvers of a value with none of its own: none.
public struct EmptyResolverSpecification<Value>: ResolverSpecification where Value: _IntentValue {
    public typealias Output = Value
    public typealias Element = any Resolver

    public init() {}

    public func makeIterator() -> IndexingIterator<[any Resolver]> {
        [any Resolver]().makeIterator()
    }

    public static func == (a: Self, b: Self) -> Bool { true }
    public func hash(into hasher: inout Hasher) {}
}

public typealias _FinchEmptyResolverSpecification<Output: _IntentValue> = EmptyResolverSpecification<Output>

struct ResolverList<Output>: ResolverSpecification where Output: _IntentValue {
    private let resolvers: [any Resolver]

    init(_ resolvers: [any Resolver]) { self.resolvers = resolvers }

    func makeIterator() -> IndexingIterator<[any Resolver]> { resolvers.makeIterator() }

    static func == (a: Self, b: Self) -> Bool { a.hashable == b.hashable }
    func hash(into hasher: inout Hasher) { hasher.combine(hashable) }
    private var hashable: [AnyHashable] { resolvers.map { AnyHashable($0) } }
}

@resultBuilder
public enum ResolverSpecificationBuilder<Property> where Property: _IntentValue {}

extension ResolverSpecificationBuilder {
    public static func buildExpression<ResolverType>(_ expression: ResolverType) -> ResolverType
    where Property == ResolverType.Output, ResolverType: Resolver { expression }

    public static func buildBlock() -> some ResolverSpecification { ResolverList<Property>([]) }

    public static func buildBlock<R0>(_ r0: R0) -> some ResolverSpecification where R0: Resolver {
        ResolverList<R0.Output>([r0])
    }

    public struct Specification<Output, each R>: ResolverSpecification where Output: _IntentValue, repeat each R: Resolver {
        public typealias Element = any Resolver
        fileprivate let resolvers: (repeat each R)

        fileprivate init(_ resolvers: repeat each R) { self.resolvers = (repeat each resolvers) }

        public func makeIterator() -> Array<any Resolver>.Iterator {
            var list: [any Resolver] = []
            repeat list.append(each resolvers)
            return list.makeIterator()
        }

        public static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.map { AnyHashable($0) } == rhs.map { AnyHashable($0) }
        }

        public func hash(into hasher: inout Hasher) {
            hasher.combine(map { AnyHashable($0) })
        }
    }

    public static func buildPartialBlock<R>(first: R) -> Specification<Property, R> where R: Resolver {
        Specification(first)
    }

    public static func buildPartialBlock<each Accumulated, R>(
        accumulated: Specification<Property, repeat each Accumulated>, next: R
    ) -> Specification<Property, repeat each Accumulated, R> where repeat each Accumulated: Resolver, R: Resolver {
        Specification(repeat each accumulated.resolvers, next)
    }
}

public protocol RangeComparableProperty: _IntentValue, Comparable {}

/// A resolver whose result has to be in the range its parameter declares.
public protocol RangeCheckingResolver: Resolver {}

extension RangeCheckingResolver {
    public func checkParameterRangeContains<Value>(value: Value, context: IntentParameterContext<Output>) throws
    where Value: RangeComparableProperty, Value == Output.ValueType, Output: Sendable {
        typealias Range = (lowerBound: Value, upperBound: Value)
        guard let range = context.details.inclusiveRange as? Range else { return }
        guard range.lowerBound <= value, value <= range.upperBound else { throw context.needsValueError() }
    }
}

// MARK: - Optionals and collections

extension Optional: _IntentValue where Wrapped: _IntentValue {
    public typealias ValueType = Wrapped.ValueType
    public typealias UnwrappedType = Wrapped
    public static var defaultResolverSpecification: Wrapped.UnwrappedType.Specification {
        Wrapped.UnwrappedType.defaultResolverSpecification
    }
}

extension Array: _IntentValue, _SequenceIntentValue where Element: _IntentValue {
    public typealias UnwrappedType = [Element]
    public typealias ValueType = Element
    public typealias UnderlyingSequence = [Element]
    public static var defaultResolverSpecification: EmptyResolverSpecification<[Element]> { EmptyResolverSpecification() }
}

extension Set: _IntentValue, _SequenceIntentValue where Element: _IntentValue {
    public typealias UnwrappedType = Set<Element>
    public typealias ValueType = Element
    public typealias UnderlyingSequence = Set<Element>
    public static var defaultResolverSpecification: some ResolverSpecification {
        ResolverList<Set<Element>>([SetFromArrayResolver<Element>()])
    }
}

struct SetFromArrayResolver<Element>: Resolver where Element: _IntentValue, Element: Hashable {
    func resolve(from input: [Element], context: IntentParameterContext<Set<Element>>) async throws -> Set<Element>? {
        Set(input)
    }
}

/// How many values a collection's parameter takes.
public struct IntentCollectionSize: ExpressibleByIntegerLiteral, Equatable {
    let min: Int
    let max: Int

    public init(min: _const Int, max: _const Int) {
        self.min = min
        self.max = max
    }

    public init(exactly count: _const Int) { self.init(integerLiteral: count) }

    public init(integerLiteral value: Int) {
        min = value
        max = value
    }
}

// MARK: - Numbers

extension Int: _IntentValue {
    public static var defaultResolverSpecification: some ResolverSpecification {
        ResolverList<Int>([IntResolver(), IntFromDoubleResolver(), IntFromStringResolver()])
    }
}

extension Int: RangeComparableProperty {}

public struct IntResolver: RangeCheckingResolver {
    public func resolve(from input: Int, context: IntentParameterContext<Int>) async throws -> Int? {
        try checkParameterRangeContains(value: input, context: context)
        return input
    }
}

public struct IntFromStringResolver: RangeCheckingResolver {
    public var radix: Int

    public init(radix: Int = 10) { self.radix = radix }

    public func resolve(from input: String, context: IntentParameterContext<Int>) async throws -> Int? {
        guard let value = Int(input, radix: radix) else { return nil }
        try checkParameterRangeContains(value: value, context: context)
        return value
    }
}

public struct IntFromDoubleResolver: RangeCheckingResolver {
    public var roundingRule: FloatingPointRoundingRule

    public init(roundingRule: FloatingPointRoundingRule = .towardZero) { self.roundingRule = roundingRule }

    public func resolve(from input: Double, context: IntentParameterContext<Int>) async throws -> Int? {
        guard let value = Int(exactly: input.rounded(roundingRule)) else { return nil }
        try checkParameterRangeContains(value: value, context: context)
        return value
    }
}

extension Double: _IntentValue {
    public static var defaultResolverSpecification: some ResolverSpecification {
        ResolverList<Double>([DoubleResolver(), DoubleFromStringResolver(), DoubleFromIntResolver()])
    }
}

extension Double: RangeComparableProperty {}

public struct DoubleResolver: RangeCheckingResolver {
    public func resolve(from input: Double, context: IntentParameterContext<Double>) async throws -> Double? {
        try checkParameterRangeContains(value: input, context: context)
        return input
    }
}

public struct DoubleFromStringResolver: RangeCheckingResolver {
    public func resolve(from input: String, context: IntentParameterContext<Double>) async throws -> Double? {
        guard let value = Double(input) else { return nil }
        try checkParameterRangeContains(value: value, context: context)
        return value
    }
}

public struct DoubleFromIntResolver: RangeCheckingResolver {
    public func resolve(from input: Int, context: IntentParameterContext<Double>) async throws -> Double? {
        try checkParameterRangeContains(value: Double(input), context: context)
        return Double(input)
    }
}

extension Bool: _IntentValue {
    public static var defaultResolverSpecification: some ResolverSpecification {
        ResolverList<Bool>([BoolFromStringResolver()])
    }
}

public struct BoolFromStringResolver: Resolver {
    public func resolve(from input: String, context: IntentParameterContext<Bool>) async throws -> Bool? {
        switch input {
        case "true", "yes", "y": true
        case "false", "no", "n": false
        default: nil
        }
    }
}

// MARK: - Text

extension String: _IntentValue {
    public static var defaultResolverSpecification: some ResolverSpecification {
        ResolverList<String>([StringFromIntResolver<Int, String>(), StringFromIntResolver<[Int], String>(),
                              StringFromDoubleResolver(), StringFromAttributedStringResolver()])
    }
}

public struct StringFromIntResolver<Input, Output>: Resolver
where Input: _IntentValue, Output: _IntentValue, Output.ValueType == String {
    public func resolve(from input: Input, context: IntentParameterContext<Output>) async throws -> Output? {
        let text: String
        switch input {
        case let number as Int: text = String(number)
        case let numbers as [Int]: text = numbers.map { String($0) }.joined(separator: ", ")
        default: return nil
        }
        return text as? Output ?? [text] as? Output
    }
}

public struct StringFromDoubleResolver: Resolver {
    public func resolve(from input: Double, context: IntentParameterContext<String>) async throws -> String? {
        input.formatted()
    }
}

struct StringFromAttributedStringResolver: Resolver {
    func resolve(from input: AttributedString, context: IntentParameterContext<String>) async throws -> String? {
        String(input.characters)
    }
}

extension AttributedString: _IntentValue {
    public static var defaultResolverSpecification: some ResolverSpecification {
        ResolverList<AttributedString>([AttributedStringFromStringResolver()])
    }
}

public struct AttributedStringFromStringResolver: Resolver {
    public func resolve(from input: String, context: IntentParameterContext<AttributedString>) async throws -> AttributedString? {
        AttributedString(input)
    }
}

extension URL: _IntentValue {
    public static var defaultResolverSpecification: some ResolverSpecification {
        ResolverList<URL>([URLFromStringResolver()])
    }
}

public struct URLFromStringResolver: Resolver {
    public func resolve(from input: String, context: IntentParameterContext<URL>) async throws -> URL? {
        URL(string: input)
    }
}

extension StringSearchCriteria {
    public static var defaultResolverSpecification: some ResolverSpecification {
        ResolverList<StringSearchCriteria>([StringSearchCriteriaFromStringResolverSpecificification()])
    }
}

public struct StringSearchCriteriaFromStringResolverSpecificification: Resolver {
    public func resolve(from input: String, context: IntentParameterContext<StringSearchCriteria>) async throws -> StringSearchCriteria? {
        StringSearchCriteria(term: input)
    }
}

// MARK: - Dates

/// The date a text is, as people write one: a day alone is its noon, a time alone is today's.
/// (macOS also finds one within a sentence; Finch's data detector doesn't know dates yet.)
private func date(in text: String) -> Date? {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard text.contains(where: \.isNumber) else { return nil }
    if let date = try? Date(text, strategy: .iso8601) { return date }

    let locale = Locale.current
    let order = DateFormatter.dateFormat(fromTemplate: "yMd", options: 0, locale: locale) ?? "M/d/y"
    let dayFirst = (order.firstIndex(of: "d") ?? order.endIndex) < (order.firstIndex(of: "M") ?? order.endIndex)
    let days = ["yyyy-MM-dd", dayFirst ? "d/M/yyyy" : "M/d/yyyy", "MMMM d, yyyy", "MMM d, yyyy", "d MMMM yyyy", "d MMM yyyy",
                "EEEE, MMMM d, yyyy"]
    let times = ["HH:mm", "HH:mm:ss", "h:mm a", "h a"]

    let formatter = DateFormatter()
    formatter.locale = locale
    formatter.isLenient = false
    func read(_ format: String) -> Date? {
        formatter.dateFormat = format
        return formatter.date(from: text)
    }
    let calendar = Calendar.current
    for day in days {
        if let date = read(day) { return calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date) }
        for time in times {
            for separator in [" ", ", ", " 'at' "] {
                if let date = read(day + separator + time) { return date }
            }
        }
    }
    for time in times {
        guard let date = read(time) else { continue }
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        return calendar.date(bySettingHour: parts.hour ?? 0, minute: parts.minute ?? 0, second: parts.second ?? 0, of: Date())
    }
    return nil
}

extension Date: _IntentValue {
    public static var defaultResolverSpecification: some ResolverSpecification {
        ResolverList<Date>([DateFromStringResolver()])
    }
}

struct DateFromStringResolver: Resolver {
    func resolve(from input: String, context: IntentParameterContext<Date>) async throws -> Date? {
        date(in: input)
    }
}

extension DateComponents: _IntentValue {
    public static var defaultResolverSpecification: some ResolverSpecification {
        ResolverList<DateComponents>([DateComponentsFromStringResolver()])
    }
}

struct DateComponentsFromStringResolver: Resolver {
    func resolve(from input: String, context: IntentParameterContext<DateComponents>) async throws -> DateComponents? {
        date(in: input).map { Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: $0) }
    }
}

extension Calendar.RecurrenceRule: _IntentValue {
    public static var defaultResolverSpecification: some ResolverSpecification {
        ResolverList<Calendar.RecurrenceRule>([])
    }
}

// MARK: - Measurements

extension Measurement: _IntentValue {
    public static var defaultResolverSpecification: some ResolverSpecification {
        ResolverList<Measurement<UnitType>>([MeasurementFromStringResolver<UnitType>()])
    }
}

/// Reads a number and one of its dimension's units, by symbol or by name.
struct MeasurementFromStringResolver<UnitType>: Resolver where UnitType: Unit {
    func resolve(from input: String, context: IntentParameterContext<Measurement<UnitType>>) async throws -> Measurement<UnitType>? {
        let scanner = Scanner(string: input)
        guard let number = scanner.scanDouble() else { return nil }
        let name = input[scanner.currentIndex...].trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        let formatter = MeasurementFormatter()
        formatter.unitOptions = .providedUnit
        for unit in parameterUnits(of: UnitType.self) {
            guard let known = unit as? UnitType else { continue }
            if unit.symbol == name { return Measurement(value: number, unit: known) }
            for style in [Formatter.UnitStyle.short, .medium, .long] {
                formatter.unitStyle = style
                let written = formatter.string(from: Measurement(value: number, unit: unit))
                if written.hasSuffix(name),
                   written.dropLast(name.count).allSatisfy({ $0.isNumber || $0.isWhitespace || $0.isPunctuation }) {
                    return Measurement(value: number, unit: known)
                }
            }
        }
        return nil
    }
}

// MARK: - Nothing

extension Never: _IntentValue {
    public static var defaultResolverSpecification: EmptyResolverSpecification<Never> { EmptyResolverSpecification() }
}

extension NSNull: _IntentValue {
    public struct NullResolver: Resolver {
        public func resolve(from input: NSNull, context: IntentParameterContext<NSNull>) async throws -> NSNull? { input }
    }

    public static var defaultResolverSpecification: some ResolverSpecification {
        ResolverList<NSNull>([NullResolver()])
    }
}

// MARK: - Money

public struct IntentCurrencyAmount: Equatable, Hashable, @unchecked Sendable {
    public let amount: Decimal
    public let currencyCode: String

    public init(amount: Decimal, currencyCode: String) {
        self.amount = amount
        self.currencyCode = currencyCode
    }
}

extension IntentCurrencyAmount: DisplayRepresentable {
    public static var typeDisplayRepresentation: TypeDisplayRepresentation { "Currency Amount" }

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(amount.formatted(.currency(code: currencyCode)))")
    }
}

extension IntentCurrencyAmount: _IntentValue {
    public static var defaultResolverSpecification: EmptyResolverSpecification<IntentCurrencyAmount> { EmptyResolverSpecification() }
}

public struct IntentPaymentMethod: Sendable {
    public enum PaymentType: Sendable, Hashable {
        case unknown
        case checking
        case savings
        case brokerage
        case debit
        case credit
        case prepaid
        case store
        case applePay
    }

    public let paymentType: PaymentType
    public let name: String?
    public let icon: DisplayRepresentation.Image?
    public let identificationHint: String?

    public init(type: PaymentType, name: LocalizedStringResource? = nil, identificationHint: String? = nil,
                icon: DisplayRepresentation.Image? = nil) {
        paymentType = type
        self.name = name.map { String(localized: $0) }
        self.identificationHint = identificationHint
        self.icon = icon
    }
}

extension IntentPaymentMethod: DisplayRepresentable {
    public static var typeDisplayRepresentation: TypeDisplayRepresentation { "Payment Method" }

    public var displayRepresentation: DisplayRepresentation {
        if let name { return DisplayRepresentation(title: "\(name)") }
        return switch paymentType {
        case .unknown: "Unnamed Payment Method"
        case .checking: "checking"
        case .savings: "savings"
        case .brokerage: "brokerage"
        case .debit: "debit"
        case .credit: "credit"
        case .prepaid: "prepaid"
        case .store: "store"
        case .applePay: "apple pay"
        }
    }
}

extension IntentPaymentMethod: _IntentValue {
    public static var defaultResolverSpecification: EmptyResolverSpecification<IntentPaymentMethod> { EmptyResolverSpecification() }
}

// MARK: - Places

extension CLPlacemark: DisplayRepresentable, @retroactive CustomLocalizedStringResourceConvertible {
    public static var typeDisplayRepresentation: TypeDisplayRepresentation { "Location" }
    public var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name ?? "")") }
}

extension CLPlacemark: _IntentValue {
    public static var defaultResolverSpecification: EmptyResolverSpecification<CLPlacemark> { EmptyResolverSpecification() }
}

// MARK: - Widgets

public enum IntentWidgetFamily: _IntentValue, Hashable {
    case systemSmall
    case systemMedium
    case systemLarge
    case systemExtraLarge
    case accessoryCorner
    case accessoryCircular
    case accessoryRectangular
    case accessoryInline

    public static var defaultResolverSpecification = EmptyResolverSpecification<IntentWidgetFamily>()
}
