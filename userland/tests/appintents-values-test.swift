// SPDX-License-Identifier: MIT OR Apache-2.0
// AppIntents' parameters and properties of every type a value can have, the resolvers that turn
// one value into another, item collections, enum URLs, intents called as functions and entities
// attached to user activities and searchable items. Nothing here donates or registers anything.

import AppIntents
import CoreLocation
import CoreSpotlight
import Darwin
import ExtensionFoundation
import Foundation
import RelevanceKit
import UniformTypeIdentifiers

func show(_ name: String, _ value: Any?) {
    print("\(name): \(value.map { String(describing: $0) } ?? "nil")")
}

func text(_ resource: LocalizedStringResource?) -> String { resource.map { String(localized: $0) } ?? "nil" }

func parameter<V>(_ name: String, _ p: IntentParameter<V>) {
    var state = "unset"
    if case .set(let v) = p.valueState { state = "set \(v)" }
    show(name, "title=\(p.title.key) optional=\(p.isOptional) default=\(p.defaultValue.map { "\($0)" } ?? "nil") \(state)")
}

enum Flavor: String, AppEnum {
    case sweet, sour
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Flavor" }
    static var caseDisplayRepresentations: [Flavor: DisplayRepresentation] { [.sweet: "Sweet", .sour: "Sour"] }
}

extension Flavor: URLRepresentableEnum {
    static var urlRepresentation: URLRepresentation {
        .init([.sweet: "https://example.com/sugar", .sour: "https://example.com/acid?case=\(.rawValue)"])
    }
}

enum Plain: String, AppEnum, URLRepresentableEnum {
    case one, two
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Plain" }
    static var caseDisplayRepresentations: [Plain: DisplayRepresentation] { [.one: "One", .two: "Two"] }
    static var urlRepresentation: URLRepresentation { "https://example.com/plain/\(.rawValue)" }
}

struct Jar: AppEntity, IndexedEntity {
    var id: String
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Jar" }
    static var defaultQuery = JarQuery()
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "Jar \(id)") }

    @Property(title: "Label") var label: String
    @Property(title: "Weight", indexingKey: \.fileSize) var weight: Int?
    @Property(title: "Kinds") var kinds: [Flavor]
    @Property var filled: Date?
    @Property(title: "Size") var size: Measurement<UnitVolume>?
    @Property(title: "Price") var price: IntentCurrencyAmount?
    @Property(title: "Repeats") var rule: Calendar.RecurrenceRule?
    @Property(title: "Names", customIndexingKey: CSCustomAttributeKey(keyName: "names")!) var names: Set<String>
    @ComputedProperty(title: "Upper") var upper: String { id.uppercased() }
    @DeferredProperty(title: "Later") var later: Int { get async throws { 7 } }

    init(id: String) { self.id = id }
}

struct JarQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [Jar] { identifiers.map(Jar.init(id:)) }
}

struct JarOptions: DynamicOptionsProvider {
    func results() async throws -> ItemCollection<String> {
        ItemCollection(promptLabel: "Pick", usesIndexedCollation: true) {
            ItemSection("First") {
                IntentItem("a", title: "A", subtitle: "sub")
                IntentItem("b")
            }
            ItemSection("Second", items: ["c", "d"])
        }
    }
}

struct Unique: UniqueAppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Only" }
    static var defaultQuery = UniqueAppEntityProvider { Unique(n: 5) }
    var n: Int
    var id: String { "x" }
}

struct Defaulted: UniqueAppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Settings" }
    static var defaultQuery = UniqueAppEntityProvider { Defaulted() }
}

struct Passing: TransientAppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Passing" }
    var displayRepresentation: DisplayRepresentation { "p" }
    init() {}
}

struct Everything: AppIntent {
    static let title: LocalizedStringResource = "Everything"

