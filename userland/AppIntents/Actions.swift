// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Running intents: calling them, asking the person something, donating what they did,
// predicting what they'll do, and the kinds of intent the system has a use for.

public import Foundation

// MARK: - Calling

extension AppIntent {
    /// Every parameter that isn't optional has to have a value, or it can't run.
    private func checkParameters() throws {
        for child in Mirror(reflecting: self).children {
            guard let parameter = child.value as? any _AnyParameter, !parameter.hasValue else { continue }
            throw AppIntentError.missingValue(of: child.label.map { $0.hasPrefix("_") ? String($0.dropFirst()) : $0 })
        }
    }

    private func run(donating: Bool) async throws -> PerformResult {
        try checkParameters()
        let result = try await perform()
        if donating { try await donate(result: result) }
        return result
    }

    public func callAsFunction(donate donateOnCompletion: Bool = true) async throws -> PerformResult.Value
    where PerformResult: ReturnsValue {
        guard let value = try await run(donating: donateOnCompletion).value else {
            throw AppIntentError(customDescription: "\(Self.self) finished without the value it returns.")
        }
        return value
    }

    public func callAsFunction(donate donateOnCompletion: Bool = true) async throws where PerformResult.Value == Never {
        _ = try await run(donating: donateOnCompletion)
    }
}

// MARK: - Asking

/// The words of a confirmation's buttons.
public struct ConfirmationActionName: Sendable {
    let acceptLabel: LocalizedStringResource
    let acceptAlternatives: [LocalizedStringResource]
    let denyLabel: LocalizedStringResource
    let denyAlternatives: [LocalizedStringResource]
    let destructive: Bool

    private init(_ accept: LocalizedStringResource) {
        self.init(accept, [], "Cancel", [], false)
    }

    private init(_ accept: LocalizedStringResource, _ acceptAlternatives: [LocalizedStringResource],
                 _ deny: LocalizedStringResource, _ denyAlternatives: [LocalizedStringResource], _ destructive: Bool) {
        acceptLabel = accept
        self.acceptAlternatives = acceptAlternatives
        denyLabel = deny
        self.denyAlternatives = denyAlternatives
        self.destructive = destructive
    }

    public static var add: ConfirmationActionName { ConfirmationActionName("Add") }
    public static var addData: ConfirmationActionName { ConfirmationActionName("Add Data") }
    public static var book: ConfirmationActionName { ConfirmationActionName("Book") }
    public static var buy: ConfirmationActionName { ConfirmationActionName("Buy") }
    public static var call: ConfirmationActionName { ConfirmationActionName("Call") }
    public static var checkIn: ConfirmationActionName { ConfirmationActionName("Check In") }
    public static var `continue`: ConfirmationActionName { ConfirmationActionName("Continue") }
    public static var create: ConfirmationActionName { ConfirmationActionName("Create") }
    public static var `do`: ConfirmationActionName { ConfirmationActionName("Do") }
    public static var download: ConfirmationActionName { ConfirmationActionName("Download") }
    public static var filter: ConfirmationActionName { ConfirmationActionName("Filter") }
    public static var find: ConfirmationActionName { ConfirmationActionName("Find") }
    public static var get: ConfirmationActionName { ConfirmationActionName("Get") }
    public static var go: ConfirmationActionName { ConfirmationActionName("Go") }
    public static var log: ConfirmationActionName { ConfirmationActionName("Log") }
    public static var open: ConfirmationActionName { ConfirmationActionName("Open") }
    public static var order: ConfirmationActionName { ConfirmationActionName("Order") }
    public static var pay: ConfirmationActionName { ConfirmationActionName("Pay") }
    public static var play: ConfirmationActionName { ConfirmationActionName("Play") }
    public static var playSound: ConfirmationActionName { ConfirmationActionName("Play Sound") }
    public static var post: ConfirmationActionName { ConfirmationActionName("Post") }
    public static var request: ConfirmationActionName { ConfirmationActionName("Request") }
    public static var run: ConfirmationActionName { ConfirmationActionName("Run") }
    public static var search: ConfirmationActionName { ConfirmationActionName("Search") }
    public static var send: ConfirmationActionName { ConfirmationActionName("Send") }
    public static var set: ConfirmationActionName { ConfirmationActionName("Set") }
    public static var share: ConfirmationActionName { ConfirmationActionName("Share") }
    public static var start: ConfirmationActionName { ConfirmationActionName("Start") }
    public static var startNavigation: ConfirmationActionName { ConfirmationActionName("Start Navigation") }
    public static var toggle: ConfirmationActionName { ConfirmationActionName("Toggle") }
    public static var turnOff: ConfirmationActionName { ConfirmationActionName("Turn Off") }
    public static var turnOn: ConfirmationActionName { ConfirmationActionName("Turn On") }
    public static var view: ConfirmationActionName { ConfirmationActionName("View") }

