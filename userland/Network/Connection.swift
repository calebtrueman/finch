// SPDX-License-Identifier: MIT OR Apache-2.0
// NWConnection: what apps see of a connection. Engine.swift does the work.
import Darwin
import Dispatch
import Foundation

@_objcRuntimeName(_TtC7Network13_NWConnection)
final public class NWConnection: CustomDebugStringConvertible, @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case setup
        case waiting(NWError)
        case preparing
        case ready
        case failed(NWError)
        case cancelled
    }

    @_objcRuntimeName(_TtCC7Network13_NWConnection14ContentContext)
    public class ContentContext: @unchecked Sendable {
        final public let identifier: String
        final public let expirationMilliseconds: UInt64
        final public let relativePriority: Double
        final public let antecedent: ContentContext?
        final public let isFinal: Bool
        let metadata: [NWProtocolMetadata]
        public var protocolMetadata: [NWProtocolMetadata] { metadata }

        public init(identifier: String, expiration: UInt64 = 0, priority: Double = 0.5,
                    isFinal: Bool = false, antecedent: ContentContext? = nil,
                    metadata: [NWProtocolMetadata]? = []) {
            self.identifier = identifier
            expirationMilliseconds = expiration
            relativePriority = priority
            self.antecedent = antecedent
            self.isFinal = isFinal
            self.metadata = metadata ?? []
        }

        public func protocolMetadata(definition: NWProtocolDefinition) -> NWProtocolMetadata? {
            protocolMetadata.first { $0.definition == definition }
        }

        public static let defaultMessage = ContentContext(identifier: "Default Message", priority: 0)
        public static let finalMessage = ContentContext(identifier: "Final Message", priority: 0, isFinal: true)
        public static let defaultStream = ContentContext(identifier: "Default Stream", priority: 0, isFinal: true)
    }

    public enum SendCompletion {
        @preconcurrency case contentProcessed(@Sendable (_ error: NWError?) -> Void)
        case idempotent
    }

    final let core: ConnectionCore
    private let number = NWConnection.nextNumber()
    public final var endpoint: NWEndpoint { core.endpoint }
    public final var parameters: NWParameters { core.parameters }

    init(core: ConnectionCore) { self.core = core }

    public init(to endpoint: NWEndpoint, using parameters: NWParameters) { core = ConnectionCore(endpoint: endpoint, parameters: parameters) }

    convenience public init(host: NWEndpoint.Host, port: NWEndpoint.Port, using parameters: NWParameters) {
        self.init(to: .hostPort(host: host, port: port), using: parameters)
    }

    final public var state: State { core.state }

    @preconcurrency
    final public var stateUpdateHandler: (@Sendable (_ state: State) -> Void)? {
        get { core.stateHandler }
        set { core.stateHandler = newValue }
    }

    final public var currentPath: NWPath? { core.path }

    @preconcurrency
    final public var pathUpdateHandler: (@Sendable (_ newPath: NWPath) -> Void)? {
        get { core.pathHandler }
        set { core.pathHandler = newValue }
    }

    @preconcurrency
    final public var viabilityUpdateHandler: (@Sendable (_ newIsViable: Bool) -> Void)? {
        get { core.viabilityHandler }
        set { core.viabilityHandler = newValue }
    }

    @preconcurrency
    final public var betterPathUpdateHandler: (@Sendable (_ newHasBetterPath: Bool) -> Void)? {
        get { core.betterPathHandler }
        set { core.betterPathHandler = newValue }
    }

    final public var maximumDatagramSize: Int { core.maximumDatagramSize }
    final public var queue: DispatchQueue? { core.userQueue }

    final public func start(queue: DispatchQueue) { core.start(queue: queue) }
    final public func cancel() { core.cancel() }
    final public func forceCancel() { core.cancel(force: true) }
    final public func cancelCurrentEndpoint() { core.tryNextEndpoint() }
    final public func restart() { core.restart() }
    final public func batch(_ block: () -> Void) { block() }

    @preconcurrency
    final public func send(content: Data?, contentContext: ContentContext = .defaultMessage,
                           isComplete: Bool = true, completion: SendCompletion) {
        var handler: ((NWError?) -> Void)?
        if case let .contentProcessed(completion) = completion { handler = completion }
        core.send(content: content, context: contentContext, isComplete: isComplete, completion: handler)
    }

    @usableFromInline
    @preconcurrency
    final func send(discontiguousContent: DispatchData, contentContext: ContentContext = .defaultMessage,
                    isComplete: Bool = true, completion: SendCompletion) {
        send(content: Data(discontiguousContent), contentContext: contentContext, isComplete: isComplete, completion: completion)
    }

    @preconcurrency
    @inlinable
    final public func send<Content>(content: Content?, contentContext: ContentContext = .defaultMessage,
                                    isComplete: Bool = true, completion: SendCompletion) where Content: DataProtocol {
        if let chunks = content as? DispatchData {
            send(discontiguousContent: chunks, contentContext: contentContext, isComplete: isComplete, completion: completion)
        } else {
            send(content: content.map { ($0 as? Data) ?? Data($0) }, contentContext: contentContext, isComplete: isComplete, completion: completion)
        }
    }

    @preconcurrency
    final public func receive(minimumIncompleteLength: Int, maximumLength: Int,
                              completion: @escaping @Sendable (_ content: Data?, _ contentContext: ContentContext?, _ isComplete: Bool, _ error: NWError?) -> Void) {
        core.receive(minimum: minimumIncompleteLength, maximum: maximumLength, wholeMessage: false, completion: completion)
    }

    @preconcurrency
    final public func receiveMessage(completion: @escaping @Sendable (_ content: Data?, _ contentContext: ContentContext?, _ isComplete: Bool, _ error: NWError?) -> Void) {
        core.receive(minimum: 1, maximum: Int.max, wholeMessage: true, completion: completion)
    }

    private static func chunks(_ data: Data?) -> DispatchData? { data.map { value in value.withUnsafeBytes { DispatchData(bytes: $0) } } }

    @preconcurrency
    final public func receiveDiscontiguous(minimumIncompleteLength: Int, maximumLength: Int,
                                           completion: @escaping @Sendable (_ content: DispatchData?, _ contentContext: ContentContext?, _ isComplete: Bool, _ error: NWError?) -> Void) {
        receive(minimumIncompleteLength: minimumIncompleteLength, maximumLength: maximumLength) { completion(Self.chunks($0), $1, $2, $3) }
    }

    @preconcurrency
    final public func receiveMessageDiscontiguous(completion: @escaping @Sendable (_ content: DispatchData?, _ contentContext: ContentContext?, _ isComplete: Bool, _ error: NWError?) -> Void) {
        receiveMessage { completion(Self.chunks($0), $1, $2, $3) }
    }

    final public func metadata(definition: NWProtocolDefinition) -> NWProtocolMetadata? { core.metadata(definition: definition) }

    @preconcurrency
    final public func requestEstablishmentReport(queue: DispatchQueue, completion: @escaping @Sendable (_ report: EstablishmentReport?) -> Void) {
        core.establishmentReport { report in queue.async { completion(report) } }
    }

    final public func startDataTransferReport() -> PendingDataTransferReport { PendingDataTransferReport(core) }

    private static let numbers = NSLock()
    nonisolated(unsafe) private static var lastNumber = 0
    private static func nextNumber() -> Int {
        numbers.withLock {
            lastNumber += 1
            return lastNumber
        }
    }
    final var name: String { "C\(number)" }

    public var debugDescription: String {
        let state = core.state
        var text = "[\(name) \(state == .ready ? "connected " : "")\(endpoint.debugDescription) \(parameters.debugDescription)"
        if state != .setup && state != .cancelled { text += ", path \((core.path ?? NWPath.toward(endpoint)).debugDescription)" }
        return text + "]"
    }
}

