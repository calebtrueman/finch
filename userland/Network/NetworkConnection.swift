// SPDX-License-Identifier: MIT OR Apache-2.0
// NetworkConnection: a connection for structured concurrency, over NWConnection.
import Darwin
import Dispatch
import Foundation
import Security

public protocol Connectable {}

public struct UnexpectedEndpointType: Error {
    public let endpoint: NWEndpoint
    public init(endpoint: NWEndpoint) { self.endpoint = endpoint }
}

/* Finch's own connectable things know their endpoint. */
protocol EndpointProvider: Connectable {
    var nwEndpoint: NWEndpoint { get }
}

/* Calls async handlers one after another, in the order the events came. */
final class HandlerQueue: @unchecked Sendable {
    private let continuation: AsyncStream<@Sendable () async -> Void>.Continuation
    init() {
        let (stream, continuation) = AsyncStream<@Sendable () async -> Void>.makeStream()
        self.continuation = continuation
        Task.detached { for await call in stream { await call() } }
    }
    func add(_ call: @escaping @Sendable () async -> Void) { continuation.yield(call) }
    deinit { continuation.finish() }
}

public class NetworkChannel<ApplicationProtocol>: CustomDebugStringConvertible, @unchecked Sendable where ApplicationProtocol: NetworkProtocolOptions {
    public enum State: Equatable, Sendable {
        case setup
        case waiting(NWError)
        case preparing
        case ready
        case failed(NWError)
        case cancelled

        init(_ state: NWConnection.State) {
            switch state {
            case .setup: self = .setup
            case let .waiting(error): self = .waiting(error)
            /* (as Apple's: a QUIC connection waits for the network to be up) */
            case .preparing: self = ApplicationProtocol.self == QUIC.self ? .waiting(networkError(ENETDOWN)) : .preparing
            case .ready: self = .ready
            case let .failed(error): self = .failed(error)
            case .cancelled: self = .cancelled
            }
        }
    }

    final let connection: NWConnection
    final let handlers = HandlerQueue()
    private let lock = NSLock()
    private var isStarted: Bool

    init(_ connection: NWConnection, isStarted: Bool = false) {
        self.connection = connection
        self.isStarted = isStarted
    }
    deinit { close() }

    public var id: String { String(connection.name.dropFirst()) }
    public var debugDescription: String { connection.debugDescription }
    public var state: NetworkChannel<ApplicationProtocol>.State { State(connection.state) }
    public var maximumDatagramSize: Int { connection.maximumDatagramSize }
    public var parameters: NWParameters { connection.parameters }
    public func metadata(definition: NWProtocolDefinition) -> NWProtocolMetadata? { connection.metadata(definition: definition) }

    /* The connection starts when it's first used. */
    final func startIfNeeded() {
        let starts = lock.withLock { () -> Bool in
            defer { isStarted = true }
            return !isStarted
        }
        if starts { connection.start(queue: DispatchQueue(label: "com.finch.network.channel")) }
    }
    /* The end, without telling the handlers. */
    final func close() {
        connection.stateUpdateHandler = nil
        connection.pathUpdateHandler = nil
        connection.viabilityUpdateHandler = nil
        connection.betterPathUpdateHandler = nil
        connection.cancel()
    }

    public func establishmentReport() async throws -> NWConnection.EstablishmentReport {
        startIfNeeded()
        let report = await withCheckedContinuation { continuation in
            connection.core.whenSettled { [connection] in
                connection.requestEstablishmentReport(queue: .global()) { continuation.resume(returning: $0) }
            }
        }
        guard let report else { throw networkError(ENOTCONN) }
        return report
    }
    public func dataTransferReport() async throws -> NWConnection.DataTransferReport {
        startIfNeeded()
        let pending = connection.startDataTransferReport()
        return await withCheckedContinuation { continuation in
            pending.collect(queue: .global()) { continuation.resume(returning: $0) }
        }
    }

    // MARK: Moving data

