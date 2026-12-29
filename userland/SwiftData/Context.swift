// SPDX-License-Identifier: MIT OR Apache-2.0
//
// A context: the models it has, by their identifiers, each once; what changed of them since they
// were loaded, which is saved to their stores, rolled back or undone; and fetches, which take what
// isn't saved yet into account. What is saved is what is in the stores for every other context.

import CoreData
import Foundation

public class ModelContext: Equatable, SendableMetatype {
    public var author: String? {
        get { editingState.author }
        set { editingState.author = newValue }
    }

    public var undoManager: UndoManager? {
        didSet { touched = [:] }
    }

    public var editingState = EditingState()
    public private(set) var container: ModelContainer
    public var autosaveEnabled = true {
        didSet { if autosaveEnabled { scheduleAutosave() } }
    }

    /// The models of the context, and of them those that have something to save, as they came.
    private var states: [PersistentIdentifier: _ModelState] = [:]
    private var pending: [ObjectIdentifier: _ModelState] = [:]
    private var count = 0
    /// Deleted models that those related to them don't know of yet.
    private var deletions: [_ModelState] = []
    private var autosave: Timer?
    private var willProcess = false
    private var isAnnounced = false

    /// What the models that changed since the last time had before, for an undo.
    private struct Before { var state: _ModelState, contents: _ModelState.Contents, saves: Int }
    private var touched: [ObjectIdentifier: Before] = [:]

    public init(_ container: ModelContainer) {
        self.container = container
        container.stores.forEach { $0.initialize(editingState) }
        _Closing.contexts { $0.append(_Closing.Weak(self)) }
    }

    deinit {
        autosave?.invalidate()
        container.stores.forEach { $0.invalidate(editingState) }
        // (states hold those they are related to)
        for state in states.values { (state.contents.links, state.saved.links, state.related) = ([:], [:], nil) }
    }

    public static func == (lhs: ModelContext, rhs: ModelContext) -> Bool { lhs === rhs }

    public static let willSave = Notification.Name("ModelContextWillSave")
    public static let didSave = Notification.Name("ModelContextDidSave")

    public enum NotificationKey: String {
        case queryGeneration = "newQueryGeneration"
        case invalidatedAllIdentifiers = "invalidatedAll"
        case insertedIdentifiers = "inserted"
        case updatedIdentifiers = "updated"
        case deletedIdentifiers = "deleted"
    }

    // MARK: What there is to save

    private func pending(_ phase: _ModelState.Phase) -> [_ModelState] {
        processDeletions()
        return pending.values.filter { $0.contents.phase == phase }.sorted { $0.order < $1.order }
    }

    public var insertedModelsArray: [any PersistentModel] { pending(.inserted).map(\.model) }
    public var changedModelsArray: [any PersistentModel] { pending(.registered).map(\.model) }
    public var deletedModelsArray: [any PersistentModel] { pending(.deleted).map(\.model) }
    public var hasChanges: Bool { !pending.isEmpty }

    /// Called before anything of a model changes.
    func willChange(_ state: _ModelState) {
        guard undoManager != nil, touched[ObjectIdentifier(state)] == nil else { return }
        touched[ObjectIdentifier(state)] = Before(state: state, contents: state.contents, saves: state.saves)
        scheduleProcessing()
    }

    func didChange(_ state: _ModelState) {
        if state.contents.isPending {
            if pending.updateValue(state, forKey: ObjectIdentifier(state)) == nil {
                count += 1
                state.order = count
            }
            if state.pendingModel == nil { state.pendingModel = state.model }
        } else {
            pending[ObjectIdentifier(state)] = nil
            state.pendingModel = nil
        }
        announce()
        scheduleAutosave()
    }

    /// Tells those that show the context's models that they may be others now: once, until something is fetched again.
    private func announce() {
        guard !isAnnounced else { return }
        isAnnounced = true
        NotificationCenter.default.post(name: _Watch.changed, object: self)
    }

