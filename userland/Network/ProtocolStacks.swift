// SPDX-License-Identifier: MIT OR Apache-2.0
// The declarative protocol stacks of macOS 26: TCP(), TLS { TCP() }, TLV { ... } and so on.
// Each is a value that writes itself into a connection's parameters, from the bottom up.
import Darwin
import Dispatch
import Foundation
import Security

// MARK: - Protocols

public protocol NetworkFixedWidthInteger: FixedWidthInteger {
    init(bigEndian: Self)
    var bigEndian: Self { get }
}
extension UInt8: NetworkFixedWidthInteger {}
extension UInt16: NetworkFixedWidthInteger {}
extension UInt32: NetworkFixedWidthInteger {}
extension UInt64: NetworkFixedWidthInteger {}
extension Int8: NetworkFixedWidthInteger {}
extension Int16: NetworkFixedWidthInteger {}
extension Int32: NetworkFixedWidthInteger {}
extension Int64: NetworkFixedWidthInteger {}

public protocol NetworkMetadataProtocol {}

public protocol NetworkProtocolOptions {
    associatedtype BelowProtocol
    associatedtype ProtocolStorage: ConnectionStorage = DefaultProtocolStorage
    associatedtype Metadata: NetworkMetadataProtocol
    typealias Message<T> = (content: T, metadata: Self.Metadata)
}

public protocol ConnectionStorage {
    init()
}
public struct DefaultProtocolStorage: ConnectionStorage, Sendable {
    public init() {}
}

public protocol OneToOneProtocol: NetworkProtocolOptions {}
public protocol MultiplexProtocol: NetworkProtocolOptions {}
public protocol StreamProtocol: OneToOneProtocol {}
public protocol MessageProtocol: OneToOneProtocol {
    associatedtype LegacyMessage
    associatedtype ContentType
}
public protocol DatagramProtocol: MessageProtocol {}

/* Finch's own protocols can put themselves into parameters. */
protocol StackElement {
    func apply(to parameters: NWParameters)
}

func applyStack(_ element: Any, to parameters: NWParameters) { (element as? any StackElement)?.apply(to: parameters) }

/* What a receive gave. */
struct ReceivedContent {
    let data: Data?
    let context: NWConnection.ContentContext?
    let isComplete: Bool
    var other: [NWProtocolMetadata] { context?.protocolMetadata ?? [] }
    var isLast: Bool { context?.isFinal ?? false }
    func first<T: NWProtocolMetadata>(_ type: T.Type) -> T? { other.lazy.compactMap { $0 as? T }.first }
}

/* A protocol whose messages `messages` can list. Nil is the end; other ends throw. */
protocol ReceivableProtocol: MessageProtocol {
    static func message(_ received: ReceivedContent) throws -> (content: ContentType, metadata: Metadata)
    static func isEnd(_ received: ReceivedContent) -> Bool
}
extension ReceivableProtocol {
    static func isEnd(_ received: ReceivedContent) -> Bool { false }
}

// MARK: - Builders

@resultBuilder
public struct ProtocolStackBuilder<ApplicationProtocol, each P> where ApplicationProtocol: NetworkProtocolOptions, repeat each P: NetworkProtocolOptions {
    public static func buildBlock(_ applicationProtocol: ApplicationProtocol, _ belowProtocols: repeat each P) -> (ApplicationProtocol, repeat each P) {
        (applicationProtocol, repeat each belowProtocols)
    }
}

@resultBuilder
public struct ProtocolMetadataBuilder {
    public static func buildBlock(_ metadata: NWProtocolMetadata...) -> [NWProtocolMetadata] { metadata }
}

// MARK: - Parameters

public protocol NWParametersProvider {
    var parameters: NWParameters { get }
    func requiredInterface(_ interface: NWInterface) -> Self
    func requiredInterfaceType(_ type: NWInterface.InterfaceType) -> Self
    func prohibitedInterfaces(_ interfaces: [NWInterface]) -> Self
    func prohibitedInterfaceTypes(_ types: [NWInterface.InterfaceType]) -> Self
    func expensivePathsProhibited(_ prohibited: Bool) -> Self
    func constrainedPathsProhibited(_ prohibited: Bool) -> Self
    func noProxiesPreferred(_ preferred: Bool) -> Self
    func localEndpoint(_ endpoint: NWEndpoint?) -> Self
    func localPort(_ port: NWEndpoint.Port) -> Self
    func localEndpointReuseAllowed(_ allowed: Bool) -> Self
    func localOnly(_ local: Bool) -> Self
    func peerToPeerIncluded(_ included: Bool) -> Self
    func dnssecValidationRequired(_ required: Bool) -> Self
    func serviceClass(_ serviceClass: NWParameters.ServiceClass) -> Self
    func multipathServiceType(_ type: NWParameters.MultipathServiceType) -> Self
    func fastOpenAllowed(_ allowed: Bool) -> Self
    func expiredDNSBehavior(_ behavior: NWParameters.ExpiredDNSBehavior) -> Self
    func ultraConstrainedPathsAllowed(_ allowed: Bool) -> Self
}

