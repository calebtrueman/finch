// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Documents that are SwiftData stores: packages with the store in them. The document's window has
// the store's context, whose changes are the document's to undo and save. A new document's store
// is in a temporary directory until the document has a file.

import CoreData
import Foundation
public import SwiftData
@_spi(SwiftData)
public import SwiftUI
public import UniformTypeIdentifiers

@available(iOS 17.0, macOS 14.0, *)
@available(tvOS, unavailable)
@available(watchOS, unavailable)
public struct ModelDocument {
    init() {}
}

@available(*, unavailable) extension ModelDocument: Sendable {}

@_silgen_name("_FinchMoveModelContainer")
private func moveStore(_ container: ModelContainer, _ url: URL) -> Bool

private struct DocumentDescription {
    var schema: Schema
    var plan: (any SchemaMigrationPlan.Type)?

    init(_ types: [any PersistentModel.Type]) { schema = Schema(types) }

    init(_ plan: any SchemaMigrationPlan.Type) {
        guard let last = plan.schemas.max(by: { $0.versionIdentifier < $1.versionIdentifier }) else {
            fatalError("A document's migration plan needs the schema that its documents have now")
        }
        (schema, self.plan) = (Schema(versionedSchema: last), plan)
    }

    func container(at package: URL, isEditable: Bool) throws -> ModelContainer {
        let store = StorePackage.store(package)
        return try ModelContainer(for: schema, migrationPlan: isEditable ? plan : nil,
                                  configurations: [ModelConfiguration(schema: schema, url: store, allowsSave: isEditable, cloudKitDatabase: .none)])
    }
}

private final class StorePackage: _FinchPackage {
    /// What the next new document starts with, instead of what its group gives it.
    @MainActor static var prepare: ((ModelContext) -> Void)?

    static func store(_ package: URL) -> URL { package.appendingPathComponent("StoreContent") }

    let container: ModelContainer
    private let content: @MainActor () -> AnyView
    private var package: URL
    /// The directory a new document is in.
    private var temporary: URL?

    @MainActor
    init(new description: DocumentDescription, _ content: @escaping @MainActor () -> AnyView, _ prepare: (ModelContext) -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftData-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        (package, temporary, self.content) = (directory, directory, content)
        container = try description.container(at: directory, isEditable: true)
        super.init()
        container.mainContext.autosaveEnabled = false
        if let next = Self.prepare { next(container.mainContext) } else { prepare(container.mainContext) }
        try container.mainContext.save()
    }

    @MainActor
    init(_ url: URL, _ description: DocumentDescription, isEditable: Bool, _ content: @escaping @MainActor () -> AnyView) throws {
        (package, self.content) = (url, content)
        container = try description.container(at: url, isEditable: isEditable)
        super.init()
        container.mainContext.autosaveEnabled = false
    }

    deinit { if let temporary { try? FileManager.default.removeItem(at: temporary) } }

    override var view: AnyView { AnyView(content().modelContext(container.mainContext)) }

    override func attach(_ undoManager: UndoManager?) { container.mainContext.undoManager = undoManager }

    override func save() throws { try container.mainContext.save() }

    override func copy(to url: URL) throws {
        let files = FileManager.default
        var isDirectory: ObjCBool = false
        if files.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue { try files.removeItem(at: url) }
        try files.createDirectory(at: url, withIntermediateDirectories: true)
        try NSPersistentStoreCoordinator(managedObjectModel: NSManagedObjectModel())
            .replacePersistentStore(at: Self.store(url), withPersistentStoreFrom: Self.store(package), type: .sqlite)
    }

    override func move(to url: URL) {
        guard url.standardizedFileURL != package.standardizedFileURL, FileManager.default.fileExists(atPath: Self.store(url).path) else { return }
        guard moveStore(container, Self.store(url)) else { return }
        package = url
        if let temporary { try? FileManager.default.removeItem(at: temporary) }
        temporary = nil
    }

    override func revert() { container.mainContext.rollback() }
}

@available(iOS 17.0, macOS 14.0, *)
@available(tvOS, unavailable)
@available(watchOS, unavailable)
extension DocumentGroup where Document == ModelDocument {
    private init(_ type: UTType, _ description: DocumentDescription, _ content: @escaping () -> Content, prepare: ((ModelContext) -> Void)?) {
        guard type.conforms(to: .package) else {
            fatalError("Documents with models are packages, and their type \(type.identifier) doesn't conform to \(UTType.package.identifier)")
        }
        let view: @MainActor () -> AnyView = { AnyView(content()) }
        self.init(package: type, make: prepare.map { prepare in { try StorePackage(new: description, view, prepare) } },
                  open: { try StorePackage($0, description, isEditable: $1, view) })
    }

    public init(editing contentType: UTType, migrationPlan: any SchemaMigrationPlan.Type, editor: @escaping () -> Content,
                prepareDocument: @escaping (ModelContext) -> Void = { _ in }) {
        self.init(contentType, DocumentDescription(migrationPlan), editor, prepare: prepareDocument)
    }

    public init(viewing contentType: UTType, migrationPlan: any SchemaMigrationPlan.Type, viewer: @escaping () -> Content) {
        self.init(contentType, DocumentDescription(migrationPlan), viewer, prepare: nil)
    }

    public init(editing modelType: any PersistentModel.Type, contentType: UTType, editor: @escaping () -> Content,
                prepareDocument: @escaping (ModelContext) -> Void = { _ in }) {
        self.init(contentType, DocumentDescription([modelType]), editor, prepare: prepareDocument)
    }

    public init(editing modelTypes: [any PersistentModel.Type], contentType: UTType, editor: @escaping () -> Content,
                prepareDocument: @escaping (ModelContext) -> Void = { _ in }) {
        self.init(contentType, DocumentDescription(modelTypes), editor, prepare: prepareDocument)
    }

    public init(viewing modelType: any PersistentModel.Type, contentType: UTType, viewer: @escaping () -> Content) {
        self.init(contentType, DocumentDescription([modelType]), viewer, prepare: nil)
    }

    public init(viewing modelTypes: [any PersistentModel.Type], contentType: UTType, viewer: @escaping () -> Content) {
        self.init(contentType, DocumentDescription(modelTypes), viewer, prepare: nil)
    }
}

@available(macOS 14.0, *)
@available(iOS, unavailable)
@available(tvOS, unavailable)
@available(watchOS, unavailable)
extension NewDocumentAction {
    @MainActor @preconcurrency
    public func callAsFunction(contentType: UTType, prepareDocument: @escaping (ModelContext) -> Void) {
        StorePackage.prepare = prepareDocument
        defer { StorePackage.prepare = nil }
        self(contentType: contentType)
    }
}
