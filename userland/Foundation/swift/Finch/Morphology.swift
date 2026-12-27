// SPDX-License-Identifier: MIT OR Apache-2.0
// Morphology and InflectionRule (automatic grammar agreement), with the API
// of Apple's Foundation (the SDK's Foundation.swiftinterface). Apple keeps
// them beside swift-foundation in Foundation's private half; swift-foundation
// refers to them from its attribute scopes. Finch doesn't inflect text yet:
// the types carry their values and code, and canInflect answers false.

@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
public struct Morphology: Sendable {
    public init() {}

    public enum GrammaticalGender: Int, Hashable, Sendable {
        case feminine = 1, masculine, neuter
    }
    public var grammaticalGender: GrammaticalGender?

    public enum PartOfSpeech: Int, Hashable, Sendable {
        case determiner = 1, pronoun, letter, adverb, particle, adjective, adposition, verb, noun,
             conjunction, numeral, interjection, preposition, abbreviation
    }
    public var partOfSpeech: PartOfSpeech?

    public enum GrammaticalNumber: Int, Hashable, Sendable {
        case singular = 1, zero, plural, pluralTwo, pluralFew, pluralMany
    }
    public var number: GrammaticalNumber?

    fileprivate var customPronouns: [String: CustomPronoun] = [:]

    @available(macOS 14, iOS 17, tvOS 17, watchOS 10, *)
    public enum GrammaticalCase: Int, Hashable, Sendable {
        case nominative = 1, accusative, dative, genitive, prepositional, ablative, adessive, allative,
             elative, illative, essive, inessive, locative, translative
    }
    public var grammaticalCase: GrammaticalCase?

    @available(macOS 14, iOS 17, tvOS 17, watchOS 10, *)
    public enum GrammaticalPerson: Int, Hashable, Sendable {
        case first = 1, second, third
    }
    public var grammaticalPerson: GrammaticalPerson?

    @available(macOS 14, iOS 17, tvOS 17, watchOS 10, *)
    public enum PronounType: Int, Hashable, Sendable {
        case personal = 1, reflexive, possessive
    }
    public var pronounType: PronounType?

    @available(macOS 14, iOS 17, tvOS 17, watchOS 10, *)
    public enum Determination: Int, Hashable, Sendable {
        case independent = 1, dependent
    }
    public var determination: Determination?

    @available(macOS 14, iOS 17, tvOS 17, watchOS 10, *)
    public enum Definiteness: Int, Hashable, Sendable {
        case indefinite = 1, definite
    }
    public var definiteness: Definiteness?

}

@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
public enum InflectionRule: Sendable {
    case automatic
    case explicit(Morphology)
    public init(morphology: Morphology) { self = .explicit(morphology) }
}

@available(macOS 12, iOS 15, tvOS 15, watchOS 8, *)
extension Morphology: Hashable {}
@available(macOS 12, iOS 15, tvOS 15, watchOS 8, *)
extension InflectionRule: Hashable {}

/// The grammatical features are coded by name, in the order of their raw values (which
/// start at 1). For a number the names are ICU's plural categories.
private protocol _FinchNamedCase: RawRepresentable where RawValue == Int {
    static var names: [String] { get }
}
extension _FinchNamedCase {
    fileprivate static func named(_ decoder: any Decoder) throws -> Self {
        let name = try decoder.singleValueContainer().decode(String.self)
        guard let index = names.firstIndex(of: name), let value = Self(rawValue: index + 1) else {
            throw CocoaError(.coderInvalidValue)
        }
        return value
    }
    fileprivate func encodeName(_ encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(Self.names[rawValue - 1])
    }
}