/* (each changes the parameters the provider has, and gives the provider back) */
extension NWParametersProvider {
    private func with(_ change: (NWParameters) -> Void) -> Self {
        change(parameters)
        return self
    }
    public func requiredInterface(_ interface: NWInterface) -> Self { with { $0.requiredInterface = interface } }
    public func requiredInterfaceType(_ type: NWInterface.InterfaceType) -> Self { with { $0.requiredInterfaceType = type } }
    public func prohibitedInterfaces(_ interfaces: [NWInterface]) -> Self { with { $0.prohibitedInterfaces = interfaces } }
    public func prohibitedInterfaceTypes(_ types: [NWInterface.InterfaceType]) -> Self { with { $0.prohibitedInterfaceTypes = types } }
    public func expensivePathsProhibited(_ prohibited: Bool) -> Self { with { $0.prohibitExpensivePaths = prohibited } }
    public func constrainedPathsProhibited(_ prohibited: Bool) -> Self { with { $0.prohibitConstrainedPaths = prohibited } }
    public func noProxiesPreferred(_ noProxies: Bool) -> Self { with { $0.preferNoProxies = noProxies } }
    public func localEndpoint(_ endpoint: NWEndpoint?) -> Self { with { $0.requiredLocalEndpoint = endpoint } }
    public func localPort(_ port: NWEndpoint.Port) -> Self { with { $0.requiredLocalEndpoint = .hostPort(host: .ipv6(.any), port: port) } }
    public func localEndpointReuseAllowed(_ allowed: Bool) -> Self { with { $0.allowLocalEndpointReuse = allowed } }
    public func localOnly(_ local: Bool) -> Self { with { $0.acceptLocalOnly = local } }
    public func peerToPeerIncluded(_ included: Bool) -> Self { with { $0.includePeerToPeer = included } }
    public func dnssecValidationRequired(_ required: Bool) -> Self { with { $0.requiresDNSSECValidation = required } }
    public func serviceClass(_ serviceClass: NWParameters.ServiceClass) -> Self { with { $0.serviceClass = serviceClass } }
    public func multipathServiceType(_ type: NWParameters.MultipathServiceType) -> Self { with { $0.multipathServiceType = type } }
    public func fastOpenAllowed(_ allowed: Bool) -> Self { with { $0.allowFastOpen = allowed } }
    public func expiredDNSBehavior(_ behavior: NWParameters.ExpiredDNSBehavior) -> Self { with { $0.expiredDNSBehavior = behavior } }
    public func ultraConstrainedPathsAllowed(_ val: Bool) -> Self { with { $0.allowUltraConstrainedPaths = val } }
}

extension NWParameters: NWParametersProvider {
    public var parameters: NWParameters { self }
}

/* Parameters and a stack that goes into them when a connection or listener is made. */
public struct NWParametersBuilder<Top, each P>: NWParametersProvider where Top: NetworkProtocolOptions, repeat each P: NetworkProtocolOptions {
    public var parameters: NWParameters
    private let elements: [Any]

    public static func parameters(@ProtocolStackBuilder<Top, repeat each P> _ builder: () -> (Top, repeat each P)) -> NWParametersBuilder<Top, repeat each P> {
        NWParametersBuilder(NWParameters(), builder)
    }
    public static func parameters(initialParameters: NWParameters,
                                  @ProtocolStackBuilder<Top, repeat each P> _ builder: () -> (Top, repeat each P)) -> NWParametersBuilder<Top, repeat each P> {
        NWParametersBuilder(initialParameters, builder)
    }
    public init(auto: () -> (Top, repeat each P)) { self.init(NWParameters(), auto) }
    public init(@ProtocolStackBuilder<Top, repeat each P> _ builder: () -> (Top, repeat each P)) { self.init(NWParameters(), builder) }

    /* (the compiler can't pass on a tuple with a pack in it, so the closure goes along instead) */
    private init(_ parameters: NWParameters, _ builder: () -> (Top, repeat each P)) {
        self.parameters = parameters
        let stack: Any = builder()
        elements = stack is any NetworkProtocolOptions ? [stack] : Mirror(reflecting: stack).children.map(\.value)
    }

    func makeParameters() -> NWParameters {
        let made = parameters.copy()
        elements.reversed().forEach { applyStack($0, to: made) }
        return made
    }
}

func makeParameters(_ stack: Any) -> NWParameters {
    let parameters = NWParameters()
    applyStack(stack, to: parameters)
    return parameters
}

// MARK: - IP, TCP and UDP

public struct IP: NetworkProtocolOptions, StackElement {
    public struct Metadata: NetworkMetadataProtocol {
        public let other: [NWProtocolMetadata]
    }
    public typealias BelowProtocol = Void
    public typealias ProtocolStorage = DefaultProtocolStorage