    @Parameter(title: "S", description: "d", default: "x", inputOptions: .init(keyboardType: .URL)) var string: String
    @Parameter(title: "O") var optional: String?
    @Parameter(title: "I", default: 4, controlStyle: .field, inclusiveRange: (1, 9)) var int: Int
    @Parameter(description: "no title", controlStyle: .stepper) var untitled: Int?
    @Parameter(title: "D", default: 1.5, controlStyle: .slider, inclusiveRange: (0, 2)) var double: Double
    @Parameter(title: "B", default: true, displayName: .init(true: "Yes", false: "No")) var bool: Bool
    @Parameter(title: "When", kind: .time) var date: Date
    @Parameter(title: "Parts", kind: .date) var parts: DateComponents?
    @Parameter(title: "L", defaultValue: 3, defaultUnit: .feet, supportsNegativeNumbers: false) var length: Measurement<UnitLength>
    @Parameter(title: "F", defaultValue: 2, unit: .hours) var hours: Measurement<UnitDuration>
    @Parameter(title: "T", defaultUnit: .celsius, defaultUnitAdjustForLocale: true) var warm: Measurement<UnitTemperature>?
    @Parameter(title: "Cash", currencyCodes: ["USD", "EUR"], inclusiveRange: (1, 100)) var cash: IntentCurrencyAmount
    @Parameter(title: "Pay") var pay: IntentPaymentMethod?
    @Parameter(title: "Who", mode: .email) var who: IntentPerson
    @Parameter(title: "Where", displayStyle: .city) var place: CLPlacemark?
    @Parameter(title: "File", supportedContentTypes: [.png, .jpeg]) var file: IntentFile
    @Parameter(title: "Link", default: URL(string: "https://example.com")!) var link: URL
    @Parameter(title: "Links", default: [URL(string: "https://a.example"), nil]) var links: [URL]
    @Parameter(title: "Rich") var rich: AttributedString
    @Parameter(title: "Flavor", default: .sour) var flavor: Flavor
    @Parameter(title: "Flavors", supportedValues: [.sweet]) var flavors: [Flavor]
    @Parameter(title: "Jar") var jar: Jar
    @Parameter(title: "Jars", size: [.systemSmall: 2, .systemLarge: .init(min: 1, max: 4)]) var jars: [Jar]
    @Parameter(title: "Rule") var rule: Calendar.RecurrenceRule
    @Parameter(title: "Listed", optionsProvider: JarOptions()) var listed: String
    @Parameter(title: "Resolved", resolvers: { IntFromStringResolver(radix: 16); IntFromDoubleResolver() }) var resolved: Int

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        .result(value: "\(string)-\(int)", dialog: "Done")
    }
}

struct Quiet: AppIntent {
    static let title: LocalizedStringResource = "Quiet"
    func perform() async throws -> IntentResultContainer<Never, Never, Never, Never> { print("quiet ran"); return .result() }
}

struct Counted: AppIntent {
    static let title: LocalizedStringResource = "Counted"
    @Parameter(title: "Count", default: 2) var count: Int
    @Parameter(title: "Note") var note: String?
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        .result(value: "\(count) \(note ?? "none")", dialog: "Done")
    }
}

struct Summed: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Summed"
    @Parameter(title: "Count", default: 2) var count: Int
}

struct Opener: OpenIntent, URLRepresentableIntent {
    static let title: LocalizedStringResource = "Opener"
    @Parameter(title: "Target") var target: Plain
}

struct PlainOpener: OpenIntent {
    static let title: LocalizedStringResource = "Opener"
    @Parameter(title: "Target") var target: Kind
}

enum Kind: String, AppEntity, CaseIterable {
    case sweet, bittersweet
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Kind" }
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "The \(rawValue) one") }
}

struct Old: AppIntent, DeprecatedAppIntent {
    static let title: LocalizedStringResource = "Old"
    static var deprecation: IntentDeprecation<Quiet> { .init(message: "Use Quiet", replacedBy: Quiet.self) }
    func perform() async throws -> some IntentResult { .result() }
}

