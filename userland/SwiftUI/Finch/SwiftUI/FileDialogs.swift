// SPDX-License-Identifier: MIT OR Apache-2.0
//
// fileImporter, fileExporter and fileMover, to Apple's interface: AppKit's open and save
// panels, as sheets on the key window when there is one, set up by the fileDialog modifiers
// around them. The importer gives the chosen URLs; the exporter writes documents or
// transferable items, one to a file the user names or several into a folder; the mover moves
// files, one to a new place or several into a folder.

import AppKit
public import CoreTransferable
public import Foundation
public import SwiftUICore
public import UniformTypeIdentifiers

// MARK: - Options

@available(macOS 14.0, *)
public struct FileDialogBrowserOptions: OptionSet {
    public let rawValue: Int

    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let enumeratePackages = FileDialogBrowserOptions(rawValue: 1 << 0)
    public static let includeHiddenFiles = FileDialogBrowserOptions(rawValue: 1 << 1)
    public static let displayFileExtensions = FileDialogBrowserOptions(rawValue: 1 << 2)
}

@available(*, unavailable) extension FileDialogBrowserOptions: Sendable {}

struct _FinchFileDialogOptions {
    var directory: URL?
    var identifier: String?
    var message, confirmation, filenameLabel: Text?
    var isEnabled: Predicate<URL>?
    var importsAliases = false
    var browser: FileDialogBrowserOptions = []

    @MainActor
    func apply(to panel: NSSavePanel, environment: EnvironmentValues) {
        if let directory { panel.directoryURL = directory }
        if let identifier { panel.identifier = NSUserInterfaceItemIdentifier(identifier) }
        if let message { panel.message = message._resolveText(in: environment) }
        if let confirmation { panel.prompt = confirmation._resolveText(in: environment) }
        if let filenameLabel { panel.nameFieldLabel = filenameLabel._resolveText(in: environment) }
        panel.treatsFilePackagesAsDirectories = browser.contains(.enumeratePackages)
        panel.showsHiddenFiles = browser.contains(.includeHiddenFiles)
        if browser.contains(.displayFileExtensions) { panel.isExtensionHidden = false }
        if let open = panel as? NSOpenPanel { open.resolvesAliases = !importsAliases }
    }
}

private struct _FinchFileDialogOptionsKey: EnvironmentKey {
    static var defaultValue: _FinchFileDialogOptions { .init() }
}

extension EnvironmentValues {
    var _finchFileDialog: _FinchFileDialogOptions {
        get { self[_FinchFileDialogOptionsKey.self] }
        set { self[_FinchFileDialogOptionsKey.self] = newValue }
    }
}

@available(macOS 14.0, *)
extension View {
    nonisolated public func fileDialogDefaultDirectory(_ defaultDirectory: URL?) -> some View {
        transformEnvironment(\._finchFileDialog) { $0.directory = defaultDirectory }
    }

    nonisolated public func fileDialogCustomizationID(_ id: String) -> some View {
        transformEnvironment(\._finchFileDialog) { $0.identifier = id }
    }

    nonisolated public func fileDialogMessage(_ message: Text?) -> some View {
        transformEnvironment(\._finchFileDialog) { $0.message = message }
    }

    nonisolated public func fileDialogMessage(_ messageKey: LocalizedStringKey) -> some View { fileDialogMessage(Text(messageKey)) }

    @_disfavoredOverload
    nonisolated public func fileDialogMessage(_ messageResource: LocalizedStringResource) -> some View { fileDialogMessage(Text(messageResource)) }

    @_disfavoredOverload
    nonisolated public func fileDialogMessage<S>(_ message: S) -> some View where S: StringProtocol { fileDialogMessage(Text(message)) }

    nonisolated public func fileDialogConfirmationLabel(_ label: Text?) -> some View {
        transformEnvironment(\._finchFileDialog) { $0.confirmation = label }
    }

    nonisolated public func fileDialogConfirmationLabel(_ labelKey: LocalizedStringKey) -> some View { fileDialogConfirmationLabel(Text(labelKey)) }

