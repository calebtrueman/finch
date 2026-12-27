// SPDX-License-Identifier: MIT OR Apache-2.0
//
// ExtensionFoundation.framework: Finch's, to Apple's interface: what an app extension is made of
// (AppExtension, its configuration, the point it extends), and its main function, which serves
// the connections that come to it. Finch has no register of extensions and starts none, so the
// host's side isn't here: AppExtensionPoint.Monitor, AppExtensionIdentity, AppExtensionProcess.

public import Foundation
public import XPC

// MARK: - Extensions

@available(macOS 13.0, *)
public protocol AppExtension {
    associatedtype Configuration: AppExtensionConfiguration
    @preconcurrency @MainActor var configuration: Configuration { get }
    @preconcurrency @MainActor init()

    @available(macOS 26.2, *)
    typealias Identifier = AppExtensionPoint.Identifier
    @available(macOS 26.2, *)
    typealias Implementing = AppExtensionPoint.Capabilities
    @available(macOS 26.2, *)
    typealias Bind = AppExtensionPoint.Bind
    @available(macOS 26.2, *)
    @MainActor @AppExtensionPoint.Bind var extensionPoint: AppExtensionPoint { get }
}

@available(macOS 26.2, *)
extension AppExtension {
    @available(macOS 26.2, *)
    @MainActor public var extensionPoint: AppExtensionPoint {
        guard let own = AppExtensionPoint.current else { return AppExtensionPoint(error: .onlyAppExtensionsCanBindToAppExtensionPoints) }
        return AppExtensionPoint(id: own)
    }
}

@available(macOS 13.0, *)
extension AppExtension {
    /// Makes the extension and serves it, for as long as its process lives.
    @preconcurrency @MainActor public static func main() throws {
        let configuration = Self().configuration
        guard Bundle.main.object(forInfoDictionaryKey: "EXAppExtensionAttributes") != nil,
              Bundle.main.bundleURL.pathExtension == "appex" else { fatalError("Unrecognized extension type") }
        if #available(macOS 26.0, *), let handler = (configuration as? ConnectionHandler)?.sessions, let name = Bundle.main.bundleIdentifier {
            let listener = try XPCListener(service: name) { handler($0) }
            withExtendedLifetime(listener) { dispatchMain() }
        }
        let connections = Connections(configuration)
        let listener = NSXPCListener.service()
        listener.delegate = connections
        // (doesn't return)
        withExtendedLifetime(connections) { listener.resume() }
    }
}

private final class Connections: NSObject, NSXPCListenerDelegate {
    let configuration: any AppExtensionConfiguration

    init(_ configuration: any AppExtensionConfiguration) { self.configuration = configuration }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        configuration.accept(connection: connection)
    }
}

@available(macOS 13.0, *)
@preconcurrency @MainActor
public protocol AppExtensionConfiguration: Sendable {
    nonisolated func accept(connection: NSXPCConnection) -> Bool
}

/// A configuration that hands an extension's connections, or sessions, to a closure.
@available(macOS 26.0, *)
@MainActor @preconcurrency
public struct ConnectionHandler: AppExtensionConfiguration {
    nonisolated let sessions: (@Sendable (XPCListener.IncomingSessionRequest) -> XPCListener.IncomingSessionRequest.Decision)?
    nonisolated let connections: (@Sendable (NSXPCConnection) -> Bool)?

    @MainActor @preconcurrency
    public init(onSessionRequest requestHandler: @escaping @Sendable (XPCListener.IncomingSessionRequest)
        -> XPCListener.IncomingSessionRequest.Decision) {
        sessions = requestHandler
        connections = nil
    }

    @MainActor @preconcurrency
    public init(onConnection connectionHandler: @escaping @Sendable (NSXPCConnection) -> Bool) {
        sessions = nil
        connections = connectionHandler
    }

    nonisolated public func accept(connection: NSXPCConnection) -> Bool { connections?(connection) ?? false }
}

// MARK: - Extension points

/// What apps open to extensions, and an extension binds to.
@available(macOS 26.0, *)
public struct AppExtensionPoint: Sendable, Identifiable, Hashable, Equatable {
    public enum Error: Swift.Error {
        case unspecifiedAppExtensionPointName
        case hostMustBeApplicationOrAppExtension
        case hostMustHaveBundleIdentifier
        case hostMustDefineAppExtensionPoint(String)
        case invalidAppExtensionPoint
        @_spi(Finch) case onlyAppExtensionsCanBindToAppExtensionPoints
    }

    public protocol Attribute {}