struct Forgotten: AppIntent, CustomIntentMigratedAppIntent {
    static let title: LocalizedStringResource = "Forgotten"
    static let intentClassName = "ForgottenIntent"
    func perform() async throws -> some IntentResult { .result() }
}

/// What a resolver is told about the parameter it resolves for. Nothing public makes one: this
/// is one with no range, unit or dialog, laid out as Apple's (and Finch's) IntentParameterContext.
struct EmptyContext {
    var metadata: [String: Any] = [:]
    var parameter: any CustomStringConvertible = 1
    var source: UInt8 = 0
    var valueDialog: IntentDialog?
    var disambiguationDialog: IntentDialog?
}

/// Runs a resolver outside the system.
func resolve<R: Resolver>(_ resolver: R, _ input: R.Input) async {
    guard MemoryLayout<EmptyContext>.size == MemoryLayout<IntentParameterContext<R.Output>>.size else {
        return show("context", "\(MemoryLayout<IntentParameterContext<R.Output>>.size) bytes, not \(MemoryLayout<EmptyContext>.size)")
    }
    let context = UnsafeMutablePointer<EmptyContext>.allocate(capacity: 1)
    context.initialize(to: EmptyContext())
    do {
        let output = try await resolver.resolve(from: input, context: UnsafeRawPointer(context).load(as: IntentParameterContext<R.Output>.self))
        show("\(R.self) \(input)", output)
    } catch {
        show("\(R.self) \(input)", "threw \(error)")
    }
}

func loadedFrom() {
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "$s10AppIntents0A5ErrorV4nullMn")
            ?? dlsym(UnsafeMutableRawPointer(bitPattern: -2), "$s10AppIntents0A11IntentErrorVMn") else { return }
    var info = Dl_info()
    dladdr(symbol, &info)
    if let path = info.dli_fname { fputs("AppIntents: \(String(cString: path))\n", stderr) }
}

func parameters() {
    let e = Everything()
    parameter("string", e.$string)
    show("string options", e.$string.inputOptions.map { "\($0.keyboardType) \($0.capitalizationType) \($0.multiline) \($0.autocorrect)" })
    parameter("optional", e.$optional)
    show("optional value", e.optional)
    parameter("int", e.$int)
    show("int style", e.$int.controlStyle); 
    parameter("untitled", e.$untitled)
    show("untitled style", e.$untitled.controlStyle); 
    parameter("double", e.$double)
    show("double style", e.$double.controlStyle); 
    parameter("bool", e.$bool)
    show("bool names", e.$bool.displayName.map { "\(text($0.true)) \(text($0.false))" })
    parameter("date", e.$date); show("date kind", e.$date.dateKind)
    parameter("parts", e.$parts); show("parts kind", e.$parts.dateKind)
    parameter("length", e.$length)
    show("length units", "\(String(describing: e.$length.unit)) \(String(describing: e.$length.defaultUnit)) \(String(describing: e.$length.unitAdjustForLocale)) \(String(describing: e.$length.supportsNegativeNumbers))")
    parameter("hours", e.$hours)
    show("hours units", "\(String(describing: e.$hours.unit)) \(String(describing: e.$hours.defaultUnit)) \(String(describing: e.$hours.unitAdjustForLocale)) \(String(describing: e.$hours.supportsNegativeNumbers))")
    parameter("warm", e.$warm)
    show("warm units", "\(String(describing: e.$warm.unit)) \(String(describing: e.$warm.defaultUnit)) \(String(describing: e.$warm.unitAdjustForLocale)) \(String(describing: e.$warm.supportsNegativeNumbers))")
    parameter("cash", e.$cash); show("cash codes", e.$cash.currencyCodes); show("cash range", e.$cash.inclusiveRange)
    parameter("pay", e.$pay)
    parameter("who", e.$who)  // Apple's has no mode to give back
    parameter("place", e.$place); show("place style", e.$place.displayStyle)
    parameter("file", e.$file)
    parameter("link", e.$link)
    parameter("links", e.$links)
    parameter("rich", e.$rich)
    parameter("flavor", e.$flavor)
    parameter("flavors", e.$flavors)
    parameter("jar", e.$jar)
    parameter("jars", e.$jars)
    parameter("rule", e.$rule)
    parameter("listed", e.$listed)
    parameter("resolved", e.$resolved)
    e.string = "y"; e.optional = "z"; e.optional = nil; e.length = Measurement(value: 1, unit: .meters)
    parameter("string set", e.$string)
    parameter("optional set", e.$optional)
    parameter("length set", e.$length)
    show("values", "\(e.int) \(e.double) \(e.bool) \(e.link) \(e.links) \(e.flavor) \(e.hours)")
    show("lengths", IntentParameter<Measurement<UnitLength>>.Length.allCases)
    show("durations", IntentParameter<Measurement<UnitDuration>>.Duration.allCases)
}