    @_disfavoredOverload
    nonisolated public func fileDialogConfirmationLabel(_ label: LocalizedStringResource) -> some View { fileDialogConfirmationLabel(Text(label)) }

    @_disfavoredOverload
    nonisolated public func fileDialogConfirmationLabel<S>(_ label: S) -> some View where S: StringProtocol { fileDialogConfirmationLabel(Text(label)) }

    nonisolated public func fileExporterFilenameLabel(_ label: Text?) -> some View {
        transformEnvironment(\._finchFileDialog) { $0.filenameLabel = label }
    }

    nonisolated public func fileExporterFilenameLabel(_ labelKey: LocalizedStringKey) -> some View { fileExporterFilenameLabel(Text(labelKey)) }

    @_disfavoredOverload
    nonisolated public func fileExporterFilenameLabel(_ label: LocalizedStringResource) -> some View { fileExporterFilenameLabel(Text(label)) }

    @_disfavoredOverload
    nonisolated public func fileExporterFilenameLabel<S>(_ label: S) -> some View where S: StringProtocol { fileExporterFilenameLabel(Text(label)) }

    nonisolated public func fileDialogURLEnabled(_ predicate: Predicate<URL>) -> some View {
        transformEnvironment(\._finchFileDialog) { $0.isEnabled = predicate }
    }

    nonisolated public func fileDialogImportsUnresolvedAliases(_ imports: Bool) -> some View {
        transformEnvironment(\._finchFileDialog) { $0.importsAliases = imports }
    }

    nonisolated public func fileDialogBrowserOptions(_ options: FileDialogBrowserOptions) -> some View {
        transformEnvironment(\._finchFileDialog) { $0.browser = options }
    }
}

// MARK: - Showing a panel

/// Greys out the files an app's predicate doesn't take.
private final class _FinchPanelDelegate: NSObject, NSOpenSavePanelDelegate {
    var isEnabled: Predicate<URL>

    init(_ isEnabled: Predicate<URL>) { self.isEnabled = isEnabled }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool { (try? isEnabled.evaluate(url)) ?? true }
}

/// Shows a panel when the binding turns true, and then does something with the answer.
private struct _FinchFileDialog: ViewModifier {
    var isPresented: Binding<Bool>
    var makePanel: @MainActor () -> NSSavePanel
    /// The URLs chosen, none when cancelled.
    var finish: ([URL]) -> Void
    @Environment(\.self) private var environment

    func body(content: Content) -> some View {
        content.onChange(of: isPresented.wrappedValue, initial: true) { _, presented in
            if presented { present() }
        }
    }

    private func present() {
        let panel = makePanel()
        environment._finchFileDialog.apply(to: panel, environment: environment)
        // the panel doesn't hold its delegate: the completion does
        let delegate = environment._finchFileDialog.isEnabled.map(_FinchPanelDelegate.init)
        panel.delegate = delegate
        let done: (NSApplication.ModalResponse) -> Void = { response in
            withExtendedLifetime(delegate) {}
            isPresented.wrappedValue = false
            guard response == .OK else { return finish([]) }
            finish((panel as? NSOpenPanel)?.urls ?? panel.url.map { [$0] } ?? [])
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: done)
        } else {
            done(panel.runModal())
        }
    }
}

/// A panel that asks for a folder to put things in.
@MainActor
private func _finchFolderPanel(_ prompt: String) -> NSOpenPanel {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.prompt = prompt
    return panel
}

/// The file in a folder with a name nothing there has yet.
func _finchFreeURL(in folder: URL, name: String, extension ext: String?) -> URL {
    for number in 1... {
        var url = folder.appendingPathComponent(number == 1 ? name : "\(name) \(number)")
        if let ext, url.pathExtension != ext { url.appendPathExtension(ext) }
        if !FileManager.default.fileExists(atPath: url.path) { return url }
    }
    return folder
}

// MARK: - Importing