    private func scheduleProcessing() {
        guard !willProcess, Thread.isMainThread else { return }
        willProcess = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            self?.willProcess = false
            self?.processPendingChanges()
        }
    }

    private func scheduleAutosave() {
        guard autosaveEnabled, autosave == nil, !pending.isEmpty else { return }
        let timer = Timer(timeInterval: 14.5, repeats: false) { [weak self] _ in self?.saveAutomatically() }
        autosave = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func saveAutomatically() {
        autosave?.invalidate()
        autosave = nil
        if autosaveEnabled, hasChanges { try? save() }
    }

    // MARK: Models

    func state(for id: PersistentIdentifier) -> _ModelState {
        if let state = states[id] { return state }
        guard let type = container.schema.type(named: id.entityName) else { fatalError("There is no model named \(id.entityName) in the container's schema") }
        let state = _ModelState(type, id: id)
        state.isLoaded = false
        register(state, .registered)
        state.saved = state.contents
        return state
    }

    private func register(_ state: _ModelState, _ phase: _ModelState.Phase) {
        states[state.id] = state
        state.contents.phase = phase
        state.context = self
        state.ownContext()
    }

    /// Has a state for what a store has. One that the context has already gets what is in the store
    /// now, unless something of it isn't saved.
    private func state(_ snapshot: DefaultSnapshot) -> _ModelState {
        let state = state(for: snapshot.persistentIdentifier)
        if !state.isLoaded || state.contents.phase == .registered && !state.contents.isPending { state.fill(snapshot) }
        return state
    }

    func stateForEvaluation(_ snapshot: DefaultSnapshot) -> _ModelState { state(snapshot) }

    func load(_ state: _ModelState) {
        guard let snapshot = try? container.store(for: state.id)?.load(state.id, state.type, editingState) else {
            state.isLoaded = false
            fatalError("This model instance was invalidated because its backing data could no longer be found the store. \(state.id)")
        }
        state.fill(snapshot)
    }

    public func model(for persistentModelID: PersistentIdentifier) -> any PersistentModel { state(for: persistentModelID).model }

    public func registeredModel<T>(for persistentModelID: PersistentIdentifier) -> T? where T: PersistentModel {
        states[persistentModelID].flatMap { $0.contents.phase == .gone ? nil : $0.model as? T }
    }

    public func insert<T>(_ model: T) where T: PersistentModel {
        guard let state = _state(of: model) else { return }
        insert(state)
    }

    func insert(_ state: _ModelState) {
        if let other = state.context, other !== self {
            fatalError("attempting to relate model - \(state.id) with model context - \(self) to destination model with a different context - \(other)")
        }
        switch state.contents.phase {
        case .registered, .inserted: return
        case .deleted:
            willChange(state)
            deletions.removeAll { $0 === state }
            state.contents.phase = .registered
        case .alone, .gone:
            state.context = self
            willChange(state)
            if !state.id.isTemporary { state.id = PersistentIdentifier(temporary: state.entityName) }
            register(state, .inserted)
            state.joinLinks()
        }
        didChange(state)
    }

    public func delete<T>(_ model: T) where T: PersistentModel {
        guard let state = _state(of: model), state.context === self else { return }
        delete(state)
    }

    private func delete(_ state: _ModelState) {
        switch state.contents.phase {
        case .inserted, .registered:
            state.load()
            willChange(state)
            deletions.append(state)
            if state.contents.phase == .inserted {
                state.contents.phase = .alone
                states[state.id] = nil
            } else {
                state.contents.phase = .deleted
            }
            didChange(state)
        case .alone, .deleted, .gone: break
        }
    }

    /// Deletes what goes with the models that were deleted, and takes them from those that stay.
    private func processDeletions() {
        while !deletions.isEmpty {
            let state = deletions.removeFirst()
            for relationship in state.relationships {
                let links = state.links(relationship.name)
                switch relationship.deleteRule {
                case .cascade: links.forEach { delete($0.state) }
                case .nullify, .deny: // (which keeps nothing from being deleted, on macOS either)
                    guard let inverse = relationship.inverseName else { continue }
                    for link in links where link.state.contents.phase == .registered || link.state.contents.phase == .inserted { link.state.unlink(inverse, from: state) }
                case .noAction: break
                }
            }
            if state.contents.phase == .alone { state.context = nil }
        }
    }

    // MARK: Undo

    public func processPendingChanges() {
        processDeletions()
        guard let undoManager, !touched.isEmpty else { return }
        let before = Array(touched.values)
        touched = [:]
        undoManager.registerUndo(withTarget: self) { $0.restore(before) }
    }

    private func restore(_ before: [Before]) {
        processPendingChanges()
        for each in before { willChange(each.state) }
        for each in before { give(each.state, each.contents, isSaved: each.saves != each.state.saves) }
        processPendingChanges()
    }

    /// Gives a model what it had, and the store that at the next save.
    private func give(_ state: _ModelState, _ contents: _ModelState.Contents, isSaved: Bool) {
        let now = state.contents
        state.contents = contents
        switch (contents.phase, now.phase) {
        case (.alone, .registered), (.gone, .registered):
            state.contents = now
            state.contents.phase = .deleted
        case (.alone, _), (.gone, _):
            states[state.id] = nil
            state.contents.phase = .alone
        case (_, .gone), (_, .alone):
            state.id = PersistentIdentifier(temporary: state.entityName)
            register(state, .inserted)
        case (.inserted, .registered), (.inserted, .deleted), (.registered, _) where isSaved:
            state.contents.phase = .registered
            state.contents.changed = Set(contents.values.keys).union(contents.links.keys)
        default: break
        }
        didChange(state)
        if state.contents.phase == .alone { state.context = nil }
        state.notify(Array(contents.changed.union(now.changed)))
    }

    /// Everything as it was last saved, with nothing of it to be undone.
    public func rollback() {
        let all = pending.values.sorted { $0.order < $1.order }
        (deletions, touched) = ([], [:])
        for state in all {
            let changed = state.contents.changed
            if state.contents.phase == .inserted {
                states[state.id] = nil
                state.contents.phase = .alone
                state.contents.changed = []
                didChange(state)
                state.context = nil
            } else {
                state.contents = state.saved
                state.contents.phase = .registered
                didChange(state)
                state.notify(Array(changed))
            }
        }
        undoManager?.removeAllActions(withTarget: self)
    }

    // MARK: Saving

    public func transaction(block: () throws -> Void) throws {
        try block()
        try save()
    }

    public func save() throws {
        NotificationCenter.default.post(name: Self.willSave, object: self)
        processPendingChanges()
        guard !pending.isEmpty else { return }
        autosave?.invalidate()
        autosave = nil
        let inserted = pending(.inserted), updated = pending(.registered), deleted = pending(.deleted)
        for store in container.stores {
            func own(_ states: [_ModelState]) -> [_ModelState] { container.stores.count == 1 ? states : states.filter { container.store(for: $0.id) === store } }
            let (mine, changed, gone) = (own(inserted), own(updated), own(deleted))
            guard !(mine.isEmpty && changed.isEmpty && gone.isEmpty) else { continue }
            let result = try store.save(inserted: mine, updated: changed, deleted: gone, editingState)
            // (a model that took the place of another of the store's isn't the one the context has)
            for state in mine {
                states[state.id] = nil
                state.id = result.remapped[state.id] ?? state.id
                if let other = states[state.id], other !== state {
                    if other.contents.phase == .registered { (other.isLoaded, other.contents.values) = (false, [:]) }
                    finish(state, .gone)
                    other.notify(_TypeSchema.of(other.type).names)
                } else if result.replaced.contains(state.id) {
                    finish(state, .gone)
                } else {
                    states[state.id] = state
                    finish(state, .registered)
                }
            }
            changed.forEach { finish($0, .registered) }
            // (what is related to something else now is asked of the store)
            if !result.replaced.isEmpty { for state in states.values where state.contents.phase == .registered { state.forgetLinks() } }
            for state in gone {
                states[state.id] = nil
                finish(state, .gone)
                state.context = nil
            }
            for snapshot in result.reregistered where states[snapshot.persistentIdentifier]?.contents.phase == .registered { states[snapshot.persistentIdentifier]!.fill(snapshot) }
        }
        NotificationCenter.default.post(name: Self.didSave, object: self, userInfo: [
            NotificationKey.insertedIdentifiers.rawValue: inserted.map(\.id), NotificationKey.updatedIdentifiers.rawValue: updated.map(\.id),
            NotificationKey.deletedIdentifiers.rawValue: deleted.map(\.id)
        ])
    }

    private func finish(_ state: _ModelState, _ phase: _ModelState.Phase) {
        state.contents.phase = phase
        state.contents.changed = []
        state.saves += 1
        if phase == .registered { state.asksStore() }
        state.saved = state.contents
        didChange(state)
    }

    // MARK: Fetching

    /// The models that a descriptor asks for: from the stores, and with what isn't saved yet. The
    /// descriptor's offset and limit are for the stores, and what isn't saved comes on top of that.
    private func fetchStates<T: PersistentModel>(_ descriptor: FetchDescriptor<T>) throws -> [_ModelState] {
        processPendingChanges()
        isAnnounced = false
        let entity = _entityName(T.self), stores = container.stores.filter { $0.has(entity) }
        if stores.isEmpty { return [] }
        let mixes = descriptor.includePendingChanges && !pending.isEmpty
        if stores.count == 1, !mixes { return try stores[0].fetch(descriptor, self).map { state($0) } }
        func sort(_ states: [_ModelState]) -> [_ModelState] {
            if descriptor.sortBy.isEmpty { return states }
            return states.map { ($0, $0.model as! T) }.sorted { a, b in descriptor.sortBy.compare(a.1, b.1) == .orderedAscending }.map(\.0)
        }
        func limit(_ states: [_ModelState]) -> [_ModelState] { descriptor.fetchLimit.map { $0 > 0 ? Array(states.prefix($0)) : states } ?? states }
        var plain = descriptor, filters = false
        if mixes, descriptor.predicate != nil {
            _ = try stores[0].check(descriptor)
            // (what a predicate says of related models may be something that isn't saved)
            if pending.values.contains(where: { !($0.type is T.Type) }) { (plain.predicate, filters) = (nil, true) }
        }
        let isWhole = stores.count == 1 && !filters
        if !isWhole { (plain.fetchLimit, plain.fetchOffset) = (nil, nil) }
        var found = try stores.flatMap { try $0.fetch(plain, self) }.map { state($0) }
        if filters, let predicate = descriptor.predicate { found = try found.filter { try $0.contents.isPending || predicate.evaluate($0.model as! T) } }
        if !isWhole {
            if stores.count > 1 { found = sort(found) }
            found = limit(Array(found.dropFirst(descriptor.fetchOffset ?? 0)))
        }
        if mixes {
            found.removeAll { $0.contents.isPending }
            for state in pending.values.sorted(by: { $0.order < $1.order }) where state.contents.phase != .deleted {
                guard let model = state.model as? T, try descriptor.predicate?.evaluate(model) ?? true else { continue }
                found.append(state)
            }
            found = limit(sort(found))
        }
        return found
    }

    public func fetch<T>(_ descriptor: FetchDescriptor<T>) throws -> [T] where T: PersistentModel {
        try fetchStates(descriptor).compactMap { $0.model as? T }
    }

    /// Whether a fetch is only of what the stores have.
    private func isPlain<T>(_ descriptor: FetchDescriptor<T>) -> Bool { !descriptor.includePendingChanges || pending.isEmpty }

    public func fetchCount<T>(_ descriptor: FetchDescriptor<T>) throws -> Int where T: PersistentModel {
        processDeletions()
        let stores = container.stores.filter { $0.has(_entityName(T.self)) }
        guard isPlain(descriptor), stores.count == 1 else { return try fetchStates(descriptor).count }
        return try stores[0].count(descriptor, self)
    }

    public func fetchIdentifiers<T>(_ descriptor: FetchDescriptor<T>) throws -> [PersistentIdentifier] where T: PersistentModel {
        processDeletions()
        let stores = container.stores.filter { $0.has(_entityName(T.self)) }
        guard isPlain(descriptor), stores.count == 1 else {
            guard descriptor.sortBy.isEmpty else { throw SwiftDataError.sortingPendingChangesWithIdentifiers }
            return try fetchStates(descriptor).map(\.id)
        }
        return try stores[0].identifiers(descriptor, self)
    }

    private func checkBatches<T>(_ descriptor: FetchDescriptor<T>) throws {
        processDeletions()
        if descriptor.includePendingChanges, !pending.isEmpty { throw SwiftDataError.includePendingChangesWithBatchSize }
    }

    public func fetch<T>(_ descriptor: FetchDescriptor<T>, batchSize: Int) throws -> FetchResultsCollection<T> where T: PersistentModel {
        try checkBatches(descriptor)
        let ids = try fetchIdentifiers(descriptor)
        return FetchResultsCollection(count: ids.count, batchSize: batchSize) { range in
            let ids = Array(ids[range]), missing = ids.filter { self.states[$0]?.isLoaded != true }
            // (all of a batch at once)
            if !missing.isEmpty, let snapshots = try? self.container.store(for: missing[0])?.load(missing, self.editingState) { snapshots.forEach { _ = self.state($0) } }
            return ids.compactMap { self.state(for: $0).model as? T }
        }
    }

    public func fetchIdentifiers<T>(_ descriptor: FetchDescriptor<T>, batchSize: Int) throws -> FetchResultsCollection<PersistentIdentifier> where T: PersistentModel {
        try checkBatches(descriptor)
        let ids = try fetchIdentifiers(descriptor)
        return FetchResultsCollection(count: ids.count, batchSize: batchSize) { Array(ids[$0]) }
    }

    public func enumerate<T>(_ fetch: FetchDescriptor<T>, batchSize: Int = 5000, allowEscapingMutations: Bool = false, block: (_ model: T) throws -> Void) throws where T: PersistentModel {
        if fetch.includePendingChanges, !pending.isEmpty {
            for model in try self.fetch(fetch) { try block(model) }
        } else {
            let all = try self.fetch(fetch, batchSize: batchSize)
            for start in stride(from: 0, to: all.count, by: Swift.max(1, batchSize)) {
                try autoreleasepool { for index in start..<Swift.min(all.count, start + Swift.max(1, batchSize)) { try block(all[index]) } }
            }
        }
    }

    /// Deletes models in the stores at once: those a context has already aren't told.
    public func delete<T>(model: T.Type, where predicate: Predicate<T>? = nil, includeSubclasses: Bool = true) throws where T: PersistentModel {
        for store in container.stores where store.has(_entityName(model)) {
            try store.delete(DataStoreBatchDeleteRequest(editingState: editingState, predicate: predicate, includeSubclasses: includeSubclasses))
        }
    }

    // MARK: History

    public func fetchHistory<T>(_ descriptor: HistoryDescriptor<T>) throws -> [T] where T: HistoryTransaction {
        let stores = container.stores.filter { $0.historyType == T.self }
        guard !stores.isEmpty else { throw DataStoreError.unsupportedFeature }
        return try stores.flatMap { try $0.history(descriptor) }
    }

    public func deleteHistory<T>(_ descriptor: HistoryDescriptor<T>) throws where T: HistoryTransaction {
        let stores = container.stores.filter { $0.historyType == T.self }
        guard !stores.isEmpty else { throw DataStoreError.unsupportedFeature }
        for store in stores { try store.deleteHistory(descriptor) }
    }
}