func properties() async throws {
    var jar = Jar(id: "j")
    jar.label = "Plum"
    show("label", "\(jar.label) \(jar.$label.title.key) \(jar.$label.isOptional)")
    show("weight", "\(String(describing: jar.weight)) \(jar.$weight.title.key) \(jar.$weight.isOptional)")
    jar.weight = 12
    show("weight set", jar.weight)
    jar.kinds = [.sour, .sweet]
    show("kinds", "\(jar.kinds) \(jar.$kinds.isOptional)")
    show("filled", "\(String(describing: jar.filled)) [\(jar.$filled.title.key)]")
    jar.size = Measurement(value: 2, unit: .liters)
    show("size", jar.size)
    jar.price = IntentCurrencyAmount(amount: 3, currencyCode: "EUR")
    show("price", jar.price.map { "\($0.amount) \($0.currencyCode)" })
    show("rule", "\(String(describing: jar.rule)) \(jar.$rule.title.key)")
    jar.names = ["n"]
    show("names", "\(jar.names) \(jar.$names.title.key)")
    show("upper", "\(jar.upper) \(jar.$upper.title.key)")
    show("later", "\(try await jar.later) \(jar.$later.title.key)")
    show("property", jar.$label)
    show("optional property", jar.$weight)
    let named = EntityProperty<String>(identifier: "named", title: "Named")
    named.wrappedValue = "v"
    show("named", named)
    named.title = "Renamed"
    show("renamed", "\(named.title.key) \(named.wrappedValue)")
    let attributes = jar.defaultAttributeSet
    show("attributes", "\(attributes.title ?? "nil") \(attributes.displayName ?? "nil") \(attributes.fileSize?.description ?? "nil")")
}

