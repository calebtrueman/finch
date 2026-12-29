// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Containers and contexts for views and scenes. A container that is described by its models is
// made once, for as long as the view or scene is there.

import AppKit
import Combine
import Foundation
public import SwiftData
public import SwiftUI

private struct ContainerDescription {
    var types: [any PersistentModel.Type]
    var inMemory: Bool
    var isAutosaveEnabled: Bool
    var isUndoEnabled: Bool
    var onSetup: (Result<ModelContainer, any Error>) -> Void
}

@MainActor
private final class ContainerHolder: ObservableObject {
    private var made: Result<ModelContainer, any Error>?
    private var wasToldOf = false
    private var observer: (any NSObjectProtocol)?

    nonisolated init() {}

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    func context(_ description: ContainerDescription) -> ModelContext? {
        let result = made ?? Result { try ModelContainer(for: Schema(description.types), configurations: [ModelConfiguration(isStoredInMemoryOnly: description.inMemory)]) }
        if made == nil {
            made = result
            if case .success(let container) = result { container.mainContext.autosaveEnabled = description.isAutosaveEnabled }
        }
        return try? result.get().mainContext
    }

    func tell(_ description: ContainerDescription) {
        guard let made, !wasToldOf else { return }
        wasToldOf = true
        description.onSetup(made)
    }

    /// A scene's windows have undo managers of their own: changes are the front window's to undo.
    func followWindows(_ description: ContainerDescription) {
        guard description.isUndoEnabled, observer == nil, let context = context(description) else { return }
        context.undoManager = NSApp?.keyWindow?.undoManager
        observer = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak context] note in
            MainActor.assumeIsolated {
                if let undoManager = (note.object as? NSWindow)?.undoManager, context?.undoManager !== undoManager { context?.undoManager = undoManager }
            }
        }
    }
}

private struct ContainerModifier: ViewModifier {
    var description: ContainerDescription
    @StateObject private var holder = ContainerHolder()
    @Environment(\.undoManager) private var undoManager
    @Environment(\.modelContext) private var outer

    func body(content: Content) -> some View {
        let context = holder.context(description)
        if description.isUndoEnabled, let context, let undoManager, context.undoManager !== undoManager { context.undoManager = undoManager }
        return content
            .environment(\.modelContext, context ?? outer)
            .onAppear { holder.tell(description) }
    }
}

private struct ContainerScene<Content: Scene>: Scene {
    var content: Content
    var description: ContainerDescription
    @StateObject private var holder = ContainerHolder()
    @Environment(\.modelContext) private var outer

    var body: some Scene {
        let context = holder.context(description)
        DispatchQueue.main.async {
            holder.followWindows(description)
            holder.tell(description)
        }
        return content.environment(\.modelContext, context ?? outer)
    }
}

@available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *)
extension View {
    @MainActor @preconcurrency
    public func modelContext(_ modelContext: ModelContext) -> some View { environment(\.modelContext, modelContext) }

    @MainActor @preconcurrency
    public func modelContainer(for modelType: any PersistentModel.Type, inMemory: Bool = false, isAutosaveEnabled: Bool = true, isUndoEnabled: Bool = false,
                               onSetup: @escaping (Result<ModelContainer, any Error>) -> Void = { _ in }) -> some View {
        modelContainer(for: [modelType], inMemory: inMemory, isAutosaveEnabled: isAutosaveEnabled, isUndoEnabled: isUndoEnabled, onSetup: onSetup)
    }

    @MainActor @preconcurrency
    public func modelContainer(for modelTypes: [any PersistentModel.Type], inMemory: Bool = false, isAutosaveEnabled: Bool = true, isUndoEnabled: Bool = false,
                               onSetup: @escaping (Result<ModelContainer, any Error>) -> Void = { _ in }) -> some View {
        modifier(ContainerModifier(description: ContainerDescription(types: modelTypes, inMemory: inMemory, isAutosaveEnabled: isAutosaveEnabled,
                                                                     isUndoEnabled: isUndoEnabled, onSetup: onSetup)))
    }

    @MainActor @preconcurrency
    public func modelContainer(_ container: ModelContainer) -> some View { modelContext(container.mainContext) }
}

@available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *)
extension Scene {
    @MainActor @preconcurrency
    public func modelContext(_ modelContext: ModelContext) -> some Scene { environment(\.modelContext, modelContext) }

    @MainActor @preconcurrency
    public func modelContainer(for modelType: any PersistentModel.Type, inMemory: Bool = false, isAutosaveEnabled: Bool = true, isUndoEnabled: Bool = false,
                               onSetup: @escaping (Result<ModelContainer, any Error>) -> Void = { _ in }) -> some Scene {
        modelContainer(for: [modelType], inMemory: inMemory, isAutosaveEnabled: isAutosaveEnabled, isUndoEnabled: isUndoEnabled, onSetup: onSetup)
    }

    @MainActor @preconcurrency
    public func modelContainer(for modelTypes: [any PersistentModel.Type], inMemory: Bool = false, isAutosaveEnabled: Bool = true, isUndoEnabled: Bool = false,
                               onSetup: @escaping (Result<ModelContainer, any Error>) -> Void = { _ in }) -> some Scene {
        ContainerScene(content: self, description: ContainerDescription(types: modelTypes, inMemory: inMemory, isAutosaveEnabled: isAutosaveEnabled,
                                                                        isUndoEnabled: isUndoEnabled, onSetup: onSetup))
    }

    @MainActor @preconcurrency
    public func modelContainer(_ container: ModelContainer) -> some Scene { modelContext(container.mainContext) }
}
