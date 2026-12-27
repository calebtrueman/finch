// SPDX-License-Identifier: MIT OR Apache-2.0
//
// What an intent's perform() gives back: a value, words, and what comes next (another intent,
// a snippet, the action button's next press).

public import Foundation

public struct _SnippetViewContainer {}
public struct _SnippetIntentContainer {}

public protocol ShowsSnippetView: IntentResult where Snippet == _SnippetViewContainer {}
public protocol ShowsSnippetIntent: IntentResult where Snippet == _SnippetIntentContainer {}

/// A result's value and any dialog or follow-up intent, kept together for the caller.
public struct IntentResultContainer<Value: _IntentValue, OpensAppIntent: AppIntent, Snippet, Dialog>: IntentResult, @unchecked Sendable {
    public var value: Value?
    public var dialog: IntentDialog?
    public var opensIntent: OpensAppIntent?
    public var activityIdentifier: String?
    /// The intent to run next: for the system, as on macOS opensIntent doesn't give it back
    var nextIntent: (any AppIntent)?
    var snippetIntent: (any SnippetIntent)?
    var actionButtonIntent: (any AppIntent)?

    public init(value: Value? = nil, dialog: IntentDialog? = nil, opensIntent: OpensAppIntent? = nil,
                activityIdentifier: String? = nil) {
        self.value = value
        self.dialog = dialog
        self.opensIntent = opensIntent
        self.activityIdentifier = activityIdentifier
    }

    init(value: Value? = nil, dialog: IntentDialog? = nil, next: (any AppIntent)?, snippet: (any SnippetIntent)? = nil,
         actionButton: (any AppIntent)? = nil, activityIdentifier: String? = nil) {
        self.init(value: value, dialog: dialog, activityIdentifier: activityIdentifier)
        nextIntent = next
        snippetIntent = snippet
        actionButtonIntent = actionButton
    }
}

extension IntentResultContainer: ReturnsValue {}
extension IntentResultContainer: OpensIntent {}
extension IntentResultContainer: ProvidesDialog where Dialog == IntentDialog {}
extension IntentResultContainer: ShowsSnippetView where Snippet == _SnippetViewContainer {}
extension IntentResultContainer: ShowsSnippetIntent where Snippet == _SnippetIntentContainer {}

extension IntentResult {
    public static func result() -> Self
    where Self == IntentResultContainer<Never, Never, Never, Never> {
        IntentResultContainer()
    }

    public static func result(dialog: IntentDialog) -> Self
    where Self == IntentResultContainer<Never, Never, Never, IntentDialog> {
        IntentResultContainer(dialog: dialog)
    }

    @_disfavoredOverload
    public static func result<OpensAppIntent>(opensIntent: OpensAppIntent) -> Self
    where Self == IntentResultContainer<Never, OpensAppIntent, Never, Never>, OpensAppIntent: AppIntent {
        IntentResultContainer(next: opensIntent)
    }

    @_disfavoredOverload
    public static func result<OpensAppIntent>(opensIntent: OpensAppIntent, dialog: IntentDialog) -> Self
    where Self == IntentResultContainer<Never, OpensAppIntent, Never, IntentDialog>, OpensAppIntent: AppIntent {
        IntentResultContainer(dialog: dialog, next: opensIntent)
    }

    public static func result(opensIntent: some AppIntent) -> Self
    where Self == IntentResultContainer<Never, Never, Never, Never> {
        IntentResultContainer(next: opensIntent)
    }

    public static func result(opensIntent: some AppIntent, dialog: IntentDialog) -> Self
    where Self == IntentResultContainer<Never, Never, Never, IntentDialog> {
        IntentResultContainer(dialog: dialog, next: opensIntent)
    }

    public static func result<Value>(value: Value) -> Self
    where Self == IntentResultContainer<Value, Never, Never, Never>, Value: _IntentValue {
        IntentResultContainer(value: value)
    }

    public static func result<Value>(value: Value, dialog: IntentDialog) -> Self
    where Self == IntentResultContainer<Value, Never, Never, IntentDialog>, Value: _IntentValue {
        IntentResultContainer(value: value, dialog: dialog)
    }