    private var settings: [(NWProtocolIP.Options) -> Void] = []
    private func with(_ setting: @escaping (NWProtocolIP.Options) -> Void) -> IP {
        var copy = self
        copy.settings.append(setting)
        return copy
    }
    func apply(to parameters: NWParameters) {
        let options = NWProtocolIP.Options()
        settings.forEach { $0(options) }
        parameters.ipOptions = options
    }

    public init() {}
    public func version(_ version: NWProtocolIP.Options.Version) -> IP { with { $0.version = version } }
    public func hopLimit(_ limit: UInt8) -> IP { with { $0.hopLimit = limit } }
    public func minimumMTU(_ useMinimumMTU: Bool) -> IP { with { $0.useMinimumMTU = useMinimumMTU } }
    public func fragmentationDisabled(_ dontFragment: Bool) -> IP { with { $0.disableFragmentation = dontFragment } }
    public func receiveTimeCalculated(_ calculateReceiveTime: Bool) -> IP { with { $0.shouldCalculateReceiveTime = calculateReceiveTime } }
    public func localAddressPreference(_ preference: NWProtocolIP.Options.AddressPreference) -> IP { with { $0.localAddressPreference = preference } }
    public func multicastLoopbackDisabled(_ disableMulticastLoopback: Bool) -> IP { with { $0.disableMulticastLoopback = disableMulticastLoopback } }
}

public struct TCP: StreamProtocol, StackElement {
    public struct Metadata: NetworkMetadataProtocol {
        public let endOfStream: Bool
        public let other: [NWProtocolMetadata]
    }
    public typealias BelowProtocol = IP
    public typealias ProtocolStorage = DefaultProtocolStorage

    private let below: IP
    private var settings: [(NWProtocolTCP.Options) -> Void] = []
    private func with(_ setting: @escaping (NWProtocolTCP.Options) -> Void) -> TCP {
        var copy = self
        copy.settings.append(setting)
        return copy
    }
    func apply(to parameters: NWParameters) {
        below.apply(to: parameters)
        let options = NWProtocolTCP.Options()
        settings.forEach { $0(options) }
        parameters.transportOptions = options
        if options.enableFastOpen { parameters.allowFastOpen = true }
    }

    public init() { below = IP() }
    public init(@ProtocolStackBuilder<IP> _ builder: () -> IP) { below = builder() }
    public func noDelay(_ noDelay: Bool) -> TCP { with { $0.noDelay = noDelay } }
    public func noPush(_ noPush: Bool) -> TCP { with { $0.noPush = noPush } }
    public func noOptions(_ noOptions: Bool) -> TCP { with { $0.noOptions = noOptions } }
    public func keepalive(idleTimeInSeconds: UInt32, count: UInt32, intervalInSeconds: UInt32) -> TCP {
        with {
            $0.enableKeepalive = true
            $0.keepaliveIdle = Int(idleTimeInSeconds)
            $0.keepaliveCount = Int(count)
            $0.keepaliveInterval = Int(intervalInSeconds)
        }
    }
    public func maximumSegmentSize(_ bytes: UInt32) -> TCP { with { $0.maximumSegmentSize = Int(bytes) } }
    public func connectionTimeout(_ timeout: UInt32) -> TCP { with { $0.connectionTimeout = Int(timeout) } }
    public func persistTimeout(_ timeout: UInt32) -> TCP { with { $0.persistTimeout = Int(timeout) } }
    public func retransmitConnectionDropTime(_ timeout: UInt32) -> TCP { with { $0.connectionDropTime = Int(timeout) } }
    public func retransmitFinDrop(_ drop: Bool) -> TCP { with { $0.retransmitFinDrop = drop } }
    public func ackStretchingDisabled(_ disableAckStretching: Bool) -> TCP { with { $0.disableAckStretching = disableAckStretching } }
    public func ecnDisabled(_ disableECN: Bool) -> TCP { with { $0.disableECN = disableECN } }
    public func fastOpenAllowed(_ allowed: Bool) -> TCP { with { $0.enableFastOpen = allowed } }
}

public struct UDP: DatagramProtocol, StackElement, ReceivableProtocol {
    public struct Metadata: NetworkMetadataProtocol {
        public let other: [NWProtocolMetadata]
    }
    public typealias ContentType = Data
    public typealias BelowProtocol = IP
    public typealias LegacyMessage = (content: Data, metadata: [NWProtocolMetadata]?)
    public typealias ProtocolStorage = DefaultProtocolStorage

    private let below: IP
    private var prefersNoChecksum: Bool?
    func apply(to parameters: NWParameters) {
        below.apply(to: parameters)
        let options = NWProtocolUDP.Options()
        if let prefersNoChecksum { options.preferNoChecksum = prefersNoChecksum }
        parameters.transportOptions = options
    }
    static func message(_ received: ReceivedContent) throws -> (content: Data, metadata: Metadata) {
        (received.data ?? Data(), Metadata(other: received.other))
    }

