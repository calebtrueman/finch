// SPDX-License-Identifier: MIT OR Apache-2.0
import Darwin
import Foundation
import Security

@_objcRuntimeName(_TtC7Network21_NWProtocolDefinition)
public class NWProtocolDefinition: Equatable, CustomDebugStringConvertible, @unchecked Sendable {
    public let name: String
    init(name: String) { self.name = name }
    public var debugDescription: String { name }
    /* (two framers may share a label, so theirs compare by identity) */
    func isEqual(to other: NWProtocolDefinition) -> Bool { name == other.name && !(other is NWProtocolFramer.Definition) }
    public static func == (lhs: NWProtocolDefinition, rhs: NWProtocolDefinition) -> Bool { lhs === rhs || lhs.isEqual(to: rhs) }
}

@_objcRuntimeName(_TtC7Network18_NWProtocolOptions)
public class NWProtocolOptions: @unchecked Sendable {
    init() {}
    var protocolDefinition: NWProtocolDefinition? { nil }
    /* Parameters copy their stack's options, so a connection's don't change under it. */
    func copyOptions() -> NWProtocolOptions { self }
}

@_objcRuntimeName(_TtC7Network19_NWProtocolMetadata)
public class NWProtocolMetadata: @unchecked Sendable {
    let definition: NWProtocolDefinition?
    init(definition: NWProtocolDefinition? = nil) { self.definition = definition }
}

@_objcRuntimeName(_TtC7Network11_NWProtocol)
public class NWProtocol: @unchecked Sendable {
    init() {}
}

@_objcRuntimeName(_TtC7Network14_NWProtocolTCP)
public class NWProtocolTCP: NWProtocol, @unchecked Sendable {
    public static let definition = NWProtocolDefinition(name: "tcp")

    @_objcRuntimeName(_TtCC7Network14_NWProtocolTCP7Options)
    public class Options: NWProtocolOptions, @unchecked Sendable {
        public var noDelay = false
        public var noPush = false
        public var noOptions = false
        public var enableKeepalive = false
        public var keepaliveCount = 0
        public var keepaliveIdle = 0
        public var keepaliveInterval = 0
        public var maximumSegmentSize = 0
        public var connectionTimeout = 0
        public var persistTimeout = 0
        public var connectionDropTime = 0
        public var retransmitFinDrop = false
        public var disableAckStretching = false
        public var enableFastOpen = false
        public var disableECN = false

        public override init() { super.init() }

        override var protocolDefinition: NWProtocolDefinition? { NWProtocolTCP.definition }
        override func copyOptions() -> NWProtocolOptions { copy() }
        func copy() -> Options {
            let value = Options()
            value.noDelay = noDelay
            value.noPush = noPush
            value.noOptions = noOptions
            value.enableKeepalive = enableKeepalive
            value.keepaliveCount = keepaliveCount
            value.keepaliveIdle = keepaliveIdle
            value.keepaliveInterval = keepaliveInterval
            value.maximumSegmentSize = maximumSegmentSize
            value.connectionTimeout = connectionTimeout
            value.persistTimeout = persistTimeout
            value.connectionDropTime = connectionDropTime
            value.retransmitFinDrop = retransmitFinDrop
            value.disableAckStretching = disableAckStretching
            value.enableFastOpen = enableFastOpen
            value.disableECN = disableECN
            return value
        }
    }

    @_objcRuntimeName(_TtCC7Network14_NWProtocolTCP8Metadata)
    public class Metadata: NWProtocolMetadata, @unchecked Sendable {
        public internal(set) var availableReceiveBuffer: UInt32 = 0
        public internal(set) var availableSendBuffer: UInt32 = 0
        init() { super.init(definition: NWProtocolTCP.definition) }
    }
}

@_objcRuntimeName(_TtC7Network14_NWProtocolUDP)
public class NWProtocolUDP: NWProtocol, @unchecked Sendable {
    public static let definition = NWProtocolDefinition(name: "udp")

    @_objcRuntimeName(_TtCC7Network14_NWProtocolUDP7Options)
    public class Options: NWProtocolOptions, @unchecked Sendable {
        public var preferNoChecksum = false
        public override init() { super.init() }
        override var protocolDefinition: NWProtocolDefinition? { NWProtocolUDP.definition }
        override func copyOptions() -> NWProtocolOptions { copy() }
        func copy() -> Options {
            let value = Options()
            value.preferNoChecksum = preferNoChecksum
            return value
        }
    }

