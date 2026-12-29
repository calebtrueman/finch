// SPDX-License-Identifier: MIT OR Apache-2.0
//
// SwiftData in views, to Apple's interface: the environment's model context, and Query, which
// fetches from it and updates the views that read it when what it finds may have changed: in the
// context, by a save of another context, or by anything else that wrote to the store.

public import Foundation
import Combine
@_exported public import Observation
@_exported public import SwiftData
import os
@_spi(SwiftData)
public import SwiftUI

// MARK: - The context

private struct ModelContextKey: EnvironmentKey {
    // (nothing is in its schema: queries in it find nothing)
    nonisolated(unsafe) static let defaultValue: ModelContext = {
        do { return ModelContext(try ModelContainer(for: Schema([]), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])) }
        catch { fatalError("The default model context can't be made: \(error)") }
    }()
}

extension EnvironmentValues {
    @available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *)
    public var modelContext: ModelContext {
        get { self[ModelContextKey.self] }
        set { self[ModelContextKey.self] = newValue }
    }
}

@available(swift 5.9)
@available(macOS 14, iOS 17, tvOS 17, watchOS 10, *)
extension ModelContext {
    public var debugDescription: String { "SwiftData.ModelContext" }
}

@_silgen_name("_FinchWatchModelContext")
private func watch(_ context: ModelContext, _ change: @escaping @Sendable () -> Void) -> AnyObject

private let log = Logger(subsystem: "org.finch.swiftdata", category: "SwiftUI")

// MARK: - Query

/// What a query was made with. A view that is made again has another.
private final class QueryRequest<Element: PersistentModel>: @unchecked Sendable {
    let descriptor: FetchDescriptor<Element>
    let transaction: Transaction?

    init(_ descriptor: FetchDescriptor<Element>, _ transaction: Transaction?) {
        self.descriptor = descriptor
        self.transaction = transaction
    }
}

/// Whether some query is fetching: a view is being updated then, and is told of nothing.
@MainActor private var isFetching = false

@MainActor
private final class QueryResults<Element: PersistentModel>: ObservableObject {
    nonisolated let objectWillChange = ObservableObjectPublisher()
    private(set) var models: [Element] = []
    private(set) var error: (any Error)?
    private var request: QueryRequest<Element>?
    private var context: ModelContext?
    private var watcher: AnyObject?
    private var isOld = true

    nonisolated init() {}

    func update(_ request: QueryRequest<Element>, in context: ModelContext) {
        if self.context !== context {
            self.context = context
            watcher = watch(context) { [weak self] in
                if Thread.isMainThread {
                    MainActor.assumeIsolated { self?.change() }
                } else {
                    DispatchQueue.main.async { self?.change() }
                }
            }
            isOld = true
        }
        guard isOld || self.request !== request else { return }
        self.request = request
        isOld = false
        let wasFetching = isFetching
        isFetching = true
        defer { isFetching = wasFetching }
        if context === ModelContextKey.defaultValue {
            log.error("A query needs a model context in the view's environment: set one with modelContext(_:) or modelContainer(_:)")
            (models, error) = ([], SwiftDataError.missingModelContext)
            return
        }
        do {
            (models, error) = (try context.fetch(request.descriptor), nil)
        } catch {
            log.error("A query failed: \(String(describing: error))")
            (models, self.error) = ([], error)
        }
    }

    private func change() {
        if isFetching {
            DispatchQueue.main.async { self.change() }
            return
        }
        isOld = true
        if let transaction = request?.transaction {
            withTransaction(transaction) { objectWillChange.send() }
        } else {
            objectWillChange.send()
        }
    }
}

@available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *)
@preconcurrency
@MainActor
public struct Query<Element, Result>: DynamicProperty where Element: PersistentModel {
    @Environment(\.modelContext) private var context
    @StateObject private var results = QueryResults<Element>()
    private let request: QueryRequest<Element>

    @MainActor @preconcurrency public var modelContext: ModelContext { context }
    @MainActor @preconcurrency public var fetchError: (any Error)? { results.error }
    // (every query's result is an array of its models)
    @MainActor @preconcurrency public var wrappedValue: Result { results.models as! Result }

