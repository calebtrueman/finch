// SPDX-License-Identifier: MIT OR Apache-2.0
//
// An intent's parameters and an entity's properties. Their initializers, one set for each type
// a value can have, are written at build time (gen-declarations.py); all of them end in the
// one stored form here.

public import CoreSpotlight
public import Foundation
public import UniformTypeIdentifiers

/// What a parameter was declared with besides its title and default.
struct ParameterDetails {
    var description: LocalizedStringResource?
    var requestValueDialog: IntentDialog?
    var requestDisambiguationDialog: IntentDialog?
    var inputConnectionBehavior: InputConnectionBehavior = .default
    var resolvers: (() -> any ResolverSpecification)?
    var optionsProvider: (any DynamicOptionsProvider)?
    var query: (any DynamicOptionsProvider)?
    var supportedValues: [Any]?
    var inputOptions: String.IntentInputOptions?
    var displayName: Bool.IntentDisplayName?
    // these are of types nested in IntentParameter<Value>
    var kind: Any?
    var controlStyle: Any?
    var inclusiveRange: Any?
    var size: Any?
    var mode: IntentPerson.ParameterMode?
    var currencyCodes: [String]?
    var supportedContentTypes: [UTType]?
    var supportedTypeIdentifiers: [String]?
    var displayStyle: Any?
    var unit: Any?
    var defaultUnit: Any?
    var unitAdjustForLocale: Bool?
    var supportsNegativeNumbers: Bool?
}

public protocol AnyIntentValue: Sendable {
    associatedtype Value: _IntentValue, Sendable
    var isOptional: Bool { get }
    var title: LocalizedStringResource { get }
}

/// A parameter whose value type isn't known, as an intent's are when it is called.
protocol _AnyParameter {
    var hasValue: Bool { get }
}

/// The value of an optional type that stands for none; nil for a type that has none.
private func none<Value: _IntentValue>(_: Value.Type) -> Value? {
    Optional<Value.UnwrappedType>.none as? Value
}

@propertyWrapper
public final class IntentParameter<Value>: @unchecked Sendable where Value: _IntentValue, Value: Sendable {
    public enum DateKind: Hashable {
        case date
        case time
        case dateTime
    }

    public enum ValueState {
        case unset
        case set(Value)
    }

    public final let defaultValue: Value.UnwrappedType?
    public final let title: LocalizedStringResource
    let details: ParameterDetails
    private let lock = NSLock()
    private var value: Value?

    @available(*, unavailable)
    public init() {
        fatalError("Use an intent parameter initializer")
    }

    init(title: LocalizedStringResource, defaultValue: Value.UnwrappedType?, details: ParameterDetails) {
        self.title = title
        self.defaultValue = defaultValue
        self.details = details
    }

    public final var isOptional: Bool { Value.self != Value.UnwrappedType.self }
    public final var projectedValue: IntentParameter<Value> { self }

    public final var valueState: ValueState {
        lock.withLock { value.map { .set($0) } ?? .unset }
    }

    /// What reading the parameter gives: what was set, the default, or an optional's nil.
    var currentValue: Value? {
        if let value = lock.withLock({ value }) { return value }
        if let defaultValue {
            return defaultValue as? Value ?? Optional<Value.UnwrappedType>.some(defaultValue) as? Value
        }
        return none(Value.self)
    }

    public final var wrappedValue: Value {
        get {
            guard let currentValue else { fatalError("AppIntents: \(title.key) has no value") }
            return currentValue
        }
        set { lock.withLock { value = newValue } }
    }

    /// The resolvers its declaration named, or its type's own.
    var resolverSpecification: any ResolverSpecification {
        details.resolvers?() ?? Value.UnwrappedType.defaultResolverSpecification
    }

    /// A measurement's default is declared as a number, in the default unit or else the base one.
    static func measured<Quantity: Dimension>(_ number: Double?, _ unit: Quantity?) -> Value.UnwrappedType? {
        number.flatMap { Measurement(value: $0, unit: unit ?? Quantity.baseUnit()) as? Value.UnwrappedType }
    }

    /// A collection's default is declared with elements that may be nil, which are left out.
    static func collected<Element>(_ elements: [Element?]) -> Value.UnwrappedType? {
        elements.compactMap { $0 } as? Value.UnwrappedType
    }
}

extension IntentParameter: AnyIntentValue {}

extension IntentParameter: _AnyParameter {
    var hasValue: Bool { currentValue != nil }
}

extension IntentParameter.ValueState: Equatable where Value: Equatable {
    public static func == (lhs: IntentParameter<Value>.ValueState, rhs: IntentParameter<Value>.ValueState) -> Bool {
        switch (lhs, rhs) {
        case (.unset, .unset): true
        case let (.set(a), .set(b)): a == b
        default: false
        }
    }
}

