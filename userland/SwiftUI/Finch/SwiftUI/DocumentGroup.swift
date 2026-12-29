// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Document apps, to Apple's interface: DocumentGroup scenes, the configurations their editors
// are given, and the actions and buttons that make and open documents.
//
// A group's documents are NSDocuments of one class, `_FinchDocument`, made by a document
// controller that knows the app's groups: opening, saving, recents, closing and undo are
// AppKit's. Each holds the app's document in a box, whose view is the group's editor. A
// change to a value document registers its undo (which marks it edited), unless what made the
// change has, such as typing; a reference document's are the app's to register, as Apple's.

import AppKit
public import Combine
public import Foundation
@_spi(ForOpenSwiftUIOnly)
public import SwiftUICore
public import UniformTypeIdentifiers

// MARK: - Configurations

@available(OpenSwiftUI_v2_0, *)
public struct FileDocumentConfiguration<Document> where Document: FileDocument {
    @Binding public var document: Document
    public var fileURL: URL?
    public var isEditable: Bool

    init(document: Binding<Document>, fileURL: URL?, isEditable: Bool) {
        _document = document
        self.fileURL = fileURL
        self.isEditable = isEditable
    }
}

@available(*, unavailable) extension FileDocumentConfiguration: Sendable {}

@available(OpenSwiftUI_v2_0, *)
@MainActor
@preconcurrency
public struct ReferenceFileDocumentConfiguration<Document> where Document: ReferenceFileDocument {
    @ObservedObject @MainActor @preconcurrency public var document: Document
    @MainActor @preconcurrency public var fileURL: URL?
    @MainActor @preconcurrency public var isEditable: Bool

    init(document: Document, fileURL: URL?, isEditable: Bool) {
        self.document = document
        self.fileURL = fileURL
        self.isEditable = isEditable
    }
}

@available(*, unavailable) extension ReferenceFileDocumentConfiguration: Sendable {}

// MARK: - The group

@available(OpenSwiftUI_v2_0, *)
public struct DocumentGroup<Document, Content>: Scene where Content: View {
    var group: _FinchDocumentGroup

    @MainActor
    @preconcurrency
    public var body: some Scene {
        let id = "DocumentGroup \(_typeName(Document.self)) \(_typeName(Content.self))"
        _FinchDocuments.add(group, id: id)
        return WindowSceneList(
            configuration: WindowSceneConfiguration(
                attributes: WindowGroupConfigurationAttributes(),
                mainContent: AnyView(EmptyView()),
                title: nil,
                presentationDataType: nil,
                decoder: nil),
            id: id,
            contentType: Content.self)
    }
}

@available(*, unavailable) extension DocumentGroup: Sendable {}

@available(OpenSwiftUI_v2_0, *)
extension DocumentGroup where Document: FileDocument {
    @preconcurrency
    nonisolated public init(newDocument: @autoclosure @escaping @Sendable () -> Document,
                            @ViewBuilder editor: @escaping (FileDocumentConfiguration<Document>) -> Content) {
        group = .init(make: newDocument, editor: editor)
    }

    nonisolated public init(viewing documentType: Document.Type,
                            @ViewBuilder viewer: @escaping (FileDocumentConfiguration<Document>) -> Content) {
        group = .init(make: nil, editor: viewer)
    }
}

@available(OpenSwiftUI_v2_0, *)
extension DocumentGroup where Document: ReferenceFileDocument {
    @preconcurrency
    nonisolated public init(newDocument: @escaping @Sendable () -> Document,
                            @ViewBuilder editor: @escaping (ReferenceFileDocumentConfiguration<Document>) -> Content) {
        group = .init(make: newDocument, editor: editor)
    }

    nonisolated public init(viewing documentType: Document.Type,
                            @ViewBuilder viewer: @escaping (ReferenceFileDocumentConfiguration<Document>) -> Content) {
        group = .init(make: nil, editor: viewer)
    }
}