    nonisolated public func update() {
        MainActor.assumeIsolated { results.update(request, in: context) }
    }

    @MainActor @preconcurrency
    public init<Value>(filter: Predicate<Element>? = nil, sort keyPath: KeyPath<Element, Value>, order: SortOrder = .forward, animation: Animation) where Result == [Element], Value: Comparable {
        self.init(FetchDescriptor(predicate: filter, sortBy: [SortDescriptor(keyPath, order: order)]), animation: animation)
    }

    @MainActor @preconcurrency
    public init<Value>(filter: Predicate<Element>? = nil, sort keyPath: KeyPath<Element, Value?>, order: SortOrder = .forward, animation: Animation) where Result == [Element], Value: Comparable {
        self.init(FetchDescriptor(predicate: filter, sortBy: [SortDescriptor(keyPath, order: order)]), animation: animation)
    }

    @MainActor @preconcurrency
    public init<Value>(filter: Predicate<Element>? = nil, sort keyPath: KeyPath<Element, Value>, order: SortOrder = .forward, transaction: Transaction? = nil) where Result == [Element], Value: Comparable {
        self.init(FetchDescriptor(predicate: filter, sortBy: [SortDescriptor(keyPath, order: order)]), transaction: transaction)
    }

    @MainActor @preconcurrency
    public init<Value>(filter: Predicate<Element>? = nil, sort keyPath: KeyPath<Element, Value?>, order: SortOrder = .forward, transaction: Transaction? = nil) where Result == [Element], Value: Comparable {
        self.init(FetchDescriptor(predicate: filter, sortBy: [SortDescriptor(keyPath, order: order)]), transaction: transaction)
    }

    @MainActor @preconcurrency
    public init(filter: Predicate<Element>? = nil, sort descriptors: [SortDescriptor<Element>] = [], animation: Animation) where Result == [Element] {
        self.init(FetchDescriptor(predicate: filter, sortBy: descriptors), animation: animation)
    }

    @MainActor @preconcurrency
    public init(filter: Predicate<Element>? = nil, sort descriptors: [SortDescriptor<Element>] = [], transaction: Transaction? = nil) where Result == [Element] {
        self.init(FetchDescriptor(predicate: filter, sortBy: descriptors), transaction: transaction)
    }

    @MainActor @preconcurrency
    public init(_ descriptor: FetchDescriptor<Element>, transaction: Transaction? = nil) where Result == [Element] {
        request = QueryRequest(descriptor, transaction)
    }

    @MainActor @preconcurrency
    public init(_ descriptor: FetchDescriptor<Element>, animation: Animation) where Result == [Element] {
        self.init(descriptor, transaction: Transaction(animation: animation))
    }
}

@available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *)
extension Query: @unchecked Sendable {}

// MARK: - Identifiers in defaults

private func identifier(_ store: UserDefaults, _ key: String) -> PersistentIdentifier? {
    store.data(forKey: key).flatMap { try? JSONDecoder().decode(PersistentIdentifier.self, from: $0) }
}

private func setIdentifier(_ store: UserDefaults, _ key: String, _ value: PersistentIdentifier?) {
    if let data = value.flatMap({ try? JSONEncoder().encode($0) }) {
        store.set(data, forKey: key)
    } else {
        store.removeObject(forKey: key)
    }
}

extension AppStorage {
    @available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *)
    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value == PersistentIdentifier {
        self.init(key: key, store: store, defaultValue: wrappedValue, read: identifier, write: { setIdentifier($0, $1, $2) })
    }

    @available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *)
    public init(_ key: String, store: UserDefaults? = nil) where Value == PersistentIdentifier? {
        self.init(key: key, store: store, defaultValue: nil, read: { .some(identifier($0, $1)) }, write: setIdentifier)
    }
}

extension SceneStorage {
    @available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *)
    public init(wrappedValue: Value, _ key: String) where Value == PersistentIdentifier {
        self.init(key: key, defaultValue: wrappedValue, read: identifier, write: { setIdentifier($0, $1, $2) })
    }

    @available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *)
    public init(_ key: String) where Value == PersistentIdentifier? {
        self.init(key: key, defaultValue: nil, read: { .some(identifier($0, $1)) }, write: setIdentifier)
    }
}