func values() {
    func display(_ name: String, _ value: some DisplayRepresentable) {
        let r = value.displayRepresentation
        show(name, "\(text(type(of: value).typeDisplayRepresentation.name)) | \(text(r.title)) | \(text(r.subtitle)) | image \(r.image != nil)")
    }
    display("currency", IntentCurrencyAmount(amount: Decimal(string: "1234.5")!, currencyCode: "USD"))
    display("currency 2", IntentCurrencyAmount(amount: 3, currencyCode: "JPY"))
    display("payment", IntentPaymentMethod(type: .credit, name: "Card", identificationHint: "1234"))
    display("payment 2", IntentPaymentMethod(type: .applePay))
    let method = IntentPaymentMethod(type: .debit, name: "Bank", identificationHint: "h", icon: .init(systemName: "star"))
    show("method", "\(method.paymentType) \(method.name ?? "nil") \(method.identificationHint ?? "nil")")  // Apple's loses the icon
    show("placemark", text(CLPlacemark.typeDisplayRepresentation.name))
    display("unique", Defaulted())
    show("unique id", Defaulted().id); show("default modifiers", MemoryLayout<EntityPropertyModifiers>.size)
    let first = Passing(), second = Passing()
    show("transient ids differ", first.id != second.id)
    let choice = IntentChoiceOption(title: "Go", style: .destructive)
    show("choice", "\(text(choice.title)) \(choice.style == .destructive) \(choice == IntentChoiceOption(title: "Go")) \(text(IntentChoiceOption.cancel.title)) \(IntentChoiceOption.cancel.style == .cancel)")
    show("size", "\(IntentCollectionSize(exactly: 3) == 3) \(IntentCollectionSize(min: 1, max: 3) == 3)")
    show("modifiers", "\(EntityPropertyModifiers.readOnly.rawValue) \(EntityPropertyModifiers.async.rawValue)")
    let images: [DisplayRepresentation.Image] = [.init(named: "a", isTemplate: nil, displayStyle: .circular), .init(named: "a"),
        .init(url: URL(string: "https://example.com")!, width: 1, height: 2), .init(url: URL(string: "https://example.com")!)]
    show("images", "\(images[0] == images[1]) \(images[2] == images[3]) \(DisplayRepresentation.Image.DisplayStyle.circular == .default)")
    show("migrated", Forgotten.persistentIdentifier)
    show("deprecation", "\(text(Old.deprecation.message)) \(String(describing: Old.deprecation.replacedBy))")
    show("modes", "\(IntentModes.background.rawValue) \(IntentModes.foreground.rawValue) \(IntentModes.foreground(.immediate).rawValue) \(IntentModes.foreground(.deferred).rawValue) \(IntentModes.foreground(.dynamic).rawValue)")
    show("current modes", "\(IntentModes.Current.background) \(IntentModes.Current.foreground) \(IntentModes.Current.background.canContinueInForeground)")
    show("default modes", "\(Quiet.supportedModes == .background) \(Quiet.openAppWhenRun) \(Quiet.isDiscoverable) \(Quiet.authenticationPolicy)")
    show("focus context", "\(FocusFilterAppContext(notificationFilterPredicate: NSPredicate(value: true), targetContentIdentifierPrefix: "p"))")
}

func errors() {
    func error(_ name: String, _ e: AppIntentError) { show(name, "\(e) | \(text(e.localizedStringResource)) | \(e.localizedDescription) | \((e as NSError).domain) \((e as NSError).code)") }
    let e = Everything()
    error("needs value", e.$string.needsValueError("Which?"))
    error("needs value, no dialog", e.$string.needsValueError())
    error("needs choice", e.$string.needsDisambiguationError(among: ["a"], dialog: "Pick"))
    error("foreground", e.needsToContinueInForegroundError("Open it"))
    show("equal", "\(e.$string.needsValueError("Which?") == e.$string.needsValueError("Which?")) \(e.$string.needsValueError("Which?") == e.$string.needsValueError("Other"))")
    show("focus errors", "\(SetFocusFilterIntentError.notFound.localizedDescription) | \(SetFocusFilterIntentError.missingParameterValue.localizedDescription)")
}

/// The resolver of a type's own that turns an R.Input into it.
func own<R: Resolver>(_ specification: some ResolverSpecification, _ type: R.Type) -> R? {
    specification.lazy.compactMap { $0 as? R }.first
}

func resolve(_ specification: some ResolverSpecification, _ input: Any) async {
    func with<R: Resolver>(_ resolver: R) async {
        if let input = input as? R.Input { await resolve(resolver, input) }
    }
    for resolver in specification { await with(resolver) }
}