// MARK: - Packages

/// A document that keeps itself at a place of its own: SwiftData's, whose store is in a package.
@_spi(SwiftData)
open class _FinchPackage {
    public init() {}

    @MainActor open var view: AnyView { AnyView(EmptyView()) }
    /// The document's undo manager, when it has one.
    @MainActor open func attach(_ undoManager: UndoManager?) {}
    /// Keeps what changed where the document is.
    @MainActor open func save() throws {}
    /// Writes a copy of the document as it is now.
    @MainActor open func copy(to url: URL) throws {}
    /// The document is at another place now, where it was copied or moved.
    @MainActor open func move(to url: URL) {}
    /// Everything as it was last saved.
    @MainActor open func revert() {}
}

@_spi(SwiftData)
@available(OpenSwiftUI_v2_0, *)
extension DocumentGroup {
    /// Documents of a type of package: new ones are made, unless they are only viewed, and others
    /// opened, by whether they can be edited.
    nonisolated public init(package type: UTType, make: (@MainActor () throws -> _FinchPackage)?,
                            open: @escaping @MainActor (URL, Bool) throws -> _FinchPackage) {
        group = _FinchDocumentGroup(package: type, make: make, open: open)
    }
}

private final class PackageBox: _FinchDocumentBox {
    let package: _FinchPackage

    init(_ package: _FinchPackage) { self.package = package }

    func attach() { MainActor.assumeIsolated { package.attach(document?.undoManager) } }
}

// MARK: - Boxes

/// An open document, its type known only to its group.
class _FinchDocumentBox: ObservableObject {
    @Published var fileURL: URL?
    var isEditable = true
    weak var document: NSDocument?

    /// Its file, made from the document as it is now; the closure can run later.
    func contents(as type: UTType, existingFile: FileWrapper?) throws -> FileWrapper { fatalError() }
    func read(_ configuration: FileDocumentReadConfiguration) throws { fatalError() }
}

private final class ValueBox<D: FileDocument>: _FinchDocumentBox {
    @Published var base: D?

    init(_ base: D) { self.base = base }

    override func contents(as type: UTType, existingFile: FileWrapper?) throws -> FileWrapper {
        try base!.fileWrapper(configuration: .init(contentType: type, existingFile: existingFile))
    }

    override func read(_ configuration: FileDocumentReadConfiguration) throws { base = try D(configuration: configuration) }

    var binding: Binding<D> {
        Binding(get: { self.base! }, set: { new, transaction in
            MainActor.assumeIsolated {
                guard self.isEditable else { return }
                // the change is part of what is being undone, or registered by what made it
                if let undo = self.document?.undoManager, !undo.isUndoing, !undo.isRedoing, undo.groupingLevel == 0 {
                    if self.isTyping {
                        // one undo of the text view's covers what is typed in a row
                        self.document?.updateChangeCount(.changeDone)
                    } else {
                        self.registerUndo(self.base!, in: undo)
                    }
                }
                withTransaction(transaction) { self.base = new }
            }
        })
    }

    private var isTyping: Bool {
        NSApp.currentEvent?.type == .keyDown
            && (document?.windowForSheet?.firstResponder as? NSTextView)?.allowsUndo == true
    }

    private func registerUndo(_ old: D, in undo: UndoManager) {
        undo.registerUndo(withTarget: self) { box in
            box.registerUndo(box.base!, in: undo)
            box.base = old
        }
    }
}

private final class ReferenceBox<D: ReferenceFileDocument>: _FinchDocumentBox {
    @Published var base: D?

    init(_ base: D) { self.base = base }

    override func contents(as type: UTType, existingFile: FileWrapper?) throws -> FileWrapper {
        try base!.fileWrapper(snapshot: base!.snapshot(contentType: type),
                              configuration: .init(contentType: type, existingFile: existingFile))
    }

