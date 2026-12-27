// SPDX-License-Identifier: MIT OR Apache-2.0
//
// An app's intents outside the app: the extension that holds them, and when a widget's are of use.

public import ExtensionFoundation
public import Foundation
public import RelevanceKit

// MARK: - The app intents extension

@available(macOS 13.0, *)
public protocol AppIntentsExtension: AppExtension {}

@available(macOS 13.0, *)
extension AppIntentsExtension {
    public var configuration: some AppExtensionConfiguration { ExtensionConnectionHandler() }
}

/// (it takes the connections; nothing on Finch connects to run intents yet)
private struct ExtensionConnectionHandler: AppExtensionConfiguration {
    nonisolated func accept(connection: NSXPCConnection) -> Bool { true }
}

// MARK: - Relevant intents

/// A widget's configuration, and when the widget is of use with it.
@available(macOS 14.0, *)
public struct RelevantIntent {
    let intent: any AppIntent
    let widgetKind: String
    let context: RelevantContext

    public init<IntentType>(_ intent: IntentType, widgetKind: String, relevance: RelevantContext)
        where IntentType: WidgetConfigurationIntent {
        self.intent = intent
        self.widgetKind = widgetKind
        context = relevance
    }
}

@available(macOS 14.0, *)
extension RelevantIntent: CustomDebugStringConvertible {
    public var debugDescription: String { "{\(intent) \(widgetKind): \(context)}" }
}

@available(macOS 14.0, *)
final public class RelevantIntentManager {
    nonisolated(unsafe) public static let shared = RelevantIntentManager()

    init() {}

    /// Takes the place of what was relevant before. (Nothing suggests widgets by it.)
    final public func updateRelevantIntents(_ relevantIntents: [RelevantIntent]) async throws {
        if !relevantIntents.isEmpty { AppIntentsSystemServices.recordUnavailable("Relevant intents") }
    }
}