    public init() { below = IP() }
    public init(@ProtocolStackBuilder<IP> _ builder: () -> IP) { below = builder() }
    public func noChecksumPreferred(_ noChecksum: Bool) -> UDP {
        var copy = self
        copy.prefersNoChecksum = noChecksum
        return copy
    }
}

// MARK: - TLS

/* (the SDK has this for other systems only) */
@_silgen_name("sec_protocol_options_set_peer_authentication_optional")
private func setPeerAuthenticationOptional(_ options: sec_protocol_options_t, _ optional: Bool)

private let certificateQueue = DispatchQueue(label: "com.finch.network.certificates")

public struct TLS: StreamProtocol, StackElement {
    public struct Metadata: NetworkMetadataProtocol {
        public let endOfStream: Bool
        public let other: [NWProtocolMetadata]
    }
    public enum PeerAuthentication {
        case none
        case optional
        case required

        func apply(_ options: sec_protocol_options_t) {
            sec_protocol_options_set_peer_authentication_required(options, self == .required)
            if self == .optional { setPeerAuthenticationOptional(options, true) }
        }
    }
    public typealias BelowProtocol = TCP
    public typealias ProtocolStorage = DefaultProtocolStorage

    private let below: TCP
    private var settings: [(sec_protocol_options_t) -> Void] = []
    private func with(_ setting: @escaping (sec_protocol_options_t) -> Void) -> TLS {
        var copy = self
        copy.settings.append(setting)
        return copy
    }
    func apply(to parameters: NWParameters) {
        below.apply(to: parameters)
        let options = NWProtocolTLS.Options()
        settings.forEach { $0(options.securityProtocolOptions) }
        parameters.applicationProtocols.insert(options, at: 0)
    }

    static func validate(_ options: sec_protocol_options_t,
                         _ handler: @escaping @isolated(any) @Sendable (sec_protocol_metadata_t, sec_trust_t) async -> Bool) {
        struct Question: @unchecked Sendable {
            let metadata: sec_protocol_metadata_t
            let trust: sec_trust_t
            let answer: (Bool) -> Void
        }
        sec_protocol_options_set_verify_block(options, { metadata, trust, answer in
            let question = Question(metadata: metadata, trust: trust, answer: answer)
            Task { question.answer(await handler(question.metadata, question.trust)) }
        }, certificateQueue)
    }

    public init() { below = TCP() }
    public init(@ProtocolStackBuilder<TCP> _ builder: () -> TCP) { below = builder() }
    public func localIdentity(_ identity: sec_identity_t) -> TLS { with { sec_protocol_options_set_local_identity($0, identity) } }
    public func certificateValidator(@_inheritActorContext _ handler: @escaping @isolated(any) @Sendable (sec_protocol_metadata_t, sec_trust_t) async -> Bool) -> TLS {
        with { TLS.validate($0, handler) }
    }
    public func peerAuthentication(_ preference: TLS.PeerAuthentication) -> TLS { with { preference.apply($0) } }
    public func applicationProtocols(_ protocols: [String]) -> TLS {
        with { options in protocols.forEach { sec_protocol_options_add_tls_application_protocol(options, $0) } }
    }
    public func cipherSuites(_ suites: [tls_ciphersuite_t]) -> TLS {
        with { options in suites.forEach { sec_protocol_options_append_tls_ciphersuite(options, $0) } }
    }
    public func cipherSuiteGroups(_ groups: [tls_ciphersuite_group_t]) -> TLS {
        with { options in groups.forEach { sec_protocol_options_append_tls_ciphersuite_group(options, $0) } }
    }
    /* (Secure Transport here never sends early data, so there is nothing to turn on) */
    public func earlyDataEnabled(_ enabled: Bool) -> TLS { self }
    public func ticketsEnabled(_ enabled: Bool) -> TLS { with { sec_protocol_options_set_tls_tickets_enabled($0, enabled) } }
    public func version(min: tls_protocol_version_t? = nil, max: tls_protocol_version_t? = nil) -> TLS {
        with {
            if let min { sec_protocol_options_set_min_tls_protocol_version($0, min) }
            if let max { sec_protocol_options_set_max_tls_protocol_version($0, max) }
        }
    }
    @available(*, unavailable, message: "Pass a minimum or maximum version")
    public func version() -> TLS { fatalError() }
}

// MARK: - QUIC

public struct QUIC: MultiplexProtocol, StackElement {
    public struct Metadata: NetworkMetadataProtocol {}
    public struct ProtocolStorage: ConnectionStorage {
        public init() {}
    }
    public typealias BelowProtocol = UDP

    private let alpn: [String]
    private let below: UDP
    private var settings: [(NWProtocolQUIC.Options) -> Void] = []
    fileprivate func with(_ setting: @escaping (NWProtocolQUIC.Options) -> Void) -> QUIC {
        var copy = self
        copy.settings.append(setting)
        return copy
    }
    func apply(to parameters: NWParameters) {
        below.apply(to: parameters)
        let options = NWProtocolQUIC.Options(alpn: alpn)
        settings.forEach { $0(options) }
        parameters.transportOptions = options
    }