    public static func custom(acceptLabel: LocalizedStringResource, acceptAlternatives: [LocalizedStringResource],
                              denyLabel: LocalizedStringResource, denyAlternatives: [LocalizedStringResource],
                              destructive: Bool = false) -> ConfirmationActionName {
        ConfirmationActionName(acceptLabel, acceptAlternatives, denyLabel, denyAlternatives, destructive)
    }
}

public struct IntentChoiceOption: Equatable {
    public struct Style: Equatable, Hashable {
        private enum Kind { case `default`, cancel, destructive }
        private let kind: Kind

        public static var cancel: Style { Style(kind: .cancel) }
        public static var destructive: Style { Style(kind: .destructive) }
        public static var `default`: Style { Style(kind: .default) }
    }

    public let title: LocalizedStringResource
    public let style: Style

    public init(title: LocalizedStringResource, style: Style = .default) {
        self.title = title
        self.style = style
    }

    public static var cancel: IntentChoiceOption { IntentChoiceOption(title: "Cancel", style: .cancel) }
}

/// Only the system that runs an intent can ask on its behalf; one an app performs itself gets
/// the same error on macOS.
extension AppIntent {
    public typealias Option = IntentChoiceOption

    public func requestChoice(between options: [IntentChoiceOption], dialog: IntentDialog? = nil) async throws -> IntentChoiceOption {
        throw PerformIntentError.noContext
    }

    public func requestConfirmation<Result>(result: Result, confirmationActionName: ConfirmationActionName = .`continue`,
                                            showPrompt: Bool = true) async throws where Result: IntentResult {
        throw PerformIntentError.noContext
    }

    public func requestConfirmation() async throws { throw PerformIntentError.noContext }

    public func requestConfirmation(conditions: ConfirmationConditions = [], actionName: ConfirmationActionName = .`continue`,
                                    dialog: IntentDialog) async throws {
        throw PerformIntentError.noContext
    }

    @discardableResult
    public func requestConfirmation<Snippet>(conditions: ConfirmationConditions = [], actionName: ConfirmationActionName = .`continue`,
                                             dialog: IntentDialog? = nil, showDialogAsPrompt: Bool = true,
                                             snippetIntent: Snippet) async throws -> Snippet.PerformResult.Value
    where Snippet: SnippetIntent, Snippet.PerformResult: ReturnsValue {
        throw PerformIntentError.noContext
    }

    public func requestConfirmation<Snippet>(conditions: ConfirmationConditions = [], actionName: ConfirmationActionName = .`continue`,
                                             dialog: IntentDialog? = nil, showDialogAsPrompt: Bool = true,
                                             snippetIntent: Snippet) async throws where Snippet: SnippetIntent {
        throw PerformIntentError.noContext
    }

    @available(*, deprecated)
    public func requestConfirmation<Result>(output: Result, confirmationActionName: ConfirmationActionName = .`continue`,
                                            showPrompt: Bool = true) async throws where Result: IntentResult {
        throw PerformIntentError.noContext
    }

    public func needsToContinueInForegroundError(_ dialog: IntentDialog? = nil, alwaysConfirm: Bool = true) -> AppIntentError {
        .Unrecoverable.notAllowed
    }

    public func continueInForeground(_ dialog: IntentDialog? = nil, alwaysConfirm: Bool = true) async throws {
        throw needsToContinueInForegroundError(dialog, alwaysConfirm: alwaysConfirm)
    }
}

// MARK: - Modes

extension IntentModes {
    /// Where an intent is running.
    public struct Current: Hashable, Sendable, CustomDebugStringConvertible {
        private let isForeground: Bool

        public static var background: Current { Current(isForeground: false) }
        public static var foreground: Current { Current(isForeground: true) }

        /// Moving to the foreground is the running system's to do.
        public var canContinueInForeground: Bool { false }
        public var debugDescription: String { isForeground ? "IntentMode.foreground" : "IntentMode.background" }
    }
}

extension IntentSystemContext {
    public var currentMode: IntentModes.Current { .background }
}

