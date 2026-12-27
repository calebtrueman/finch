// SPDX-License-Identifier: MIT OR Apache-2.0
// QUIC's options and metadata, and its streams and datagrams for structured concurrency.
// QUICSession.swift has the connections.
import Darwin
import Foundation
import Security

public class NWProtocolQUIC: NWProtocol, @unchecked Sendable {
    public static let definition = NWProtocolDefinition(name: "quic")

    public class Options: NWProtocolOptions, @unchecked Sendable {
        let tls: NWProtocolTLS.Options

        public enum Direction: Sendable { case bidirectional, unidirectional }

        public override init() {
            tls = NWProtocolTLS.Options()
            super.init()
        }
        init(tls: NWProtocolTLS.Options, alpn: [String]) {
            self.tls = tls
            super.init()
            self.alpn = alpn
        }
        public convenience init(alpn: [String]) {
            self.init()
            self.alpn = alpn
        }
        public var alpn: [String] = []
        public var direction: Direction = .bidirectional
        public var isDatagram = false
        public var securityProtocolOptions: sec_protocol_options_t { tls.securityProtocolOptions }
        public var idleTimeout = Int(UInt32.max)
        public var maxUDPPayloadSize = 65_535
        /* (nil until set: then what's usual applies, and the C API reads UINT64_MAX) */
        struct Limits {
            var initialMaxData: Int?
            var initialMaxStreamDataBidirectionalRemote: Int?, initialMaxStreamDataBidirectionalLocal: Int?, initialMaxStreamDataUnidirectional: Int?
            var initialMaxStreamsBidirectional: Int?, initialMaxStreamsUnidirectional: Int?
        }
        var limits = Limits()
        public var initialMaxData: Int { get { limits.initialMaxData ?? 0 } set { limits.initialMaxData = newValue } }
        public var initialMaxStreamDataBidirectionalRemote: Int { get { limits.initialMaxStreamDataBidirectionalRemote ?? 0 } set { limits.initialMaxStreamDataBidirectionalRemote = newValue } }
        public var initialMaxStreamDataBidirectionalLocal: Int { get { limits.initialMaxStreamDataBidirectionalLocal ?? 0 } set { limits.initialMaxStreamDataBidirectionalLocal = newValue } }
        public var initialMaxStreamDataUnidirectional: Int { get { limits.initialMaxStreamDataUnidirectional ?? 0 } set { limits.initialMaxStreamDataUnidirectional = newValue } }
        public var initialMaxStreamsBidirectional: Int { get { limits.initialMaxStreamsBidirectional ?? 0 } set { limits.initialMaxStreamsBidirectional = newValue } }
        public var initialMaxStreamsUnidirectional: Int { get { limits.initialMaxStreamsUnidirectional ?? 0 } set { limits.initialMaxStreamsUnidirectional = newValue } }
        public var maxDatagramFrameSize = 0
        override var protocolDefinition: NWProtocolDefinition? { NWProtocolQUIC.definition }
    }

    public struct ApplicationError: ExpressibleByIntegerLiteral, Sendable {
        public let code: UInt64
        public let reason: String?
        public init(integerLiteral code: UInt64) { self.init(code: code) }
        public init(code: UInt64, reason: String? = nil) {
            self.code = code
            self.reason = reason
        }
    }

    /* What a stream's or a whole connection's metadata says is asked of the connection as it is now. */
    public class Metadata: NWProtocolMetadata, @unchecked Sendable {
        private let lock = NSLock()
        private var _session: QUICSession?
        private var _flow: QUICFlow?
        private var early: (keepAlive: KeepAliveBehavior?, error: ApplicationError?, streamError: UInt64?) = (nil, nil, nil)
        private let ownTLS = NWProtocolTLS.Metadata()
        let strings = NWCStrings()

        init() { super.init(definition: NWProtocolQUIC.definition) }
        convenience init(session: QUICSession) {
            self.init()
            _session = session
        }
        convenience init(flow: QUICFlow) {
            self.init()
            _session = flow.session
            _flow = flow
        }
        /* The connection is being made. (On its queue.) */
        func begin(_ session: QUICSession, _ flow: QUICFlow? = nil) {
            let early = lock.withLock { () -> (KeepAliveBehavior?, ApplicationError?, UInt64?) in
                defer { self.early = (nil, nil, flow == nil ? self.early.streamError : nil) }
                _session = session
                _flow = flow
                return self.early
            }
            if let keepAlive = early.0 { session.setKeepAlive(keepAlive) }
            if let error = early.1 { session.applicationError = error }
            if let flow, let code = early.2 { flow.applicationErrorCode = code }
        }
        private var session: QUICSession? { lock.withLock { _session } }
        private var flow: QUICFlow? { lock.withLock { _flow } }
        private func ask<T>(_ none: T, _ body: (QUICSession) -> T) -> T {
            guard let session else { return none }
            return session.sync { body(session) }
        }
        private func askFlow<T>(_ none: T, _ body: (QUICFlow) -> T) -> T {
            guard let flow else { return none }
            return flow.session.sync { body(flow) }
        }

