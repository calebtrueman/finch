// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Core Data in views, to Apple's interface: FetchRequest and SectionedFetchRequest fetch from the
// environment's managed object context through a fetched results controller, whose changes update
// the views that read them (with the request's animation).

public import CoreData
public import Foundation
import Combine
import OpenAttributeGraphShims
@_spi(ForOpenSwiftUIOnly)
public import SwiftUICore

// MARK: - The context

private struct ManagedObjectContextKey: EnvironmentKey {
    // (without a store: requests in it find nothing)
    nonisolated(unsafe) static let defaultValue = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
}

@available(OpenSwiftUI_v1_0, *)
extension EnvironmentValues {
    public var managedObjectContext: NSManagedObjectContext {
        get { self[ManagedObjectContextKey.self] }
        set { self[ManagedObjectContextKey.self] = newValue }
    }
}

// MARK: - The controller

/// What one request in a view has fetched, and what the view has since asked it to fetch instead.
private final class FetchController<Result>: NSObject, ObservableObject, @MainActor NSFetchedResultsControllerDelegate
    where Result: NSFetchRequestResult {
    let objectWillChange = ObservableObjectPublisher()
    /// The request the view was made with. Another one takes back what the view set.
    private var given: NSFetchRequest<Result>?
    private var transaction = Transaction()
    private var controller: NSFetchedResultsController<Result>?
    private var needsFetch = false

    var descriptors: [NSSortDescriptor] = [] { didSet { change() } }
    var predicate: NSPredicate? { didSet { change() } }
    /// The key path objects are put in sections by.
    var sections: AnyKeyPath? { didSet { change() } }
    private var updating = false

    var objects: [Result] { controller?.fetchedObjects ?? [] }
    var groups: [any NSFetchedResultsSectionInfo] { controller?.sections ?? [] }

    private func change() {
        guard !updating else { return }
        needsFetch = true
        withTransaction(transaction) { objectWillChange.send() }
    }

    func update(_ request: NSFetchRequest<Result>, sections: AnyKeyPath? = nil, transaction: Transaction, in context: NSManagedObjectContext) {
        updating = true
        defer { updating = false }
        self.transaction = transaction
        if given !== request {
            given = request
            descriptors = request.sortDescriptors ?? []
            predicate = request.predicate
            self.sections = sections
            needsFetch = true
        }
        guard needsFetch || controller?.managedObjectContext !== context else { return }
        needsFetch = false
        controller?.delegate = nil
        controller = nil
        guard context.persistentStoreCoordinator != nil || context.parent != nil else { return }
        let request = request.copy() as! NSFetchRequest<Result>
        request.sortDescriptors = descriptors
        request.predicate = predicate
        let controller = NSFetchedResultsController(
            fetchRequest: request, managedObjectContext: context,
            sectionNameKeyPath: self.sections.map { NSExpression(forKeyPath: $0).keyPath }, cacheName: nil)
        controller.delegate = self
        // (one that can't be made has no results, as macOS's)
        try? controller.performFetch()
        self.controller = controller
    }

    func controllerDidChangeContent(_ controller: NSFetchedResultsController<any NSFetchRequestResult>) {
        withTransaction(transaction) { objectWillChange.send() }
    }
}

private extension NSExpression {
    convenience init(forKeyPath keyPath: AnyKeyPath) {
        guard let string = keyPath._kvcKeyPathString else {
            fatalError("Could not extract a String from KeyPath \(keyPath)")
        }
        self.init(forKeyPath: string)
    }
}

private func request<Result>(_ entity: NSEntityDescription, _ descriptors: [NSSortDescriptor], _ predicate: NSPredicate?) -> NSFetchRequest<Result> {
    let request = NSFetchRequest<Result>()
    request.entity = entity
    request.sortDescriptors = descriptors
    request.predicate = predicate
    return request
}

private func transaction(_ animation: Animation?) -> Transaction { Transaction(animation: animation) }