@available(macOS 13.0, iOS 16.0, watchOS 9.0, tvOS 16.0, *)
extension IntentParameter {
    public enum IntControlStyle: Hashable {
        case stepper
        case field
    }

    public enum DoubleControlStyle: Hashable {
        case stepper
        case field
        case slider
    }

    public enum PlacemarkDisplayStyle: Hashable {
        case name
        case address
        case city
    }

    public typealias InclusiveRange<Bound> = (lowerBound: Bound, upperBound: Bound) where Bound: Comparable
}

// MARK: - Asking for a value

/// Asking the person who runs an intent needs the system that runs it. An intent an app
/// performs itself has none, on macOS as here.
enum PerformIntentError: Error {
    case noContext
}

extension AppIntentError {
    static func missingValue(of parameter: String? = nil) -> AppIntentError {
        AppIntentError(customDescription: "AppIntent has missing parameter value\(parameter.map { " for '\($0)'" } ?? ""). You may need to set a default value in the initializer of your @Parameter, or using the default method on your Query.")
    }

    static var ambiguousValue: AppIntentError {
        AppIntentError(customDescription: "AppIntent needs to disambiguate a parameter value.")
    }
}

extension IntentParameter {
    public final func requestValue(_ dialog: IntentDialog? = nil) async throws -> Value.ValueType {
        throw PerformIntentError.noContext
    }

    public final func requestDisambiguation(among itemsToDisambiguate: [Value.ValueType],
                                            dialog: IntentDialog? = nil) async throws -> Value.ValueType {
        throw PerformIntentError.noContext
    }

    public final func requestConfirmation(for itemToConfirm: Value.ValueType,
                                          dialog: IntentDialog? = nil) async throws -> Bool {
        throw PerformIntentError.noContext
    }

    public final func needsValueError(_ dialog: IntentDialog? = nil) -> AppIntentError { .missingValue() }

    public final func needsDisambiguationError(among itemsToDisambiguate: [Value.ValueType],
                                               dialog: IntentDialog? = nil) -> AppIntentError { .ambiguousValue }

    @available(*, deprecated, renamed: "needsValueError")
    public final func requestValue(_ dialog: IntentDialog? = nil) -> any Error { needsValueError(dialog) }
}

/// What a resolver is told about the parameter it resolves a value for.
@available(macOS 13.0, iOS 16.0, watchOS 9.0, tvOS 16.0, *)
public struct IntentParameterContext<Value>: AnyIntentValue, @unchecked Sendable where Value: _IntentValue, Value: Sendable {
    /// What wants the value: the intent's parameter, or a query comparing with it.
    enum Source: UInt8 {
        case parameter
        case comparator
    }

    private let declared: [String: Any]
    private let parameter: any AnyIntentValue
    private let source: Source
    let defaultRequestValueDialog: IntentDialog?
    let defaultRequestDisambiguationDialog: IntentDialog?

    init(_ parameter: IntentParameter<Value>) {
        declared = ["details": parameter.details]
        self.parameter = parameter
        source = .parameter
        defaultRequestValueDialog = parameter.details.requestValueDialog
        defaultRequestDisambiguationDialog = parameter.details.requestDisambiguationDialog
    }

    var details: ParameterDetails { declared["details"] as? ParameterDetails ?? ParameterDetails() }

    public var isOptional: Bool { parameter.isOptional }
    public var title: LocalizedStringResource { parameter.title }

    public func requestValue(_ dialog: IntentDialog? = nil) async throws -> Value.ValueType {
        throw PerformIntentError.noContext
    }

    public func requestDisambiguation(among itemsToDisambiguate: [Value.ValueType],
                                      dialog: IntentDialog? = nil) async throws -> Value.ValueType {
        throw PerformIntentError.noContext
    }

    public func requestConfirmation(for itemToConfirm: Value.ValueType, dialog: IntentDialog? = nil) async throws -> Bool {
        throw PerformIntentError.noContext
    }

    public func needsValueError(_ dialog: IntentDialog? = nil) -> AppIntentError { .missingValue() }

    public func needsDisambiguationError(among itemsToDisambiguate: [Value.ValueType],
                                         dialog: IntentDialog? = nil) -> AppIntentError { .ambiguousValue }
}

// MARK: - An entity's properties

/// Where an entity's property gets its value.
enum PropertySource {
    case value
    case getter(AnyKeyPath)
    case getSetter(AnyKeyPath)
    /// a closure from the entity, that may take its time
    case deferred(Any)
}