    /* (cancelling the task cancels the connection, which ends what is waiting) */
    final func transmit(_ content: Data?, _ context: NWConnection.ContentContext, isComplete: Bool = true) async throws {
        startIfNeeded()
        let connection = connection
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                connection.send(content: content, contentContext: context, isComplete: isComplete, completion: .contentProcessed { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                })
            }
        } onCancel: { connection.cancel() }
    }
    final func transmitIdempotent(_ content: Data?, _ context: NWConnection.ContentContext, isComplete: Bool = true) {
        startIfNeeded()
        connection.send(content: content, contentContext: context, isComplete: isComplete, completion: .idempotent)
    }

    private func received(_ start: (NWConnection, @escaping @Sendable (Data?, NWConnection.ContentContext?, Bool, NWError?) -> Void) -> Void) async throws -> ReceivedContent {
        startIfNeeded()
        let connection = connection
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                start(connection) { data, context, isComplete, error in
                    if let error, data == nil { return continuation.resume(throwing: error) }
                    continuation.resume(returning: ReceivedContent(data: data, context: context, isComplete: isComplete))
                }
            }
        } onCancel: { connection.cancel() }
    }
    final func receivePart(_ minimum: Int, _ maximum: Int) async throws -> ReceivedContent {
        try await received { $0.receive(minimumIncompleteLength: minimum, maximumLength: maximum, completion: $1) }
    }
    final func receiveWhole() async throws -> ReceivedContent { try await received { $0.receiveMessage(completion: $1) } }

    static func context(_ name: String, _ metadata: [NWProtocolMetadata], isFinal: Bool = false) -> NWConnection.ContentContext {
        .init(identifier: name, isFinal: isFinal, metadata: metadata)
    }
}

@available(macOS 26.1, *)
extension NetworkChannel: Identifiable, Hashable {
    public typealias ID = String
    public static func == (lhs: NetworkChannel, rhs: NetworkChannel) -> Bool { lhs === rhs }
    public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

final public class NetworkConnection<ApplicationProtocol>: NetworkChannel<ApplicationProtocol>, @unchecked Sendable where ApplicationProtocol: NetworkProtocolOptions {
    init(_ connection: NWConnection) { super.init(connection) }

    public var currentPath: NWPath? { connection.currentPath }
    public var localEndpoint: NWEndpoint? { connection.core.localEndpoint }
    public var remoteEndpoint: NWEndpoint? { connection.core.remoteEndpoint }
    public func tryNextEndpoint() { connection.cancelCurrentEndpoint() }

    @discardableResult
    public func onStateUpdate(@_inheritActorContext _ handler: @escaping @isolated(any) @Sendable (_ connection: NetworkConnection<ApplicationProtocol>, _ state: NetworkChannel<ApplicationProtocol>.State) -> Void) -> Self {
        let isLate = ApplicationProtocol.self == QUIC.self && !connection.core.isServer
        connection.stateUpdateHandler = { [weak self] state in
            /* (as Apple's: a QUIC client is told of the wait when it's over) */
            if isLate, state == .preparing { return }
            if isLate, state == .ready { self?.handlers.add { [weak self] in if let self { await handler(self, State(.preparing)) } } }
            self?.handlers.add { [weak self] in if let self { await handler(self, State(state)) } }
        }
        return self
    }

    fileprivate convenience init(_ endpoint: NWEndpoint, _ parameters: NWParameters) {
        self.init(NWConnection(to: endpoint, using: parameters))
        connection.core.opensStream = ApplicationProtocol.self != QUIC.self
    }
    fileprivate static func endpoint(of provider: any Connectable) -> NWEndpoint {
        guard let provider = provider as? any EndpointProvider else { preconditionFailure("\(type(of: provider)) has no endpoint to connect to") }
        return provider.nwEndpoint
    }
}

extension NetworkConnection where ApplicationProtocol: OneToOneProtocol {
    convenience public init(to endpoint: NWEndpoint, @ProtocolStackBuilder<ApplicationProtocol> using builder: () -> ApplicationProtocol) {
        self.init(endpoint, makeParameters(builder()))
    }
    convenience public init(to provider: any Connectable, @ProtocolStackBuilder<ApplicationProtocol> using builder: () -> ApplicationProtocol) {
        self.init(Self.endpoint(of: provider), makeParameters(builder()))
    }
    convenience public init(to endpoint: NWEndpoint, using builder: NWParametersBuilder<ApplicationProtocol>) {
        self.init(endpoint, builder.makeParameters())
    }
    convenience public init(to provider: any Connectable, using builder: NWParametersBuilder<ApplicationProtocol>) {
        self.init(Self.endpoint(of: provider), builder.makeParameters())
    }