func resolvers() async {
    for s in ["2024-05-06", "May 6, 2024", "5/6/2024 14:30", "14:30", "2024-05-06T07:08:09Z", "", "x"] {
        await resolve(Date.defaultResolverSpecification, s)
        await resolve(DateComponents.defaultResolverSpecification, s)
    }
    for s in ["3 ft", "3", "3 feet", "2.5 m", "1,5 km", "", "5 kg", "ten miles"] { await resolve(Measurement<UnitLength>.defaultResolverSpecification, s) }
    await resolve(String.defaultResolverSpecification, AttributedString("plain"))
    await resolve(String.defaultResolverSpecification, [1, 2])
    await resolve(Set<String>.defaultResolverSpecification, ["a", "a"])
    if let r = own(Bool.defaultResolverSpecification, BoolFromStringResolver.self) {
        for s in ["true", "YES", "no", "0", "1", "on", "off", "yes", "n", "false", "Yes", "TRUE", "maybe", " true", "False", "y", "t", ""] { await resolve(r, s) }
    }
    if let r = own(URL.defaultResolverSpecification, URLFromStringResolver.self) {
        for s in ["https://example.com/a b", "example.com", "", "file:///tmp", "a", "mailto:a@example.com"] { await resolve(r, s) }
    }
    if let r = own(AttributedString.defaultResolverSpecification, AttributedStringFromStringResolver.self) {
        for s in ["*hi* there", "", "[a](https://example.com)"] { await resolve(r, s) }
    }
    if let r = own(String.defaultResolverSpecification, StringFromDoubleResolver.self) {
        for d in [1.0, 1.25, 1e20, -0.0, 1234567.5, .nan] { await resolve(r, d) }
    }
    if let r = own(String.defaultResolverSpecification, StringFromIntResolver<Int, String>.self) {
        for i in [0, -5, 1234567] { await resolve(r, i) }
    }
    if let r = own(StringSearchCriteria.defaultResolverSpecification, StringSearchCriteriaFromStringResolverSpecificification.self) {
        await resolve(r, "term")
    }
    for s in ["10", "0x1f", "-3", " 4", "1.5", "1,000", "", "9223372036854775808"] { await resolve(IntFromStringResolver(), s) }
    for s in ["ff", "0xff", "zz"] { await resolve(IntFromStringResolver(radix: 16), s) }
    for d in [2.5, -2.5, -0.5] { await resolve(IntFromDoubleResolver(), d); await resolve(IntFromDoubleResolver(roundingRule: .up), d) }
    if let r = own(Int.defaultResolverSpecification, IntResolver.self) { await resolve(r, 12) }
    if let r = own(Double.defaultResolverSpecification, DoubleResolver.self) { await resolve(r, 1.5) }
    if let r = own(Double.defaultResolverSpecification, DoubleFromIntResolver.self) { await resolve(r, 7) }
    if let r = own(Double.defaultResolverSpecification, DoubleFromStringResolver.self) {
        for s in ["10", "1.5", "-3e2", "1,5", "1,000", "", "inf", "x"] { await resolve(r, s) }
    }
    show("resolver equality", "\(IntFromStringResolver() == IntFromStringResolver(radix: 10)) \(IntFromStringResolver() == IntFromStringResolver(radix: 2)) \(IntFromDoubleResolver().roundingRule)")
    show("specs", "\(String.defaultResolverSpecification.map { "\(type(of: $0))" }) \(Int.defaultResolverSpecification.map { "\(type(of: $0))" })")
    show("specs 2", "\(Double.defaultResolverSpecification.map { "\(type(of: $0))" }) \(Bool.defaultResolverSpecification.map { "\(type(of: $0))" }) \(URL.defaultResolverSpecification.map { "\(type(of: $0))" })")
    show("specs 3", "\(Date.defaultResolverSpecification.map { "\(type(of: $0))" }) \(DateComponents.defaultResolverSpecification.map { "\(type(of: $0))" }) \(AttributedString.defaultResolverSpecification.map { "\(type(of: $0))" })")
    show("specs 4", "\(Measurement<UnitLength>.defaultResolverSpecification.map { "\(type(of: $0))" })")
    show("specs 5", "\(Set<String>.defaultResolverSpecification.map { "\(type(of: $0))" }) \([String].defaultResolverSpecification.map { "\(type(of: $0))" }) \(StringSearchCriteria.defaultResolverSpecification.map { "\(type(of: $0))" }) \(Flavor.defaultResolverSpecification.map { "\(type(of: $0))" })")
}

