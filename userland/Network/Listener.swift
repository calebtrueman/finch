// SPDX-License-Identifier: MIT OR Apache-2.0
import Darwin
import Dispatch
import Foundation
import Security

@_silgen_name("finch_network_dns_register")
private func finchDNSRegister(_ name: UnsafePointer<CChar>?, _ type: UnsafePointer<CChar>,
                              _ domain: UnsafePointer<CChar>?, _ noAutoRename: Bool, _ port: UInt16,
                              _ txt: UnsafeRawPointer?, _ txtLength: UInt16,
                              _ callback: DNSRegisterCallback, _ client: UnsafeMutableRawPointer?,
                              _ error: UnsafeMutablePointer<Int32>) -> UnsafeMutableRawPointer?
@_silgen_name("finch_network_dns_fd")
private func finchDNSFileDescriptor(_ service: UnsafeMutableRawPointer?) -> Int32
@_silgen_name("finch_network_dns_process")
private func finchDNSProcess(_ service: UnsafeMutableRawPointer?) -> Int32
@_silgen_name("finch_network_dns_cancel")
private func finchDNSCancel(_ service: UnsafeMutableRawPointer?)

private typealias DNSRegisterCallback = @convention(c) (UnsafeMutableRawPointer?, UInt32, Int32,
    UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void

private let networkListenerRegisterCallback: DNSRegisterCallback = { context, flags, error, name, type, domain in
    guard let context else { return }
    Unmanaged<NWListener>.fromOpaque(context).takeUnretainedValue().receivedRegistration(
        flags: flags, error: error, name: name.map(String.init(cString:)),
        type: type.map(String.init(cString:)), domain: domain.map(String.init(cString:)))
}

@_objcRuntimeName(_TtC7Network11_NWListener)
final public class NWListener: CustomDebugStringConvertible, @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case setup
        case waiting(NWError)
        case ready
        case failed(NWError)
        case cancelled
    }

    public struct Service: Equatable, CustomDebugStringConvertible, Sendable {
        public let name: String?
        public let type: String
        public let domain: String?
        public private(set) var txtRecord: Data?
        public var noAutoRename = false
        let isApplicationService: Bool

        public init(name: String? = nil, type: String, domain: String? = nil, txtRecord: Data? = nil) {
            self.name = name
            self.type = type
            self.domain = domain
            self.txtRecord = txtRecord
            isApplicationService = false
        }
        public init(name: String? = nil, type: String, domain: String? = nil, txtRecord: NWTXTRecord) {
            self.init(name: name, type: type, domain: domain, txtRecord: txtRecord.data)
        }
        public init(applicationService: String) {
            name = nil
            type = applicationService
            domain = nil
            isApplicationService = true
        }

        public var txtRecordObject: NWTXTRecord? {
            get { txtRecord.map { NWTXTRecord($0) } }
            set { txtRecord = newValue?.data }
        }

        public var debugDescription: String {
            "\(name ?? "*").\(type).\(domain ?? "*")" + (txtRecord.map { " <\($0.count) bytes of txt>" } ?? "")
        }
    }

    public enum ServiceRegistrationChange: Sendable {
        case add(NWEndpoint)
        case remove(NWEndpoint)
    }

    private let lock = NSLock()
    public final let parameters: NWParameters
    private let requestedPort: NWEndpoint.Port
    private var currentState: State = .setup
    private var stateHandler: (@Sendable (State) -> Void)?
    private var connectionHandler: (@Sendable (NWConnection) -> Void)?
    private var groupHandler: (@Sendable (NWConnectionGroup) -> Void)?
    private var registrationHandler: (@Sendable (ServiceRegistrationChange) -> Void)?
    private var _service: Service?
    private var workQueue: DispatchQueue?
    private var descriptor: Int32 = -1
    private var quicPort: QUICPort?
    /* NetworkListener's: each QUIC connection as a whole. */
    var sessionHandler: (@Sendable (NWConnection) -> Void)?
    private var acceptSource: DispatchSourceRead?
    private var acceptQueue: DispatchQueue?
    private var dnsService: UnsafeMutableRawPointer?
    private var dnsReadSource: DispatchSourceRead?
    private var registeredEndpoint: NWEndpoint?
    private var boundPort: NWEndpoint.Port?
    private var connectionLimit = Int.max
    private var acceptSuspended = false
    /* From start until it has ended, though the app may have let go of it. */
    private var keepAlive: NWListener?
    /* UDP: the connection for each peer, so datagrams that reach the listener's socket before
       the peer has one of its own still go to it. */
    private var peers: [NWEndpoint: WeakConnection] = [:]
    private struct WeakConnection { weak var core: ConnectionCore? }
    /* UDP, on the accept queue: what waits for a descriptor, for which none was left. */
    private struct Datagram { let data: Data, peer: sockaddr_storage }
    private var held: [Datagram] = []

    public static let InfiniteConnectionLimit = Int.max

    public init(using parameters: NWParameters, on port: NWEndpoint.Port = .any) throws {
        guard [.tcp, .udp, .quic].contains(parameters.transport) else { throw networkError(EPROTONOSUPPORT) }
        guard !parameters.hasUnsupportedRoutingPolicy else { throw networkError(EOPNOTSUPP) }
        self.parameters = parameters
        requestedPort = port
        boundPort = .any
    }

    /* Listens for an application service; other devices' copies of the app find it by name. */
    public convenience init(applicationService name: String, using parameters: NWParameters = .applicationService) throws {
        try self.init(service: Service(applicationService: name), using: parameters)
    }

    /* A socket launchd made for this job. (Finch's launchd hands none out by key yet.) */
    public convenience init?(launchd key: String, using parameters: NWParameters) { return nil }

    /* (as Apple's: a key launchd has no socket for is a mistake in the job, and stops it) */
    public convenience init(launchdSocketKey: String, parameters: NWParameters) {
        self.init(launchd: launchdSocketKey, using: parameters)!
    }

    public convenience init(service: Service, using parameters: NWParameters) throws {
        try self.init(using: parameters, on: .any)
        self.service = service
    }

    final public var state: State { lock.withLock { currentState } }

    @preconcurrency
    final public var stateUpdateHandler: (@Sendable (State) -> Void)? {
        get { lock.withLock { stateHandler } }
        set { lock.withLock { stateHandler = newValue } }
    }

    @preconcurrency
    final public var newConnectionHandler: (@Sendable (NWConnection) -> Void)? {
        get { lock.withLock { connectionHandler } }
        set { lock.withLock { connectionHandler = newValue } }
    }

    @preconcurrency
    final public var newConnectionGroupHandler: (@Sendable (NWConnectionGroup) -> Void)? {
        get { lock.withLock { groupHandler } }
        set { lock.withLock { groupHandler = newValue } }
    }

    @preconcurrency
    final public var serviceRegistrationUpdateHandler: (@Sendable (ServiceRegistrationChange) -> Void)? {
        get { lock.withLock { registrationHandler } }
        set { lock.withLock { registrationHandler = newValue } }
    }

    final public var service: Service? {
        get { lock.withLock { _service } }
        set { lock.withLock { _service = newValue } }
    }

    final public var port: NWEndpoint.Port? { lock.withLock { boundPort } }
    final public var queue: DispatchQueue? { lock.withLock { workQueue } }
    final public var newConnectionLimit: Int {
        get { lock.withLock { connectionLimit } }
        set {
            let source = lock.withLock { () -> DispatchSourceRead? in
                connectionLimit = max(0, newValue)
                guard connectionLimit > 0, acceptSuspended else { return nil }
                acceptSuspended = false
                return acceptSource
            }
            source?.resume()
        }
    }

    final public func start(queue: DispatchQueue) {
        let shouldStart = lock.withLock { () -> Bool in
            guard currentState == .setup, workQueue == nil else { return false }
            workQueue = queue
            keepAlive = self
            return true
        }
        guard shouldStart else { return }
        queue.async { [weak self] in self?.openListener() }
    }

    final public func cancel() {
        let (fd, source, sourceWasSuspended, dnsService, dnsSource) = lock.withLock { () -> (Int32, DispatchSourceRead?, Bool, UnsafeMutableRawPointer?, DispatchSourceRead?) in
            let fd = descriptor
            descriptor = -1
            let source = acceptSource
            acceptSource = nil
            let sourceWasSuspended = acceptSuspended
            acceptSuspended = false
            let dnsService = self.dnsService
            let dnsSource = dnsReadSource
            self.dnsService = nil
            dnsReadSource = nil
            return (fd, source, sourceWasSuspended, dnsService, dnsSource)
        }
        if sourceWasSuspended { source?.resume() }
        source?.cancel()
        dnsSource?.cancel()
        if dnsSource == nil { finchDNSCancel(dnsService) }
        if fd >= 0 { Darwin.close(fd) }
        lock.withLock { () -> QUICPort? in
            defer { quicPort = nil }
            return quicPort
        }?.close()
        let removal = lock.withLock { () -> (NWEndpoint, (@Sendable (ServiceRegistrationChange) -> Void)?, DispatchQueue?)? in
            defer { registeredEndpoint = nil }
            guard let endpoint = registeredEndpoint else { return nil }
            return (endpoint, registrationHandler, workQueue)
        }
        if let removal, let handler = removal.1, let queue = removal.2 {
            queue.async { handler(.remove(removal.0)) }
        }
        transition(to: .cancelled)
    }

    private let number = NWListener.nextNumber()
    private static let numbers = NSLock()
    nonisolated(unsafe) private static var lastNumber = 0
    private static func nextNumber() -> Int {
        numbers.withLock {
            lastNumber += 1
            return lastNumber
        }
    }

    public var debugDescription: String {
        let path = state == .ready ? NWPath.current().debugDescription : "<NULL>"
        return "[L\(number) \(listenerStateName(state)), local endpoint: <NULL>, parameters: \(listeningParameters), port: \(port?.rawValue ?? 0), " +
            "path \(path), service: \(state == .setup ? "<NULL>" : service?.debugDescription ?? "<NULL>")]"
    }

    private var listeningParameters: String {
        let shown = parameters.copy()
        if shown.requiredLocalEndpoint == nil { shown.requiredLocalEndpoint = .hostPort(host: .ipv6(.any), port: requestedPort) }
        return shown.debugDescription.replacingOccurrences(of: ", attribution:", with: ", definite, attribution:") + ", server"
    }

    private func openListener() {
        var chosenError: Int32 = EADDRNOTAVAIL
        let interface = parameters.listeningInterface
        /* (as on macOS it is ready without an interface it may use, but nobody can reach it) */
        var isReachable = true
        if case .none = interface { isReachable = false }
        for address in listenerAddresses() {
            let isDatagram = parameters.transport != .tcp
            let protocolType = address.family == AF_UNIX ? 0 : isDatagram ? IPPROTO_UDP : IPPROTO_TCP
            let fd = socket(address.family, isDatagram ? SOCK_DGRAM : SOCK_STREAM, protocolType)
            guard fd >= 0 else { chosenError = errno; continue }
            configureSocket(fd, parameters: parameters, family: address.family)
            if address.family == AF_INET6 {
                var both: Int32 = 0
                _ = setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &both, socklen_t(MemoryLayout<Int32>.size))
            }
            if case let .only(interface) = interface, address.family != AF_UNIX, !limitSocket(fd, to: interface, family: address.family) {
                chosenError = errno
                Darwin.close(fd)
                continue
            }
            let failure = bindListener(fd, to: address, isDatagram: isDatagram)
            guard failure == 0, isDatagram || !isReachable || listen(fd, SOMAXCONN) == 0 else {
                chosenError = failure != 0 ? failure : errno
                Darwin.close(fd)
                /* (somebody has the port: IPv4 alone wouldn't be any better) */
                if chosenError == EADDRINUSE { break }
                continue
            }
            setSocketNonblocking(fd)
            /* (each UDP peer gets a socket of its own on this port) */
            if parameters.transport == .udp { Self.allowSharing(fd) }
            guard let local = socketEndpoint(fd, peer: false) else {
                chosenError = EADDRNOTAVAIL
                Darwin.close(fd)
                continue
            }
            let boundPort: NWEndpoint.Port?
            switch local {
            case let .hostPort(_, port): boundPort = port
            case .unix: boundPort = nil
            default:
                chosenError = EADDRNOTAVAIL
                Darwin.close(fd)
                continue
            }
            if service != nil && boundPort == nil {
                Darwin.close(fd)
                transition(to: .failed(networkError(EOPNOTSUPP)))
                return
            }
            let accepted = lock.withLock { () -> Bool in
                guard currentState != .cancelled else { return false }
                descriptor = fd
                self.boundPort = boundPort
                return true
            }
            guard accepted else { Darwin.close(fd); return }
            transition(to: .ready)
            guard isReachable else {
                /* (a socket that has the port but doesn't listen leaves a TCP client waiting, where macOS refuses it) */
                if !isDatagram, lock.withLock({ () -> Bool in defer { if descriptor == fd { descriptor = -1 } }; return descriptor == fd }) { Darwin.close(fd) }
                return
            }
            if parameters.transport == .quic { beginQUIC(fd) } else { beginAccepting(fd) }
            beginServiceRegistration()
            return
        }
        transition(to: .failed(networkError(chosenError)))
    }

    /* Binds; 0 or the error. An IPv6 socket that also takes IPv4 may get a port that an IPv4 socket
       of anybody's has already (the kernel doesn't always look, neither for a port it chooses nor
       for one that's asked for), and IPv4 packets would go on to that one. So the port is taken for
       IPv4 first, and let go once the listener has it for both. */
    private func bindListener(_ descriptor: Int32, to address: NetworkSocketAddress, isDatagram: Bool) -> Int32 {
        func bound(_ descriptor: Int32, _ address: NetworkSocketAddress) -> Int32 {
            address.withSockaddr { bind(descriptor, $0, address.length) } == 0 ? 0 : errno
        }
        guard case let .hostPort(host, port)? = networkEndpoint(for: address.storage), case let .ipv6(ip) = host, ip.isAny else {
            return bound(descriptor, address)
        }
        var failure = EADDRINUSE
        for _ in 0 ..< (port == .any ? 32 : 1) {
            let claim = socket(AF_INET, isDatagram ? SOCK_DGRAM : SOCK_STREAM, isDatagram ? IPPROTO_UDP : IPPROTO_TCP)
            /* (no IPv4 here, so nobody has the port on it) */
            guard claim >= 0 else { return errno == EAFNOSUPPORT || errno == EPROTONOSUPPORT ? bound(descriptor, address) : errno }
            defer { Darwin.close(claim) }
            if !isDatagram, parameters.allowLocalEndpointReuse {
                var one: Int32 = 1
                _ = setsockopt(claim, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
            }
            guard let any = numericAddresses(for: .hostPort(host: .ipv4(.any), port: port))?.first else { return EADDRNOTAVAIL }
            failure = bound(claim, any)
            guard failure == 0 else { return failure }
            /* An app that shares may take a port from connections that are ending, but not from a
               socket on one of this computer's addresses, which "every address" passes over. */
            if !isDatagram, parameters.allowLocalEndpointReuse, case let .hostPort(_, own)? = socketEndpoint(claim, peer: false), isHeldSomewhere(own) {
                if port != .any { return EADDRINUSE }
                continue
            }
            guard case let .hostPort(_, claimed)? = socketEndpoint(claim, peer: false),
                  let both = numericAddresses(for: .hostPort(host: host, port: claimed))?.first else { return EADDRNOTAVAIL }
            failure = bound(descriptor, both)
            /* (an IPv6 socket has the one chosen here: try another) */
            if failure != EADDRINUSE { return failure }
        }
        return failure
    }

    private func isHeldSomewhere(_ port: NWEndpoint.Port) -> Bool {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return false }
        defer { freeifaddrs(list) }
        return sequence(first: list!, next: { $0.pointee.ifa_next }).contains { interface in
            guard let address = interface.pointee.ifa_addr, [AF_INET, AF_INET6].contains(Int32(address.pointee.sa_family)) else { return false }
            let probe = socket(Int32(address.pointee.sa_family), SOCK_STREAM, IPPROTO_TCP)
            guard probe >= 0 else { return false }
            defer { Darwin.close(probe) }
            var one: Int32 = 1, own = sockaddr_storage()
            _ = setsockopt(probe, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
            memcpy(&own, address, Int(address.pointee.sa_len))
            /* (the port is at the same place for both) */
            withUnsafeMutableBytes(of: &own) { $0.storeBytes(of: port.rawValue.bigEndian, toByteOffset: 2, as: UInt16.self) }
            return withUnsafePointer(to: &own) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(probe, $0, socklen_t(address.pointee.sa_len)) } } != 0 && errno == EADDRINUSE
        }
    }

    private func listenerAddresses() -> [NetworkSocketAddress] {
        if let local = parameters.requiredLocalEndpoint {
            if case let .hostPort(host, port) = local.resolved, port == .any { return numericAddresses(for: .hostPort(host: host, port: requestedPort)) ?? [] }
            return numericAddresses(for: local) ?? []
        }
        /* (one socket takes both families; IPv4 alone if there's no IPv6) */
        let hosts: [NWEndpoint.Host] = parameters.ipOptions.version == .v4 ? [.ipv4(.any)] : [.ipv6(.any), .ipv4(.any)]
        return hosts.flatMap { numericAddresses(for: .hostPort(host: $0, port: requestedPort)) ?? [] }
    }

    private static func allowSharing(_ descriptor: Int32) {
        var one: Int32 = 1
        _ = setsockopt(descriptor, SOL_SOCKET, SO_REUSEPORT, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    private func beginAccepting(_ fd: Int32) {
        guard let queue else { return }
        /* (the app's queue may run several things at once) */
        let accepting = DispatchQueue(label: "com.finch.network.listener", target: queue)
        acceptQueue = accepting
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: accepting)
        source.setEventHandler { [weak self] in self?.acceptConnections() }
        acceptSource = source
        source.resume()
    }

    /* All of its connections are on the one socket, which is the port's from now on. */
    private func beginQUIC(_ fd: Int32) {
        guard let options = parameters.transportOptions as? NWProtocolQUIC.Options else { return }
        let parameters = parameters
        lock.withLock {
            guard descriptor == fd else { return }
            descriptor = -1
            quicPort = QUICPort(descriptor: fd, options: options,
                                admits: { [weak self] peer in parameters.admits(peer) && self?.takeFromLimit() == true },
                                arrived: { [weak self] session in
                                    guard let self, let queue = self.queue else { return session.queue.async { session.close() } }
                                    queue.async { self.deliver(session) }
                                })
        }
    }

    private func deliver(_ session: QUICSession) {
        let (group, whole, single) = lock.withLock { (groupHandler, sessionHandler, connectionHandler) }
        if let group { return group(NWConnectionGroup(session: session, parameters: parameters.copy())) }
        if let whole { return whole(NWConnection(core: ConnectionCore(session: session, parameters: parameters.copy()))) }
        guard let single else { return session.queue.async { session.close() } }
        /* A connection for the whole, on a stream of this side's or on the datagrams, and then one
           for each stream of the client's. */
        let options = parameters.transportOptions as? NWProtocolQUIC.Options
        let flow = QUICFlow(session: session, unidirectional: options?.direction == .unidirectional, datagrams: options?.isDatagram == true)
        single(NWConnection(core: ConnectionCore(flow: flow, ownsSession: true, parameters: parameters.copy())))
        session.queue.async { [weak self] in
            session.onStream = { [weak self] stream in
                guard let self, let queue = self.queue else { return stream.close(reset: true) }
                queue.async {
                    guard let handler = self.lock.withLock({ self.connectionHandler }) else { return session.queue.async { stream.close(reset: true) } }
                    handler(NWConnection(core: ConnectionCore(flow: stream, parameters: self.parameters.copy())))
                }
            }
        }
    }

    private func beginServiceRegistration() {
        guard state == .ready, let service, let queue, let port else { return }
        /* (application services go over a system daemon Finch hasn't got) */
        guard !service.isApplicationService else { return transition(to: .failed(networkError(EOPNOTSUPP))) }
        let txt = service.txtRecord ?? Data()
        guard txt.count <= Int(UInt16.max) else { transition(to: .failed(networkError(EINVAL))); return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        var error: Int32 = 0
        let handle = service.type.withCString { typePointer in
            let register: (UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> UnsafeMutableRawPointer? = { namePointer, domainPointer in
                txt.withUnsafeBytes { bytes in
                    finchDNSRegister(namePointer, typePointer, domainPointer, service.noAutoRename,
                                     port.rawValue, bytes.baseAddress, UInt16(txt.count),
                                     networkListenerRegisterCallback, context, &error)
                }
            }
            if let name = service.name, let domain = service.domain {
                return name.withCString { namePointer in domain.withCString { register(namePointer, $0) } }
            }
            if let name = service.name { return name.withCString { register($0, nil) } }
            if let domain = service.domain { return domain.withCString { register(nil, $0) } }
            return register(nil, nil)
        }
        guard let handle else { transition(to: .failed(.dns(error))); return }
        let fd = finchDNSFileDescriptor(handle)
        guard fd >= 0 else {
            finchDNSCancel(handle)
            transition(to: .failed(.dns(-65540)))
            return
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            let status = finchDNSProcess(handle)
            if status != 0 { self?.transition(to: .failed(.dns(status))) }
        }
        source.setCancelHandler { finchDNSCancel(handle) }
        let installed = lock.withLock { () -> Bool in
            guard currentState != .cancelled else { return false }
            dnsService = handle
            dnsReadSource = source
            return true
        }
        guard installed else { source.resume(); source.cancel(); return }
        source.resume()
    }

    fileprivate func receivedRegistration(flags: UInt32, error: Int32, name: String?, type: String?, domain: String?) {
        guard state != .cancelled else { return }
        guard error == 0, let name, let type, let domain else {
            if error != 0 { transition(to: .failed(.dns(error))) }
            return
        }
        let endpoint = NWEndpoint.service(name: name, type: type, domain: domain, interface: nil)
        let handler = lock.withLock { () -> (@Sendable (ServiceRegistrationChange) -> Void)? in
            registeredEndpoint = endpoint
            return registrationHandler
        }
        if flags & 2 != 0 { handler?(.add(endpoint)) }
    }

    private func acceptConnections() {
        let (fd, source, canAccept) = lock.withLock { () -> (Int32, DispatchSourceRead?, Bool) in
            guard descriptor >= 0 else { return (-1, nil, false) }
            guard connectionLimit > 0 else {
                if !acceptSuspended, let acceptSource {
                    acceptSuspended = true
                    acceptSource.suspend()
                }
                return (descriptor, acceptSource, false)
            }
            return (descriptor, acceptSource, true)
        }
        guard fd >= 0, canAccept else { return }
        if parameters.transport == .udp { return acceptDatagrams() }
        while true {
            var peer = sockaddr_storage()
            var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let accepted = withUnsafeMutablePointer(to: &peer) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.accept(fd, $0, &length) }
            }
            if accepted < 0 {
                if errno == EINTR || errno == ECONNABORTED { continue }
                if errno == EMFILE || errno == ENFILE { pauseAccepting() }
                return
            }
            if !parameters.admits(peer) {
                Darwin.close(accepted)
                continue
            }
            guard takeFromLimit() else {
                Darwin.close(accepted)
                return
            }
            setSocketNonblocking(accepted)
            configureSocket(accepted, parameters: parameters, family: Int32(peer.ss_family))
            deliver(ConnectionCore(endpoint: networkEndpoint(for: peer) ?? .unix(path: ""), parameters: parameters.copy(), acceptedSocket: accepted))
            if lock.withLock({ acceptSuspended }) { return }
        }
    }

    private func deliver(_ core: ConnectionCore) {
        guard let handler = lock.withLock({ connectionHandler }) else { return }
        handler(NWConnection(core: core))
    }

    /* One more connection, if the app's limit allows; accepting stops when it's used up. */
    private func takeFromLimit() -> Bool {
        let (allowed, source) = lock.withLock { () -> (Bool, DispatchSourceRead?) in
            let allowed = connectionLimit > 0
            if allowed && connectionLimit != Self.InfiniteConnectionLimit { connectionLimit -= 1 }
            guard connectionLimit == 0, !acceptSuspended else { return (allowed, nil) }
            acceptSuspended = true
            return (allowed, acceptSource)
        }
        source?.suspend()
        return allowed
    }

    /* Out of descriptors: the socket stays readable, so look again in a moment. */
    private func pauseAccepting() {
        let source = lock.withLock { () -> DispatchSourceRead? in
            guard !acceptSuspended, let acceptSource else { return nil }
            acceptSuspended = true
            return acceptSource
        }
        guard let source, let acceptQueue else { return }
        source.suspend()
        acceptQueue.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            let resumes = self.lock.withLock { () -> Bool in
                guard self.acceptSuspended, self.connectionLimit > 0, self.acceptSource === source else { return false }
                self.acceptSuspended = false
                return true
            }
            if resumes { source.resume() }
            if !self.held.isEmpty { self.acceptDatagrams() }
        }
    }

    private func acceptDatagrams(_ handed: [Datagram] = []) {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        func next(_ fd: Int32) -> Datagram? {
            while true {
                var peer = sockaddr_storage()
                var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
                let count = withUnsafeMutablePointer(to: &peer) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buffer, buffer.count, 0, $0, &length) }
                }
                if count >= 0 { return Datagram(data: Data(buffer.prefix(count)), peer: peer) }
                if errno != EINTR && errno != ECONNREFUSED { return nil }
            }
        }
        /* What didn't come from the listener's socket, or did and had to wait. */
        var others = held + handed
        held = []
        while true {
            let (fd, suspended, limit) = lock.withLock { (self.descriptor, acceptSuspended, connectionLimit) }
            guard fd >= 0 else { return }
            var waiting = others.isEmpty ? nil : others.removeFirst()
            if waiting == nil, !suspended, limit > 0 { waiting = next(fd) }
            guard let datagram = waiting else { return }
            guard let endpoint = networkEndpoint(for: datagram.peer), parameters.admits(datagram.peer) else { continue }
            if let core = lock.withLock({ peers[endpoint]?.core }), core.state != .cancelled {
                core.inject(datagram.data)
                continue
            }
            guard limit > 0 else { continue }
            let descriptor = connectedSocket(to: endpoint)
            guard descriptor >= 0 else {
                if descriptor == -EMFILE || descriptor == -ENFILE {
                    held = Array(([datagram] + others).prefix(1024))
                    return pauseAccepting()
                }
                continue
            }
            guard takeFromLimit() else {
                Darwin.close(descriptor)
                continue
            }
            /* Between its bind and its connect the socket was as much the port's as the listener's,
               so what's in it already may be from others, whose connections must have it. */
            var own = [datagram.data]
            /* (a peer that never stops sending doesn't keep the others waiting) */
            for _ in 0 ..< 1024 {
                guard let early = next(descriptor) else { break }
                if networkEndpoint(for: early.peer) == endpoint { own.append(early.data) } else { others.append(early) }
            }
            let core = ConnectionCore(endpoint: endpoint, parameters: parameters.copy(), acceptedSocket: descriptor, firstDatagrams: own,
                                      strangers: { [weak self] data, peer in self?.redirect(data, from: peer) })
            lock.withLock {
                if peers.count >= 256 { peers = peers.filter { $0.value.core != nil } }
                peers[endpoint] = WeakConnection(core: core)
            }
            deliver(core)
        }
    }

    /* A datagram that a connection's socket got though it isn't from its peer. */
    private func redirect(_ data: Data, from peer: sockaddr_storage) {
        acceptQueue?.async { self.acceptDatagrams([Datagram(data: data, peer: peer)]) }
    }

    /* A socket on the listener's port that only the one peer's datagrams reach, or an error below 0. */
    private func connectedSocket(to endpoint: NWEndpoint) -> Int32 {
        guard let address = numericAddresses(for: endpoint)?.first, let port else { return -EADDRNOTAVAIL }
        let descriptor = socket(address.family, SOCK_DGRAM, IPPROTO_UDP)
        guard descriptor >= 0 else { return -errno }
        setSocketNonblocking(descriptor)
        configureSocket(descriptor, parameters: parameters, family: address.family)
        Self.allowSharing(descriptor)
        var host: NWEndpoint.Host = address.family == AF_INET6 ? .ipv6(.any) : .ipv4(.any)
        if case let .hostPort(required, _)? = parameters.requiredLocalEndpoint?.resolved { host = required }
        guard let local = numericAddresses(for: .hostPort(host: host, port: port))?.first,
              local.withSockaddr({ bind(descriptor, $0, local.length) }) == 0,
              address.withSockaddr({ Darwin.connect(descriptor, $0, address.length) }) == 0 else {
            Darwin.close(descriptor)
            return -EADDRNOTAVAIL
        }
        return descriptor
    }

    private func transition(to state: State) {
        let (handler, queue) = lock.withLock { () -> ((@Sendable (State) -> Void)?, DispatchQueue?) in
            guard currentState != state else { return (nil, nil) }
            currentState = state
            if case .failed = state { boundPort = nil }
            return (stateHandler, workQueue)
        }
        queue?.async { [self] in
            handler?(state)
            guard state == .cancelled else { return }
            /* (handlers usually hold their listener; nothing calls them any more) */
            lock.withLock {
                stateHandler = nil
                connectionHandler = nil
                groupHandler = nil
                sessionHandler = nil
                registrationHandler = nil
                keepAlive = nil
            }
        }
    }

}

private func listenerStateName(_ state: NWListener.State) -> String {
    switch state {
    case .setup: return "invalid"
    case .waiting: return "waiting"
    case .ready: return "ready"
    case .failed: return "failed"
    case .cancelled: return "cancelled"
    }
}