    @_objcRuntimeName(_TtCC7Network14_NWProtocolUDP8Metadata)
    public class Metadata: NWProtocolMetadata, @unchecked Sendable {
        public init() { super.init(definition: NWProtocolUDP.definition) }
    }
}

/* IP: the version and per-packet settings a stack's internet protocol carries. */
@_objcRuntimeName(_TtC7Network13_NWProtocolIP)
public class NWProtocolIP: NWProtocol, @unchecked Sendable {
    public static let definition = NWProtocolDefinition(name: "ip")

    public enum ECN: Equatable, Hashable { case nonECT, ect0, ect1, ce }

    @_objcRuntimeName(_TtCC7Network13_NWProtocolIP7Options)
    public class Options: NWProtocolOptions, @unchecked Sendable {
        public enum Version: Equatable, Hashable { case any, v4, v6 }
        public enum AddressPreference: Equatable, Hashable { case `default`, temporary, stable }

        public var version: Version = .any
        public var hopLimit: UInt8 = 0
        public var useMinimumMTU = false
        public var disableFragmentation = false
        public var shouldCalculateReceiveTime = false
        public var localAddressPreference: AddressPreference = .default
        public var disableMulticastLoopback = false
        public override init() { super.init() }
        override var protocolDefinition: NWProtocolDefinition? { NWProtocolIP.definition }
        override func copyOptions() -> NWProtocolOptions { copy() }
        func copy() -> Options {
            let value = Options()
            value.version = version
            value.hopLimit = hopLimit
            value.useMinimumMTU = useMinimumMTU
            value.disableFragmentation = disableFragmentation
            value.shouldCalculateReceiveTime = shouldCalculateReceiveTime
            value.localAddressPreference = localAddressPreference
            value.disableMulticastLoopback = disableMulticastLoopback
            return value
        }
    }

    @_objcRuntimeName(_TtCC7Network13_NWProtocolIP8Metadata)
    public class Metadata: NWProtocolMetadata, @unchecked Sendable {
        public var ecn: ECN = .nonECT
        public var serviceClass: NWParameters.ServiceClass = .bestEffort
        public internal(set) var receiveTime: UInt64 = 0
        public init() { super.init(definition: NWProtocolIP.definition) }
    }
}

@_silgen_name("finch_network_sec_protocol_options_create")
private func makeSecProtocolOptions() -> sec_protocol_options_t

@_silgen_name("finch_network_sec_protocol_metadata_create")
private func makeSecProtocolMetadata() -> sec_protocol_metadata_t

@_silgen_name("_FinchSecProtocolOptionsCopy")
private func copySecProtocolOptions(_ source: sec_protocol_options_t,
                                    _ destination: sec_protocol_options_t) -> Int32

@_objcRuntimeName(_TtC7Network14_NWProtocolTLS)
public class NWProtocolTLS: NWProtocol, @unchecked Sendable {
    public static let definition = NWProtocolDefinition(name: "tls")

    @_objcRuntimeName(_TtCC7Network14_NWProtocolTLS7Options)
    public class Options: NWProtocolOptions, @unchecked Sendable {
        private let options = makeSecProtocolOptions()
        public var securityProtocolOptions: sec_protocol_options_t { options }
        public override init() { super.init() }
        override var protocolDefinition: NWProtocolDefinition? { NWProtocolTLS.definition }
        override func copyOptions() -> NWProtocolOptions { copy() }
        func copy() -> Options {
            let value = Options()
            _ = copySecProtocolOptions(options, value.options)
            return value
        }
    }

    @_objcRuntimeName(_TtCC7Network14_NWProtocolTLS8Metadata)
    public class Metadata: NWProtocolMetadata, @unchecked Sendable {
        private let metadata: sec_protocol_metadata_t
        public var securityProtocolMetadata: sec_protocol_metadata_t { metadata }

        public convenience init() { self.init(makeSecProtocolMetadata()) }

        init(_ metadata: sec_protocol_metadata_t) {
            self.metadata = metadata
            super.init(definition: NWProtocolTLS.definition)
        }
    }
}

@_objcRuntimeName(_TtC7Network13_NWParameters)
public final class NWParameters: CustomDebugStringConvertible, @unchecked Sendable {
    enum Transport: Equatable { case tcp, udp, quic, customIP(UInt8) }