    @discardableResult
    final public func onPathUpdate(@_inheritActorContext _ handler: @escaping @isolated(any) @Sendable (_ connection: NetworkConnection<ApplicationProtocol>, _ newPath: NWPath) -> Void) -> Self {
        connection.pathUpdateHandler = { [weak self] path in self?.handlers.add { [weak self] in if let self { await handler(self, path) } } }
        return self
    }
    @discardableResult
    final public func onViabilityUpdate(@_inheritActorContext _ handler: @escaping @isolated(any) @Sendable (_ connection: NetworkConnection<ApplicationProtocol>, _ newViable: Bool) -> Void) -> Self {
        connection.viabilityUpdateHandler = { [weak self] value in self?.handlers.add { [weak self] in if let self { await handler(self, value) } } }
        return self
    }
    @discardableResult
    final public func onBetterPathUpdate(@_inheritActorContext _ handler: @escaping @isolated(any) @Sendable (_ connection: NetworkConnection<ApplicationProtocol>, _ newValue: Bool) -> Void) -> Self {
        connection.betterPathUpdateHandler = { [weak self] value in self?.handlers.add { [weak self] in if let self { await handler(self, value) } } }
        return self
    }
}

extension NetworkConnection where ApplicationProtocol: MultiplexProtocol {
    convenience public init(to endpoint: NWEndpoint, @ProtocolStackBuilder<ApplicationProtocol> using builder: () -> ApplicationProtocol) {
        self.init(endpoint, makeParameters(builder()))
    }
    convenience public init(to provider: any Connectable, @ProtocolStackBuilder<ApplicationProtocol> using builder: () -> ApplicationProtocol) {
        self.init(Self.endpoint(of: provider), makeParameters(builder()))
    }
    convenience public init(to endpoint: NWEndpoint, using builder: NWParametersBuilder<ApplicationProtocol>) {
        self.init(endpoint, builder.makeParameters())
    }
    convenience public init(to provider: any Connectable, using builder: NWParametersBuilder<ApplicationProtocol>) {
        self.init(Self.endpoint(of: provider), builder.makeParameters())
    }
    final public func start() -> Self {
        startIfNeeded()
        return self
    }
}

// MARK: - Streams

extension NetworkChannel where ApplicationProtocol: StreamProtocol {
    private func bigEndian<Value: NetworkFixedWidthInteger>(_ value: Value) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
    private func streamContext(_ endOfStream: Bool, _ metadata: [NWProtocolMetadata]) -> NWConnection.ContentContext {
        Self.context("Stream", metadata, isFinal: endOfStream)
    }
    private func message<T>(_ content: T, _ received: ReceivedContent) -> ApplicationProtocol.Message<T> {
        let metadata: any NetworkMetadataProtocol
        if ApplicationProtocol.self == TCP.self { metadata = TCP.Metadata(endOfStream: received.isComplete, other: received.other) }
        else if ApplicationProtocol.self == TLS.self { metadata = TLS.Metadata(endOfStream: received.isComplete, other: received.other) }
        else { metadata = QUICStream.Metadata(endOfStream: received.isComplete, other: received.other) }
        return (content, metadata as! ApplicationProtocol.Metadata)
    }