@available(macOS 14.0, iOS 16.4, watchOS 9.4, tvOS 16.4, *)
public protocol ForegroundContinuableIntent: AppIntent {}

extension ForegroundContinuableIntent {
    public func needsToContinueInForegroundError(_ dialog: IntentDialog? = nil,
                                                 continuation: (@MainActor () async throws -> Void)? = nil) -> AppIntentError {
        .Unrecoverable.notAllowed
    }

    @discardableResult
    public func requestToContinueInForeground<ResultValue>(
        _ dialog: IntentDialog? = nil, continuation: @MainActor () async throws -> ResultValue = { () }
    ) async throws -> ResultValue where ResultValue: Sendable {
        throw needsToContinueInForegroundError(dialog)
    }
}

// MARK: - Donations

public struct IntentDonationIdentifier: Hashable, Codable, Sendable {
    let id: UUID

    init() { id = UUID() }

    public init(from decoder: any Decoder) throws { id = try UUID(from: decoder) }
    public func encode(to encoder: any Encoder) throws { try id.encode(to: encoder) }
}

public struct IntentDonationMatchingPredicate {
    let matches: (Donation) -> Bool

    public static func donationIdentifier(_ identifier: IntentDonationIdentifier) -> IntentDonationMatchingPredicate {
        donationIdentifiers([identifier])
    }

    public static func donationIdentifiers(_ identifiers: [IntentDonationIdentifier]) -> IntentDonationMatchingPredicate {
        IntentDonationMatchingPredicate { identifiers.contains($0.identifier) }
    }

    public static func entityIdentifier(_ identifier: EntityIdentifier) -> IntentDonationMatchingPredicate {
        entityIdentifiers([identifier])
    }

    public static func entityIdentifiers(_ identifiers: [EntityIdentifier]) -> IntentDonationMatchingPredicate {
        IntentDonationMatchingPredicate { !$0.entities.isDisjoint(with: identifiers) }
    }

    public static func intentType(_ intentType: any AppIntent.Type, entityIdentifier: EntityIdentifier? = nil) -> IntentDonationMatchingPredicate {
        IntentDonationMatchingPredicate { donation in
            donation.intentType == ObjectIdentifier(intentType) && entityIdentifier.map { donation.entities.contains($0) } ?? true
        }
    }
}

/// Something the person did in the app, told to the system so that it can offer it again.
struct Donation {
    let identifier = IntentDonationIdentifier()
    let intentType: ObjectIdentifier
    let entities: Set<EntityIdentifier>

    init(_ intent: some AppIntent) {
        intentType = ObjectIdentifier(type(of: intent))
        entities = Set(Mirror(reflecting: intent).children.flatMap { child in
            (child.value as? any _EntityHolding)?.entityIdentifiers ?? []
        })
    }
}

protocol _EntityHolding {
    var entityIdentifiers: [EntityIdentifier] { get }
}

extension IntentParameter: _EntityHolding {
    var entityIdentifiers: [EntityIdentifier] {
        guard let value = currentValue else { return [] }
        if let entity = value as? any AppEntity { return [EntityIdentifier(for: entity)] }
        return ((value as? [Any]) ?? []).compactMap { ($0 as? any AppEntity).map { EntityIdentifier(for: $0) } }
    }
}

/// The app's donations. Finch has no Siri or Spotlight suggestions to pass them to, so they
/// last as long as the process, where the app can still find and delete them.
public struct IntentDonationManager {
    private final class Store: @unchecked Sendable {
        let lock = NSLock()
        var donations: [Donation] = []
    }

    private let store = Store()

    public static var shared: IntentDonationManager { sharedManager }
    private static let sharedManager = IntentDonationManager()

    private func keep(_ intent: some AppIntent) -> IntentDonationIdentifier {
        let donation = Donation(intent)
        store.lock.withLock { store.donations.append(donation) }
        AppIntentsSystemServices.recordUnavailable("Donations")
        return donation.identifier
    }

    @discardableResult
    public func donate(intent: some AppIntent) async throws -> IntentDonationIdentifier { keep(intent) }

    @discardableResult
    public func donate(intent: some AppIntent, result: some IntentResult) async throws -> IntentDonationIdentifier { keep(intent) }

    @discardableResult
    public func donate(intent: some AppIntent) -> IntentDonationIdentifier { keep(intent) }

    @discardableResult
    public func donate(intent: some AppIntent, result: some IntentResult) -> IntentDonationIdentifier { keep(intent) }

