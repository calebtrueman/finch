// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Cut, copy and paste, to Apple's interface: the Edit menu's commands (and their keys) with
// item providers or transferable values, over the general pasteboard. A command reaches the
// view's window when nothing focused in it takes the command itself; of several views in a
// window with the same command, the last to appear gets it (Apple's: the one with focus).

public import AppKit
public import CoreTransferable
public import Foundation
public import SwiftUICore
public import UniformTypeIdentifiers

// MARK: - Providers and pasteboards

/// Waits for an item provider's data, which it loads on another thread.
func _finchData(of provider: NSItemProvider, type: String) -> Data? {
    final class Box: @unchecked Sendable { var data: Data? }
    let box = Box(), done = DispatchSemaphore(value: 0)
    _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
        box.data = data
        done.signal()
    }
    // a provider that waits for the main thread can't be waited for: give up on it
    return done.wait(timeout: .now() + 5) == .success ? box.data : nil
}

nonisolated(unsafe) private var _finchSourceKey: UInt8 = 0

/// An item provider's data as a pasteboard item, each type loaded when asked for.
func _finchPasteboardItem(_ provider: NSItemProvider) -> NSPasteboardItem {
    final class Source: NSObject, NSPasteboardItemDataProvider {
        let provider: NSItemProvider
        init(_ provider: NSItemProvider) { self.provider = provider }

        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            if let data = _finchData(of: provider, type: type.rawValue) { item.setData(data, forType: type) }
        }
    }
    let item = NSPasteboardItem(), source = Source(provider)
    item.setDataProvider(source, forTypes: provider.registeredTypeIdentifiers.map { NSPasteboard.PasteboardType($0) })
    // the item doesn't hold its source
    objc_setAssociatedObject(item, &_finchSourceKey, source, .OBJC_ASSOCIATION_RETAIN)
    return item
}

func _finchProvider<T: Transferable>(_ item: T) -> NSItemProvider {
    let provider = NSItemProvider()
    provider.register(item)
    return provider
}

func _finchProviders<T: Transferable>(_ items: [T]) -> [NSItemProvider] { items.map { _finchProvider($0) } }

/// The types a transferable can be made from, as NSItemProvider has them.
func _finchImportedTypes<T: Transferable>(_ type: T.Type) -> [UTType] {
    if #available(macOS 15.2, *) { T.importedContentTypes() } else { [] }
}

private final class _FinchLoaded<T>: @unchecked Sendable {
    var values: [T?]
    let lock = NSLock()
    init(count: Int) { values = Array(repeating: nil, count: count) }
}

/// Makes values from providers, those that can be, and gives them on the main thread, in order.
func _finchLoad<T: Transferable>(_ type: T.Type, from providers: [NSItemProvider], then: @escaping ([T]) -> Void) {
    let loaded = _FinchLoaded<T>(count: providers.count), group = DispatchGroup()
    for (index, provider) in providers.enumerated() {
        group.enter()
        _ = provider.loadTransferable(type: type) { result in
            loaded.lock.withLock { loaded.values[index] = try? result.get() }
            group.leave()
        }
    }
    group.notify(queue: .main) { then(loaded.values.compactMap { $0 }) }
}

// MARK: - Commands

private func _finchCopy(_ providers: [NSItemProvider]) {
    guard !providers.isEmpty else { return }
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    // the data is put there now: what's copied is what there is now
    pasteboard.writeObjects(providers.map { provider in
        let item = NSPasteboardItem()
        for type in provider.registeredTypeIdentifiers {
            if let data = _finchData(of: provider, type: type) { item.setData(data, forType: .init(type)) }
        }
        return item
    })
}