    @resultBuilder
    public struct Definition {
        /// The point an app opens: its name, after the app's identifier.
        public static func buildBlock<each T>(_ name: Name, _ attributes: repeat each T) -> AppExtensionPoint
            where repeat each T: Attribute {
            guard ["app", "appex"].contains(Bundle.main.bundleURL.pathExtension) else {
                return AppExtensionPoint(error: .hostMustBeApplicationOrAppExtension)
            }
            guard let host = Bundle.main.bundleIdentifier else { return AppExtensionPoint(error: .hostMustHaveBundleIdentifier) }
            guard !name.value.isEmpty else { return AppExtensionPoint(error: .unspecifiedAppExtensionPointName) }
            return AppExtensionPoint(id: "\(host).\(name.value)")
        }
    }

    @resultBuilder
    public struct Bind {
        public static func buildBlock(_ identifier: Identifier) -> AppExtensionPoint { bound(identifier, Capabilities()) }

        @available(macOS 26.2, *)
        public static func buildBlock(_ identifier: Identifier, _ capabilities: Capabilities) -> AppExtensionPoint {
            bound(identifier, capabilities)
        }

        private static func bound(_ identifier: Identifier, _ capabilities: Capabilities) -> AppExtensionPoint {
            guard Bundle.main.bundleURL.pathExtension == "appex", AppExtensionPoint.current != nil else {
                return AppExtensionPoint(error: .onlyAppExtensionsCanBindToAppExtensionPoints)
            }
            return AppExtensionPoint(id: identifier.value, capabilities: capabilities)
        }
    }

    let error: Error?
    let capabilities: Capabilities
    /// (a point that couldn't be made has why as its identifier, as Apple's does)
    public let id: String

    init(id: String, capabilities: Capabilities = Capabilities()) {
        error = nil
        self.capabilities = capabilities
        self.id = id
    }

    init(error: Error) {
        self.error = error
        capabilities = Capabilities()
        id = error.localizedDescription
    }

    /// The point that this process, an extension, says it extends.
    static var current: String? {
        let attributes = Bundle.main.object(forInfoDictionaryKey: "EXAppExtensionAttributes") as? [String: Any]
        return attributes?["EXExtensionPointIdentifier"] as? String
    }

    /// The registered point of an identifier: none is, on Finch.
    public init(identifier: StaticString) throws {
        // kLSApplicationNotFoundErr
        throw NSError(domain: NSOSStatusErrorDomain, code: -10814)
    }

    public static func == (lhs: AppExtensionPoint, rhs: AppExtensionPoint) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

@available(macOS 26.0, *)
extension AppExtensionPoint: CustomDebugStringConvertible, CustomStringConvertible {
    @_spi(Finch) public var description: String { "<AppExtensionPoint - []>" }
    @_spi(Finch) public var debugDescription: String { description }
}

@available(macOS 26.0, *)
public protocol ExtensionPointDefining {}

@available(macOS 26.0, *)
extension AppExtensionPoint: ExtensionPointDefining {}

@available(macOS 26.0, *)
extension AppExtensionPoint {
    public struct Name {
        let value: String
        public init(_ value: StaticString) { self.value = value.description }
    }

    public struct Identifier {
        let value: String
        public init(_ value: StaticString) { self.value = value.description }
        public init(host bundleIdentifier: StaticString, name: StaticString) { value = "\(bundleIdentifier).\(name)" }
    }

    /// Whose extensions may extend the point: the app's own, or anyone's.
    public struct Scope: Attribute {
        public enum Restriction {
            case application
            case none
        }

        let restriction: Restriction
        public init(restriction: Restriction = .application) { self.restriction = restriction }
    }

    /// Whether extensions show an interface of their own.
    public struct UserInterface: Attribute {
        public let value: Bool
        public init(_ value: Bool = true) { self.value = value }
    }

    /// Whether extensions run with the enhanced protections.
    public struct EnhancedSecurity: Attribute {
        let value: Bool
        public init(_ value: Bool = true) { self.value = value }
    }
}

@available(macOS 26.2, *)
extension AppExtensionPoint {
    public protocol Capability: Identifiable where ID == String {}
}

@available(macOS 26.0, *)
extension AppExtensionPoint {
    /// What an extension says it can do.
    @available(macOS 26.0, *)
    public struct Capabilities: @unchecked Sendable {
        let values: [Any]

        init(values: [Any] = []) { self.values = values }

        @resultBuilder
        public struct Builder {
            @available(macOS 26.2, *)
            public static func buildBlock<each T>(_ capabilities: repeat each T) -> Capabilities where repeat each T: Capability {
                var values: [Any] = []
                repeat values.append(each capabilities)
                return Capabilities(values: values)
            }
        }

        @available(macOS 26.2, *)
        public init(@Builder _ builder: () -> Capabilities) { self = builder() }
    }
}