    public init(alpn: [String]) {
        self.alpn = alpn
        below = UDP()
    }
    public init(alpn: [String], @ProtocolStackBuilder<UDP> _ builder: () -> UDP) {
        self.alpn = alpn
        below = builder()
    }
    public func idleTimeout(_ timeout: Int) -> QUIC { with { $0.idleTimeout = timeout } }
    public func maxUDPPayloadSize(_ size: Int) -> QUIC { with { $0.maxUDPPayloadSize = size } }
    public func initialMaxData(_ initialMaxData: Int) -> QUIC { with { $0.initialMaxData = initialMaxData } }
    public func initialMaxStreamDataBidirectionalRemote(_ initialMaxStreamDataBidiRemote: Int) -> QUIC {
        with { $0.initialMaxStreamDataBidirectionalRemote = initialMaxStreamDataBidiRemote }
    }
    public func initialMaxStreamDataBidirectionalLocal(_ initialMaxStreamDataBidiLocal: Int) -> QUIC {
        with { $0.initialMaxStreamDataBidirectionalLocal = initialMaxStreamDataBidiLocal }
    }
    public func initialMaxStreamDataUnidirectional(_ initialMaxStreamDataUni: Int) -> QUIC {
        with { $0.initialMaxStreamDataUnidirectional = initialMaxStreamDataUni }
    }
    public func initialMaxBidirectionalStreams(_ initialMaxStreamsBidi: Int) -> QUIC { with { $0.initialMaxStreamsBidirectional = initialMaxStreamsBidi } }
    public func initialMaxUnidirectionalStreams(_ initialMaxStreamDataUni: Int) -> QUIC { with { $0.initialMaxStreamsUnidirectional = initialMaxStreamDataUni } }
    public func maxDatagramFrameSize(_ size: Int) -> QUIC { with { $0.maxDatagramFrameSize = size } }
    public var tls: QUIC.TLS { TLS(quic: self) }

    public struct TLS {
        fileprivate let quic: QUIC
        private func with(_ setting: @escaping (sec_protocol_options_t) -> Void) -> QUIC { quic.with { setting($0.securityProtocolOptions) } }
        public func localIdentity(_ identity: sec_identity_t) -> QUIC { with { sec_protocol_options_set_local_identity($0, identity) } }
        public func certificateValidator(@_inheritActorContext _ handler: @escaping @isolated(any) @Sendable (sec_protocol_metadata_t, sec_trust_t) async -> Bool) -> QUIC {
            with { Network.TLS.validate($0, handler) }
        }
        public func peerAuthentication(_ preference: Network.TLS.PeerAuthentication) -> QUIC { with { preference.apply($0) } }
        public func cipherSuites(_ suites: [tls_ciphersuite_t]) -> QUIC {
            with { options in suites.forEach { sec_protocol_options_append_tls_ciphersuite(options, $0) } }
        }
        public func ciphersuiteGroups(_ groups: [tls_ciphersuite_group_t]) -> QUIC {
            with { options in groups.forEach { sec_protocol_options_append_tls_ciphersuite_group(options, $0) } }
        }
    }
}

public struct QUICStream: StreamProtocol, StackElement {
    init() {}
    func apply(to parameters: NWParameters) {}      // (its connection's parameters have it)
    public struct Metadata: NetworkMetadataProtocol {
        public let endOfStream: Bool
        public let other: [NWProtocolMetadata]
    }
    public enum Directionality: Equatable {
        case unidirectional
        case bidirectional
    }
    public enum Initiator: Equatable {
        case client
        case server
    }
    public typealias BelowProtocol = Void
    public typealias ProtocolStorage = DefaultProtocolStorage
}

public struct QUICDatagram: DatagramProtocol, ReceivableProtocol {
    public struct Metadata: NetworkMetadataProtocol {
        public let other: [NWProtocolMetadata]
    }
    public typealias ContentType = Data
    public typealias BelowProtocol = Void
    public typealias LegacyMessage = (content: Data, metadata: [NWProtocolMetadata]?)
    public typealias ProtocolStorage = DefaultProtocolStorage
    static func message(_ received: ReceivedContent) throws -> (content: Data, metadata: Metadata) {
        (received.data ?? Data(), Metadata(other: received.other))
    }
}

// MARK: - Lengths before messages