@available(macOS 12, iOS 15, tvOS 15, watchOS 8, *)
extension Morphology: Codable {
    private enum CodingKeys: String, CodingKey {
        case grammaticalGender, partOfSpeech, number, grammaticalCase, grammaticalPerson,
             pronounType, determination, definiteness, customPronouns
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        grammaticalGender = try c.decodeIfPresent(GrammaticalGender.self, forKey: .grammaticalGender)
        partOfSpeech = try c.decodeIfPresent(PartOfSpeech.self, forKey: .partOfSpeech)
        number = try c.decodeIfPresent(GrammaticalNumber.self, forKey: .number)
        grammaticalCase = try c.decodeIfPresent(GrammaticalCase.self, forKey: .grammaticalCase)
        grammaticalPerson = try c.decodeIfPresent(GrammaticalPerson.self, forKey: .grammaticalPerson)
        pronounType = try c.decodeIfPresent(PronounType.self, forKey: .pronounType)
        determination = try c.decodeIfPresent(Determination.self, forKey: .determination)
        definiteness = try c.decodeIfPresent(Definiteness.self, forKey: .definiteness)
        customPronouns = try c.decodeIfPresent([String: CustomPronoun].self, forKey: .customPronouns) ?? [:]
    }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(grammaticalGender, forKey: .grammaticalGender)
        try c.encodeIfPresent(partOfSpeech, forKey: .partOfSpeech)
        try c.encodeIfPresent(number, forKey: .number)
        try c.encodeIfPresent(grammaticalCase, forKey: .grammaticalCase)
        try c.encodeIfPresent(grammaticalPerson, forKey: .grammaticalPerson)
        try c.encodeIfPresent(pronounType, forKey: .pronounType)
        try c.encodeIfPresent(determination, forKey: .determination)
        try c.encodeIfPresent(definiteness, forKey: .definiteness)
        if !customPronouns.isEmpty { try c.encode(customPronouns, forKey: .customPronouns) }
    }
}
@available(macOS 12, iOS 15, tvOS 15, watchOS 8, *)
extension Morphology.GrammaticalGender: Codable, _FinchNamedCase {
    static var names: [String] { ["feminine", "masculine", "neuter"] }
    public init(from decoder: any Decoder) throws { self = try Self.named(decoder) }
    public func encode(to encoder: any Encoder) throws { try encodeName(encoder) }
}
@available(macOS 12, iOS 15, tvOS 15, watchOS 8, *)
extension Morphology.GrammaticalNumber: Codable, _FinchNamedCase {
    static var names: [String] { ["one", "zero", "other", "two", "few", "many"] }
    public init(from decoder: any Decoder) throws { self = try Self.named(decoder) }
    public func encode(to encoder: any Encoder) throws { try encodeName(encoder) }
}
@available(macOS 12, iOS 15, tvOS 15, watchOS 8, *)
extension Morphology.PartOfSpeech: Codable, _FinchNamedCase {
    static var names: [String] { ["determiner", "pronoun", "letter", "adverb", "particle", "adjective", "adposition",
                                "verb", "noun", "conjunction", "numeral", "interjection", "preposition", "abbreviation"] }
    public init(from decoder: any Decoder) throws { self = try Self.named(decoder) }
    public func encode(to encoder: any Encoder) throws { try encodeName(encoder) }
}
@available(macOS 14, iOS 17, tvOS 17, watchOS 10, *)
extension Morphology.GrammaticalCase: Codable, _FinchNamedCase {
    static var names: [String] { ["nominative", "accusative", "dative", "genitive", "prepositional", "ablative", "adessive",
                                "allative", "elative", "illative", "essive", "inessive", "locative", "translative"] }
    public init(from decoder: any Decoder) throws { self = try Self.named(decoder) }
    public func encode(to encoder: any Encoder) throws { try encodeName(encoder) }
}
@available(macOS 14, iOS 17, tvOS 17, watchOS 10, *)
extension Morphology.Determination: Codable, _FinchNamedCase {
    static var names: [String] { ["independent", "dependent"] }
    public init(from decoder: any Decoder) throws { self = try Self.named(decoder) }
    public func encode(to encoder: any Encoder) throws { try encodeName(encoder) }
}
@available(macOS 14, iOS 17, tvOS 17, watchOS 10, *)
extension Morphology.Definiteness: Codable, _FinchNamedCase {
    static var names: [String] { ["indefinite", "definite"] }
    public init(from decoder: any Decoder) throws { self = try Self.named(decoder) }
    public func encode(to encoder: any Encoder) throws { try encodeName(encoder) }
}
@available(macOS 14, iOS 17, tvOS 17, watchOS 10, *)
extension Morphology.GrammaticalPerson: Codable, _FinchNamedCase {
    static var names: [String] { ["first", "second", "third"] }
    public init(from decoder: any Decoder) throws { self = try Self.named(decoder) }
    public func encode(to encoder: any Encoder) throws { try encodeName(encoder) }
}
@available(macOS 14, iOS 17, tvOS 17, watchOS 10, *)
extension Morphology.PronounType: Codable, _FinchNamedCase {
    static var names: [String] { ["personal", "reflexive", "possessive"] }
    public init(from decoder: any Decoder) throws { self = try Self.named(decoder) }
    public func encode(to encoder: any Encoder) throws { try encodeName(encoder) }
}