// MARK: - FetchRequest

@available(OpenSwiftUI_v1_0, *)
@preconcurrency
@MainActor
public struct FetchedResults<Result>: @preconcurrency RandomAccessCollection where Result: NSFetchRequestResult {
    fileprivate let controller: FetchController<Result>
    fileprivate let results: [Result]

    public var nsSortDescriptors: [NSSortDescriptor] {
        get { controller.descriptors }
        nonmutating set { controller.descriptors = newValue }
    }

    public var nsPredicate: NSPredicate? {
        get { controller.predicate }
        nonmutating set { controller.predicate = newValue }
    }

    nonisolated public var startIndex: Int { 0 }
    public var endIndex: Int { results.count }
    public subscript(position: Int) -> Result { results[position] }

    public typealias Element = Result
    public typealias Index = Int
    public typealias Indices = Range<Int>
    public typealias Iterator = IndexingIterator<FetchedResults<Result>>
    public typealias SubSequence = Slice<FetchedResults<Result>>
}

@available(OpenSwiftUI_v3_0, *)
extension FetchedResults where Result: NSManagedObject {
    public var sortDescriptors: [SortDescriptor<Result>] {
        get { nsSortDescriptors.compactMap { SortDescriptor($0, comparing: Result.self) } }
        nonmutating set { nsSortDescriptors = newValue.map { NSSortDescriptor($0) } }
    }
}

@available(OpenSwiftUI_v1_0, *)
@propertyWrapper
@preconcurrency
@MainActor
public struct FetchRequest<Result> where Result: NSFetchRequestResult {
    @StateObject private var controller = FetchController<Result>()
    @Environment(\.managedObjectContext) private var context
    private let request: NSFetchRequest<Result>
    private let transaction: Transaction

    public var wrappedValue: FetchedResults<Result> { FetchedResults(controller: controller, results: controller.objects) }

    @available(OpenSwiftUI_v3_0, *)
    @preconcurrency
    @MainActor
    public struct Configuration {
        public var nsSortDescriptors: [NSSortDescriptor]
        public var nsPredicate: NSPredicate?
    }

    @available(OpenSwiftUI_v3_0, *)
    public var projectedValue: Binding<FetchRequest<Result>.Configuration> {
        let controller = controller
        return Binding {
            Configuration(nsSortDescriptors: controller.descriptors, nsPredicate: controller.predicate)
        } set: {
            controller.descriptors = $0.nsSortDescriptors
            controller.predicate = $0.nsPredicate
        }
    }
}

@available(OpenSwiftUI_v1_0, *)
extension FetchRequest: @preconcurrency DynamicProperty {
    public mutating func update() {
        controller.update(request, transaction: transaction, in: context)
    }
}

@available(OpenSwiftUI_v1_0, *)
extension FetchRequest {
    public static var _propertyBehaviors: UInt32 { DynamicPropertyBehaviors.requiresMainThread.rawValue }

    public init(entity: NSEntityDescription, sortDescriptors: [NSSortDescriptor], predicate: NSPredicate? = nil, animation: Animation? = nil) {
        self.init(fetchRequest: SwiftUI.request(entity, sortDescriptors, predicate), animation: animation)
    }

    public init(fetchRequest: NSFetchRequest<Result>, animation: Animation? = nil) {
        self.init(fetchRequest: fetchRequest, transaction: SwiftUI.transaction(animation))
    }

    public init(fetchRequest: NSFetchRequest<Result>, transaction: Transaction) {
        request = fetchRequest
        self.transaction = transaction
    }
}

@available(OpenSwiftUI_v1_0, *)
extension FetchRequest where Result: NSManagedObject {
    public init(sortDescriptors: [NSSortDescriptor], predicate: NSPredicate? = nil, animation: Animation? = nil) {
        self.init(entity: Result.entity(), sortDescriptors: sortDescriptors, predicate: predicate, animation: animation)
    }