struct PropertyDetails {
    var identifier: String?
    var title: LocalizedStringResource = ""
    var indexingKey: PartialKeyPath<CSSearchableItemAttributeSet>?
    var customIndexingKey: CSCustomAttributeKey?
    var source = PropertySource.value
}

@propertyWrapper
public final class EntityProperty<Value>: AnyIntentValue, @unchecked Sendable where Value: _IntentValue, Value: Sendable {
    private let lock = NSLock()
    private var value: Value?
    private var storedTitle: LocalizedStringResource
    let details: PropertyDetails

    @available(*, unavailable)
    public init() {
        fatalError("Use an entity property initializer")
    }

    init(stored details: PropertyDetails) {
        self.details = details
        storedTitle = details.title
    }

    public final var title: LocalizedStringResource {
        get { lock.withLock { storedTitle } }
        set { lock.withLock { storedTitle = newValue } }
    }

    public final var isOptional: Bool { Value.self != Value.UnwrappedType.self }
    public final var projectedValue: EntityProperty<Value> { self }

    var currentValue: Value? {
        lock.withLock { value } ?? none(Value.self)
    }

    public final var wrappedValue: Value {
        get {
            guard case .value = details.source else {
                fatalError("Cannot read wrapped value for non-property wrapper based EntityProperty")
            }
            guard let currentValue else { fatalError("AppIntents: \(title.key) has no value") }
            return currentValue
        }
        set { lock.withLock { value = newValue } }
    }
}

extension EntityProperty: CustomStringConvertible {
    public final var description: String {
        let written = lock.withLock { value }.map { "\($0)" } ?? "<unresolved>(nil)"
        return "\(details.identifier ?? "<no identifier>"): <\(Value.self)>(\(written))"
    }
}

extension EntityProperty: Codable where Value: Decodable, Value: Encodable {
    private enum CodingKeys: String, CodingKey {
        case title, identifier, value
    }

    public convenience init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(stored: PropertyDetails(identifier: try container.decodeIfPresent(String.self, forKey: .identifier),
                                          title: try container.decode(LocalizedStringResource.self, forKey: .title)))
        value = try container.decodeIfPresent(Value.self, forKey: .value)
    }

    public final func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(title, forKey: .title)
        try container.encodeIfPresent(details.identifier, forKey: .identifier)
        try container.encodeIfPresent(lock.withLock { value }, forKey: .value)
    }
}

@available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
public struct EntityPropertyModifiers: OptionSet {
    public var rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let readOnly = EntityPropertyModifiers(rawValue: 1 << 0)
    /// Read-only too: a value that has to be waited for can't be set.
    public static let async = EntityPropertyModifiers(rawValue: 1 << 0 | 1 << 1)
}

// MARK: - Another intent's parameters

/// The intent an options provider is asked for, with the parameters it depends on. The system
/// provides it while it configures a widget or a shortcut; there is none otherwise.
@propertyWrapper
public final class IntentParameterDependency<Intent>: @unchecked Sendable where Intent: AppIntent {
    struct Parameter {
        let keyPath: PartialKeyPath<Intent>
        init<Value: AnyIntentValue>(_ keyPath: KeyPath<Intent, Value>) { self.keyPath = keyPath }
    }

    private let parameters: [Parameter]

    init(parameters: [Parameter]) { self.parameters = parameters }

    /// nil unless a widget's or a shortcut's configuration is being edited, which Finch has
    /// no host for yet.
    public final var wrappedValue: IntentProjection<Intent>? { nil }
}

extension IntentParameterDependency: Hashable {
    public static func == (lhs: IntentParameterDependency<Intent>, rhs: IntentParameterDependency<Intent>) -> Bool {
        lhs.parameters.map(\.keyPath) == rhs.parameters.map(\.keyPath)
    }

    public final func hash(into hasher: inout Hasher) {
        hasher.combine(parameters.map(\.keyPath))
    }
}

extension IntentParameterDependency: CustomDebugStringConvertible {
    public final var debugDescription: String {
        parameters.map { "\($0.keyPath)" }.joined(separator: ", ")
    }
}

/// An intent whose parameters read as set: what depends on them runs only when they are.
@dynamicMemberLookup
public final class IntentProjection<Intent> where Intent: AppIntent {
    private let intent: Intent

    init(_ intent: Intent) { self.intent = intent }

    public final subscript<Value>(dynamicMember keyPath: KeyPath<Intent, Value>) -> Value.UnwrappedType where Value: _IntentValue {
        let value = intent[keyPath: keyPath]
        guard let unwrapped = value as? Value.UnwrappedType else {
            fatalError("AppIntents: \(keyPath) of \(Intent.self) has no value")
        }
        return unwrapped
    }
}

extension DynamicOptionsProvider {
    public typealias ParameterDependency = IntentParameterDependency
}