/* A framer whose messages have a header: maybe a type, then a length, both big-endian. */
private func headedDefinition(_ name: String, typeWidth: Int, lengthWidth: Int) -> NWProtocolFramer.Definition {
    let header = typeWidth + lengthWidth
    return NWProtocolFramer.Definition(identifier: name) { framer in
        framer.inputHandler = { framer in
            while true {
                var type: UInt64 = 0, length: UInt64 = 0
                let parsed = framer.parseInput(minimumIncompleteLength: header, maximumLength: header) { bytes, _ in
                    guard let bytes, bytes.count == header else { return 0 }
                    type = bytes[..<typeWidth].reduce(0) { $0 << 8 | UInt64($1) }
                    length = bytes[typeWidth...].reduce(0) { $0 << 8 | UInt64($1) }
                    return header
                }
                guard parsed else { return header }
                let message = NWProtocolFramer.Message(instance: framer)
                message["type"] = Int(clamping: type)
                message["length"] = Int(clamping: length)
                guard framer.deliverInputNoCopy(length: Int(clamping: length), message: message, isComplete: true) else { return 0 }
            }
        }
        framer.outputHandler = { framer, message, length, _ in
            func bytes(_ value: Int, _ width: Int) -> [UInt8] {
                precondition(width >= 8 || value >> (8 * width) == 0, "\(value) doesn't fit in the \(8 * width) bits \(name) has for it")
                return (0..<width).reversed().map { $0 < 8 ? UInt8(truncatingIfNeeded: value >> (8 * $0)) : 0 }
            }
            framer.writeOutput(data: Data(bytes(message["type"] as? Int ?? 0, typeWidth) + bytes(length, lengthWidth)))
            try? framer.writeOutputNoCopy(length: length)
        }
        return .ready
    }
}

public struct TLV: MessageProtocol, StackElement, ReceivableProtocol {
    public struct Metadata: NetworkMetadataProtocol {
        public let type: Int
        public let length: Int
        public let isComplete: Bool
        public let lastMessage: Bool
        public let other: [NWProtocolMetadata]
    }
    public typealias BelowProtocol = any NetworkProtocolOptions
    public typealias ContentType = Data
    public typealias LegacyMessage = (type: Int, content: Data, metadata: [NWProtocolMetadata]?, isFinal: Bool)
    public typealias ProtocolStorage = DefaultProtocolStorage

    private let below: any NetworkProtocolOptions
    private let definition: NWProtocolFramer.Definition
    private static let standard = headedDefinition("TLV", typeWidth: 4, lengthWidth: 4)
    func apply(to parameters: NWParameters) {
        applyStack(below, to: parameters)
        parameters.applicationProtocols.insert(NWProtocolFramer.Options(definition: definition), at: 0)
    }
    private static func definition<T: UnsignedInteger, L: UnsignedInteger>(_: T.Type, _: L.Type) -> NWProtocolFramer.Definition {
        headedDefinition("TLV", typeWidth: T().bitWidth / 8, lengthWidth: L().bitWidth / 8)
    }
    static func message(_ received: ReceivedContent) throws -> (content: Data, metadata: Metadata) {
        guard let message = received.first(NWProtocolFramer.Message.self), let type = message["type"] as? Int else { throw networkError(EINVAL) }
        return (received.data ?? Data(), Metadata(type: type, length: message["length"] as? Int ?? 0, isComplete: received.isComplete,
                                                  lastMessage: received.isLast, other: received.other))
    }

    public init<BelowProtocol>(@ProtocolStackBuilder<BelowProtocol> _ builder: () -> BelowProtocol) where BelowProtocol: StreamProtocol {
        below = builder()
        definition = Self.standard
    }
    public init<BelowProtocol>(@ProtocolStackBuilder<BelowProtocol> _ builder: () -> BelowProtocol) where BelowProtocol: MessageProtocol {
        below = builder()
        definition = Self.standard
    }
    public init<T, L, BelowProtocol>(type: T.Type, length: L.Type, @ProtocolStackBuilder<BelowProtocol> _ builder: () -> BelowProtocol)
        where T: Sendable, T: UnsignedInteger, L: Sendable, L: UnsignedInteger, BelowProtocol: StreamProtocol {
        below = builder()
        definition = Self.definition(type, length)
    }
    public init<T, L, BelowProtocol>(type: T.Type, length: L.Type, @ProtocolStackBuilder<BelowProtocol> _ builder: () -> BelowProtocol)
        where T: Sendable, T: UnsignedInteger, L: Sendable, L: UnsignedInteger, BelowProtocol: MessageProtocol {
        below = builder()
        definition = Self.definition(type, length)
    }
}

// MARK: - Coder

public protocol NetworkEncoder {
    func encode<T>(_ value: T) throws -> Data where T: Encodable
}
extension JSONEncoder: NetworkEncoder {}
extension PropertyListEncoder: NetworkEncoder {}

public protocol NetworkDecoder {
    func decode<T>(_ type: T.Type, from data: Data) throws -> T where T: Decodable
}
extension JSONDecoder: NetworkDecoder {}
extension PropertyListDecoder: NetworkDecoder {}