    /* The stack: application protocols from the top down, over a transport, over IP. */
    var applicationProtocols: [NWProtocolOptions] = []
    var transportOptions: NWProtocolOptions?
    var ipOptions = NWProtocolIP.Options()
    var customIPProtocol: UInt8?
    var requiresApplicationService = false
    var privacyContext: PrivacyContext?

    /* (parameters with no transport connect with TCP) */
    var transport: Transport {
        if let customIPProtocol { return .customIP(customIPProtocol) }
        if transportOptions is NWProtocolUDP.Options { return .udp }
        return transportOptions is NWProtocolQUIC.Options ? .quic : .tcp
    }
    var tlsOptions: NWProtocolTLS.Options? { applicationProtocols.lazy.compactMap { $0 as? NWProtocolTLS.Options }.first }
    var tcpOptions: NWProtocolTCP.Options { transportOptions as? NWProtocolTCP.Options ?? NWProtocolTCP.Options() }
    var udpOptions: NWProtocolUDP.Options {
        get { transportOptions as? NWProtocolUDP.Options ?? NWProtocolUDP.Options() }
        set { transportOptions = newValue }
    }

    @_objcRuntimeName(_TtCC7Network13_NWParameters13ProtocolStack)
    public class ProtocolStack: @unchecked Sendable {
        let parameters: NWParameters
        init(_ parameters: NWParameters) { self.parameters = parameters }

        public var applicationProtocols: [NWProtocolOptions] {
            get { parameters.applicationProtocols }
            set { parameters.applicationProtocols = newValue }
        }
        public var transportProtocol: NWProtocolOptions? {
            get { parameters.transportOptions }
            set { parameters.transportOptions = newValue }
        }
        public var internetProtocol: NWProtocolOptions? {
            get { parameters.ipOptions }
            set { if let options = newValue as? NWProtocolIP.Options { parameters.ipOptions = options } }
        }
    }

    public var defaultProtocolStack: ProtocolStack { ProtocolStack(self) }

    public var requiredInterface: NWInterface?
    public var requiredInterfaceType: NWInterface.InterfaceType = .other
    public var prohibitedInterfaces: [NWInterface]?
    public var prohibitedInterfaceTypes: [NWInterface.InterfaceType]? {
        didSet { if prohibitedInterfaceTypes?.isEmpty == true { prohibitedInterfaceTypes = nil } }
    }
    public var prohibitExpensivePaths = false
    public var prohibitConstrainedPaths = false
    public var allowUltraConstrainedPaths = false
    public var preferNoProxies = false
    public var requiredLocalEndpoint: NWEndpoint?
    public var allowLocalEndpointReuse = false
    public var acceptLocalOnly = false
    public var includePeerToPeer = false
    public var requiresDNSSECValidation = false
    public var allowFastOpen = false
    public var multipathServiceType: MultipathServiceType = .disabled

    public enum ServiceClass: Equatable, Hashable, Sendable {
        case bestEffort, background, interactiveVideo, interactiveVoice, responsiveData, signaling
    }

    public enum MultipathServiceType: Equatable, Hashable, Sendable {
        case disabled, handover, interactive, aggregate
    }

    public enum ExpiredDNSBehavior: Equatable, Hashable, Sendable {
        case systemDefault, allow, prohibit, persistent
    }

    public enum Attribution: Equatable, Hashable, Sendable {
        case developer, user
    }

    public var serviceClass: ServiceClass = .bestEffort
    public var expiredDNSBehavior: ExpiredDNSBehavior = .systemDefault
    public var attribution: Attribution = .developer
    public var proxyConfigurations: [ProxyConfiguration] = []

    public init() {}

    public convenience init(tls: NWProtocolTLS.Options?, tcp: NWProtocolTCP.Options = NWProtocolTCP.Options()) {
        self.init()
        applicationProtocols = tls.map { [$0] } ?? []
        transportOptions = tcp
    }

    public convenience init(dtls: NWProtocolTLS.Options?, udp: NWProtocolUDP.Options = NWProtocolUDP.Options()) {
        self.init()
        applicationProtocols = dtls.map { [$0] } ?? []
        transportOptions = udp
    }

    public convenience init(quic: NWProtocolQUIC.Options) {
        self.init()
        transportOptions = quic
    }

    public init(customIPProtocolNumber: UInt8) { customIPProtocol = customIPProtocolNumber }