        public var securityProtocolMetadata: sec_protocol_metadata_t { (session?.tls ?? ownTLS).securityProtocolMetadata }
        public var negotiatedALPN: String? { ask(nil) { $0.negotiatedALPN } }
        public var streamIdentifier: UInt64 { askFlow(0) { UInt64(max(0, $0.identifier)) } }
        /* (nw_quic_stream_type_t) */
        var streamType: UInt8 { askFlow(0) { $0.isDatagram ? 3 : $0.identifier < 0 ? 0 : $0.isUnidirectional ? 2 : 1 } }
        public var remoteIdleTimeout: Int { ask(0) { Int(clamping: $0.remoteIdleTimeout) } }
        public var applicationError: ApplicationError {
            get { ask(lock.withLock { early.error }) { $0.applicationError } ?? ApplicationError(code: .max, reason: "") }
            set { if session == nil { lock.withLock { early.error = newValue } } else { ask(()) { $0.applicationError = newValue } } }
        }
        public var streamApplicationErrorCode: UInt64 {
            get { askFlow(lock.withLock { early.streamError }) { $0.applicationErrorCode } ?? .max }
            set { if flow == nil { lock.withLock { early.streamError = newValue } } else { askFlow(()) { $0.applicationErrorCode = newValue } } }
        }
        public var localMaxStreamsUnidirectional: Int {
            get { ask(0) { $0.localMaxStreams.unidirectional } }
            set { ask(()) { $0.allowStreams(newValue, unidirectional: true) } }
        }
        public var remoteMaxStreamsUnidirectional: Int { ask(0) { $0.remoteMaxStreams.unidirectional } }
        public var localMaxStreamsBidirectional: Int {
            get { ask(0) { $0.localMaxStreams.bidirectional } }
            set { ask(()) { $0.allowStreams(newValue, unidirectional: false) } }
        }
        public var remoteMaxStreamsBidirectional: Int { ask(0) { $0.remoteMaxStreams.bidirectional } }
        public var usableDatagramFrameSize: Int { askFlow(0) { $0.isDatagram ? Int(clamping: $0.session.info.usableDatagram) : 0 } }
        public enum KeepAliveBehavior: Sendable {
            case on
            case off
            case seconds(Int)
        }
        public var keepAlive: KeepAliveBehavior {
            get { ask(lock.withLock { early.keepAlive }) { $0.keepAlive } ?? .off }
            set { if session == nil { lock.withLock { early.keepAlive = newValue } } else { ask(()) { $0.setKeepAlive(newValue) } } }
        }
    }
}

// MARK: - Structured concurrency

extension QUIC {
    final public class Stream<ApplicationProtocol>: NetworkChannel<ApplicationProtocol>, @unchecked Sendable where ApplicationProtocol: NetworkProtocolOptions {
        public let parent: NetworkConnection<QUIC>
        private var quic: NWProtocolQUIC.Metadata { connection.core.quicMetadata }
        init(_ connection: NWConnection, parent: NetworkConnection<QUIC>) {
            self.parent = parent
            super.init(connection)
        }
        init(started connection: NWConnection, parent: NetworkConnection<QUIC>) {
            self.parent = parent
            super.init(connection, isStarted: true)
        }
        public var streamID: UInt64 { quic.streamIdentifier }
        /* (the two low bits of a stream's number say what it is: RFC 9000, 2.1) */
        public var directionality: QUICStream.Directionality { streamID & 2 == 0 ? .bidirectional : .unidirectional }
        public var initiator: QUICStream.Initiator { streamID & 1 == 0 ? .client : .server }
        public var streamApplicationErrorCode: UInt64 {
            get { quic.streamApplicationErrorCode }
            set { quic.streamApplicationErrorCode = newValue }
        }
    }
    final public class Datagrams<ApplicationProtocol>: NetworkChannel<ApplicationProtocol>, @unchecked Sendable where ApplicationProtocol: NetworkProtocolOptions {
        public let parent: NetworkConnection<QUIC>
        init(_ connection: NWConnection, parent: NetworkConnection<QUIC>) {
            self.parent = parent
            super.init(connection)
        }
        init(started connection: NWConnection, parent: NetworkConnection<QUIC>) {
            self.parent = parent
            super.init(connection, isStarted: true)
        }
    }
}

extension NetworkConnection where ApplicationProtocol == QUIC {
    private var quic: NWProtocolQUIC.Metadata { connection.core.quicMetadata }