    /// Gives the identifiers of what it deleted.
    @discardableResult
    public func deleteDonations(matching predicate: IntentDonationMatchingPredicate) async throws -> [IntentDonationIdentifier] {
        store.lock.withLock {
            let deleted = store.donations.filter(predicate.matches)
            store.donations.removeAll(where: predicate.matches)
            return deleted.map(\.identifier)
        }
    }
}

extension AppIntent {
    @discardableResult
    public func donate() async throws -> IntentDonationIdentifier { try await IntentDonationManager.shared.donate(intent: self) }

    @discardableResult
    public func donate() -> IntentDonationIdentifier { IntentDonationManager.shared.donate(intent: self) }

    @discardableResult
    public func donate(result: some IntentResult) async throws -> IntentDonationIdentifier {
        try await IntentDonationManager.shared.donate(intent: self, result: result)
    }

    @discardableResult
    public func donate(result: some IntentResult) -> IntentDonationIdentifier {
        IntentDonationManager.shared.donate(intent: self, result: result)
    }
}

// MARK: - Predictions

public protocol IntentPredictionConfiguration {
    associatedtype Intent: AppIntent
}

public protocol PredictableIntent: AppIntent {
    associatedtype Prediction: IntentPredictionConfiguration
    @IntentPredictionsBuilder<Self> static var predictionConfiguration: Prediction { get }
}

/// How an intent is shown when the system offers it with the parameters it was donated with.
public struct IntentPrediction<Intent, T>: IntentPredictionConfiguration where Intent: AppIntent {
    let keyPaths: [PartialKeyPath<Intent>]
    let displayRepresentation: (Intent) -> DisplayRepresentation

    init(keyPaths: [PartialKeyPath<Intent>], displayRepresentation: @escaping (Intent) -> DisplayRepresentation) {
        self.keyPaths = keyPaths
        self.displayRepresentation = displayRepresentation
    }

    public init(displayRepresentation: @escaping () -> DisplayRepresentation) where T == () {
        self.init(keyPaths: []) { _ in displayRepresentation() }
    }
}

public struct TupleIntentPrediction<Intent, T>: IntentPredictionConfiguration where Intent: AppIntent {
    let predictions: T

    init(_ predictions: T) { self.predictions = predictions }
}

@resultBuilder
public enum IntentPredictionsBuilder<Intent> where Intent: AppIntent {
    public static func buildExpression<A0>(_ expression: A0) -> A0 where Intent == A0.Intent, A0: IntentPredictionConfiguration { expression }
    public static func buildBlock<A0>(_ block: A0) -> A0 where Intent == A0.Intent, A0: IntentPredictionConfiguration { block }
}

// MARK: - Intents that took another's place

public struct IntentDeprecation<ReplacementIntent> where ReplacementIntent: AppIntent {
    public var message: LocalizedStringResource
    public var replacedBy: ReplacementIntent.Type?

    public init(message: LocalizedStringResource, replacedBy: ReplacementIntent.Type?) {
        self.message = message
        self.replacedBy = replacedBy
    }

    public init(message: LocalizedStringResource) where ReplacementIntent == Never {
        self.init(message: message, replacedBy: ReplacementIntent.self)
    }

    public init(replacedBy: ReplacementIntent.Type) {
        self.init(message: "Deprecated", replacedBy: replacedBy)
    }
}

public protocol DeprecatedAppIntent: AppIntent {
    associatedtype ReplacementIntent: AppIntent = Never
    static var deprecation: IntentDeprecation<ReplacementIntent> { get }
}

extension DeprecatedAppIntent {
    public static var deprecation: IntentDeprecation<Never> { IntentDeprecation(message: "Deprecated") }
}

/// An intent that was a SiriKit one, and answers to that one's name.
public protocol CustomIntentMigratedAppIntent: AppIntent {
    static var intentClassName: String { get }
}

extension CustomIntentMigratedAppIntent {
    public static var persistentIdentifier: String { intentClassName }
}

// MARK: - Intents with a place in the system

/// An intent that only holds a configuration is never performed.
@available(macOS 14.0, iOS 17.0, watchOS 10.0, *)
public protocol WidgetConfigurationIntent: AppIntent {
    associatedtype NeverResult where NeverResult == Never
}

extension WidgetConfigurationIntent {
    public func perform() async throws -> NeverResult { fatalError("\(Self.self) only configures a widget") }
}

@available(macOS 26.0, iOS 18.0, watchOS 26.0, *)
public protocol ControlConfigurationIntent: AppIntent {
    associatedtype NeverResult where NeverResult == Never
}