    override func read(_ configuration: FileDocumentReadConfiguration) throws { base = try D(configuration: configuration) }
}

@available(macOS 14.0, *) extension ValueBox: DocumentBaseBox {}
@available(macOS 14.0, *) extension ReferenceBox: DocumentBaseBox {}

private struct ValueEditor<D: FileDocument, Content: View>: View {
    @ObservedObject var box: ValueBox<D>
    var editor: (FileDocumentConfiguration<D>) -> Content

    var body: some View {
        editor(FileDocumentConfiguration(document: box.binding, fileURL: box.fileURL, isEditable: box.isEditable))
    }
}

private struct ReferenceEditor<D: ReferenceFileDocument, Content: View>: View {
    @ObservedObject var box: ReferenceBox<D>
    var editor: (ReferenceFileDocumentConfiguration<D>) -> Content

    var body: some View {
        editor(ReferenceFileDocumentConfiguration(document: box.base!, fileURL: box.fileURL, isEditable: box.isEditable))
    }
}

/// A document group, without its types.
struct _FinchDocumentGroup {
    var readable: [UTType]
    var writable: [UTType]
    /// Makes a new document; nil when the group only views them.
    var make: (() -> _FinchDocumentBox)?
    var read: (FileDocumentReadConfiguration) throws -> _FinchDocumentBox
    /// The box of a document the app made.
    var box: (Any) -> _FinchDocumentBox?
    var view: (_FinchDocumentBox) -> AnyView
    /// Opens a package, which can be edited or not.
    var open: ((URL, Bool) throws -> _FinchDocumentBox)?

    init(package type: UTType, make: (@MainActor () throws -> _FinchPackage)?, open: @escaping @MainActor (URL, Bool) throws -> _FinchPackage) {
        readable = [type]
        writable = make == nil ? [] : [type]
        self.make = make.map { make in
            {
                do { return try MainActor.assumeIsolated { PackageBox(try make()) } } catch { fatalError("A new document can't be made: \(error)") }
            }
        }
        read = { _ in throw CocoaError(.fileReadUnsupportedScheme) }
        box = { _ in nil }
        view = { box in MainActor.assumeIsolated { (box as! PackageBox).package.view } }
        self.open = { url, isEditable in try MainActor.assumeIsolated { PackageBox(try open(url, isEditable)) } }
    }

    init<D: FileDocument, Content: View>(make: (() -> D)?, editor: @escaping (FileDocumentConfiguration<D>) -> Content) {
        readable = D.readableContentTypes
        writable = D.writableContentTypes
        self.make = make.map { make in { ValueBox(make()) } }
        read = { ValueBox(try D(configuration: $0)) }
        box = { ($0 as? D).map { ValueBox($0) } }
        view = { AnyView(ValueEditor(box: $0 as! ValueBox<D>, editor: editor)) }
    }

    init<D: ReferenceFileDocument, Content: View>(make: (() -> D)?,
                                                  editor: @escaping (ReferenceFileDocumentConfiguration<D>) -> Content) {
        readable = D.readableContentTypes
        writable = D.writableContentTypes
        self.make = make.map { make in { ReferenceBox(make()) } }
        read = { ReferenceBox(try D(configuration: $0)) }
        box = { ($0 as? D).map { ReferenceBox($0) } }
        view = { AnyView(ReferenceEditor(box: $0 as! ReferenceBox<D>, editor: editor)) }
    }

    func reads(_ type: UTType) -> Bool { readable.contains { type.conforms(to: $0) } }
}

// MARK: - Documents

@MainActor
enum _FinchDocuments {
    /// The app's groups, in the order of its scenes.
    private(set) static var groups: [(id: String, group: _FinchDocumentGroup)] = []

    static func add(_ group: _FinchDocumentGroup, id: String) {
        if let index = groups.firstIndex(where: { $0.id == id }) {
            groups[index].group = group
        } else {
            groups.append((id, group))
        }
    }