@available(OpenSwiftUI_v2_0, *)
extension View {
    nonisolated private func _finchImporter(_ isPresented: Binding<Bool>, _ types: [UTType], multiple: Bool,
                                            _ onCompletion: @escaping ([URL]) -> Void, _ onCancellation: @escaping () -> Void) -> some View {
        modifier(_FinchFileDialog(isPresented: isPresented, makePanel: {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = types
            panel.allowsMultipleSelection = multiple
            panel.canChooseDirectories = types.contains(.folder) || types.contains(.directory)
            return panel
        }, finish: { $0.isEmpty ? onCancellation() : onCompletion($0) }))
    }

    nonisolated public func fileImporter(isPresented: Binding<Bool>, allowedContentTypes: [UTType],
                                         onCompletion: @escaping (_ result: Result<URL, any Error>) -> Void) -> some View {
        _finchImporter(isPresented, allowedContentTypes, multiple: false, { onCompletion(.success($0[0])) }, {})
    }

    nonisolated public func fileImporter(isPresented: Binding<Bool>, allowedContentTypes: [UTType], allowsMultipleSelection: Bool,
                                         onCompletion: @escaping (_ result: Result<[URL], any Error>) -> Void) -> some View {
        _finchImporter(isPresented, allowedContentTypes, multiple: allowsMultipleSelection, { onCompletion(.success($0)) }, {})
    }

    @available(OpenSwiftUI_v5_0, *)
    nonisolated public func fileImporter(isPresented: Binding<Bool>, allowedContentTypes: [UTType], allowsMultipleSelection: Bool,
                                         onCompletion: @escaping (_ result: Result<[URL], any Error>) -> Void,
                                         onCancellation: @escaping () -> Void) -> some View {
        _finchImporter(isPresented, allowedContentTypes, multiple: allowsMultipleSelection, { onCompletion(.success($0)) }, onCancellation)
    }
}

// MARK: - Exporting

/// How to write a thing to a file.
struct _FinchExport {
    /// The types it can be written as.
    var types: [UTType]
    var write: (URL, UTType) async throws -> Void

    init<D: FileDocument>(_ document: D, _ types: [UTType]) {
        self.types = types.isEmpty ? D.writableContentTypes : types
        write = { url, type in
            let wrapper = try document.fileWrapper(configuration: .init(contentType: type, existingFile: nil))
            try wrapper.write(to: url, options: .atomic, originalContentsURL: nil)
        }
    }

    init<D: ReferenceFileDocument>(reference document: D, _ types: [UTType]) {
        self.types = types.isEmpty ? D.writableContentTypes : types
        write = { url, type in
            let wrapper = try document.fileWrapper(snapshot: document.snapshot(contentType: type),
                                                   configuration: .init(contentType: type, existingFile: nil))
            try wrapper.write(to: url, options: .atomic, originalContentsURL: nil)
        }
    }

    init<T: Transferable>(item: T, _ types: [UTType]) {
        let provider = NSItemProvider()
        provider.register(item)
        self.types = types.isEmpty ? provider.registeredContentTypes : types
        write = { url, type in
            let data = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, any Error>) in
                _ = provider.loadDataRepresentation(for: type) { data, error in
                    continuation.resume(with: data.map { .success($0) } ?? .failure(error ?? CocoaError(.fileWriteUnknown)))
                }
            }
            try data.write(to: url, options: .atomic)
        }
    }
}

@available(OpenSwiftUI_v2_0, *)
extension View {
    nonisolated private func _finchExporter(_ isPresented: Binding<Bool>, _ export: @escaping () -> _FinchExport?, name: String?,
                                            _ onCompletion: @escaping (Result<URL, any Error>) -> Void,
                                            _ onCancellation: @escaping () -> Void) -> some View {
        modifier(_FinchFileDialog(isPresented: isPresented, makePanel: {
            let panel = NSSavePanel()
            panel.allowedContentTypes = export()?.types ?? []
            if let name { panel.nameFieldStringValue = name }
            return panel
        }, finish: { urls in
            guard let url = urls.first, let export = export() else { return onCancellation() }
            // the type the name's extension says, among the ones offered
            let type = export.types.first { $0.preferredFilenameExtension == url.pathExtension } ?? export.types.first ?? .data
            Task { @MainActor in
                do {
                    try await export.write(url, type)
                    onCompletion(.success(url))
                } catch {
                    onCompletion(.failure(error))
                }
            }
        }))
    }