    final public var securityProtocolMetadata: sec_protocol_metadata_t { quic.securityProtocolMetadata }
    final public var negotiatedALPN: String? { quic.negotiatedALPN }
    final public var remoteIdleTimeout: Int { quic.remoteIdleTimeout }
    final public var applicationError: NWProtocolQUIC.ApplicationError {
        get { quic.applicationError }
        set { quic.applicationError = newValue }
    }
    final public var remoteMaxStreamsUnidirectional: Int { quic.remoteMaxStreamsUnidirectional }
    final public var remoteMaxStreamsBidirectional: Int { quic.remoteMaxStreamsBidirectional }
    final public var usableDatagramFrameSize: Int { quic.usableDatagramFrameSize }
    final public var keepalive: NWProtocolQUIC.Metadata.KeepAliveBehavior {
        get { quic.keepAlive }
        set { quic.keepAlive = newValue }
    }

    /* This connection's parameters for one of its streams, with the protocols the app puts over it. */
    private func streamParameters(_ stack: Any?, _ setting: (NWProtocolQUIC.Options) -> Void) -> NWParameters {
        let parameters = connection.parameters.copy()
        let options = NWProtocolQUIC.Options()
        setting(options)
        parameters.transportOptions = options
        if let stack { applyStack(stack, to: parameters) }
        return parameters
    }
    /* A stream or the datagrams, once open. */
    private func open(_ parameters: NWParameters) async throws -> NWConnection {
        startIfNeeded()
        let child = NWConnection(core: ConnectionCore(streamOf: connection.core, parameters: parameters))
        child.start(queue: DispatchQueue(label: "com.finch.network.channel"))
        return try await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in child.core.whenSettled { continuation.resume() } }
            switch child.state {
            case .ready: return child
            case let .failed(error), let .waiting(error): throw error
            default: throw networkError(ECANCELED)
            }
        } onCancel: { child.cancel() }
    }

    final public func openStream(directionality: QUICStream.Directionality = .bidirectional) async throws -> QUIC.Stream<QUICStream> {
        let parameters = streamParameters(nil) { $0.direction = directionality == .unidirectional ? .unidirectional : .bidirectional }
        return QUIC.Stream(started: try await open(parameters), parent: self)
    }
    final public func openStream<NewApplicationProtocol>(directionality: QUICStream.Directionality = .bidirectional,
                                                         @ProtocolStackBuilder<NewApplicationProtocol> _ prepending: (QUICStream) -> NewApplicationProtocol) async throws -> QUIC.Stream<NewApplicationProtocol>
        where NewApplicationProtocol: OneToOneProtocol {
        let parameters = streamParameters(prepending(QUICStream())) { $0.direction = directionality == .unidirectional ? .unidirectional : .bidirectional }
        return QUIC.Stream(started: try await open(parameters), parent: self)
    }
    final public var datagrams: QUIC.Datagrams<QUICDatagram> {
        get async throws {
            let core = connection.core
            if let current = core.datagramChannel as? QUIC.Datagrams<QUICDatagram> { return current }
            let channel = QUIC.Datagrams<QUICDatagram>(started: try await open(streamParameters(nil) { $0.isDatagram = true }), parent: self)
            core.datagramChannel = channel
            return channel
        }
    }

    final public func inboundStreams(@_inheritActorContext _ handler: @escaping @isolated(any) @Sendable (QUIC.Stream<QUICStream>) async throws -> Void) async throws {
        try await serveStreams(streamParameters(nil) { _ in }, handler)
    }
    final public func inboundStreams<NewApplicationProtocol>(@ProtocolStackBuilder<NewApplicationProtocol> prepending: @escaping (QUICStream) -> NewApplicationProtocol,
                                                             @_inheritActorContext _ handler: @escaping @isolated(any) @Sendable (QUIC.Stream<NewApplicationProtocol>) async throws -> Void) async throws
        where NewApplicationProtocol: OneToOneProtocol {
        try await serveStreams(streamParameters(prepending(QUICStream())) { _ in }, handler)
    }

    /* Each of the peer's streams has a child task. It's over when the connection is, or the task is cancelled. */
    private func serveStreams<P>(_ parameters: NWParameters, _ handler: @escaping @isolated(any) @Sendable (QUIC.Stream<P>) async throws -> Void) async throws {
        startIfNeeded()
        let core = connection.core
        await withCheckedContinuation { continuation in core.whenSettled { continuation.resume() } }
        guard let session = core.queue.sync(execute: { core.session }) else {
            if case let .failed(error) = connection.state { throw error }
            throw networkError(ECANCELED)
        }
        let (flows, arrivals) = AsyncStream<QUICFlow>.makeStream()
        session.queue.async {
            session.whenEnded { _ in arrivals.finish() }
            session.onStream = { arrivals.yield($0) }
        }
        defer { session.queue.async { session.onStream = nil } }
        try await withThrowingDiscardingTaskGroup { group in
            for await flow in flows {
                group.addTask {
                    let stream = QUIC.Stream<P>(NWConnection(core: ConnectionCore(flow: flow, parameters: parameters.copy())), parent: self)
                    defer { stream.close() }
                    try? await handler(stream)
                }
            }
            if Task.isCancelled { group.cancelAll() }
        }
    }
}