extension ControlConfigurationIntent {
    public func perform() async throws -> NeverResult { fatalError("\(Self.self) only configures a control") }
}

public protocol AudioRecordingIntent: SystemIntent {}
public protocol AudioStartingIntent: SystemIntent {}
public protocol PauseWorkoutIntent: SystemIntent {}
public protocol ResumeWorkoutIntent: SystemIntent {}

public protocol StartWorkoutIntent: InstanceDisplayRepresentable, SystemIntent {
    associatedtype WorkoutStyle: AppValue
    var workoutStyle: WorkoutStyle { get set }
    static var suggestedWorkouts: [Self] { get }
}

extension StartWorkoutIntent {
    public static var openAppWhenRun: Bool { true }
    public static func invalidateSuggestedWorkouts() { AppIntentsSystemServices.recordUnavailable("Workouts") }

    public init(style: WorkoutStyle) {
        self.init()
        workoutStyle = style
    }
}

/// One progress for each intent, for as long as it is around: an intent is a value, so it is
/// told apart by its parameters' storage.
public protocol ProgressReportingIntent: AppIntent {}

extension ProgressReportingIntent {
    public var progress: Progress { AttachedObjects.object(of: self, make: { Progress(totalUnitCount: -1) }) }
}

public protocol UndoableIntent: SystemIntent {}

extension UndoableIntent {
    @MainActor public var undoManager: UndoManager? { AttachedObjects.object(of: self, make: { UndoManager() }) }
}

/// Objects an intent has besides its parameters. An intent with parameters has its own, kept
/// with the first parameter's storage; those without any share one for each type.
private enum AttachedObjects {
    private static let lock = NSRecursiveLock()
    nonisolated(unsafe) private static let byParameter = NSMapTable<AnyObject, NSMutableDictionary>.weakToStrongObjects()
    nonisolated(unsafe) private static var byType: [ObjectIdentifier: NSMutableDictionary] = [:]

    static func object<Intent: AppIntent, Object: AnyObject>(of intent: Intent, make: () -> Object) -> Object {
        lock.withLock {
            let objects: NSMutableDictionary
            if let parameter = Mirror(reflecting: intent).children.lazy.compactMap({ $0.value as? any _AnyParameter }).first {
                let key = parameter as AnyObject
                objects = byParameter.object(forKey: key) ?? NSMutableDictionary()
                byParameter.setObject(objects, forKey: key)
            } else {
                objects = byType[ObjectIdentifier(Intent.self)] ?? NSMutableDictionary()
                byType[ObjectIdentifier(Intent.self)] = objects
            }
            let name = String(describing: Object.self) as NSString
            if let object = objects[name] as? Object { return object }
            let object = make()
            objects[name] = object
            return object
        }
    }
}

// MARK: - Focus filters

public struct FocusFilterAppContext {
    public let notificationFilterPredicate: NSPredicate?
    public let targetContentIdentifierPrefix: String?

    public init(notificationFilterPredicate: NSPredicate? = nil) {
        self.init(notificationFilterPredicate: notificationFilterPredicate, targetContentIdentifierPrefix: nil)
    }

    public init(notificationFilterPredicate: NSPredicate? = nil, targetContentIdentifierPrefix: String? = nil) {
        self.notificationFilterPredicate = notificationFilterPredicate
        self.targetContentIdentifierPrefix = targetContentIdentifierPrefix
    }
}

public struct FocusFilterSuggestionContext {}

public enum SetFocusFilterIntentError: LocalizedError, Hashable {
    case notFound
    case missingParameterValue
}

public protocol SetFocusFilterIntent: AppIntent, InstanceDisplayRepresentable {
    var appContext: FocusFilterAppContext { get }
    static func suggestedFocusFilters(for context: FocusFilterSuggestionContext) async -> [Self]
}

extension SetFocusFilterIntent {
    public var appContext: FocusFilterAppContext { FocusFilterAppContext() }
    public static func suggestedFocusFilters(for context: FocusFilterSuggestionContext) async -> [Self] { [] }
    public static func invalidateFocusFilterAppContext() { AppIntentsSystemServices.recordUnavailable("Focus") }

    /// The filter of the Focus that is on. Finch has no Focus, so none is ever found.
    public static var current: Self {
        get async throws { throw SetFocusFilterIntentError.notFound }
    }
}

// MARK: - Video