extension NWConnection {
    convenience public init?(message: NWConnectionGroup.Message) {
        guard let connection = message.extractConnection() else { return nil }
        self.init(to: connection.endpoint, using: connection.parameters.copy())
    }

    convenience public init?(from group: NWConnectionGroup, to endpoint: NWEndpoint? = nil,
                             using options: NWProtocolOptions? = nil) {
        guard let connection = group.extract(connectionTo: endpoint, using: options) else { return nil }
        self.init(to: connection.endpoint, using: connection.parameters.copy())
    }

    public struct EstablishmentReport: CustomDebugStringConvertible, Sendable {
        public struct Resolution: Sendable {
            public enum Source: Equatable, Hashable, Sendable { case query, cache, expiredCache }
            public enum DNSProtocol: Equatable, Hashable, Sendable { case unknown, udp, tcp, tls, https }
            public let source: Source
            public let duration: TimeInterval
            public let endpointCount: Int
            public let successfulEndpoint: NWEndpoint
            public let preferredEndpoint: NWEndpoint
            public var dnsProtocol: DNSProtocol { .unknown }
            init(source: Source, duration: TimeInterval, endpointCount: Int,
                 successfulEndpoint: NWEndpoint, preferredEndpoint: NWEndpoint) {
                self.source = source
                self.duration = duration
                self.endpointCount = endpointCount
                self.successfulEndpoint = successfulEndpoint
                self.preferredEndpoint = preferredEndpoint
            }
        }

        public struct Handshake: Sendable {
            public let definition: NWProtocolDefinition
            public let handshakeDuration: TimeInterval
            public let handshakeRTT: TimeInterval
        }