public protocol NetworkCoder: Sendable {
    associatedtype Encoder: NetworkEncoder
    associatedtype Decoder: NetworkDecoder
    init()
    func makeEncoder() -> Self.Encoder
    func makeDecoder() -> Self.Decoder
}
extension NetworkCoder where Self == NetworkJSONCoder {
    public static var json: NetworkJSONCoder { NetworkJSONCoder() }
}
extension NetworkCoder where Self == NetworkPropertyListCoder {
    public static var propertyList: NetworkPropertyListCoder { NetworkPropertyListCoder() }
}
public struct NetworkJSONCoder: NetworkCoder {
    public typealias Decoder = JSONDecoder
    public typealias Encoder = JSONEncoder
    public init() {}
    public func makeEncoder() -> JSONEncoder { JSONEncoder() }
    public func makeDecoder() -> JSONDecoder { JSONDecoder() }
}
public struct NetworkPropertyListCoder: NetworkCoder {
    public typealias Decoder = PropertyListDecoder
    public typealias Encoder = PropertyListEncoder
    public init() {}
    public func makeEncoder() -> PropertyListEncoder {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return encoder
    }
    public func makeDecoder() -> PropertyListDecoder { PropertyListDecoder() }
}

private let coderDefinition = headedDefinition("Coder", typeWidth: 0, lengthWidth: 8)

/* (a connection knows only its protocol's type, so which coder made it is made again) */
public struct Coder<Sending, Receiving, CoderType>: MessageProtocol, StackElement, ReceivableProtocol
    where Sending: Encodable, Receiving: Decodable, CoderType: NetworkCoder {
    public struct Metadata: NetworkMetadataProtocol {
        public let isComplete: Bool
        public let lastMessage: Bool
        public let other: [NWProtocolMetadata]
    }
    public typealias ContentType = Receiving
    public typealias BelowProtocol = any NetworkProtocolOptions
    public typealias LegacyMessage = (content: Coder<Sending, Receiving, CoderType>.ContentType, metadata: [NWProtocolMetadata]?, isFinal: Bool)
    public typealias ProtocolStorage = DefaultProtocolStorage

    private let below: any NetworkProtocolOptions
    private let isOverStream: Bool
    func apply(to parameters: NWParameters) {
        applyStack(below, to: parameters)
        /* (a datagram is a message already) */
        if isOverStream { parameters.applicationProtocols.insert(NWProtocolFramer.Options(definition: coderDefinition), at: 0) }
    }
    static func encode(_ value: Sending) throws -> Data { try CoderType().makeEncoder().encode(value) }
    static func message(_ received: ReceivedContent) throws -> (content: Receiving, metadata: Metadata) {
        guard let data = received.data else { throw networkError(EINVAL) }
        return (try CoderType().makeDecoder().decode(Receiving.self, from: data),
                Metadata(isComplete: received.isComplete, lastMessage: received.isLast, other: received.other))
    }
    static func isEnd(_ received: ReceivedContent) -> Bool { received.data == nil && received.other.isEmpty }

    private init(_ below: any NetworkProtocolOptions, isOverStream: Bool) {
        self.below = below
        self.isOverStream = isOverStream
    }
    public init<BelowProtocol>(sending: Sending.Type, receiving: Receiving.Type, using: CoderType,
                               @ProtocolStackBuilder<BelowProtocol> _ builder: () -> BelowProtocol) where BelowProtocol: StreamProtocol {
        self.init(builder(), isOverStream: true)
    }
    public init<BelowProtocol>(sending: Sending.Type, receiving: Receiving.Type, using: CoderType,
                               @ProtocolStackBuilder<BelowProtocol> _ builder: () -> BelowProtocol) where BelowProtocol: DatagramProtocol {
        self.init(builder(), isOverStream: false)
    }
    public init<BelowProtocol>(receiving: Receiving.Type, sending: Sending.Type, using: CoderType,
                               @ProtocolStackBuilder<BelowProtocol> _ builder: () -> BelowProtocol) where BelowProtocol: StreamProtocol {
        self.init(builder(), isOverStream: true)
    }
    public init<BelowProtocol>(receiving: Receiving.Type, sending: Sending.Type, using: CoderType,
                               @ProtocolStackBuilder<BelowProtocol> _ builder: () -> BelowProtocol) where BelowProtocol: DatagramProtocol {
        self.init(builder(), isOverStream: false)
    }
}
extension Coder where Sending: Decodable, Sending == Receiving {
    public init<BelowProtocol>(_ type: Sending.Type, using: CoderType,
                               @ProtocolStackBuilder<BelowProtocol> _ builder: () -> BelowProtocol) where BelowProtocol: StreamProtocol {
        self.init(builder(), isOverStream: true)
    }
    public init<BelowProtocol>(_ type: Sending.Type, using: CoderType,
                               @ProtocolStackBuilder<BelowProtocol> _ builder: () -> BelowProtocol) where BelowProtocol: DatagramProtocol {
        self.init(builder(), isOverStream: false)
    }
}

// MARK: - WebSocket and framers