    nonisolated private func _finchExporter(_ isPresented: Binding<Bool>, all exports: @escaping () -> [_FinchExport],
                                            _ onCompletion: @escaping (Result<[URL], any Error>) -> Void,
                                            _ onCancellation: @escaping () -> Void) -> some View {
        modifier(_FinchFileDialog(isPresented: isPresented, makePanel: { _finchFolderPanel("Export") }, finish: { urls in
            guard let folder = urls.first else { return onCancellation() }
            Task { @MainActor in
                do {
                    var written: [URL] = []
                    for export in exports() {
                        let type = export.types.first ?? .data
                        let url = _finchFreeURL(in: folder, name: "Untitled", extension: type.preferredFilenameExtension)
                        try await export.write(url, type)
                        written.append(url)
                    }
                    onCompletion(.success(written))
                } catch {
                    onCompletion(.failure(error))
                }
            }
        }))
    }

    nonisolated public func fileExporter<D>(isPresented: Binding<Bool>, document: D?, contentType: UTType, defaultFilename: String? = nil,
                                            onCompletion: @escaping (_ result: Result<URL, any Error>) -> Void) -> some View
        where D: FileDocument {
        _finchExporter(isPresented, { document.map { _FinchExport($0, [contentType]) } }, name: defaultFilename, onCompletion, {})
    }

    nonisolated public func fileExporter<C>(isPresented: Binding<Bool>, documents: C, contentType: UTType,
                                            onCompletion: @escaping (_ result: Result<[URL], any Error>) -> Void) -> some View
        where C: Collection, C.Element: FileDocument {
        _finchExporter(isPresented, all: { documents.map { _FinchExport($0, [contentType]) } }, onCompletion, {})
    }

    @available(macOS 14.0, *)
    nonisolated public func fileExporter<D>(isPresented: Binding<Bool>, document: D?, contentTypes: [UTType] = [],
                                            defaultFilename: String? = nil, onCompletion: @escaping (Result<URL, any Error>) -> Void,
                                            onCancellation: @escaping () -> Void = {}) -> some View where D: FileDocument {
        _finchExporter(isPresented, { document.map { _FinchExport($0, contentTypes) } }, name: defaultFilename, onCompletion, onCancellation)
    }

    @available(macOS 14.0, *)
    nonisolated public func fileExporter<C>(isPresented: Binding<Bool>, documents: C, contentTypes: [UTType] = [],
                                            onCompletion: @escaping (Result<[URL], any Error>) -> Void,
                                            onCancellation: @escaping () -> Void = {}) -> some View
        where C: Collection, C.Element: FileDocument {
        _finchExporter(isPresented, all: { documents.map { _FinchExport($0, contentTypes) } }, onCompletion, onCancellation)
    }

    nonisolated public func fileExporter<D>(isPresented: Binding<Bool>, document: D?, contentType: UTType, defaultFilename: String? = nil,
                                            onCompletion: @escaping (_ result: Result<URL, any Error>) -> Void) -> some View
        where D: ReferenceFileDocument {
        _finchExporter(isPresented, { document.map { _FinchExport(reference: $0, [contentType]) } }, name: defaultFilename, onCompletion, {})
    }

    nonisolated public func fileExporter<C>(isPresented: Binding<Bool>, documents: C, contentType: UTType,
                                            onCompletion: @escaping (_ result: Result<[URL], any Error>) -> Void) -> some View
        where C: Collection, C.Element: ReferenceFileDocument {
        _finchExporter(isPresented, all: { documents.map { _FinchExport(reference: $0, [contentType]) } }, onCompletion, {})
    }

    @available(macOS 14.0, *)
    nonisolated public func fileExporter<D>(isPresented: Binding<Bool>, document: D?, contentTypes: [UTType] = [],
                                            defaultFilename: String? = nil, onCompletion: @escaping (Result<URL, any Error>) -> Void,
                                            onCancellation: @escaping () -> Void = {}) -> some View where D: ReferenceFileDocument {
        _finchExporter(isPresented, { document.map { _FinchExport(reference: $0, contentTypes) } }, name: defaultFilename, onCompletion, onCancellation)
    }