func collections() async throws {
    let list = try await JarOptions().results()
    show("collection", "\(text(list.promptLabel)) \(list.usesIndexedCollation) \(list.items) \(list.sections.count)")
    for section in list.sections {
        show("section", "\(text(section.description?.title)) \(section.items.map { "\($0.value)/\(text($0.description.title))/\(text($0.description.subtitle))" })")
    }
    show("empty", "\(IntentItemCollection<String>.empty.sections.count) \(IntentItemCollection<Int>.empty.items)")
    show("of entities", IntentItemCollection(items: [Jar(id: "1"), Jar(id: "2")]).sections.map { $0.items.map { text($0.description.title) } })
    show("default result", await JarOptions().defaultResult())
    let query = Unique.defaultQuery
    show("unique query", "\(try await query.allEntities().map(\.n)) \(try await query.entities(for: ["x"]).map(\.n)) \(try await query.entities(for: ["other"]).map(\.n)) \(try await query.suggestedEntities().map(\.n))")
    for text in ["sweet", "SWEET", "one", "bitter", "", "zzz"] {
        show("kinds matching \(text)", try await Kind.defaultQuery.entities(matching: text).map(\.id))
    }
    show("kinds", "\(try await Kind.defaultQuery.entities(for: ["bittersweet", "x"])) \(try await Kind.defaultQuery.suggestedEntities())")
    show("transient query", try await Passing.defaultQuery.entities(for: [UUID()]).count)
}

func urls() async throws {
    show("sweet", Flavor.sweet.urlRepresentation); show("sour", Flavor.sour.urlRepresentation)
    show("sour parameter", Flavor.sour.urlRepresentationParameter)
    show("plain", Plain.two.urlRepresentation)
    show("open", try OpenURLIntent(urlRepresentable: Plain.one).url)
    let opener = Opener()
    opener.target = .two
    show("opener", "\(String(describing: await opener.urlRepresentation)) \(Opener.openAppWhenRun)")
    let plainOpener = PlainOpener()
    plainOpener.target = .sweet
    show("plain opener", "\(PlainOpener.openAppWhenRun) \(try await plainOpener.perform().value == nil)")
    show("url intent", await OpenURLIntent(URL(string: "https://e.example/a?b=c")!).urlRepresentation)
    show("open 2", OpenURLIntent(URL(string: "https://example.com/z")!).url)
}

func attached() async throws {
    let activity = NSUserActivity(activityType: "org.finch.test")
    show("activity entity", activity.appEntityIdentifier)
    activity.appEntityIdentifier = EntityIdentifier(for: Jar(id: "jar1"))
    show("activity entity set", activity.appEntityIdentifier)
    show("activity info", activity.userInfo)
    show("activity persistent", activity.persistentIdentifier)
    let id = EntityIdentifier(for: Jar.self, identifier: "abc")
    show("identifier", "\(id) \(id == EntityIdentifier(for: Jar(id: "abc"))) \(EntityIdentifier.valueMaximumLength)")
    show("entity json", FileEntityIdentifier.entityIdentifier(for: "{}")?.isDraft)
    show("widget intent", activity.widgetConfigurationIntent(of: Summed.self))
    let item = CSSearchableItem(appEntity: Jar(id: "jar2"))
    show("item", "\(item.uniqueIdentifier) \(item.domainIdentifier ?? "nil") \(item.attributeSet.title ?? "nil") \(item.attributeSet.displayName ?? "nil")")
    let other = CSSearchableItem(uniqueIdentifier: "u", domainIdentifier: "d", attributeSet: CSSearchableItemAttributeSet(contentType: .text))
    other.associateAppEntity(Jar(id: "jar3"), priority: 2)
    show("associated", "\(other.uniqueIdentifier) \(other.domainIdentifier ?? "nil") \(other.attributeSet.title ?? "nil")")
}

func calls() async throws {
    let e = Everything()
    do { show("call", try await e(donate: false)) } catch { show("call", "threw \(error)") }
    show("counted", try await Counted()(donate: false))
    let counted = Counted(); counted.count = 5; counted.note = "n"
    show("counted set", try await counted(donate: false))
    let nothing: Void = try await Quiet()(donate: false)
    show("nothing", nothing)
    show("result", try await e.perform().value)
    show("container", IntentResultContainer<String, Never, Never, IntentDialog>.result(value: "v", opensIntent: Quiet(), dialog: "d").value)
}