    public class var tls: NWParameters { NWParameters(tls: NWProtocolTLS.Options()) }
    public class var dtls: NWParameters { NWParameters(dtls: NWProtocolTLS.Options()) }
    public class var tcp: NWParameters { NWParameters(tls: nil) }
    public class var udp: NWParameters { NWParameters(dtls: nil) }
    public class func quic(alpn: [String]) -> NWParameters { NWParameters(quic: NWProtocolQUIC.Options(alpn: alpn)) }
    public class func quicDatagram(alpn: [String]) -> NWParameters {
        let options = NWProtocolQUIC.Options(alpn: alpn)
        options.isDatagram = true
        return NWParameters(quic: options)
    }
    public class var applicationService: NWParameters {
        let parameters = NWParameters.tcp
        parameters.requiresApplicationService = true
        return parameters
    }

    public func setPrivacyContext(_ privacyContext: PrivacyContext) { self.privacyContext = privacyContext }

    public func copy() -> NWParameters {
        let copy = NWParameters()
        copy.applicationProtocols = applicationProtocols.map { $0.copyOptions() }
        copy.transportOptions = transportOptions?.copyOptions()
        copy.ipOptions = ipOptions.copy()
        copy.customIPProtocol = customIPProtocol
        copy.privacyContext = privacyContext
        copy.allowUltraConstrainedPaths = allowUltraConstrainedPaths
        copy.requiresDNSSECValidation = requiresDNSSECValidation
        copy.allowFastOpen = allowFastOpen
        copy.requiresApplicationService = requiresApplicationService
        copy.requiredInterface = requiredInterface
        copy.requiredInterfaceType = requiredInterfaceType
        copy.prohibitedInterfaces = prohibitedInterfaces
        copy.prohibitedInterfaceTypes = prohibitedInterfaceTypes
        copy.prohibitExpensivePaths = prohibitExpensivePaths
        copy.prohibitConstrainedPaths = prohibitConstrainedPaths
        copy.preferNoProxies = preferNoProxies
        copy.requiredLocalEndpoint = requiredLocalEndpoint
        copy.allowLocalEndpointReuse = allowLocalEndpointReuse
        copy.acceptLocalOnly = acceptLocalOnly
        copy.includePeerToPeer = includePeerToPeer
        copy.multipathServiceType = multipathServiceType
        copy.serviceClass = serviceClass
        copy.expiredDNSBehavior = expiredDNSBehavior
        copy.attribution = attribution
        copy.proxyConfigurations = proxyConfigurations
        return copy
    }

    var hasUnsupportedRoutingPolicy: Bool {
        requiresApplicationService || prohibitExpensivePaths || prohibitConstrainedPaths || includePeerToPeer ||
            multipathServiceType != .disabled || expiredDNSBehavior != .systemDefault ||
            requiresDNSSECValidation || privacyContext?.requiresEncryptedResolution == true
    }

    var limitsInterfaces: Bool {
        requiredInterface != nil || requiredInterfaceType != .other || !(prohibitedInterfaces ?? []).isEmpty || !(prohibitedInterfaceTypes ?? []).isEmpty
    }
    func allows(_ interface: NWInterface) -> Bool { objection(to: interface) == nil }
    /* Why not an interface, in macOS's words. */
    private func objection(to interface: NWInterface) -> String? {
        if let required = requiredInterface, required.name != interface.name { return "Interface '\(required.name)' is required by parameters" }
        if requiredInterfaceType != .other, requiredInterfaceType != interface.type { return "Interface type \(interfaceTypeName(requiredInterfaceType)) is required by parameters" }
        if prohibitedInterfaceTypes?.contains(interface.type) == true { return "Interface type '\(interfaceTypeName(interface.type))' is prohibited by parameters" }
        if prohibitedInterfaces?.contains(where: { $0.name == interface.name }) == true { return "Interface '\(interface.name)'['\(interface.index)'] is prohibited by parameters" }
        return nil
    }