    static func isGroup(_ item: SceneList.Item) -> Bool { groups.contains { item.id == .string($0.id) } }

    static func group(_ id: String) -> _FinchDocumentGroup? { groups.first { $0.id == id }?.group }

    /// The group new documents are in, of a type when one is asked for.
    static func groupForNew(_ type: UTType? = nil) -> (id: String, group: _FinchDocumentGroup)? {
        groups.first { entry in entry.group.make != nil && type.map { entry.group.writable.contains($0) || entry.group.reads($0) } ?? true }
    }

    static func group(reading type: UTType) -> (id: String, group: _FinchDocumentGroup)? {
        groups.first { $0.group.readable.contains(type) } ?? groups.first { $0.group.reads(type) }
    }

    /// Makes the document controller the app's, before anything asks for one.
    static func install() {
        // the groups are added as the app's scenes are made
        _ = AppGraph.shared?.rootSceneList
        if !groups.isEmpty { _ = controller }
    }

    static let controller = _FinchDocumentController()

    /// Shows a document the app made, or a new one (nil).
    static func open(_ document: Any?, contentType: UTType? = nil) throws {
        var chosen = groupForNew(contentType), box: _FinchDocumentBox?
        if let document {
            for entry in groups {
                if let made = entry.group.box(document) { (chosen, box) = (entry, made); break }
            }
            guard box != nil else { throw CocoaError(.fileReadUnsupportedScheme) }
        }
        guard let chosen, let type = contentType ?? chosen.group.writable.first ?? chosen.group.readable.first,
              let box = box ?? chosen.group.make?() else { throw CocoaError(.featureUnsupported) }
        let opened = _FinchDocument(id: chosen.id, box: box)
        opened.fileType = type.identifier
        show(opened)
    }

    private static func show(_ document: _FinchDocument) {
        controller.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
    }
}

final class _FinchDocumentController: NSDocumentController {
    override var defaultType: String? {
        MainActor.assumeIsolated { _FinchDocuments.groupForNew()?.group }.flatMap { $0.writable.first ?? $0.readable.first }?.identifier
    }

    override var documentClassNames: [String] { [NSStringFromClass(_FinchDocument.self)] }

    override func documentClass(forType typeName: String) -> AnyClass? {
        guard let type = UTType(typeName) else { return nil }
        return MainActor.assumeIsolated { _FinchDocuments.group(reading: type) ?? _FinchDocuments.groupForNew(type) } == nil
            ? nil : _FinchDocument.self
    }

    override func typeForContents(of url: URL) throws -> String {
        let type = try url.resourceValues(forKeys: [.contentTypeKey]).contentType ?? UTType(filenameExtension: url.pathExtension)
        guard let type, MainActor.assumeIsolated({ _FinchDocuments.group(reading: type) }) != nil else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSURLErrorKey: url])
        }
        return type.identifier
    }

    override func beginOpenPanel(_ openPanel: NSOpenPanel, forTypes inTypes: [String]?, completionHandler: @escaping (Int) -> Void) {
        MainActor.assumeIsolated { openPanel.allowedContentTypes = _FinchDocuments.groups.flatMap(\.group.readable) }
        super.beginOpenPanel(openPanel, forTypes: inTypes, completionHandler: completionHandler)
    }
}

/// An open document of a group.
@objc(_FinchDocument)
final class _FinchDocument: NSDocument {
    private var id = ""
    private var box: _FinchDocumentBox?

    override init() { super.init() }

    init(id: String, box: _FinchDocumentBox) {
        super.init()
        adopt(id, box)
    }

    private func adopt(_ id: String, _ box: _FinchDocumentBox) {
        self.id = id
        self.box = box
        box.document = self
        box.fileURL = fileURL
        box.isEditable = MainActor.assumeIsolated { _FinchDocuments.group(id)?.make != nil }
        (box as? PackageBox)?.attach()
    }