    public func send<Content>(_ content: Content, endOfStream: Bool = false, @ProtocolMetadataBuilder metadata builder: () -> [NWProtocolMetadata] = { [] }) async throws where Content: DataProtocol {
        try await transmit(Data(content), streamContext(endOfStream, builder()), isComplete: endOfStream)
    }
    public func send<Value>(_ value: Value, endOfStream: Bool = false, @ProtocolMetadataBuilder metadata builder: () -> [NWProtocolMetadata] = { [] }) async throws where Value: NetworkFixedWidthInteger {
        try await transmit(bigEndian(value), streamContext(endOfStream, builder()), isComplete: endOfStream)
    }
    public func sendIdempotent<Content>(_ content: Content, endOfStream: Bool = false, @ProtocolMetadataBuilder metadata builder: () -> [NWProtocolMetadata] = { [] }) where Content: DataProtocol {
        transmitIdempotent(Data(content), streamContext(endOfStream, builder()), isComplete: endOfStream)
    }
    public func sendIdempotent<Value>(_ value: Value, endOfStream: Bool = false, @ProtocolMetadataBuilder metadata builder: () -> [NWProtocolMetadata] = { [] }) where Value: NetworkFixedWidthInteger {
        transmitIdempotent(bigEndian(value), streamContext(endOfStream, builder()), isComplete: endOfStream)
    }

