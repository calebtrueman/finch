// SPDX-License-Identifier: MIT OR Apache-2.0
//
// SwiftUI scenes in an app whose life cycle is AppKit's: they are the app's once it adds them, and
// the actions in their environment open their windows. Also the scene for Assistive Access, which
// a Mac doesn't have.

public import AppKit
@_spi(ForOpenSwiftUIOnly)
public import SwiftUICore

/// The scenes as an app, which is what has a graph.
private struct _FinchRepresentedApp<Root: Scene>: App {
    var root: Root

    init(root: Root) { self.root = root }
    init() { fatalError("made with its scenes") }

    var body: some Scene { root }
}

@available(macOS 26.0, *)
@MainActor
open class NSHostingSceneRepresentation<Content> where Content: Scene {
    let graph: AppGraph

    public init(@SceneBuilder rootScene: () -> Content) {
        let app = _FinchRepresentedApp(root: rootScene())
        graph = Update.dispatchImmediately(reason: nil) {
            let graph = AppGraph(app: app)
            graph.instantiate()
            return graph
        }
    }

    /// Where the scenes' actions are: openWindow, dismissWindow and openSettings.
    public var environment: EnvironmentValues { EnvironmentValues() }
}

@available(*, unavailable) extension NSHostingSceneRepresentation: Sendable {}

@available(macOS 26.0, *)
extension NSApplication {
    @MainActor
    @preconcurrency
    public func addSceneRepresentation<C>(_ representation: NSHostingSceneRepresentation<C>) where C: Scene {
        _FinchWindows.add(representation.graph)
        // the bodies of scenes without windows do their work as the list is read
        _ = representation.graph.rootSceneList
    }
}

// MARK: - Assistive Access

/// The scene an app shows in Assistive Access: none on a Mac.
@available(macOS 26.0, *)
public struct AssistiveAccess<Content>: Scene where Content: View {
    public init(@ViewBuilder content: () -> Content) {}

    @MainActor
    @preconcurrency
    public var body: some Scene { _EmptyScene() }
}

@available(*, unavailable) extension AssistiveAccess: Sendable {}

// MARK: - What this Mac doesn't have

@available(macOS 15.0, *)
extension EnvironmentValues {
    /// Whether a view may ask the person to authenticate where the app is shown.
    public var isUserAuthenticationEnabled: Bool { false }
}

/// A device that shows an app's immersive content for it.
@available(macOS 26.0, *)
public struct RemoteDeviceIdentifier: Sendable, Hashable {
    private var id: UUID
}

@available(macOS 26.0, *)
extension EnvironmentValues {
    /// The device the content is shown on, when it isn't this one.
    public var remoteDeviceIdentifier: RemoteDeviceIdentifier? { nil }
}

extension Subview {
    @available(macOS 26.0, *)
    public enum ContainerSizingOptions: Sendable {
        case uniform(axis: Axis.Set)
        case variable
    }
}