    @available(OpenSwiftUI_v3_0, *)
    @_disfavoredOverload
    public init(sortDescriptors: [SortDescriptor<Result>], predicate: NSPredicate? = nil, animation: Animation? = nil) {
        self.init(sortDescriptors: sortDescriptors.map { NSSortDescriptor($0) }, predicate: predicate, animation: animation)
    }
}

@available(OpenSwiftUI_v3_0, *)
extension FetchRequest.Configuration where Result: NSManagedObject {
    public var sortDescriptors: [SortDescriptor<Result>] {
        get { nsSortDescriptors.compactMap { SortDescriptor($0, comparing: Result.self) } }
        set { nsSortDescriptors = newValue.map { NSSortDescriptor($0) } }
    }
}

// MARK: - SectionedFetchRequest

@available(OpenSwiftUI_v3_0, *)
@preconcurrency
@MainActor
public struct SectionedFetchResults<SectionIdentifier, Result>: RandomAccessCollection
    where SectionIdentifier: Hashable, Result: NSFetchRequestResult {
    @preconcurrency
    @MainActor
    public struct Section: @preconcurrency Identifiable, RandomAccessCollection {
        nonisolated(unsafe) fileprivate let results: [Result]

        nonisolated public var startIndex: Int { 0 }
        nonisolated public var endIndex: Int { results.count }
        nonisolated public subscript(position: Int) -> Result { results[position] }

        public let id: SectionIdentifier

        public typealias Element = Result
        public typealias ID = SectionIdentifier
        public typealias Index = Int
        public typealias Indices = Range<Int>
        public typealias Iterator = IndexingIterator<SectionedFetchResults<SectionIdentifier, Result>.Section>
        public typealias SubSequence = Slice<SectionedFetchResults<SectionIdentifier, Result>.Section>
    }

    fileprivate let controller: FetchController<Result>
    nonisolated(unsafe) fileprivate let groups: [Section]

    public var nsSortDescriptors: [NSSortDescriptor] {
        get { controller.descriptors }
        nonmutating set { controller.descriptors = newValue }
    }

    public var nsPredicate: NSPredicate? {
        get { controller.predicate }
        nonmutating set { controller.predicate = newValue }
    }

    public var sectionIdentifier: KeyPath<Result, SectionIdentifier> {
        get { controller.sections as! KeyPath<Result, SectionIdentifier> }
        nonmutating set { controller.sections = newValue }
    }

    nonisolated public var startIndex: Int { 0 }
    nonisolated public var endIndex: Int { groups.count }
    nonisolated public subscript(position: Int) -> SectionedFetchResults<SectionIdentifier, Result>.Section { groups[position] }

    public typealias Element = SectionedFetchResults<SectionIdentifier, Result>.Section
    public typealias Index = Int
    public typealias Indices = Range<Int>
    public typealias Iterator = IndexingIterator<SectionedFetchResults<SectionIdentifier, Result>>
    public typealias SubSequence = Slice<SectionedFetchResults<SectionIdentifier, Result>>
}

@available(OpenSwiftUI_v3_0, *)
extension SectionedFetchResults where Result: NSManagedObject {
    public var sortDescriptors: [SortDescriptor<Result>] {
        get { nsSortDescriptors.compactMap { SortDescriptor($0, comparing: Result.self) } }
        nonmutating set { nsSortDescriptors = newValue.map { NSSortDescriptor($0) } }
    }
}

@available(OpenSwiftUI_v3_0, *)
@propertyWrapper
@MainActor
@preconcurrency
public struct SectionedFetchRequest<SectionIdentifier, Result> where SectionIdentifier: Hashable, Result: NSFetchRequestResult {
    @StateObject private var controller = FetchController<Result>()
    @Environment(\.managedObjectContext) private var context
    private let request: NSFetchRequest<Result>
    private let sectionIdentifier: KeyPath<Result, SectionIdentifier>
    private let transaction: Transaction

