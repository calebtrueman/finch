// SPDX-License-Identifier: MIT OR Apache-2.0
// NetworkListener: a listener for structured concurrency, over NWListener.
import Darwin
import Dispatch
import Foundation

public protocol ListenerProvider {
    var service: NWListener.Service { get }
}

public struct BonjourListenerProvider: ListenerProvider {
    public let service: NWListener.Service
    public init(name: String? = nil, type: String, domain: String? = nil, txtRecord: NWTXTRecord? = nil) {
        service = NWListener.Service(name: name, type: type, domain: domain, txtRecord: txtRecord?.data)
    }
}
extension ListenerProvider where Self == BonjourListenerProvider {
    public static func bonjour(name: String? = nil, type: String, domain: String? = nil, txtRecord: NWTXTRecord? = nil) -> BonjourListenerProvider {
        BonjourListenerProvider(name: name, type: type, domain: domain, txtRecord: txtRecord)
    }
}

final public class NetworkListener<ApplicationProtocol>: @unchecked Sendable, CustomDebugStringConvertible where ApplicationProtocol: NetworkProtocolOptions {
    public enum State: Equatable, Sendable {
        case setup
        case waiting(NWError)
        case ready
        case failed(NWError)
        case cancelled

        init(_ state: NWListener.State) {
            switch state {
            case .setup: self = .setup
            case let .waiting(error): self = .waiting(error)
            case .ready: self = .ready
            case let .failed(error): self = .failed(error)
            case .cancelled: self = .cancelled
            }
        }
    }
    public enum ServiceRegistrationChange: Sendable {
        case add(NWEndpoint)
        case remove(NWEndpoint)
    }
    public typealias StateUpdateHandler = @isolated(any) @Sendable (_ listener: NetworkListener<ApplicationProtocol>, _ state: NetworkListener<ApplicationProtocol>.State) -> Void
    public typealias ServiceRegistrationUpdateHandler = @isolated(any) @Sendable (_ listener: NetworkListener<ApplicationProtocol>, _ change: NetworkListener<ApplicationProtocol>.ServiceRegistrationChange) -> Void

    private let listener: NWListener
    private let handlers = HandlerQueue()
    private let lock = NSLock()
    private var stateHandler: StateUpdateHandler?
    private var hasRun = false

    private init(_ provider: (any ListenerProvider)?, _ parameters: NWParameters) throws {
        listener = try NWListener(using: parameters)
        listener.service = provider?.service
    }
    convenience public init(for provider: (any ListenerProvider)? = nil, @ProtocolStackBuilder<ApplicationProtocol> using builder: () -> ApplicationProtocol) throws {
        try self.init(provider, makeParameters(builder()))
    }
    convenience public init(for provider: (any ListenerProvider)? = nil, using builder: NWParametersBuilder<ApplicationProtocol>) throws {
        try self.init(provider, builder.makeParameters())
    }
    deinit { listener.cancel() }

    public var debugDescription: String { listener.debugDescription }
    public var service: NWListener.Service? {
        get { listener.service }
        set { listener.service = newValue }
    }
    public var port: NWEndpoint.Port? { listener.port }
    public var newConnectionLimit: Int {
        get { listener.newConnectionLimit }
        set { listener.newConnectionLimit = newValue }
    }
    public func newConnectionLimit(_ limit: Int) -> Self {
        newConnectionLimit = limit
        return self
    }

    @discardableResult
    public func onStateUpdate(@_inheritActorContext _ handler: @escaping @isolated(any) @Sendable (_ listener: NetworkListener<ApplicationProtocol>, _ state: NetworkListener<ApplicationProtocol>.State) -> Void) -> Self {
        lock.withLock { stateHandler = handler }
        return self
    }
    @discardableResult
    public func onServiceRegistrationUpdate(@_inheritActorContext _ handler: @escaping @isolated(any) @Sendable (_ listener: NetworkListener<ApplicationProtocol>, _ change: NetworkListener<ApplicationProtocol>.ServiceRegistrationChange) -> Void) -> Self {
        listener.serviceRegistrationUpdateHandler = { [weak self] change in
            let change: ServiceRegistrationChange = switch change {
            case let .add(endpoint): .add(endpoint)
            case let .remove(endpoint): .remove(endpoint)
            }
            self?.handlers.add { [weak self] in if let self { await handler(self, change) } }
        }
        return self
    }

    /* Each connection has a child task, and is closed when its handler returns or throws.
       Listening ends when the task is cancelled, or by throwing when the listener fails. */
    fileprivate func serve(_ handler: @escaping @isolated(any) @Sendable (NetworkConnection<ApplicationProtocol>) async throws -> Void) async throws {
        let isFirst = lock.withLock { () -> Bool in
            defer { hasRun = true }
            return !hasRun
        }
        guard isFirst else { throw networkError(ECANCELED) }
        let (connections, arrivals) = AsyncThrowingStream<NWConnection, any Error>.makeStream()
        if ApplicationProtocol.self == QUIC.self { listener.sessionHandler = { arrivals.yield($0) } }
        else { listener.newConnectionHandler = { arrivals.yield($0) } }
        listener.stateUpdateHandler = { [weak self] state in
            if let self, let update = self.lock.withLock({ self.stateHandler }) {
                self.handlers.add { [weak self] in if let self { await update(self, State(state)) } }
            }
            if case let .failed(error) = state { arrivals.finish(throwing: error) }
            if case .cancelled = state { arrivals.finish() }
        }
        listener.start(queue: DispatchQueue(label: "com.finch.network.listener"))
        defer {
            listener.stateUpdateHandler = nil
            listener.newConnectionHandler = nil
            listener.sessionHandler = nil
            listener.cancel()
        }
        try await withThrowingDiscardingTaskGroup { group in
            for try await connection in connections {
                group.addTask {
                    let connection = NetworkConnection<ApplicationProtocol>(connection)
                    defer { connection.close() }
                    /* (one connection's error doesn't end the others) */
                    try? await handler(connection)
                }
            }
            if Task.isCancelled { group.cancelAll() }
        }
    }
}

extension NetworkListener where ApplicationProtocol: OneToOneProtocol {
    final public func run(@_inheritActorContext _ handler: @escaping @isolated(any) @Sendable (NetworkConnection<ApplicationProtocol>) async throws -> Void) async throws {
        try await serve(handler)
    }
}
extension NetworkListener where ApplicationProtocol: MultiplexProtocol {
    final public func run(@_inheritActorContext _ handler: @escaping @isolated(any) @Sendable (NetworkConnection<ApplicationProtocol>) async throws -> Void) async throws {
        try await serve(handler)
    }
}
