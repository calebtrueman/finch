// SPDX-License-Identifier: MIT OR Apache-2.0
// QUIC's options and metadata. Finch's OpenSSL is built without QUIC, so the settings are
// kept and read back but a connection or listener that needs QUIC fails with
// EPROTONOSUPPORT, as for any protocol the system doesn't have.
import Darwin
import Foundation
import Security

public class NWProtocolQUIC: NWProtocol, @unchecked Sendable {
    public static let definition = NWProtocolDefinition(name: "quic")

    public class Options: NWProtocolOptions, @unchecked Sendable {
        let tls = NWProtocolTLS.Options()

        public enum Direction: Sendable { case bidirectional, unidirectional }

        public override init() { super.init() }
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
        public var initialMaxData = 0
        public var initialMaxStreamDataBidirectionalRemote = 0
        public var initialMaxStreamDataBidirectionalLocal = 0
        public var initialMaxStreamDataUnidirectional = 0
        public var initialMaxStreamsBidirectional = 0
        public var initialMaxStreamsUnidirectional = 0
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

    public class Metadata: NWProtocolMetadata, @unchecked Sendable {
        let tls = NWProtocolTLS.Metadata()
        var streamType: UInt8 = 0
        let strings = NWCStrings()
        init() { super.init(definition: NWProtocolQUIC.definition) }

        public var securityProtocolMetadata: sec_protocol_metadata_t { tls.securityProtocolMetadata }
        public internal(set) var negotiatedALPN: String?
        public internal(set) var streamIdentifier: UInt64 = 0
        public internal(set) var remoteIdleTimeout = 0
        public var applicationError = ApplicationError(code: UInt64.max)
        public var streamApplicationErrorCode = UInt64.max
        public var localMaxStreamsUnidirectional = 0
        public internal(set) var remoteMaxStreamsUnidirectional = 0
        public var localMaxStreamsBidirectional = 0
        public internal(set) var remoteMaxStreamsBidirectional = 0
        public internal(set) var usableDatagramFrameSize = 0
        public enum KeepAliveBehavior: Sendable {
            case on
            case off
            case seconds(Int)
        }
        public var keepAlive: KeepAliveBehavior = .off
    }
}

// MARK: - Structured concurrency

/* Streams and datagrams of a QUIC connection. None can be opened without QUIC, so asking
   for one throws EPROTONOSUPPORT. */
extension QUIC {
    final public class Stream<ApplicationProtocol>: NetworkChannel<ApplicationProtocol>, @unchecked Sendable where ApplicationProtocol: NetworkProtocolOptions {
        public let parent: NetworkConnection<QUIC>
        private let quic = NWProtocolQUIC.Metadata()
        init(_ connection: NWConnection, parent: NetworkConnection<QUIC>) {
            self.parent = parent
            super.init(connection)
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
    }
}

extension NetworkConnection where ApplicationProtocol == QUIC {
    private var quic: NWProtocolQUIC.Metadata { connection.core.quicMetadata }
    private func unavailable() -> NWError {
        startIfNeeded()
        return networkError(EPROTONOSUPPORT)
    }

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
    final public func openStream(directionality: QUICStream.Directionality = .bidirectional) async throws -> QUIC.Stream<QUICStream> { throw unavailable() }
    final public func openStream<NewApplicationProtocol>(directionality: QUICStream.Directionality = .bidirectional,
                                                         @ProtocolStackBuilder<NewApplicationProtocol> _ prepending: (QUICStream) -> NewApplicationProtocol) async throws -> QUIC.Stream<NewApplicationProtocol>
        where NewApplicationProtocol: OneToOneProtocol { throw unavailable() }
    final public var datagrams: QUIC.Datagrams<QUICDatagram> { get async throws { throw unavailable() } }
    final public func inboundStreams(@_inheritActorContext _ handler: @escaping @isolated(any) @Sendable (QUIC.Stream<QUICStream>) async throws -> Void) async throws { throw unavailable() }
    final public func inboundStreams<NewApplicationProtocol>(@ProtocolStackBuilder<NewApplicationProtocol> prepending: @escaping (QUICStream) -> NewApplicationProtocol,
                                                             @_inheritActorContext _ handler: @escaping @isolated(any) @Sendable (QUIC.Stream<NewApplicationProtocol>) async throws -> Void) async throws
        where NewApplicationProtocol: OneToOneProtocol { throw unavailable() }
}
