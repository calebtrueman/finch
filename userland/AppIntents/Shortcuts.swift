// SPDX-License-Identifier: MIT OR Apache-2.0
//
// The shortcuts an app comes with: their phrases, how a parameter's choices are presented,
// and the phrases that shouldn't start one.

public import Foundation

public enum ShortcutTileColor: Hashable, Sendable {
    case red
    case orange
    case tangerine
    case yellow
    case lime
    case teal
    case lightBlue
    case blue
    case navy
    case grape
    case purple
    case pink
    case grayBlue
    case grayGreen
    case grayBrown
}

public struct AppShortcut {
    public let intent: any AppIntent
    public let phrases: [String]
    public let shortTitle: LocalizedStringResource?
    public let systemImageName: String?
    /// An AppShortcutParameterPresentation
    let parameterPresentation: Any?

    private init<Intent: AppIntent>(_ intent: Intent, _ phrases: [AppShortcutPhrase<Intent>], _ shortTitle: LocalizedStringResource?,
                                    _ systemImageName: String?, _ parameterPresentation: Any? = nil) {
        self.intent = intent
        self.phrases = phrases.map(\.value)
        self.shortTitle = shortTitle
        self.systemImageName = systemImageName
        self.parameterPresentation = parameterPresentation
    }

    public init<Intent>(intent: Intent, phrases: [AppShortcutPhrase<Intent>],
                        shortTitle: LocalizedStringResource? = nil, systemImageName: _const String? = nil)
    where Intent: AppIntent {
        self.init(intent, phrases, shortTitle, systemImageName)
    }

    public init<Intent>(intent: Intent, phrases: [AppShortcutPhrase<Intent>],
                        shortTitle: LocalizedStringResource, systemImageName: _const String)
    where Intent: AppIntent {
        self.init(intent, phrases, shortTitle, systemImageName)
    }

    public init<Intent, Value, Parameter, ParameterKeyPath>(
        intent: Intent, phrases: [AppShortcutPhrase<Intent>], shortTitle: LocalizedStringResource, systemImageName: _const String,
        parameterPresentation: AppShortcutParameterPresentation<Intent, Value, Parameter, ParameterKeyPath>
    ) where Intent: AppIntent, Value: _IntentValue, Value: Sendable, Parameter: IntentParameter<Value>, ParameterKeyPath: KeyPath<Intent, Parameter> {
        self.init(intent, phrases, shortTitle, systemImageName, parameterPresentation)
    }
}

// MARK: - Shortcuts that depend on the system's version

public protocol AppShortcutsContent {
    var appShortcuts: [AppShortcut] { get }
}

@_marker public protocol _AppShortcutsContentMarker {}
@_marker public protocol _AppShortcutsContentEmitterMarker {}
@_marker public protocol _LimitedAvailabilityAppShortcutsContentMarker {}

@usableFromInline
@frozen
struct LimitedAvailabilityAppShortcuts: AppShortcutsContent, _AppShortcutsContentMarker, _AppShortcutsContentEmitterMarker,
                                        _LimitedAvailabilityAppShortcutsContentMarker {
    @usableFromInline var appShortcuts: [AppShortcut]
    @usableFromInline init(_ appShortcuts: [AppShortcut]) { self.appShortcuts = appShortcuts }
}

extension AppShortcutsBuilder {
    @_alwaysEmitIntoClient
    public static func buildOptional(
        _ component: (any _AppShortcutsContentEmitterMarker & _AppShortcutsContentMarker & _LimitedAvailabilityAppShortcutsContentMarker)?
    ) -> [AppShortcut] {
        if let component { (component as! LimitedAvailabilityAppShortcuts).appShortcuts } else { [] }
    }

    public static func buildOptional<A>(_ appShortcuts: A?) -> [AppShortcut] where A: _AppShortcutsContentMarker {
        (appShortcuts as? any AppShortcutsContent)?.appShortcuts ?? []
    }

    public static func buildOptional(_ appShortcuts: [AppShortcut]?) -> [AppShortcut] { appShortcuts ?? [] }

    @_disfavoredOverload
    public static func buildOptional(
        _ component: (any _AppShortcutsContentMarker & _LimitedAvailabilityAppShortcutsContentMarker)?
    ) -> [AppShortcut] {
        (component as? LimitedAvailabilityAppShortcuts)?.appShortcuts ?? []
    }

    public static func buildLimitedAvailability(
        _ components: [AppShortcut]
    ) -> any _AppShortcutsContentMarker & _LimitedAvailabilityAppShortcutsContentMarker {
        LimitedAvailabilityAppShortcuts(components)
    }
}

// MARK: - A parameter's choices

public struct AppShortcutParameterPresentationSummaryString<Intent, Value, Parameter, ParameterKeyPath>: ExpressibleByStringInterpolation
where Intent: AppIntent, Value: _IntentValue, Value: Sendable, Parameter: IntentParameter<Value>, ParameterKeyPath: KeyPath<Intent, Parameter> {
    private let format: String
    private let keyPaths: [ParameterKeyPath]

    public init(_ value: String) {
        format = value
        keyPaths = []
    }

    public init(stringLiteral value: String) { self.init(value) }

    public init(stringInterpolation: StringInterpolation) {
        format = stringInterpolation.format
        keyPaths = stringInterpolation.keyPaths
    }

    public struct StringInterpolation: StringInterpolationProtocol {
        fileprivate var format = ""
        fileprivate var keyPaths: [ParameterKeyPath] = []

        public init(literalCapacity: Int, interpolationCount: Int) {}
        public mutating func appendLiteral(_ literal: String) { format += literal }
        public mutating func appendInterpolation(_ subject: ParameterKeyPath) {
            keyPaths.append(subject)
            format += "%@"
        }
    }
}