extension ModelContext: @unchecked Sendable {}

/// Tells when what a context's fetches find may have changed: in the context, by a save of another
/// of its container, or by anything else that wrote to its stores. Called on any thread.
final class _Watch: @unchecked Sendable {
    static let changed = Notification.Name("_FinchModelContextChanged")
    private var observers: [any NSObjectProtocol] = []

    init(_ context: ModelContext, _ change: @escaping @Sendable () -> Void) {
        let container = context.container, own = ObjectIdentifier(context), center = NotificationCenter.default
        func observe(_ name: Notification.Name, _ object: Any?, _ block: @escaping @Sendable (Notification) -> Void) {
            observers.append(center.addObserver(forName: name, object: object, queue: nil, using: block))
        }
        observe(Self.changed, context) { _ in change() }
        observe(ModelContext.didSave, nil) { [weak container] note in
            guard let other = note.object as? ModelContext, ObjectIdentifier(other) != own, other.container === container else { return }
            change()
        }
        for coordinator in container.stores.compactMap(\.coordinator) { observe(.NSPersistentStoreRemoteChange, coordinator) { _ in change() } }
    }

    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }
}

/// For _SwiftData_SwiftUI's queries: what it gives watches for as long as it is there.
@_silgen_name("_FinchWatchModelContext")
public func _finchWatch(_ context: ModelContext, _ change: @escaping @Sendable () -> Void) -> AnyObject { _Watch(context, change) }