@available(macOS 12, iOS 15, tvOS 15, watchOS 8, *)
extension InflectionRule: Codable {
    /// true for the automatic rule, otherwise the morphology itself.
    public init(from decoder: any Decoder) throws {
        if (try? decoder.singleValueContainer().decode(Bool.self)) == true {
            self = .automatic
        } else {
            self = .explicit(try Morphology(from: decoder))
        }
    }
    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .automatic:
            var c = encoder.singleValueContainer()
            try c.encode(true)
        case .explicit(let m): try m.encode(to: encoder)
        }
    }
}

@available(macOS 12, iOS 15, tvOS 15, watchOS 8, *)
extension InflectionRule {
    public static func canInflect(language: String) -> Bool { false }
    public static var canInflectPreferredLocalization: Bool { false }
}

@available(macOS, introduced: 12.0, deprecated: 14.0, message: "Use TermOfAddress instead")
@available(iOS, introduced: 15.0, deprecated: 17.0, message: "Use TermOfAddress instead")
@available(tvOS, introduced: 15.0, deprecated: 17.0, message: "Use TermOfAddress instead")
@available(watchOS, introduced: 8.0, deprecated: 10.0, message: "Use TermOfAddress instead")
extension Morphology {
    public func customPronoun(forLanguage language: String) -> CustomPronoun? {
        customPronouns[language]
    }
    public mutating func setCustomPronoun(_ pronoun: CustomPronoun?, forLanguage language: String) throws {
        customPronouns[language] = pronoun
    }

    public struct CustomPronoun: Sendable, Codable, Hashable, Equatable {
        public init() {}
        public static func isSupported(forLanguage language: String) -> Bool { language.hasPrefix("en") }
        public static func requiredKeys(forLanguage language: String) -> [PartialKeyPath<CustomPronoun>] {
            isSupported(forLanguage: language)
                ? [\.subjectForm, \.objectForm, \.possessiveForm, \.possessiveAdjectiveForm, \.reflexiveForm] : []
        }
        public var subjectForm: String? {
            get { _subjectForm } set { _subjectForm = newValue }
        }
        public var objectForm: String? {
            get { _objectForm } set { _objectForm = newValue }
        }
        public var possessiveForm: String? {
            get { _possessiveForm } set { _possessiveForm = newValue }
        }
        public var possessiveAdjectiveForm: String? {
            get { _possessiveAdjectiveForm } set { _possessiveAdjectiveForm = newValue }
        }
        public var reflexiveForm: String? {
            get { _reflexiveForm } set { _reflexiveForm = newValue }
        }
        private var _subjectForm: String?
        private var _objectForm: String?
        private var _possessiveForm: String?
        private var _possessiveAdjectiveForm: String?
        private var _reflexiveForm: String?
    }
}