@available(OpenSwiftUI_v1_0, *)
extension View {
    nonisolated public func onCopyCommand(perform payloadAction: (() -> [NSItemProvider])?) -> some View {
        background(_FinchCommandHost(selector: #selector(NSText.copy(_:)), action: payloadAction.map { action in { _finchCopy(action()) } }))
    }

    nonisolated public func onCutCommand(perform payloadAction: (() -> [NSItemProvider])?) -> some View {
        background(_FinchCommandHost(selector: #selector(NSText.cut(_:)), action: payloadAction.map { action in { _finchCopy(action()) } }))
    }

    nonisolated public func onPasteCommand(of supportedContentTypes: [UTType],
                                           perform payloadAction: @escaping ([NSItemProvider]) -> Void) -> some View {
        onPasteCommand(of: supportedContentTypes, validator: { $0.isEmpty ? nil : $0 }, perform: payloadAction)
    }

    nonisolated public func onPasteCommand<Payload>(of supportedContentTypes: [UTType], validator: @escaping ([NSItemProvider]) -> Payload?,
                                                    perform payloadAction: @escaping (Payload) -> Void) -> some View {
        let payload = { validator(_finchItemProviders(.general, supportedContentTypes)) }
        return background(_FinchCommandHost(selector: #selector(NSText.paste(_:)), isEnabled: { payload() != nil }, action: {
            if let payload = payload() { payloadAction(payload) }
        }))
    }

    nonisolated public func onPasteCommand(of supportedTypes: [String], perform payloadAction: @escaping ([NSItemProvider]) -> Void) -> some View {
        onPasteCommand(of: supportedTypes.compactMap { UTType($0) }, perform: payloadAction)
    }

    nonisolated public func onPasteCommand<Payload>(of supportedTypes: [String], validator: @escaping ([NSItemProvider]) -> Payload?,
                                                    perform payloadAction: @escaping (Payload) -> Void) -> some View {
        onPasteCommand(of: supportedTypes.compactMap { UTType($0) }, validator: validator, perform: payloadAction)
    }
}

@available(macOS 13.0, *)
extension View {
    nonisolated public func copyable<T>(_ payload: @autoclosure @escaping () -> [T]) -> some View where T: Transferable {
        onCopyCommand { _finchProviders(payload()) }
    }

    nonisolated public func cuttable<T>(for payloadType: T.Type = T.self, action: @escaping () -> [T]) -> some View where T: Transferable {
        onCutCommand { _finchProviders(action()) }
    }

    nonisolated public func pasteDestination<T>(for payloadType: T.Type = T.self, action: @escaping ([T]) -> Void,
                                                validator: @escaping ([T]) -> [T] = { $0 }) -> some View where T: Transferable {
        onPasteCommand(of: _finchImportedTypes(T.self)) { providers in
            _finchLoad(T.self, from: providers) { values in
                let values = validator(values)
                if !values.isEmpty { action(values) }
            }
        }
    }
}

// MARK: - PasteButton

/// A button that pastes, enabled while the pasteboard has something of its types.
@available(OpenSwiftUI_v1_0, *)
@MainActor
@preconcurrency
public struct PasteButton: View {
    private var isEnabled: () -> Bool
    private var paste: () -> Void
    @State private var changeCount = 0

    @MainActor
    @preconcurrency
    public init(supportedContentTypes: [UTType], payloadAction: @escaping ([NSItemProvider]) -> Void) {
        self.init(supportedContentTypes: supportedContentTypes, validator: { $0.isEmpty ? nil : $0 }, payloadAction: payloadAction)
    }

    @MainActor
    @preconcurrency
    public init<Payload>(supportedContentTypes: [UTType], validator: @escaping ([NSItemProvider]) -> Payload?,
                         payloadAction: @escaping (Payload) -> Void) {
        let payload = { validator(_finchItemProviders(.general, supportedContentTypes)) }
        isEnabled = { payload() != nil }
        paste = { if let payload = payload() { payloadAction(payload) } }
    }

    @available(macOS 13.0, *)
    @MainActor
    @preconcurrency
    public init<T>(payloadType: T.Type, onPaste: @escaping ([T]) -> Void) where T: Transferable {
        self.init(supportedContentTypes: _finchImportedTypes(T.self)) { _finchLoad(T.self, from: $0, then: onPaste) }
    }

    @MainActor
    @preconcurrency
    public init(supportedTypes: [String], payloadAction: @escaping ([NSItemProvider]) -> Void) {
        self.init(supportedContentTypes: supportedTypes.compactMap { UTType($0) }, payloadAction: payloadAction)
    }

    @MainActor
    @preconcurrency
    public init<Payload>(supportedTypes: [String], validator: @escaping ([NSItemProvider]) -> Payload?,
                         payloadAction: @escaping (Payload) -> Void) {
        self.init(supportedContentTypes: supportedTypes.compactMap { UTType($0) }, validator: validator, payloadAction: payloadAction)
    }

    @MainActor
    @preconcurrency
    public var body: some View {
        let _ = changeCount
        Button(action: paste) { Label("Paste", systemImage: "doc.on.clipboard") }
            .disabled(!isEnabled())
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                changeCount = NSPasteboard.general.changeCount
            }
    }
}

@available(*, unavailable) extension PasteButton: Sendable {}

// MARK: - Services

/// Gives the Services menu the view's items, and takes what a service returns.
private struct _FinchServicesHost: NSViewRepresentable {
    var exported: [UTType] = []
    var onExport: (() -> [NSItemProvider])?
    var imported: [UTType] = []
    var onImport: (([NSItemProvider]) -> Bool)?

    final class Responder: NSResponder, NSServicesMenuRequestor {
        var host = _FinchServicesHost()

        override func validRequestor(forSendType sent: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
            func takes(_ types: [UTType], _ type: NSPasteboard.PasteboardType?) -> Bool {
                guard let type else { return true }
                return types.contains { $0.identifier == type.rawValue || UTType(type.rawValue)?.conforms(to: $0) == true }
            }
            let gives = sent == nil || host.onExport != nil, gets = returnType == nil || host.onImport != nil
            if gives, gets, takes(host.exported, sent), takes(host.imported, returnType) { return self }
            return super.validRequestor(forSendType: sent, returnType: returnType)
        }

        func writeSelection(to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
            guard let providers = host.onExport?(), !providers.isEmpty else { return false }
            pasteboard.clearContents()
            return pasteboard.writeObjects(providers.map(_finchPasteboardItem))
        }

        func readSelection(from pasteboard: NSPasteboard) -> Bool {
            host.onImport?(_finchItemProviders(pasteboard, host.imported)) ?? false
        }
    }

    final class HostView: NSView {
        let responder = Responder()

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow new: NSWindow?) {
            super.viewWillMove(toWindow: new)
            guard new !== window else { return }
            var previous: NSResponder? = window
            while let next = previous?.nextResponder, next !== responder { previous = next }
            if previous?.nextResponder === responder { previous?.nextResponder = responder.nextResponder }
            responder.nextResponder = new?.nextResponder
            new?.nextResponder = responder
        }
    }

    func makeNSView(context: Context) -> HostView { HostView() }
    func updateNSView(_ view: HostView, context: Context) { view.responder.host = self }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: HostView, context: Context) -> CGSize? { .zero }
}