/// For _SwiftData_CoreData.
@_silgen_name("_FinchManagedObjectModel")
public func _finchManagedModel(_ schema: Schema) -> NSManagedObjectModel? { try? schema.managedModel() }

/// For _SwiftData_SwiftUI's documents: the store is at another place from now on, where a copy of it is.
@_silgen_name("_FinchMoveModelContainer")
public func _finchMove(_ container: ModelContainer, _ url: URL) -> Bool {
    guard container.stores.count == 1, let store = container.stores[0].coordinator?.persistentStores.first, store.coordinator(set: url) else { return false }
    container.configurations = Set(container.configurations.map { old in
        ModelConfiguration(old.name, schema: old.schema, url: url, allowsSave: old.allowsSave, cloudKitDatabase: old.cloudKitDatabase)
    })
    return true
}

private extension NSPersistentStore {
    func coordinator(set url: URL) -> Bool { persistentStoreCoordinator?.setURL(url, for: self) ?? false }
}

/// Saves what isn't saved in contexts that save on their own when the app ends or isn't in front any more.
enum _Closing {
    final class Weak { weak var value: ModelContext?; init(_ value: ModelContext) { self.value = value } }
    static let contexts: _Guarded<[Weak]> = {
        for name in ["NSApplicationWillTerminateNotification", "NSApplicationWillResignActiveNotification"] {
            NotificationCenter.default.addObserver(forName: Notification.Name(name), object: nil, queue: nil) { _ in
                for context in contexts({ all in all.removeAll { $0.value == nil }; return all.compactMap(\.value) }) { context.saveAutomatically() }
            }
        }
        return _Guarded([])
    }()
}