    convenience init(type typeName: String) throws {
        self.init()
        guard let type = UTType(typeName), let entry = MainActor.assumeIsolated({ _FinchDocuments.groupForNew(type) }),
              let new = entry.group.make?() else { throw CocoaError(.fileReadUnknown) }
        fileType = typeName
        adopt(entry.id, new)
    }

    override class var autosavesInPlace: Bool { true }

    override class var readableTypes: [String] {
        MainActor.assumeIsolated { _FinchDocuments.groups.flatMap(\.group.readable).map(\.identifier) }
    }

    override class func isNativeType(_ type: String) -> Bool { readableTypes.contains(type) }

    override func writableTypes(for saveOperation: NSDocument.SaveOperationType) -> [String] {
        MainActor.assumeIsolated { _FinchDocuments.group(id)?.writable ?? [] }.map(\.identifier)
    }

    override var fileURL: URL? {
        didSet {
            box?.fileURL = fileURL
            if let package = (box as? PackageBox)?.package, let fileURL { MainActor.assumeIsolated { package.move(to: fileURL) } }
        }
    }

    override func read(from url: URL, ofType typeName: String) throws {
        guard let type = UTType(typeName), let entry = MainActor.assumeIsolated({ _FinchDocuments.group(reading: type) }), let open = entry.group.open
        else { return try super.read(from: url, ofType: typeName) }
        if let package = (box as? PackageBox)?.package {
            MainActor.assumeIsolated { package.revert() }
        } else {
            adopt(entry.id, try open(url, entry.group.make != nil))
        }
    }

    override func writeSafely(to url: URL, ofType typeName: String, for operation: NSDocument.SaveOperationType) throws {
        guard let package = (box as? PackageBox)?.package else { return try super.writeSafely(to: url, ofType: typeName, for: operation) }
        try MainActor.assumeIsolated {
            try package.save()
            if operation == .saveOperation || operation == .autosaveInPlaceOperation, url.standardizedFileURL == fileURL?.standardizedFileURL { return }
            try package.copy(to: url)
        }
    }

    override func read(from fileWrapper: FileWrapper, ofType typeName: String) throws {
        guard let type = UTType(typeName) else { throw CocoaError(.fileReadUnknown) }
        let configuration = FileDocumentReadConfiguration(contentType: type, file: fileWrapper)
        if let box {
            // reverting
            try box.read(configuration)
        } else {
            guard let entry = MainActor.assumeIsolated({ _FinchDocuments.group(reading: type) }) else { throw CocoaError(.fileReadUnknown) }
            adopt(entry.id, try entry.group.read(configuration))
        }
    }

    override func fileWrapper(ofType typeName: String) throws -> FileWrapper {
        guard let type = UTType(typeName), let box else { throw CocoaError(.fileWriteUnknown) }
        let existing = try fileURL.flatMap { FileManager.default.fileExists(atPath: $0.path) ? try FileWrapper(url: $0) : nil }
        return try box.contents(as: type, existingFile: existing)
    }

    override func makeWindowControllers() {
        guard let box else { return }
        MainActor.assumeIsolated {
            let id = id
            guard let controller = _FinchWindows.openDocument(id: id, undoManager: undoManager, content: { _FinchDocuments.group(id)?.view(box) ?? AnyView(EmptyView()) })
            else { return }
            addWindowController(controller)
            controller.window?.title = displayName
        }
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        let saving: Set<Selector> = [#selector(save(_:)), #selector(saveAs(_:)), #selector(duplicate(_:)), #selector(revertToSaved(_:))]
        if let action = item.action, saving.contains(action), box?.isEditable == false { return false }
        return super.validateUserInterfaceItem(item)
    }
}

// MARK: - Launching

extension AppDelegate {
    /// What the delegate answers only for document apps, or when the app's own delegate does.
    static func answersForDocuments(_ selector: Selector) -> Bool? {
        MainActor.assumeIsolated {
            switch selector {
            case #selector(applicationOpenUntitledFile(_:)): _FinchWindows.startsWithDocuments
            case #selector(application(_:open:)): !_FinchDocuments.groups.isEmpty
            default: nil
            }
        }
    }