    public func receive(atLeast: Int = 1, atMost: Int) async throws -> ApplicationProtocol.Message<Data> {
        let received = try await receivePart(atLeast, atMost)
        return message(received.data ?? Data(), received)
    }
    public func receive(exactly: Int) async throws -> ApplicationProtocol.Message<Data> { try await receive(atLeast: exactly, atMost: exactly) }
    public func receive<Value>(as type: Value.Type) async throws -> ApplicationProtocol.Message<Value> where Value: NetworkFixedWidthInteger {
        let size = MemoryLayout<Value>.size
        let received = try await receivePart(size, size)
        /* (Apple's crashes when the stream ends inside the number) */
        guard let data = received.data, data.count == size else { throw networkError(ENODATA) }
        return message(Value(bigEndian: data.withUnsafeBytes { $0.loadUnaligned(as: Value.self) }), received)
    }
}

// MARK: - Messages

extension NetworkChannel where ApplicationProtocol: DatagramProtocol {
    public func send<Content>(_ content: Content, @ProtocolMetadataBuilder metadata builder: () -> [NWProtocolMetadata] = { [] }) async throws where Content: DataProtocol {
        try await transmit(Data(content), Self.context("Datagram", builder()))
    }
    public func receive() async throws -> ApplicationProtocol.Message<Data> {
        let received = try await receiveWhole()
        let metadata: any NetworkMetadataProtocol = ApplicationProtocol.self == UDP.self ? UDP.Metadata(other: received.other) : QUICDatagram.Metadata(other: received.other)
        return (received.data ?? Data(), metadata as! ApplicationProtocol.Metadata)
    }
}

extension NetworkChannel where ApplicationProtocol == WebSocket {
    private func frame(_ opcode: NWProtocolWebSocket.Opcode, _ other: [NWProtocolMetadata]) -> NWConnection.ContentContext {
        Self.context("WebSocket", [NWProtocolWebSocket.Metadata(opcode: opcode)] + other)
    }
    public func send(_ content: String, @ProtocolMetadataBuilder metadata builder: () -> [NWProtocolMetadata] = { [] }) async throws {
        try await transmit(Data(content.utf8), frame(.text, builder()))
    }
    public func sendIdempotent(_ content: String, @ProtocolMetadataBuilder metadata builder: () -> [NWProtocolMetadata] = { [] }) {
        transmitIdempotent(Data(content.utf8), frame(.text, builder()))
    }
    public func send<Content>(_ content: Content, @ProtocolMetadataBuilder metadata builder: () -> [NWProtocolMetadata] = { [] }) async throws where Content: DataProtocol {
        try await transmit(Data(content), frame(.binary, builder()))
    }
    public func sendIdempotent<Content>(_ content: Content, @ProtocolMetadataBuilder metadata builder: () -> [NWProtocolMetadata] = { [] }) where Content: DataProtocol {
        transmitIdempotent(Data(content), frame(.binary, builder()))
    }
    public func startSend(_ content: String, @ProtocolMetadataBuilder metadata builder: () -> [NWProtocolMetadata] = { [] },
                          handler: (_ send: (_ content: String, _ isComplete: Bool) async throws -> Void) async throws -> Void) async throws {
        let context = frame(.text, builder())
        try await transmit(Data(content.utf8), context, isComplete: false)
        try await handler { try await self.transmit(Data($0.utf8), context, isComplete: $1) }
    }
    public func startSend<Content>(_ content: Content, @ProtocolMetadataBuilder metadata builder: () -> [NWProtocolMetadata] = { [] },
                                   handler: (_ send: (_ content: Content, _ isComplete: Bool) async throws -> Void) async throws -> Void) async throws where Content: DataProtocol {
        let context = frame(.binary, builder())
        try await transmit(Data(content), context, isComplete: false)
        try await handler { try await self.transmit(Data($0), context, isComplete: $1) }
    }
    public func ping<Content>(_ content: Content? = nil, @ProtocolMetadataBuilder metadata builder: () -> [NWProtocolMetadata] = { [] }) async throws where Content: DataProtocol {
        try await transmit(content.map { Data($0) }, frame(.ping, builder()))
    }
    public func pong<Content>(_ content: Content? = nil, @ProtocolMetadataBuilder metadata builder: () -> [NWProtocolMetadata] = { [] }) async throws where Content: DataProtocol {
        try await transmit(content.map { Data($0) }, frame(.pong, builder()))
    }
    public func close(code: NWProtocolWebSocket.CloseCode = .protocolCode(.normalClosure), reason: String? = nil,
                      @ProtocolMetadataBuilder metadata builder: () -> [NWProtocolMetadata] = { [] }) async throws {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
        metadata.closeCode = code
        try await transmit(reason.map { Data($0.utf8) }, Self.context("WebSocket", [metadata] + builder()))
    }
    public func receive() async throws -> ApplicationProtocol.Message<Data> { try WebSocket.message(try await receiveWhole()) }
    public func startReceive(_ handler: (_ receive: (_ atLeast: Int, _ atMost: Int) async throws -> ApplicationProtocol.Message<Data>) async throws -> Void) async throws {
        try await handler { try WebSocket.message(try await self.receivePart($0, $1)) }
    }
}

extension NetworkChannel where ApplicationProtocol == TLV {
    /* (the header comes from the TLV options at the top of this channel's stack) */
    private func context(_ type: Int, _ isLast: Bool, _ other: [NWProtocolMetadata]) -> NWConnection.ContentContext {
        guard let options = parameters.applicationProtocols.first as? NWProtocolFramer.Options else { return Self.context("TLV", other, isFinal: isLast) }
        let message = NWProtocolFramer.Message(definition: options.definition)
        message["type"] = type
        return Self.context("TLV", [message] + other, isFinal: isLast)
    }
    public func send<Content>(_ content: Content, type: Int, lastMessage: Bool = false, @ProtocolMetadataBuilder metadata builder: () -> [NWProtocolMetadata] = { [] }) async throws where Content: DataProtocol {
        try await transmit(Data(content), context(type, lastMessage, builder()))
    }
    public func sendIdempotent<Content>(_ content: Content, type: Int, lastMessage: Bool = false, @ProtocolMetadataBuilder metadata builder: () -> [NWProtocolMetadata] = { [] }) where Content: DataProtocol {
        transmitIdempotent(Data(content), context(type, lastMessage, builder()))
    }
    public func receive() async throws -> ApplicationProtocol.Message<Data> { try TLV.message(try await receiveWhole()) }
}

extension NetworkChannel {
    public func send<Sending, Receiving, CoderType>(_ content: Sending, @ProtocolMetadataBuilder metadata builder: () -> [NWProtocolMetadata] = { [] }) async throws
        where ApplicationProtocol == Coder<Sending, Receiving, CoderType>, Sending: Encodable, Receiving: Decodable, CoderType: NetworkCoder {
        try await transmit(try ApplicationProtocol.encode(content), Self.context("Coder", builder()))
    }
    public func receive<Sending, Receiving, CoderType>() async throws -> ApplicationProtocol.Message<Receiving>
        where ApplicationProtocol == Coder<Sending, Receiving, CoderType>, Sending: Encodable, Receiving: Decodable, CoderType: NetworkCoder {
        try ApplicationProtocol.message(try await receiveWhole())
    }