// MARK: - Model actors

public protocol ModelExecutor: Executor {
    var modelContext: ModelContext { get }
}

public protocol SerialModelExecutor: ModelExecutor, SerialExecutor {}

/// Runs a model actor's work in order on a queue of its own.
public class DefaultSerialModelExecutor: @unchecked Sendable, SerialModelExecutor {
    public final let modelContext: ModelContext
    private let queue = DispatchQueue(label: "SwiftData.DefaultSerialModelExecutor")

    public init(modelContext: ModelContext) { self.modelContext = modelContext }

    public func enqueue(_ job: __owned ExecutorJob) {
        let unowned = UnownedJob(job), executor = asUnownedSerialExecutor()
        queue.async { unowned.runSynchronously(on: executor) }
    }

    public func asUnownedSerialExecutor() -> UnownedSerialExecutor { UnownedSerialExecutor(ordinary: self) }
}

public protocol ModelActor: Actor {
    nonisolated var modelContainer: ModelContainer { get }
    nonisolated var modelExecutor: any ModelExecutor { get }
}

extension ModelActor {
    nonisolated public var unownedExecutor: UnownedSerialExecutor {
        guard let executor = modelExecutor as? any SerialExecutor else { fatalError("A model actor's executor has to be a serial one") }
        return executor.asUnownedSerialExecutor()
    }

    public var modelContext: ModelContext { modelExecutor.modelContext }

    public subscript<T>(id: PersistentIdentifier, as as: T.Type) -> T? where T: PersistentModel { modelContext.model(for: id) as? T }
}