    @objc func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        if let answer = appDelegate?.applicationOpenUntitledFile?(sender) { return answer }
        return MainActor.assumeIsolated {
            if _FinchDocuments.groupForNew() == nil {
                // only viewers: something to view is asked for, as Apple's
                _FinchDocuments.controller.openDocument(nil)
                return true
            }
            return (try? _FinchDocuments.open(nil)) != nil
        }
    }

    @objc func application(_ application: NSApplication, open urls: [URL]) {
        if let open = appDelegate?.application(_:open:) { return open(application, urls) }
        for url in urls {
            _FinchDocuments.controller.openDocument(withContentsOf: url, display: true) { _, _, error in
                if let error { NSApp.presentError(error) }
            }
        }
    }
}

// MARK: - Actions

@available(macOS 13.0, *)
@MainActor
@preconcurrency
public struct NewDocumentAction {
    @MainActor
    @preconcurrency
    public func callAsFunction<D>(_ newDocument: @autoclosure @escaping @Sendable () -> D) where D: FileDocument {
        try? _FinchDocuments.open(newDocument())
    }

    @MainActor
    @preconcurrency
    public func callAsFunction<D>(_ newDocument: @escaping @Sendable () -> D) where D: ReferenceFileDocument {
        try? _FinchDocuments.open(newDocument())
    }
}

@available(macOS 14.0, *)
extension NewDocumentAction {
    @MainActor
    @preconcurrency
    public func callAsFunction(contentType: UTType) {
        try? _FinchDocuments.open(nil, contentType: contentType)
    }
}

@available(macOS 13.0, *)
@MainActor
public struct OpenDocumentAction {
    @MainActor
    public func callAsFunction(at url: URL) async throws {
        try await _FinchDocuments.controller.openDocument(withContentsOf: url, display: true)
    }
}


@available(macOS 13.0, *)
extension EnvironmentValues {
    public var newDocument: NewDocumentAction { MainActor.assumeIsolated { NewDocumentAction() } }

    public var openDocument: OpenDocumentAction { MainActor.assumeIsolated { OpenDocumentAction() } }
}

@available(macOS 15.0, *)
public struct NewDocumentButton<Label>: View where Label: View {
    var label: Label
    var action: () async throws -> Void

    @MainActor
    @preconcurrency
    public var body: some View {
        Button {
            Task { @MainActor in
                do { try await action() } catch { NSApp.presentError(error) }
            }
        } label: {
            label
        }
    }
}

@available(*, unavailable) extension NewDocumentButton: Sendable {}

@available(macOS 15.0, *)
extension NewDocumentButton where Label == Text {
    private init(_ label: Text?, action: @escaping () async throws -> Void) {
        self.label = label ?? Text(verbatim: "New Document")
        self.action = action
    }

    public init(_ label: Text? = nil, contentType: UTType? = nil) {
        self.init(label) { try await _FinchDocuments.open(nil, contentType: contentType) }
    }

    public init(_ title: LocalizedStringKey, contentType: UTType? = nil) { self.init(Text(title), contentType: contentType) }

    @_disfavoredOverload
    public init(_ title: LocalizedStringResource, contentType: UTType? = nil) { self.init(Text(title), contentType: contentType) }

    @_disfavoredOverload
    public init(_ title: some StringProtocol, contentType: UTType? = nil) { self.init(Text(title), contentType: contentType) }

    /// Preparing can be cancelled, by giving no document.
    private init<D>(_ label: Text?, _ contentType: UTType?, prepare: @escaping () async throws -> D?) {
        self.init(label) {
            if let document = try await prepare() { try await _FinchDocuments.open(document, contentType: contentType) }
        }
    }