public struct AppShortcutParameterPresentationTitleString<Intent, Value, Parameter, ParameterKeyPath>: ExpressibleByStringInterpolation
where Intent: AppIntent, Value: _IntentValue, Value: Sendable, Parameter: IntentParameter<Value>, ParameterKeyPath: KeyPath<Intent, Parameter> {
    private let format: String
    private let keyPaths: [ParameterKeyPath]

    public init(_ value: String) {
        format = value
        keyPaths = []
    }

    public init(stringLiteral value: String) { self.init(value) }

    public init(stringInterpolation: StringInterpolation) {
        format = stringInterpolation.format
        keyPaths = stringInterpolation.keyPaths
    }

    public struct StringInterpolation: StringInterpolationProtocol {
        fileprivate var format = ""
        fileprivate var keyPaths: [ParameterKeyPath] = []

        public init(literalCapacity: Int, interpolationCount: Int) {}
        public mutating func appendLiteral(_ literal: String) { format += literal }
        public mutating func appendInterpolation(_ subject: ParameterKeyPath) {
            keyPaths.append(subject)
            format += "%@"
        }
    }
}

public struct AppShortcutParameterPresentationSummary<Intent, Value, Parameter, ParameterKeyPath>
where Intent: AppIntent, Value: _IntentValue, Value: Sendable, Parameter: IntentParameter<Value>, ParameterKeyPath: KeyPath<Intent, Parameter> {
    private let summary: AppShortcutParameterPresentationSummaryString<Intent, Value, Parameter, ParameterKeyPath>
    private let table: StaticString?

    public init(_ summaryString: AppShortcutParameterPresentationSummaryString<Intent, Value, Parameter, ParameterKeyPath>, table: StaticString? = nil) {
        summary = summaryString
        self.table = table
    }
}

public struct AppShortcutParameterPresentationTitle<Intent, Value, Parameter, ParameterKeyPath>
where Intent: AppIntent, Value: _IntentValue, Value: Sendable, Parameter: IntentParameter<Value>, ParameterKeyPath: KeyPath<Intent, Parameter> {
    private let specific: AppShortcutParameterPresentationTitleString<Intent, Value, Parameter, ParameterKeyPath>
    private let generic: StaticString
    private let table: StaticString?

    public init(specific: AppShortcutParameterPresentationTitleString<Intent, Value, Parameter, ParameterKeyPath>, generic: StaticString,
                table: StaticString? = nil) {
        self.specific = specific
        self.generic = generic
        self.table = table
    }
}

public struct AppShortcutParameterPresentation<Intent, Value, Parameter, ParameterKeyPath>
where Intent: AppIntent, Value: _IntentValue, Value: Sendable, Parameter: IntentParameter<Value>, ParameterKeyPath: KeyPath<Intent, Parameter> {
    private let keyPath: ParameterKeyPath
    private let summary: AppShortcutParameterPresentationSummary<Intent, Value, Parameter, ParameterKeyPath>
    private let optionsCollections: any AppShortcutOptionsCollectionSpecification

    public init(for keyPath: ParameterKeyPath, summary: AppShortcutParameterPresentationSummary<Intent, Value, Parameter, ParameterKeyPath>,
                @AppShortcutOptionsCollectionSpecificationBuilder<Value.UnwrappedType>
                optionsCollections: () -> some AppShortcutOptionsCollectionSpecification<Value.UnwrappedType>) {
        self.keyPath = keyPath
        self.summary = summary
        self.optionsCollections = optionsCollections()
    }
}

public protocol AppShortcutOptionsCollectionSpecification<Value>: Sendable, Sequence where Element == any AppShortcutOptionsCollectionProtocol {
    associatedtype Value: _IntentValue
}

struct AppShortcutOptionsCollectionList<Value>: AppShortcutOptionsCollectionSpecification, @unchecked Sendable where Value: _IntentValue {
    private let collections: [any AppShortcutOptionsCollectionProtocol]
    init(_ collections: [any AppShortcutOptionsCollectionProtocol]) { self.collections = collections }
    func makeIterator() -> IndexingIterator<[any AppShortcutOptionsCollectionProtocol]> { collections.makeIterator() }
}

@resultBuilder
public enum AppShortcutOptionsCollectionSpecificationBuilder<Value> where Value: _IntentValue {}

extension AppShortcutsProvider {
    public typealias ParameterPresentation = AppShortcutParameterPresentation
    public typealias Summary = AppShortcutParameterPresentationSummary
    public typealias Title = AppShortcutParameterPresentationTitle
}

// MARK: - Phrases that mean something else

public struct NegativeAppShortcutPhrase: ExpressibleByStringInterpolation {
    let phrase: String

    public init(_ phraseKey: String) { phrase = phraseKey }
    public init(stringLiteral value: StringLiteralType) { phrase = value }
    public init(stringInterpolation: StringInterpolation) { phrase = stringInterpolation.phrase }

    public struct StringInterpolation: StringInterpolationProtocol {
        fileprivate var phrase = ""

        public init(literalCapacity: Int, interpolationCount: Int) {}
        public mutating func appendLiteral(_ literal: String) { phrase += literal }
        public mutating func appendInterpolation(_ token: AppShortcutPhraseToken) {
            switch token {
            case .applicationName: phrase += "${applicationName}"
            }
        }
    }
}

public struct NegativeAppShortcutPhrases {
    let phrases: [NegativeAppShortcutPhrase]

    public init(phrases: [NegativeAppShortcutPhrase]) { self.phrases = phrases }
}

extension AppShortcutsProvider {
    public static var negativePhrases: NegativeAppShortcutPhrases { NegativeAppShortcutPhrases(phrases: []) }
}