public enum VideoCategory: String, AppEnum {
    case movies
    case tv
    case freeform

    public static var typeDisplayRepresentation: TypeDisplayRepresentation = "Video Category"
    public static var caseDisplayRepresentations: [VideoCategory: DisplayRepresentation] = [
        .movies: "Movies", .tv: "TV", .freeform: "Freeform",
    ]
}

public protocol PlayVideoIntent: SystemIntent {
    static var supportedCategories: [VideoCategory] { get }
    var term: String { get set }
}

extension PlayVideoIntent {
    public static var openAppWhenRun: Bool { true }
}

// MARK: - URLs

public protocol URLRepresentableEnum: AppEnum, CustomURLRepresentationParameterConvertible {
    static var urlRepresentation: URLRepresentation { get }
}

extension URLRepresentableEnum {
    public typealias URLRepresentation = EnumURLRepresentation<Self>
    public var urlRepresentation: URL? { Self.urlRepresentation.url(for: self) }
    public var urlRepresentationParameter: String? { String(rawValue) }
}

/// One address for all of an enum's cases, or one for each.
public struct EnumURLRepresentation<Enum>: ExpressibleByStringInterpolation where Enum: AppEnum {
    private let common: [StringInterpolation.Piece]
    private let single: [Enum: EnumSingleURLRepresentation]

    public init(_ value: String) { self.init(stringLiteral: value) }

    public init(stringLiteral value: String) {
        common = [.text(value)]
        single = [:]
    }

    public init(stringInterpolation: StringInterpolation) {
        common = stringInterpolation.pieces
        single = [:]
    }

    public init(_ urlRepresentations: [Enum: EnumSingleURLRepresentation]) {
        common = []
        single = urlRepresentations
    }

    func url(for value: Enum) -> URL? {
        let pieces = single[value]?.pieces ?? common
        guard !pieces.isEmpty else { return nil }
        return URL(string: pieces.map { $0.text(for: value) }.joined())
    }

    public struct EnumSingleURLRepresentation: ExpressibleByStringInterpolation {
        public typealias StringInterpolation = EnumURLRepresentation<Enum>.StringInterpolation
        fileprivate let pieces: [StringInterpolation.Piece]

        public init(stringLiteral value: String) { pieces = [.text(value)] }
        public init(stringInterpolation: StringInterpolation) { pieces = stringInterpolation.pieces }
    }

    public struct StringInterpolation: StringInterpolationProtocol {
        public typealias StringLiteralType = String

        public enum Token: Hashable {
            case rawValue
        }

        fileprivate enum Piece {
            case text(String)
            case rawValue
            case value(Enum)

            func text(for value: Enum) -> String {
                switch self {
                case .text(let text): text
                case .rawValue: Self.escaped(value)
                case .value(let other): Self.escaped(other)
                }
            }

            private static func escaped(_ value: Enum) -> String {
                let raw = String(value.rawValue)
                return raw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? raw
            }
        }

        fileprivate var pieces: [Piece] = []

        public init(literalCapacity: Int, interpolationCount: Int) {}
        public mutating func appendLiteral(_ literal: String) { pieces.append(.text(literal)) }
        public mutating func appendInterpolation(_ subject: Enum) { pieces.append(.value(subject)) }
        public mutating func appendInterpolation(_ subject: Token) { pieces.append(.rawValue) }
    }
}

public struct OpenURLIntent: SystemIntent, URLRepresentableIntent {
    public static var title: LocalizedStringResource = "Open URL"
    public static var urlRepresentation: URLRepresentation { URLRepresentation { $0.url } }

    @IntentParameter<URL>(title: "URL") public var url: URL

    public init() {}
    public init(_ url: URL) { self.url = url }

    public init(urlRepresentable: some URLRepresentableEnum) throws {
        guard let url = urlRepresentable.urlRepresentation else { throw URLError(.badURL) }
        self.url = url
    }

    public init(urlRepresentable: some URLRepresentableEntity) async throws {
        guard let url = await urlRepresentable.urlRepresentation else { throw URLError(.badURL) }
        self.url = url
    }
}

extension URLRepresentableIntent where Self: OpenIntent, Self.Value: URLRepresentableEnum {
    public static var urlRepresentation: URLRepresentation { URLRepresentation { $0.target.urlRepresentation } }

    public func perform() async throws -> Never {
        AppIntentsSystemServices.recordUnavailable("Universal links")
        throw AppIntentError(customDescription: "Opening a URL requires the unavailable system service.")
    }
}