    @available(macOS 14.0, *)
    nonisolated public func fileExporter<C>(isPresented: Binding<Bool>, documents: C, contentTypes: [UTType] = [],
                                            onCompletion: @escaping (Result<[URL], any Error>) -> Void,
                                            onCancellation: @escaping () -> Void = {}) -> some View
        where C: Collection, C.Element: ReferenceFileDocument {
        _finchExporter(isPresented, all: { documents.map { _FinchExport(reference: $0, contentTypes) } }, onCompletion, onCancellation)
    }

    @available(macOS 14.0, *)
    nonisolated public func fileExporter<T>(isPresented: Binding<Bool>, item: T?, contentTypes: [UTType] = [], defaultFilename: String? = nil,
                                            onCompletion: @escaping (Result<URL, any Error>) -> Void,
                                            onCancellation: @escaping () -> Void = {}) -> some View where T: Transferable {
        _finchExporter(isPresented, { item.map { _FinchExport(item: $0, contentTypes) } }, name: defaultFilename, onCompletion, onCancellation)
    }

    @available(macOS 14.0, *)
    nonisolated public func fileExporter<C, T>(isPresented: Binding<Bool>, items: C, contentTypes: [UTType] = [],
                                               onCompletion: @escaping (Result<[URL], any Error>) -> Void,
                                               onCancellation: @escaping () -> Void = {}) -> some View
        where C: Collection, T: Transferable, T == C.Element {
        _finchExporter(isPresented, all: { items.map { _FinchExport(item: $0, contentTypes) } }, onCompletion, onCancellation)
    }
}

// MARK: - Moving

@available(OpenSwiftUI_v2_0, *)
extension View {
    nonisolated private func _finchMover(_ isPresented: Binding<Bool>, _ files: [URL], _ onCompletion: @escaping (Result<[URL], any Error>) -> Void,
                                         _ onCancellation: @escaping () -> Void) -> some View {
        modifier(_FinchFileDialog(isPresented: isPresented, makePanel: { _finchFolderPanel("Move") }, finish: { urls in
            guard let folder = urls.first else { return onCancellation() }
            onCompletion(Result {
                try files.map { file in
                    let new = folder.appendingPathComponent(file.lastPathComponent)
                    try FileManager.default.moveItem(at: file, to: new)
                    return new
                }
            })
        }))
    }

    nonisolated public func fileMover(isPresented: Binding<Bool>, file: URL?,
                                      onCompletion: @escaping (_ result: Result<URL, any Error>) -> Void) -> some View {
        _finchMover(isPresented, file.map { [$0] } ?? [], { result in
            if let moved = result.map(\.first)._finchPresent { onCompletion(moved) }
        }, {})
    }

    nonisolated public func fileMover<C>(isPresented: Binding<Bool>, files: C,
                                         onCompletion: @escaping (_ result: Result<[URL], any Error>) -> Void) -> some View
        where C: Collection, C.Element == URL {
        _finchMover(isPresented, Array(files), onCompletion, {})
    }

    @available(macOS 14.0, *)
    nonisolated public func fileMover(isPresented: Binding<Bool>, file: URL?, onCompletion: @escaping (Result<URL, any Error>) -> Void,
                                      onCancellation: @escaping () -> Void) -> some View {
        _finchMover(isPresented, file.map { [$0] } ?? [], { result in
            if let moved = result.map(\.first)._finchPresent { onCompletion(moved) }
        }, onCancellation)
    }

    @available(macOS 14.0, *)
    nonisolated public func fileMover<C>(isPresented: Binding<Bool>, files: C, onCompletion: @escaping (Result<[URL], any Error>) -> Void,
                                         onCancellation: @escaping () -> Void) -> some View where C: Collection, C.Element == URL {
        _finchMover(isPresented, Array(files), onCompletion, onCancellation)
    }
}

extension Result where Success == URL?, Failure == any Error {
    /// The result without its optional; nil for a success with nothing.
    fileprivate var _finchPresent: Result<URL, any Error>? {
        switch self {
        case let .success(url): url.map { .success($0) }
        case let .failure(error): .failure(error)
        }
    }
}