    public var wrappedValue: SectionedFetchResults<SectionIdentifier, Result> {
        let path = controller.sections as? KeyPath<Result, SectionIdentifier> ?? sectionIdentifier
        return SectionedFetchResults(controller: controller, groups: controller.groups.compactMap { section in
            guard let objects = section.objects as? [Result], let first = objects.first else { return nil }
            return .init(results: objects, id: first[keyPath: path])
        })
    }

    public struct Configuration {
        public var sectionIdentifier: KeyPath<Result, SectionIdentifier>
        public var nsSortDescriptors: [NSSortDescriptor]
        public var nsPredicate: NSPredicate?
    }

    public var projectedValue: Binding<SectionedFetchRequest<SectionIdentifier, Result>.Configuration> {
        let controller = controller, given = sectionIdentifier
        return Binding {
            Configuration(sectionIdentifier: controller.sections as? KeyPath<Result, SectionIdentifier> ?? given,
                          nsSortDescriptors: controller.descriptors, nsPredicate: controller.predicate)
        } set: {
            controller.sections = $0.sectionIdentifier
            controller.descriptors = $0.nsSortDescriptors
            controller.predicate = $0.nsPredicate
        }
    }
}

@available(OpenSwiftUI_v3_0, *)
extension SectionedFetchRequest: @preconcurrency DynamicProperty {
    public static var _propertyBehaviors: UInt32 { DynamicPropertyBehaviors.requiresMainThread.rawValue }

    public func update() {
        controller.update(request, sections: sectionIdentifier, transaction: transaction, in: context)
    }
}

@available(OpenSwiftUI_v3_0, *)
extension SectionedFetchRequest {
    public init(entity: NSEntityDescription, sectionIdentifier: KeyPath<Result, SectionIdentifier>, sortDescriptors: [NSSortDescriptor],
                predicate: NSPredicate? = nil, animation: Animation? = nil) {
        self.init(fetchRequest: SwiftUI.request(entity, sortDescriptors, predicate), sectionIdentifier: sectionIdentifier, animation: animation)
    }

    public init(fetchRequest: NSFetchRequest<Result>, sectionIdentifier: KeyPath<Result, SectionIdentifier>, animation: Animation? = nil) {
        self.init(fetchRequest: fetchRequest, sectionIdentifier: sectionIdentifier, transaction: SwiftUI.transaction(animation))
    }

    public init(fetchRequest: NSFetchRequest<Result>, sectionIdentifier: KeyPath<Result, SectionIdentifier>, transaction: Transaction) {
        request = fetchRequest
        self.sectionIdentifier = sectionIdentifier
        self.transaction = transaction
    }
}

@available(OpenSwiftUI_v3_0, *)
extension SectionedFetchRequest where Result: NSManagedObject {
    public init(sectionIdentifier: KeyPath<Result, SectionIdentifier>, sortDescriptors: [NSSortDescriptor], predicate: NSPredicate? = nil,
                animation: Animation? = nil) {
        self.init(entity: Result.entity(), sectionIdentifier: sectionIdentifier, sortDescriptors: sortDescriptors, predicate: predicate,
                  animation: animation)
    }

    @_disfavoredOverload
    public init(sectionIdentifier: KeyPath<Result, SectionIdentifier>, sortDescriptors: [SortDescriptor<Result>], predicate: NSPredicate? = nil,
                animation: Animation? = nil) {
        self.init(sectionIdentifier: sectionIdentifier, sortDescriptors: sortDescriptors.map { NSSortDescriptor($0) }, predicate: predicate,
                  animation: animation)
    }
}

@available(OpenSwiftUI_v3_0, *)
extension SectionedFetchRequest.Configuration where Result: NSManagedObject {
    public var sortDescriptors: [SortDescriptor<Result>] {
        get { nsSortDescriptors.compactMap { SortDescriptor($0, comparing: Result.self) } }
        set { nsSortDescriptors = newValue.map { NSSortDescriptor($0) } }
    }
}