    public func send<T>(_ content: Data, lastMessage: Bool = false, metadata: NWProtocolFramer.Message? = nil,
                        @ProtocolMetadataBuilder other builder: () -> [NWProtocolMetadata] = { [] }) async throws where ApplicationProtocol == Framer<T>, T: FramerProtocol {
        let message = metadata ?? NWProtocolFramer.Message(definition: T.definition)
        try await transmit(content, Self.context("Framer", [message] + builder(), isFinal: lastMessage))
    }
    public func receive<T>() async throws -> ApplicationProtocol.Message<Data> where ApplicationProtocol == Framer<T>, T: FramerProtocol {
        try Framer<T>.message(try await receiveWhole())
    }
}

extension NetworkChannel where ApplicationProtocol: MessageProtocol {
    public var messages: AsyncThrowingStream<ApplicationProtocol.Message<ApplicationProtocol.ContentType>, any Error> {
        AsyncThrowingStream { [self] in
            guard let type = ApplicationProtocol.self as? any ReceivableProtocol.Type else { throw networkError(EOPNOTSUPP) }
            return try await next(type)
        }
    }
    private func next<P: ReceivableProtocol>(_ type: P.Type) async throws -> ApplicationProtocol.Message<ApplicationProtocol.ContentType>? {
        let received = try await receiveWhole()
        guard !Task.isCancelled, !type.isEnd(received) else { return nil }
        let (content, metadata) = try type.message(received)
        return (content as! ApplicationProtocol.ContentType, metadata as! ApplicationProtocol.Metadata)
    }
}

// MARK: - For the length of a closure

nonisolated(nonsending)
private func using<P>(_ connection: NetworkConnection<P>, _ handler: (NetworkConnection<P>) async throws -> Void) async throws {
    defer { connection.close() }
    try await handler(connection)
}
nonisolated(nonsending)
public func withNetworkConnection<ApplicationProtocol>(to endpoint: NWEndpoint, @ProtocolStackBuilder<ApplicationProtocol> using builder: () -> ApplicationProtocol,
                                                       _ handler: (NetworkConnection<ApplicationProtocol>) async throws -> Void) async throws where ApplicationProtocol: OneToOneProtocol {
    try await using(NetworkConnection(to: endpoint, using: builder), handler)
}
nonisolated(nonsending)
public func withNetworkConnection<ApplicationProtocol>(to endpoint: NWEndpoint, using builder: NWParametersBuilder<ApplicationProtocol>,
                                                       _ handler: (NetworkConnection<ApplicationProtocol>) async throws -> Void) async throws where ApplicationProtocol: OneToOneProtocol {
    try await using(NetworkConnection(to: endpoint, using: builder), handler)
}
nonisolated(nonsending)
public func withNetworkConnection<ApplicationProtocol>(to endpoint: NWEndpoint, @ProtocolStackBuilder<ApplicationProtocol> using builder: () -> ApplicationProtocol,
                                                       _ handler: (NetworkConnection<ApplicationProtocol>) async throws -> Void) async throws where ApplicationProtocol: MultiplexProtocol {
    try await using(NetworkConnection(to: endpoint, using: builder), handler)
}
nonisolated(nonsending)
public func withNetworkConnection<ApplicationProtocol>(to endpoint: NWEndpoint, using builder: NWParametersBuilder<ApplicationProtocol>,
                                                       _ handler: (NetworkConnection<ApplicationProtocol>) async throws -> Void) async throws where ApplicationProtocol: MultiplexProtocol {
    try await using(NetworkConnection(to: endpoint, using: builder), handler)
}