public struct WebSocket: MessageProtocol, StackElement, ReceivableProtocol {
    public struct Metadata: NetworkMetadataProtocol {
        public let opcode: NWProtocolWebSocket.Opcode
        public let closeCode: NWProtocolWebSocket.CloseCode?
        public let isComplete: Bool
        public let lastMessage: Bool
        public let other: [NWProtocolMetadata]
    }
    public typealias BelowProtocol = any NetworkProtocolOptions
    public typealias ContentType = Data
    public typealias LegacyMessage = (type: NWProtocolWebSocket.Opcode, content: Data, metadata: [NWProtocolMetadata]?, isFinal: Bool)
    public typealias ProtocolStorage = DefaultProtocolStorage

    private let below: any NetworkProtocolOptions
    private var settings: [(NWProtocolWebSocket.Options) -> Void] = []
    private func with(_ setting: @escaping (NWProtocolWebSocket.Options) -> Void) -> WebSocket {
        var copy = self
        copy.settings.append(setting)
        return copy
    }
    func apply(to parameters: NWParameters) {
        applyStack(below, to: parameters)
        let options = NWProtocolWebSocket.Options()
        settings.forEach { $0(options) }
        parameters.applicationProtocols.insert(options, at: 0)
    }
    static func message(_ received: ReceivedContent) throws -> (content: Data, metadata: Metadata) {
        guard let metadata = received.first(NWProtocolWebSocket.Metadata.self) else { throw networkError(received.isLast ? ENODATA : EINVAL) }
        return (received.data ?? Data(), Metadata(opcode: metadata.opcode, closeCode: metadata.closeCode, isComplete: received.isComplete,
                                                  lastMessage: received.isLast, other: received.other))
    }

    public init<BelowProtocol>(@ProtocolStackBuilder<BelowProtocol> _ builder: () -> BelowProtocol) where BelowProtocol: StreamProtocol { below = builder() }
    public init<BelowProtocol>(@ProtocolStackBuilder<BelowProtocol> _ builder: () -> BelowProtocol) where BelowProtocol: MessageProtocol { below = builder() }
    public func additionalHeaders(_ headers: [(name: String, value: String)]) -> WebSocket { with { $0.setAdditionalHeaders(headers) } }
    public func subprotocols(_ subprotocols: [String]) -> WebSocket { with { $0.setSubprotocols(subprotocols) } }
    public func autoReplyPing(_ reply: Bool) -> WebSocket { with { $0.autoReplyPing = reply } }
    public func skipHandshake(_ skip: Bool) -> WebSocket { with { $0.skipHandshake = skip } }
    public func maximumMessageSize(_ size: Int) -> WebSocket { with { $0.maximumMessageSize = size } }
}

public protocol FramerProtocol {
    static var definition: NWProtocolFramer.Definition { get }
}

public struct Framer<T>: MessageProtocol, StackElement, ReceivableProtocol where T: FramerProtocol {
    public struct Metadata: NetworkMetadataProtocol {
        public let framer: NWProtocolFramer.Message
        public let isComplete: Bool
        public let lastMessage: Bool
        public let other: [NWProtocolMetadata]
        public init(framer: NWProtocolFramer.Message, isComplete: Bool, lastMessage: Bool, other: [NWProtocolMetadata]?) {
            self.framer = framer
            self.isComplete = isComplete
            self.lastMessage = lastMessage
            self.other = other ?? []
        }
    }
    public typealias ContentType = Data
    public typealias BelowProtocol = any NetworkProtocolOptions
    public typealias LegacyMessage = (Data, Framer<T>.Metadata)
    public typealias ProtocolStorage = DefaultProtocolStorage

    public var options = NWProtocolFramer.Options(definition: T.definition)
    private let below: any NetworkProtocolOptions
    func apply(to parameters: NWParameters) {
        applyStack(below, to: parameters)
        parameters.applicationProtocols.insert(options, at: 0)
    }
    static func message(_ received: ReceivedContent) throws -> (content: Data, metadata: Metadata) {
        guard let message = received.first(NWProtocolFramer.Message.self) else { throw networkError(EINVAL) }
        return (received.data ?? Data(), Metadata(framer: message, isComplete: received.isComplete, lastMessage: received.isLast, other: received.other))
    }

    public init<BelowProtocol>(@ProtocolStackBuilder<BelowProtocol> _ builder: () -> BelowProtocol) where BelowProtocol: StreamProtocol { below = builder() }
    public init<BelowProtocol>(@ProtocolStackBuilder<BelowProtocol> _ builder: () -> BelowProtocol) where BelowProtocol: MessageProtocol { below = builder() }
    public init<BelowProtocol>(using framer: T.Type, @ProtocolStackBuilder<BelowProtocol> _ builder: () -> BelowProtocol) where BelowProtocol: StreamProtocol {
        below = builder()
    }
    public init<BelowProtocol>(using framer: T.Type, @ProtocolStackBuilder<BelowProtocol> _ builder: () -> BelowProtocol) where BelowProtocol: MessageProtocol {
        below = builder()
    }
}