@available(macOS 14, iOS 17, tvOS 17, watchOS 10, *)
extension Morphology {
    public struct Pronoun: Sendable, Equatable, Hashable, Codable {
        public var pronoun: String
        public var morphology: Morphology
        public var dependentMorphology: Morphology?
        public init(pronoun: String, morphology: Morphology, dependentMorphology: Morphology? = nil) {
            self.pronoun = pronoun
            self.morphology = morphology
            self.dependentMorphology = dependentMorphology
        }
    }
}

@available(macOS 12, iOS 15, tvOS 15, watchOS 8, *)
extension Morphology {
    public var isUnspecified: Bool { self == Morphology() }
    public static let user = Morphology()
}

// MARK: - As the Objective-C classes

@available(macOS 12, iOS 15, tvOS 15, watchOS 8, *)
extension Morphology: _ObjectiveCBridgeable {
    public func _bridgeToObjectiveC() -> __NSMorphology {
        let m = __NSMorphology()
        if let v = grammaticalGender { m.grammaticalGender = .init(rawValue: v.rawValue)! }
        if let v = partOfSpeech { m.partOfSpeech = .init(rawValue: v.rawValue)! }
        if let v = number { m.number = .init(rawValue: v.rawValue)! }
        if let v = grammaticalCase { m.grammaticalCase = .init(rawValue: v.rawValue)! }
        if let v = grammaticalPerson { m.grammaticalPerson = .init(rawValue: v.rawValue)! }
        if let v = pronounType { m.pronounType = .init(rawValue: v.rawValue)! }
        if let v = determination { m.determination = .init(rawValue: v.rawValue)! }
        if let v = definiteness { m.definiteness = .init(rawValue: v.rawValue)! }
        for (language, pronoun) in customPronouns {
            try? m.setCustomPronoun(pronoun._bridgeToObjectiveC(), forLanguage: language)
        }
        return m
    }
    public static func _forceBridgeFromObjectiveC(_ source: __NSMorphology, result: inout Morphology?) {
        var m = Morphology()
        m.grammaticalGender = .init(rawValue: source.grammaticalGender.rawValue)
        m.partOfSpeech = .init(rawValue: source.partOfSpeech.rawValue)
        m.number = .init(rawValue: source.number.rawValue)
        m.grammaticalCase = .init(rawValue: source.grammaticalCase.rawValue)
        m.grammaticalPerson = .init(rawValue: source.grammaticalPerson.rawValue)
        m.pronounType = .init(rawValue: source.pronounType.rawValue)
        m.determination = .init(rawValue: source.determination.rawValue)
        m.definiteness = .init(rawValue: source.definiteness.rawValue)
        if let pronoun = source.customPronoun(forLanguage: "en") {
            m.customPronouns["en"] = CustomPronoun._unconditionallyBridgeFromObjectiveC(pronoun)
        }
        result = m
    }
    public static func _conditionallyBridgeFromObjectiveC(_ source: __NSMorphology, result: inout Morphology?) -> Bool {
        _forceBridgeFromObjectiveC(source, result: &result)
        return result != nil
    }
    public static func _unconditionallyBridgeFromObjectiveC(_ source: __NSMorphology?) -> Morphology {
        var result: Morphology?
        _forceBridgeFromObjectiveC(source!, result: &result)
        return result!
    }
}

