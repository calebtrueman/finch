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