    @_disfavoredOverload
    public static func result<Value, OpensAppIntent>(value: Value, opensIntent: OpensAppIntent) -> Self
    where Self == IntentResultContainer<Value, OpensAppIntent, Never, Never>, Value: _IntentValue, OpensAppIntent: AppIntent {
        IntentResultContainer(value: value, next: opensIntent)
    }

    @_disfavoredOverload
    public static func result<Value, OpensAppIntent>(value: Value, opensIntent: OpensAppIntent, dialog: IntentDialog) -> Self
    where Self == IntentResultContainer<Value, OpensAppIntent, Never, IntentDialog>, Value: _IntentValue, OpensAppIntent: AppIntent {
        IntentResultContainer(value: value, dialog: dialog, next: opensIntent)
    }

    public static func result<Value>(value: Value, opensIntent: some AppIntent) -> Self
    where Self == IntentResultContainer<Value, Never, Never, Never>, Value: _IntentValue {
        IntentResultContainer(value: value, next: opensIntent)
    }

    public static func result<Value>(value: Value, opensIntent: some AppIntent, dialog: IntentDialog) -> Self
    where Self == IntentResultContainer<Value, Never, Never, IntentDialog>, Value: _IntentValue {
        IntentResultContainer(value: value, dialog: dialog, next: opensIntent)
    }
}

@available(macOS 26.0, iOS 26.0, watchOS 26.0, tvOS 26.0, visionOS 26.0, *)
extension IntentResult {
    public static func result(snippetIntent: some SnippetIntent = EmptySnippetIntent()) -> Self
    where Self == IntentResultContainer<Never, Never, _SnippetIntentContainer, Never> {
        IntentResultContainer(next: nil, snippet: snippetIntent)
    }

    public static func result(dialog: IntentDialog, snippetIntent: some SnippetIntent = EmptySnippetIntent()) -> Self
    where Self == IntentResultContainer<Never, Never, _SnippetIntentContainer, IntentDialog> {
        IntentResultContainer(dialog: dialog, next: nil, snippet: snippetIntent)
    }

    public static func result(opensIntent: some AppIntent, snippetIntent: some SnippetIntent = EmptySnippetIntent()) -> Self
    where Self == IntentResultContainer<Never, Never, _SnippetIntentContainer, Never> {
        IntentResultContainer(next: opensIntent, snippet: snippetIntent)
    }

    public static func result(opensIntent: some AppIntent, dialog: IntentDialog, snippetIntent: some SnippetIntent = EmptySnippetIntent()) -> Self
    where Self == IntentResultContainer<Never, Never, _SnippetIntentContainer, IntentDialog> {
        IntentResultContainer(dialog: dialog, next: opensIntent, snippet: snippetIntent)
    }

    public static func result<Value>(value: Value, snippetIntent: some SnippetIntent = EmptySnippetIntent()) -> Self
    where Self == IntentResultContainer<Value, Never, _SnippetIntentContainer, Never>, Value: _IntentValue {
        IntentResultContainer(value: value, next: nil, snippet: snippetIntent)
    }

    public static func result<Value>(value: Value, dialog: IntentDialog, snippetIntent: some SnippetIntent = EmptySnippetIntent()) -> Self
    where Self == IntentResultContainer<Value, Never, _SnippetIntentContainer, IntentDialog>, Value: _IntentValue {
        IntentResultContainer(value: value, dialog: dialog, next: nil, snippet: snippetIntent)
    }

    public static func result<Value>(value: Value, opensIntent: some AppIntent, snippetIntent: some SnippetIntent = EmptySnippetIntent()) -> Self
    where Self == IntentResultContainer<Value, Never, _SnippetIntentContainer, Never>, Value: _IntentValue {
        IntentResultContainer(value: value, next: opensIntent, snippet: snippetIntent)
    }