@available(macOS, introduced: 12.0, deprecated: 14.0, message: "Use TermOfAddress instead")
@available(iOS, introduced: 15.0, deprecated: 17.0, message: "Use TermOfAddress instead")
@available(tvOS, introduced: 15.0, deprecated: 17.0, message: "Use TermOfAddress instead")
@available(watchOS, introduced: 8.0, deprecated: 10.0, message: "Use TermOfAddress instead")
extension Morphology.CustomPronoun: _ObjectiveCBridgeable {
    public func _bridgeToObjectiveC() -> __NSMorphologyCustomPronoun {
        let p = __NSMorphologyCustomPronoun()
        p.subjectForm = subjectForm
        p.objectForm = objectForm
        p.possessiveForm = possessiveForm
        p.possessiveAdjectiveForm = possessiveAdjectiveForm
        p.reflexiveForm = reflexiveForm
        return p
    }
    public static func _forceBridgeFromObjectiveC(_ source: __NSMorphologyCustomPronoun, result: inout Morphology.CustomPronoun?) {
        var p = Morphology.CustomPronoun()
        p.subjectForm = source.subjectForm
        p.objectForm = source.objectForm
        p.possessiveForm = source.possessiveForm
        p.possessiveAdjectiveForm = source.possessiveAdjectiveForm
        p.reflexiveForm = source.reflexiveForm
        result = p
    }
    public static func _conditionallyBridgeFromObjectiveC(_ source: __NSMorphologyCustomPronoun, result: inout Morphology.CustomPronoun?) -> Bool {
        _forceBridgeFromObjectiveC(source, result: &result)
        return result != nil
    }
    public static func _unconditionallyBridgeFromObjectiveC(_ source: __NSMorphologyCustomPronoun?) -> Morphology.CustomPronoun {
        var result: Morphology.CustomPronoun?
        _forceBridgeFromObjectiveC(source!, result: &result)
        return result!
    }
}

@available(macOS 14, iOS 17, tvOS 17, watchOS 10, *)
extension Morphology.Pronoun: _ObjectiveCBridgeable {
    public func _bridgeToObjectiveC() -> __NSMorphologyPronoun {
        __NSMorphologyPronoun(pronoun: pronoun, morphology: morphology._bridgeToObjectiveC(),
                              dependentMorphology: dependentMorphology?._bridgeToObjectiveC())
    }
    public static func _forceBridgeFromObjectiveC(_ source: __NSMorphologyPronoun, result: inout Morphology.Pronoun?) {
        result = .init(pronoun: source.pronoun, morphology: ._unconditionallyBridgeFromObjectiveC(source.morphology),
                       dependentMorphology: source.dependentMorphology.map { ._unconditionallyBridgeFromObjectiveC($0) })
    }
    public static func _conditionallyBridgeFromObjectiveC(_ source: __NSMorphologyPronoun, result: inout Morphology.Pronoun?) -> Bool {
        _forceBridgeFromObjectiveC(source, result: &result)
        return result != nil
    }
    public static func _unconditionallyBridgeFromObjectiveC(_ source: __NSMorphologyPronoun?) -> Morphology.Pronoun {
        var result: Morphology.Pronoun?
        _forceBridgeFromObjectiveC(source!, result: &result)
        return result!
    }
}

@available(macOS 12, iOS 15, tvOS 15, watchOS 8, *)
extension InflectionRule: _ObjectiveCBridgeable {
    public func _bridgeToObjectiveC() -> __NSInflectionRule {
        switch self {
        case .automatic: return .automatic
        case .explicit(let m): return __NSInflectionRuleExplicit(morphology: m._bridgeToObjectiveC())
        }
    }
    public static func _forceBridgeFromObjectiveC(_ source: __NSInflectionRule, result: inout InflectionRule?) {
        if let rule = source as? __NSInflectionRuleExplicit {
            result = .explicit(._unconditionallyBridgeFromObjectiveC(rule.morphology))
        } else {
            result = .automatic
        }
    }
    public static func _conditionallyBridgeFromObjectiveC(_ source: __NSInflectionRule, result: inout InflectionRule?) -> Bool {
        _forceBridgeFromObjectiveC(source, result: &result)
        return result != nil
    }
    public static func _unconditionallyBridgeFromObjectiveC(_ source: __NSInflectionRule?) -> InflectionRule {
        var result: InflectionRule?
        _forceBridgeFromObjectiveC(source!, result: &result)
        return result!
    }
}

extension NSAttributedString.Key {
    /// The attribute name of AssumedFallbackInflectionAttribute (Apple's
    /// private NSAssumedFallbackInflection key).
    internal static let _assumedFallbackInflection = NSAttributedString.Key("NSAssumedFallbackInflection")
}