        public let duration: TimeInterval
        public let attemptStartedAfterInterval: TimeInterval
        public let previousAttemptCount: Int
        public let usedProxy: Bool
        public let proxyConfigured: Bool
        public let proxyEndpoint: NWEndpoint?
        public let resolutions: [Resolution]
        public let handshakes: [Handshake]
        public var debugDescription: String {
            func milliseconds(_ interval: TimeInterval) -> String { "\(Int(interval * 1000))ms" }
            var lines = ["Establishment Report:", "Duration: \(milliseconds(duration))", "Attempt Started After: \(milliseconds(attemptStartedAfterInterval))",
                         "Previous Attempts: \(previousAttemptCount)"]
            lines += resolutions.map { "DNS (\($0.source)): \($0.endpointCount) endpoints in \(milliseconds($0.duration)), connected to \($0.successfulEndpoint)" }
            lines += handshakes.map { "\($0.definition.name) (\(milliseconds($0.handshakeDuration))/\(milliseconds($0.handshakeRTT)) RTT)" }
            lines.append("Proxy \(proxyConfigured ? "configured" : "not configured"), \(usedProxy ? "used" : "not used"), to \(proxyEndpoint?.debugDescription ?? "unknown")")
            lines.append("Privacy stance: Not Eligible")
            return lines.joined(separator: "\n\t")
        }

        init(duration: TimeInterval, attemptStartedAfterInterval: TimeInterval, previousAttemptCount: Int,
             usedProxy: Bool, proxyConfigured: Bool, proxyEndpoint: NWEndpoint?,
             resolutions: [Resolution], handshakes: [Handshake]) {
            self.duration = duration
            self.attemptStartedAfterInterval = attemptStartedAfterInterval
            self.previousAttemptCount = previousAttemptCount
            self.usedProxy = usedProxy
            self.proxyConfigured = proxyConfigured
            self.proxyEndpoint = proxyEndpoint
            self.resolutions = resolutions
            self.handshakes = handshakes
        }
    }

    public struct DataTransferReport: CustomDebugStringConvertible, Sendable {
        public struct PathReport: Sendable {
            public let interface: NWInterface
            public var radioType: NWInterface.RadioType? { nil }
            public let receivedIPPacketCount: UInt64
            public let sentIPPacketCount: UInt64
            public let receivedTransportByteCount: UInt64
            public let receivedTransportDuplicateByteCount: UInt64
            public let receivedTransportOutOfOrderByteCount: UInt64
            public let sentTransportByteCount: UInt64
            public let retransmittedTransportByteCount: UInt64
            public let transportSmoothedRTT: TimeInterval
            public let transportMinimumRTT: TimeInterval
            public let transportRTTVariance: TimeInterval
            public let receivedApplicationByteCount: UInt64
            public let sentApplicationByteCount: UInt64

            init(interface: NWInterface, from start: ConnectionCore.Counters, to end: ConnectionCore.Counters) {
                func since(_ value: (tcp_connection_info) -> UInt64) -> UInt64 {
                    guard let now = end.tcp else { return 0 }
                    let before = start.tcp.map(value) ?? 0
                    return value(now) >= before ? value(now) - before : 0
                }
                self.interface = interface
                receivedIPPacketCount = since(\.tcpi_rxpackets)
                sentIPPacketCount = since(\.tcpi_txpackets)
                receivedTransportByteCount = end.tcp == nil ? end.receivedBytes - start.receivedBytes : since(\.tcpi_rxbytes)
                receivedTransportDuplicateByteCount = 0
                receivedTransportOutOfOrderByteCount = since(\.tcpi_rxoutoforderbytes)
                sentTransportByteCount = end.tcp == nil ? end.sentBytes - start.sentBytes : since(\.tcpi_txbytes)
                retransmittedTransportByteCount = since(\.tcpi_txretransmitbytes)
                transportSmoothedRTT = end.tcp.map { TimeInterval($0.tcpi_srtt) / 1000 } ?? 0
                transportMinimumRTT = end.tcp.map { TimeInterval(min($0.tcpi_srtt, $0.tcpi_rttcur)) / 1000 } ?? 0
                transportRTTVariance = end.tcp.map { TimeInterval($0.tcpi_rttvar) / 1000 } ?? 0
                receivedApplicationByteCount = end.receivedContent - start.receivedContent
                sentApplicationByteCount = end.sentContent - start.sentContent
            }
        }
        public let duration: TimeInterval
        public let aggregatePathReport: PathReport
        public let pathReports: [PathReport]
        public var debugDescription: String {
            "Data Transfer Report:\n\tDuration: \(Int(duration * 1000))ms\n\tReceived: \(aggregatePathReport.receivedApplicationByteCount) bytes\n\t" +
                "Sent: \(aggregatePathReport.sentApplicationByteCount) bytes"
        }
        init(duration: TimeInterval, report: PathReport) {
            self.duration = duration
            aggregatePathReport = report
            pathReports = [report]
        }
    }

    public class PendingDataTransferReport: @unchecked Sendable {
        private let core: ConnectionCore
        private var start = ConnectionCore.Counters()       // (set and read on the connection's queue)
        init(_ core: ConnectionCore) {
            self.core = core
            core.counters { self.start = $0 }
        }
        @preconcurrency
        public func collect(queue: DispatchQueue, completion: @escaping @Sendable (_ report: DataTransferReport) -> Void) {
            core.counters { [self] end in
                let interface = core.path?.availableInterfaces.first ?? NWInterface(name: "lo0", type: .loopback)
                let report = DataTransferReport(duration: end.date - start.date, report: .init(interface: interface, from: start, to: end))
                queue.async { completion(report) }
            }
        }
    }
}