    public static func result<Value>(value: Value, opensIntent: some AppIntent, dialog: IntentDialog, snippetIntent: some SnippetIntent = EmptySnippetIntent()) -> Self
    where Self == IntentResultContainer<Value, Never, _SnippetIntentContainer, IntentDialog>, Value: _IntentValue {
        IntentResultContainer(value: value, dialog: dialog, next: opensIntent, snippet: snippetIntent)
    }
}

extension IntentResult {
    public static func result<Intent>(actionButtonIntent: Intent) -> Self
    where Self == IntentResultContainer<Never, Never, Never, Never>, Intent: AppIntent {
        IntentResultContainer(next: nil, actionButton: actionButtonIntent)
    }

    public static func result<Intent>(actionButtonIntent: Intent, dialog: IntentDialog) -> Self
    where Self == IntentResultContainer<Never, Never, Never, IntentDialog>, Intent: AppIntent {
        IntentResultContainer(dialog: dialog, next: nil, actionButton: actionButtonIntent)
    }

    public static func result<Value, Intent>(value: Value, actionButtonIntent: Intent) -> Self
    where Self == IntentResultContainer<Value, Never, Never, Never>, Value: _IntentValue, Intent: AppIntent {
        IntentResultContainer(value: value, next: nil, actionButton: actionButtonIntent)
    }

    public static func result<Value, Intent>(value: Value, actionButtonIntent: Intent, dialog: IntentDialog) -> Self
    where Self == IntentResultContainer<Value, Never, Never, IntentDialog>, Value: _IntentValue, Intent: AppIntent {
        IntentResultContainer(value: value, dialog: dialog, next: nil, actionButton: actionButtonIntent)
    }

    public static func result<Intent>(actionButtonIntent: Intent, activityIdentifier: String) -> Self
    where Self == IntentResultContainer<Never, Never, Never, Never>, Intent: AppIntent {
        IntentResultContainer(next: nil, actionButton: actionButtonIntent, activityIdentifier: activityIdentifier)
    }

    public static func result<Intent>(actionButtonIntent: Intent, activityIdentifier: String, dialog: IntentDialog) -> Self
    where Self == IntentResultContainer<Never, Never, Never, IntentDialog>, Intent: AppIntent {
        IntentResultContainer(dialog: dialog, next: nil, actionButton: actionButtonIntent, activityIdentifier: activityIdentifier)
    }

    public static func result<Value, Intent>(value: Value, actionButtonIntent: Intent, activityIdentifier: String) -> Self
    where Self == IntentResultContainer<Value, Never, Never, Never>, Value: _IntentValue, Intent: AppIntent {
        IntentResultContainer(value: value, next: nil, actionButton: actionButtonIntent, activityIdentifier: activityIdentifier)
    }

    public static func result<Value, Intent>(value: Value, actionButtonIntent: Intent, activityIdentifier: String, dialog: IntentDialog) -> Self
    where Self == IntentResultContainer<Value, Never, Never, IntentDialog>, Value: _IntentValue, Intent: AppIntent {
        IntentResultContainer(value: value, dialog: dialog, next: nil, actionButton: actionButtonIntent, activityIdentifier: activityIdentifier)
    }
}

// MARK: - Snippets

/// An intent whose result is a view, shown and refreshed in place.
@available(macOS 26.0, iOS 26.0, watchOS 26.0, tvOS 26.0, visionOS 26.0, *)
public protocol SnippetIntent: AppIntent where PerformResult: ShowsSnippetView {}

extension SnippetIntent {
    /// Finch shows no snippets outside the app yet, so there is none to reload.
    public static func reload() { AppIntentsSystemServices.recordUnavailable("Snippets") }
}

@available(macOS 26.0, iOS 26.0, watchOS 26.0, tvOS 26.0, visionOS 26.0, *)
public struct EmptySnippetIntent: SnippetIntent {
    public static var title: LocalizedStringResource = ""
    public static var isDiscoverable = false

    public init() {}

    public func perform() async throws -> some ShowsSnippetView {
        IntentResultContainer<Never, Never, _SnippetViewContainer, Never>()
    }
}