    public init<D>(_ label: Text? = nil, for documentType: D.Type = D.self, contentType: UTType? = nil,
                   prepareDocument: @escaping () async throws -> D? = { nil }) where D: FileDocument {
        self.init(label, contentType, prepare: prepareDocument)
    }

    public init<D>(_ title: LocalizedStringKey, for documentType: D.Type = D.self, contentType: UTType? = nil,
                   prepareDocument: @escaping () async throws -> D? = { nil }) where D: FileDocument {
        self.init(Text(title), contentType, prepare: prepareDocument)
    }

    @_disfavoredOverload
    public init<D>(_ title: LocalizedStringResource, for documentType: D.Type = D.self, contentType: UTType? = nil,
                   prepareDocument: @escaping () async throws -> D? = { nil }) where D: FileDocument {
        self.init(Text(title), contentType, prepare: prepareDocument)
    }

    @_disfavoredOverload
    public init<D>(_ title: some StringProtocol, for documentType: D.Type = D.self, contentType: UTType? = nil,
                   prepareDocument: @escaping () async throws -> D? = { nil }) where D: FileDocument {
        self.init(Text(title), contentType, prepare: prepareDocument)
    }

    public init<D>(_ label: Text? = nil, for documentType: D.Type = D.self, contentType: UTType? = nil,
                   prepareDocument: @escaping () async throws -> D? = { nil }) where D: ReferenceFileDocument {
        self.init(label, contentType, prepare: prepareDocument)
    }

    public init<D>(_ title: LocalizedStringKey, for documentType: D.Type = D.self, contentType: UTType? = nil,
                   prepareDocument: @escaping () async throws -> D? = { nil }) where D: ReferenceFileDocument {
        self.init(Text(title), contentType, prepare: prepareDocument)
    }

    @_disfavoredOverload
    public init<D>(_ title: LocalizedStringResource, for documentType: D.Type = D.self, contentType: UTType? = nil,
                   prepareDocument: @escaping () async throws -> D? = { nil }) where D: ReferenceFileDocument {
        self.init(Text(title), contentType, prepare: prepareDocument)
    }

    @_disfavoredOverload
    public init<D>(_ title: some StringProtocol, for documentType: D.Type = D.self, contentType: UTType? = nil,
                   prepareDocument: @escaping () async throws -> D? = { nil }) where D: ReferenceFileDocument {
        self.init(Text(title), contentType, prepare: prepareDocument)
    }

    public init(_ label: Text? = nil, contentType: UTType, prepareDocumentURL: @escaping () async throws -> URL? = { nil }) {
        self.init(label) {
            if let url = try await prepareDocumentURL() {
                try await _FinchDocuments.controller.openDocument(withContentsOf: url, display: true)
            }
        }
    }

    public init(_ title: LocalizedStringKey, contentType: UTType, prepareDocumentURL: @escaping () async throws -> URL? = { nil }) {
        self.init(Text(title), contentType: contentType, prepareDocumentURL: prepareDocumentURL)
    }

    @_disfavoredOverload
    public init(_ title: LocalizedStringResource, contentType: UTType, prepareDocumentURL: @escaping () async throws -> URL? = { nil }) {
        self.init(Text(title), contentType: contentType, prepareDocumentURL: prepareDocumentURL)
    }

    @_disfavoredOverload
    public init(_ title: some StringProtocol, contentType: UTType, prepareDocumentURL: @escaping () async throws -> URL? = { nil }) {
        self.init(Text(title), contentType: contentType, prepareDocumentURL: prepareDocumentURL)
    }
}

@available(macOS 15.0, *)
public struct DefaultDocumentGroupLaunchActions: View {
    public init() {}

    @MainActor
    @preconcurrency
    public var body: some View { NewDocumentButton() }
}

@available(*, unavailable) extension DefaultDocumentGroupLaunchActions: Sendable {}