@available(macOS 12.0, *)
extension View {
    nonisolated public func exportsItemProviders(_ contentTypes: [UTType], onExport: @escaping () -> [NSItemProvider]) -> some View {
        background(_FinchServicesHost(exported: contentTypes, onExport: onExport))
    }

    nonisolated public func exportsItemProviders(_ contentTypes: [UTType], onExport: @escaping () -> [NSItemProvider],
                                                 onEdit: @escaping ([NSItemProvider]) -> Bool) -> some View {
        background(_FinchServicesHost(exported: contentTypes, onExport: onExport, imported: contentTypes, onImport: onEdit))
    }

    nonisolated public func importsItemProviders(_ contentTypes: [UTType], onImport: @escaping ([NSItemProvider]) -> Bool) -> some View {
        background(_FinchServicesHost(imported: contentTypes, onImport: onImport))
    }

    @available(macOS 13.0, *)
    nonisolated public func exportableToServices<T>(_ payload: @autoclosure @escaping () -> [T]) -> some View where T: Transferable {
        exportsItemProviders(_finchExportedTypes(T.self), onExport: { _finchProviders(payload()) })
    }

    @available(macOS 13.0, *)
    nonisolated public func exportableToServices<T>(_ payload: @autoclosure @escaping () -> [T],
                                                    onEdit: @escaping ([T]) -> Bool) -> some View where T: Transferable {
        exportsItemProviders(_finchExportedTypes(T.self), onExport: { _finchProviders(payload()) }, onEdit: { providers in
            _finchLoad(T.self, from: providers) { _ = onEdit($0) }
            return true
        })
    }

    @available(macOS 13.0, *)
    nonisolated public func importableFromServices<T>(for payloadType: T.Type = T.self, action: @escaping ([T]) -> Bool) -> some View
        where T: Transferable {
        importsItemProviders(_finchImportedTypes(T.self)) { providers in
            _finchLoad(T.self, from: providers) { _ = action($0) }
            return true
        }
    }
}

func _finchExportedTypes<T: Transferable>(_ type: T.Type) -> [UTType] {
    if #available(macOS 15.2, *) { T.exportedContentTypes() } else { [] }
}