    /* The interface to an address, given the one its route has: any, one alone, or none with the
       path that says why. As on macOS, this computer's own addresses are on lo0 whatever is asked for. */
    enum InterfaceChoice { case any, only(NWInterface), none(NWPath) }
    func interface(toward endpoint: NWEndpoint) -> InterfaceChoice {
        guard limitsInterfaces else { return .any }
        if case .unix = endpoint.resolved { return .any }
        let natural = NWPath.toward(endpoint), isLocal = natural.usesInterfaceType(.loopback)
        func none(_ interface: NWInterface?, scoped: Bool = false) -> InterfaceChoice {
            guard let interface, let reason = objection(to: interface) else { return .none(NWPath(status: .unsatisfied, remoteEndpoint: endpoint)) }
            return .none(natural.limited(to: interface, scoped: scoped, objection: reason))
        }
        if let required = requiredInterface { return allows(required) ? .only(required) : none(required, scoped: true) }
        if requiredInterfaceType != .other {
            guard let first = NWPath.current(requiredType: requiredInterfaceType).availableInterfaces.first(where: allows) else { return none(nil) }
            return isLocal && requiredInterfaceType != .loopback ? none(natural.availableInterfaces.first) : .only(first)
        }
        let first = isLocal ? natural.availableInterfaces.first : interfaceName(toward: endpoint).map { NWInterface(name: $0, type: interfaceType($0)) } ?? natural.availableInterfaces.first
        guard let first else { return none(nil) }
        if allows(first) { return isLocal ? .any : .only(first) }
        if !isLocal, let other = natural.availableInterfaces.first(where: allows) { return .only(other) }
        return none(first)
    }

    /* The interface a listener is on; what comes over those it may not use is for `admits`. */
    var listeningInterface: InterfaceChoice {
        if let required = requiredInterface { return allows(required) ? .only(required) : .none(NWPath(status: .unsatisfied)) }
        guard requiredInterfaceType != .other else { return .any }
        guard let first = NWPath.current(requiredType: requiredInterfaceType).availableInterfaces.first(where: allows) else { return .none(NWPath(status: .unsatisfied)) }
        return .only(first)
    }
    func admits(_ peer: sockaddr_storage) -> Bool {
        if acceptLocalOnly && !isOnLocalLink(peer) { return false }
        guard limitsInterfaces, Int32(peer.ss_family) != AF_UNIX else { return true }
        guard let name = interfaceName(toward: NetworkSocketAddress(storage: peer, length: socklen_t(peer.ss_len))) else { return false }
        return allows(NWInterface(name: name, type: interfaceType(name)))
    }

    public var debugDescription: String {
        var parts: [String]
        switch transport {
        case .customIP: parts = ["custom-ip"]
        default: parts = [transportOptions?.protocolDefinition?.name ?? "generic"]
        }
        /* (as Apple's: of the protocols above the transport only TLS is named) */
        if tlsOptions != nil { parts.append("tls") }
        switch serviceClass {
        case .bestEffort: break
        case .background: parts.append("traffic class: 200")
        case .responsiveData: parts.append("traffic class: 300")
        case .interactiveVideo: parts.append("traffic class: 700")
        case .interactiveVoice: parts.append("traffic class: 800")
        case .signaling: parts.append("traffic class: 10002")
        }
        if let requiredLocalEndpoint { parts.append("local: \(requiredLocalEndpoint.debugDescription)") }
        if multipathServiceType != .disabled { parts.append("multipath service: \(multipathServiceType)") }
        if allowFastOpen { parts.append("fast-open") }
        if prohibitExpensivePaths { parts.append("no expensive") }
        if prohibitConstrainedPaths { parts.append("no constrained") }
        if allowUltraConstrainedPaths { parts.append("allow ultra constrained") }
        if prohibitedInterfaceTypes?.contains(.cellular) == true { parts.append("no cellular") }
        if preferNoProxies { parts.append("prefer no proxy") }
        parts.append("attribution: \(attribution == .user ? "website" : "developer")")
        if requiresApplicationService { parts.append("don't always open listener socket") }
        if transport == .quic { parts.append("attach protocol listener") }
        if requiresDNSSECValidation { parts.append("requires DNSSEC") }
        return parts.joined(separator: ", ")
    }

    /* Which resolver and proxies a connection may use, and what it may log. */
    public class PrivacyContext: CustomDebugStringConvertible, @unchecked Sendable {
        public enum ResolverConfiguration: CustomDebugStringConvertible, Sendable {
            case tls(NWEndpoint, serverAddresses: [NWEndpoint])
            case https(URL, serverAddresses: [NWEndpoint])
            public var debugDescription: String {
                switch self {
                case let .tls(endpoint, addresses): return "tls \(endpoint.debugDescription) \(addresses)"
                case let .https(url, addresses): return "https \(url.absoluteString) \(addresses)"
                }
            }
        }
        public static let `default` = PrivacyContext(description: "Default Context")
        let name: String
        var requiresEncryptedResolution = false
        var fallbackResolver: ResolverConfiguration?
        public var proxyConfigurations: [ProxyConfiguration] = []
        public init(description: String) { name = description }
        public var debugDescription: String { name }
        public func flushCache() {}
        public func disableLogging() {}
        public func requireEncryptedNameResolution(_ requireEncryption: Bool, fallbackResolver: ResolverConfiguration?) {
            requiresEncryptedResolution = requireEncryption
            self.fallbackResolver = fallbackResolver
        }
    }
}