struct Widget: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Widget"
}

func relevance() async throws {
    let from = Date(timeIntervalSince1970: 0), to = Date(timeIntervalSince1970: 3600)
    let region = CLCircularRegion(center: CLLocationCoordinate2D(latitude: 1, longitude: 2), radius: 3, identifier: "id")
    let contexts: [RelevantContext] = [
        .date(from), .date(range: from...to, kind: .scheduled), .date(interval: DateInterval(start: from, end: to), kind: .default),
        .date(from, kind: .informational), .location(region), .location(inferred: .home), .location(inferred: .work),
        .location(inferred: .school), .location(inferred: .commute), .sleep(.wakeup), .sleep(.bedtime), .fitness(.workoutActive),
        .fitness(.activityRingsIncomplete), .hardware(headphones: .connected)]
    for context in contexts {
        print(context)
        // (archived and back, what a context holds is the same)
        let object = Mirror(reflecting: context).children.first!.value as! NSObject
        let data = try NSKeyedArchiver.archivedData(withRootObject: object, requiringSecureCoding: true)
        let copy = try NSKeyedUnarchiver.unarchivedObject(ofClasses: [type(of: object)], from: data) as? NSObject
        print(" ", type(of: object), object.superclass!, copy == object, copy?.hash == object.hash, object is NSCopying)
    }
    print(RelevantIntent(Widget(), widgetKind: "the kind", relevance: .date(from)))
    try await RelevantIntentManager.shared.updateRelevantIntents([])
}

struct Extension: AppIntentsExtension {}

struct Serving: AppExtension {
    var accepts: Bool
    init(accepts: Bool) { self.accepts = accepts }
    init() { self.init(accepts: true) }
    var configuration: ConnectionHandler { ConnectionHandler { [accepts] _ in accepts } }
}

@AppExtensionPoint.Definition func defined() -> AppExtensionPoint {
    AppExtensionPoint.Name("name")
    AppExtensionPoint.Scope(restriction: .none)
    AppExtensionPoint.UserInterface()
}

@AppExtensionPoint.Bind func bound() -> AppExtensionPoint { AppExtensionPoint.Identifier(host: "org.finch", name: "point") }

@MainActor func extensions() {
    let connection = NSXPCConnection(serviceName: "org.finch.nothing")
    show("accepts", Extension().configuration.accept(connection: connection))
    show("serves", [true, false].map { Serving(accepts: $0).configuration.accept(connection: connection) })
    // (this program is neither an app nor an extension)
    show("defined", defined().id)
    show("bound", bound().id)
    show("equal", bound() == bound() && bound() != defined() && bound().hashValue == bound().hashValue)
    show("shows an interface", (AppExtensionPoint.UserInterface().value, AppExtensionPoint.UserInterface(false).value))
}

@main
struct Main {
    static func main() async throws {
        /* (which way round 5/6 is goes by the region) */
        UserDefaults.standard.setVolatileDomain(["AppleLanguages": ["en"], "AppleLocale": "en_US"], forName: UserDefaults.argumentDomain)
        setvbuf(stdout, nil, _IONBF, 0)
        loadedFrom()
        let only = CommandLine.arguments.dropFirst().first
        func section(_ name: String, _ body: () async throws -> Void) async {
            if let only, only != name { return }
            print("== \(name)")
            do { try await body() } catch { print("threw \(error)") }
        }
        await section("parameters") { parameters() }
        await section("properties") { try await properties() }
        await section("values") { values() }
        await section("errors") { errors() }
        await section("resolvers") { await resolvers() }
        await section("collections") { try await collections() }
        await section("urls") { try await urls() }
        await section("attached") { try await attached() }
        await section("calls") { try await calls() }
        await section("relevance") { try await relevance() }
        await section("extensions") { await extensions() }
    }
}