@available(macOS 26.0, *)
extension NWProtocolIP.Metadata {
    public func ecn(_ ecn: NWProtocolIP.ECN) -> Self {
        self.ecn = ecn
        return self
    }
    public func serviceClass(_ serviceClass: NWParameters.ServiceClass) -> Self {
        self.serviceClass = serviceClass
        return self
    }
}

/* A proxy for connections (Proxy.swift), or relays (Relay.swift), or a relay for requests (ObliviousHTTP.swift). */
@available(macOS 14.0, *)
public struct ProxyConfiguration: CustomDebugStringConvertible, Sendable {
    public struct RelayHop: CustomDebugStringConvertible, Sendable {
        let http3Endpoint: NWEndpoint?
        let http2Endpoint: NWEndpoint?
        let tlsOptions: NWProtocolTLS.Options
        let headerFields: [String: String]
        init(http3Endpoint: NWEndpoint?, http2Endpoint: NWEndpoint?, tlsOptions: NWProtocolTLS.Options, headerFields: [String: String]) {
            self.http3Endpoint = http3Endpoint
            self.http2Endpoint = http2Endpoint
            self.tlsOptions = tlsOptions
            self.headerFields = headerFields
        }
        public init(http3RelayEndpoint: NWEndpoint, http2RelayEndpoint: NWEndpoint? = nil, tlsOptions: NWProtocolTLS.Options = .init(),
                    additionalHTTPHeaderFields: [String: String] = [:]) {
            http3Endpoint = http3RelayEndpoint
            http2Endpoint = http2RelayEndpoint
            self.tlsOptions = tlsOptions
            headerFields = additionalHTTPHeaderFields
        }
        public init(http2RelayEndpoint: NWEndpoint, tlsOptions: NWProtocolTLS.Options = .init(), additionalHTTPHeaderFields: [String: String] = [:]) {
            http3Endpoint = nil
            http2Endpoint = http2RelayEndpoint
            self.tlsOptions = tlsOptions
            headerFields = additionalHTTPHeaderFields
        }
        public var debugDescription: String { (http3Endpoint ?? http2Endpoint)?.debugDescription ?? "" }
    }

    enum Kind: Sendable {
        case socks(NWEndpoint)
        case httpConnect(NWEndpoint, NWProtocolTLS.Options?)
        case relay([RelayHop])
        case obliviousHTTP(RelayHop, path: String, keyConfiguration: Data)
    }
    final class Credential: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: (username: String, password: String)?
        var value: (username: String, password: String)? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    let kind: Kind
    private(set) var credential = Credential()
    public var allowFailover = false
    public var matchDomains: [String] = []
    public var excludedDomains: [String] = []

    init(kind: Kind) { self.kind = kind }
    public init(_nw: nw_proxy_config_t) { self = nwProxy(_nw)!.configuration }
    public var _nw: nw_proxy_config_t { NWConcreteProxyConfig(self) }
    public init(socksv5Proxy: NWEndpoint) { self.init(kind: .socks(socksv5Proxy)) }
    public init(httpCONNECTProxy: NWEndpoint, tlsOptions: NWProtocolTLS.Options? = nil) {
        self.init(kind: .httpConnect(httpCONNECTProxy, tlsOptions))
    }
    public init(relayHops: [RelayHop]) { self.init(kind: .relay(relayHops)) }
    public init(obliviousHTTPRelay: RelayHop, relayResourcePath: String, gatewayKeyConfig: Data, matchDomains: [String]) {
        self.init(kind: .obliviousHTTP(obliviousHTTPRelay, path: relayResourcePath, keyConfiguration: gatewayKeyConfig))
        self.matchDomains = matchDomains
    }

    public func applyCredential(username: String, password: String) { credential.value = (username, password) }

    public var debugDescription: String {
        switch kind {
        case let .socks(endpoint): return "SOCKSv5 \(endpoint.debugDescription)"
        case let .httpConnect(endpoint, _): return "HTTP CONNECT \(endpoint.debugDescription)"
        case let .relay(hops): return "Relay \(hops)"
        case let .obliviousHTTP(hop, path, _): return "Oblivious HTTP \(hop.debugDescription) \(path)"
        }
    }
}
