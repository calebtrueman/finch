// SPDX-License-Identifier: MIT OR Apache-2.0
// What drives an NWConnection: one serial queue per connection, non-blocking sockets with
// dispatch sources, and a stack of protocol layers (TLS, WebSocket, framers) between the
// socket and the app. Nothing here blocks a dispatch worker thread: names are resolved on
// the resolver's own threads, and TLS works over buffers.
import Darwin
import Dispatch
import Foundation
import Security

// MARK: - Layers

/* A protocol over the socket. A connection's layers are ordered from the socket up. All
   calls come on the connection's queue. */
class ProtocolLayer {
    unowned let core: ConnectionCore
    let name: String
    private(set) var isReady = false
    var startedAt: TimeInterval = 0
    var readyAt: TimeInterval = 0

    init(core: ConnectionCore, name: String) {
        self.core = core
        self.name = name
    }

    /* Whether the content above this layer is messages or a stream. */
    var deliversMessages: Bool { false }
    var metadata: NWProtocolMetadata? { nil }
    lazy var streamContext = NWConnection.ContentContext(identifier: core.isByName ? "endpoint_flow" : name, priority: 0, isFinal: true,
                                                         metadata: metadata.map { [$0] } ?? core.transportMetadata)

    /* The layer below is ready. */
    func start() { markReady() }
    /* Data from below; `complete` ends a message if below has messages. */
    func receive(_ data: Data, complete: Bool) { core.deliver(data, context: streamContext, complete: false, from: self) }
    func receiveEnd() { core.deliverEnd(from: self) }
    /* Content from above. */
    func send(_ data: Data, context: NWConnection.ContentContext, complete: Bool) throws { core.write(data, complete: complete, from: self) }
    func sendEnd() { core.writeEnd(from: self) }
    /* The connection is being cancelled: say goodbye, then call back. */
    func stop(_ done: @escaping () -> Void) { done() }
    /* The connection is over; nothing more is called. */
    func finish(_ error: NWError?) {}

    final func markReady() {
        guard !isReady else { return }
        isReady = true
        readyAt = ProcessInfo.processInfo.systemUptime
        core.layerIsReady(self)
    }
}

// MARK: - The socket

/* What the layers stand on: a socket, or a stream of a QUIC connection. */
class ContentTransport {
    let isDatagram: Bool
    var onRead: ((UnsafeRawBufferPointer) -> Void)?
    var onEnd: (() -> Void)?
    var onError: ((Int32, _ writing: Bool) -> Void)?
    var sentBytes: UInt64 = 0
    var receivedBytes: UInt64 = 0
    /* The end is about to follow what is being read, so the app gets them together. */
    var endFollows = false
    init(isDatagram: Bool) { self.isDatagram = isDatagram }

    func startReading() {}
    var isPaused = false
    func write(_ data: Data) {}
    func writeEnd() {}
    /* Calls back once everything written so far has left. */
    func whenWritten(_ handler: @escaping () -> Void) {}
    func flush() {}
    func close(reset: Bool = false) {}
}

final class SocketTransport: ContentTransport {
    private enum Output {
        case data(Data)
        case marker(() -> Void)
        case end
    }

    let descriptor: Int32
    private let queue: DispatchQueue
    private var readSource: DispatchSourceRead?
    private var readSuspended = false
    private var writeSource: DispatchSourceWrite?
    private var sources = 0
    private var isClosed = false
    private var output: [Output] = []
    private var outputStart = 0
    /* A listener's connection: who it's with, and what to do with anybody else's datagrams. They
       can come after connect(2) too, as the kernel looks a datagram's socket up first and puts the
       datagram in it later, without looking again. */
    private var peer: (address: sockaddr_storage, endpoint: NWEndpoint)?
    private var onStranger: ((Data, sockaddr_storage) -> Void)?

    init(descriptor: Int32, isDatagram: Bool, queue: DispatchQueue) {
        self.descriptor = descriptor
        self.queue = queue
        super.init(isDatagram: isDatagram)
    }

    /* The descriptor closes once every source on it has finished with it. */
    private func sourceFinished() {
        sources -= 1
        if isClosed && sources == 0 { Darwin.close(descriptor) }
    }

    func waitUntilWritable(_ handler: @escaping () -> Void) {
        guard !isClosed, writeSource == nil else { return }
        let source = DispatchSource.makeWriteSource(fileDescriptor: descriptor, queue: queue)
        writeSource = source
        sources += 1
        source.setCancelHandler { self.sourceFinished() }
        source.setEventHandler { [weak self, weak source] in
            source?.cancel()
            guard let self, !self.isClosed else { return }
            self.writeSource = nil
            handler()
        }
        source.resume()
    }

    func accept(only endpoint: NWEndpoint, others: @escaping (Data, sockaddr_storage) -> Void) {
        peer = (sockaddr_storage(), endpoint)
        onStranger = others
    }

    /* True for a datagram that isn't the peer's, which its own connection gets. */
    private func handOver(_ data: UnsafeRawBufferPointer, from sender: inout sockaddr_storage) -> Bool {
        guard let peer, let onStranger else { return false }
        var known = peer.address
        if memcmp(&known, &sender, MemoryLayout<sockaddr_storage>.size) == 0 { return false }
        if networkEndpoint(for: sender) == peer.endpoint {
            self.peer?.address = sender
            return false
        }
        onStranger(Data(data), sender)
        return true
    }

    private func receive(_ buffer: UnsafeMutableRawBufferPointer, from sender: inout sockaddr_storage) -> Int {
        while true {
            var count: Int
            if onStranger == nil {
                count = recv(descriptor, buffer.baseAddress, buffer.count, 0)
            } else {
                sender = sockaddr_storage()
                var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
                count = withUnsafeMutablePointer(to: &sender) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(descriptor, buffer.baseAddress, buffer.count, 0, $0, &length) }
                }
            }
            if count >= 0 || errno != EINTR { return count }
        }
    }

    override func startReading() {
        guard !isClosed, readSource == nil else { return }
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        readSource = source
        sources += 1
        source.setCancelHandler { self.sourceFinished() }
        source.setEventHandler { [weak self] in self?.read() }
        source.resume()
    }

    override var isPaused: Bool {
        get { readSuspended }
        set {
            guard let readSource, newValue != readSuspended else { return }
            readSuspended = newValue
            if newValue { readSource.suspend() } else { readSource.resume() }
        }
    }

    private func stopReading() {
        guard let source = readSource else { return }
        if readSuspended { source.resume() }
        readSuspended = false
        readSource = nil
        source.cancel()
    }

    private func read() {
        /* (a few buffers at a time, so one busy connection's events don't starve its own) */
        for _ in 0..<4 {
            guard !isClosed, readSource != nil, !readSuspended else { return }
            let more = withUnsafeTemporaryAllocation(byteCount: 65_536, alignment: 16) { buffer -> Bool in
                var sender = sockaddr_storage()
                let count = receive(buffer, from: &sender)
                if count > 0 || (count == 0 && isDatagram) {
                    if handOver(UnsafeRawBufferPointer(rebasing: buffer[..<count]), from: &sender) { return true }
                    receivedBytes += UInt64(count)
                    onRead?(UnsafeRawBufferPointer(rebasing: buffer[..<count]))
                    return isDatagram || count == buffer.count
                }
                if count == 0 {
                    stopReading()
                    onEnd?()
                    return false
                }
                let code = errno
                if code != EAGAIN && code != EWOULDBLOCK { onError?(code, false) }
                return false
            }
            if !more { return }
        }
    }

    override func write(_ data: Data) {
        guard !isClosed, isDatagram || !data.isEmpty else { return }
        output.append(.data(data))
    }
    override func writeEnd() { output.append(.end) }
    override func whenWritten(_ handler: @escaping () -> Void) { output.append(.marker(handler)) }

    override func flush() {
        while !isClosed, outputStart < output.count {
            switch output[outputStart] {
            case let .marker(handler):
                outputStart += 1
                handler()
            case .end:
                outputStart += 1
                _ = shutdown(descriptor, SHUT_WR)
            case let .data(data):
                let count = data.withUnsafeBytes { bytes -> Int in
                    var count: Int
                    repeat { count = Darwin.send(descriptor, bytes.baseAddress, bytes.count, 0) } while count < 0 && errno == EINTR
                    return count
                }
                if count < 0 {
                    let code = errno
                    if code == EAGAIN || code == EWOULDBLOCK || code == ENOBUFS {
                        waitUntilWritable { [weak self] in self?.flush() }
                        return
                    }
                    outputStart += 1
                    onError?(code, true)
                    if !isDatagram { return }
                    continue
                }
                sentBytes += UInt64(count)
                if isDatagram || count == data.count { outputStart += 1 }
                else { output[outputStart] = .data(data.dropFirst(count)) }
            }
            if outputStart > 64 && outputStart * 2 > output.count {
                output.removeFirst(outputStart)
                outputStart = 0
            }
        }
        if outputStart == output.count {
            output.removeAll(keepingCapacity: false)
            outputStart = 0
        }
    }

    override func close(reset: Bool = false) {
        guard !isClosed else { return }
        flush()
        stopReading()
        output = []
        outputStart = 0
        if reset {
            var value = linger(l_onoff: 1, l_linger: 0)
            _ = setsockopt(descriptor, SOL_SOCKET, SO_LINGER, &value, socklen_t(MemoryLayout<linger>.size))
        } else if !isDatagram {
            /* (closing over unread data resets the stream, which would lose what was just sent) */
            _ = shutdown(descriptor, SHUT_WR)
            withUnsafeTemporaryAllocation(byteCount: 16_384, alignment: 16) { buffer in
                var limit = 64
                while limit > 0, recv(descriptor, buffer.baseAddress, buffer.count, MSG_DONTWAIT) > 0 { limit -= 1 }
            }
        }
        if onStranger != nil {
            withUnsafeTemporaryAllocation(byteCount: 65_536, alignment: 16) { buffer in
                for _ in 0 ..< 1024 {
                    var sender = sockaddr_storage()
                    let count = receive(buffer, from: &sender)
                    guard count >= 0 else { break }
                    _ = handOver(UnsafeRawBufferPointer(rebasing: buffer[..<count]), from: &sender)
                }
            }
            onStranger = nil
        }
        isClosed = true
        onRead = nil
        onEnd = nil
        onError = nil
        writeSource?.cancel()
        writeSource = nil
        if sources == 0 { Darwin.close(descriptor) }
    }
}

// MARK: - The connection

final class ConnectionCore: @unchecked Sendable {
    typealias State = NWConnection.State
    typealias Context = NWConnection.ContentContext
    typealias ReceiveCompletion = (Data?, Context?, Bool, NWError?) -> Void

    private struct Receive {
        let minimum: Int
        let maximum: Int
        let wholeMessage: Bool
        let completion: ReceiveCompletion
    }
    private struct Send {
        let content: Data?
        let context: Context
        let isComplete: Bool
        let completion: ((NWError?) -> Void)?
    }
    private struct Segment {
        var data: Data
        let context: Context
        var isComplete: Bool
    }

    let endpoint: NWEndpoint
    let parameters: NWParameters
    let queue: DispatchQueue
    let isServer: Bool

    // Guarded by the lock: what the app reads and sets from anywhere.
    private let lock = NSLock()
    private var _state: State = .setup
    private var _userQueue: DispatchQueue?
    private var _stateHandler: (@Sendable (State) -> Void)?
    private var _pathHandler: (@Sendable (NWPath) -> Void)?
    private var _viabilityHandler: (@Sendable (Bool) -> Void)?
    private var _betterPathHandler: (@Sendable (Bool) -> Void)?
    private var _localEndpoint: NWEndpoint?
    private var _remoteEndpoint: NWEndpoint?
    private var keepAlive: ConnectionCore?   // from start until it has ended, as Apple's: an app may let go of it
    private var _abandoned = false
    private var _relayIsTCP: Bool?
    private var _limitedPath: NWPath?       // (when the parameters say which interfaces may be used)

    // On the connection's queue only.
    private var attempt = 0
    private var transport: ContentTransport?
    private(set) var session: QUICSession?
    private var flow: QUICFlow?              // given: a stream of a QUIC connection made already
    /* False for one that is a QUIC connection as a whole, whose streams are opened apart. */
    var opensStream = true
    private var ownsSession = true
    private var tunnel: ConnectionCore?      // the QUIC connection to open a stream on, until it's open
    weak var datagramChannel: AnyObject?
    private var acceptedDescriptor: Int32?
    /* UDP, from a listener: takes what is somebody else's. */
    private var strangers: ((Data, sockaddr_storage) -> Void)?
    private var nextAddresses: ArraySlice<NetworkSocketAddress>?
    private var firstDatagrams: [Data]
    private var layers: [ProtocolLayer] = []
    private var receives: [Receive] = []
    private var sends: [Send] = []
    private var segments: [Segment] = []
    private var bufferedBytes = 0
    private var endReceived = false
    private var writeEnded = false
    private var openContext: Context?
    private var failure: NWError?
    private var failureReported = false
    private var datagramError: NWError?
    private var isStopping = false
    private var pumping = false
    private var startedAt: TimeInterval = 0
    private var connectedAt: TimeInterval = 0
    private var readyAt: TimeInterval = 0
    private var resolutions: [NWConnection.EstablishmentReport.Resolution] = []
    private(set) var resolvedHost: String?
    /* The ways not tried yet, and the proxy of the one being tried or used. */
    private var routes: ArraySlice<ProxyConfiguration?> = []
    private var proxy: ProxyConfiguration?
    private var proxyConfigured = false, proxyAuthorizes = false
    private var proxyHost: String?
    private var proxyLayers: [ProtocolLayer] = []
    /* Through relays (Relay.swift): the way being made, then the tunnels that make it. */
    private var relayRoute: RelayRoute?
    private var relays: [RelayTunnel] = []
    /* This one is only the way to a relay, perhaps through another. */
    private let isToRelay: Bool
    private var carrier: RelayTunnel?
    private var receivedContent: UInt64 = 0
    private var sentContent: UInt64 = 0
    private let tcpMetadata = NWProtocolTCP.Metadata()
    private let udpMetadata = NWProtocolUDP.Metadata()
    let quicMetadata: NWProtocolQUIC.Metadata
    private var endWritten = false, endRead = false, bothEnded = false
    private let ipMetadata = NWProtocolIP.Metadata()

    /* (how much an app that isn't receiving can have waiting before the socket is left alone) */
    private static let bufferLimit = 512 * 1024
    private static let serial = DispatchQueue(label: "com.finch.network.connection.unused")

    init(endpoint: NWEndpoint, parameters: NWParameters, acceptedSocket: Int32? = nil, firstDatagrams: [Data] = [],
         strangers: ((Data, sockaddr_storage) -> Void)? = nil) {
        self.strangers = strangers
        self.endpoint = endpoint
        self.parameters = parameters
        acceptedDescriptor = acceptedSocket
        isServer = acceptedSocket != nil
        self.firstDatagrams = firstDatagrams
        queue = DispatchQueue(label: "com.finch.network.connection")
        isToRelay = false
        quicMetadata = NWProtocolQUIC.Metadata()
        if let acceptedSocket {
            _localEndpoint = socketEndpoint(acceptedSocket, peer: false)
            _remoteEndpoint = endpoint
        }
        QUICSession.mark(queue)
    }

    /* The connection to a relay, on the queue of the connection it's for. */
    init(toRelay endpoint: NWEndpoint, parameters: NWParameters, queue: DispatchQueue, carrier: RelayTunnel?) {
        self.endpoint = endpoint
        self.parameters = parameters
        self.queue = queue
        self.carrier = carrier
        isToRelay = true
        isServer = false
        firstDatagrams = []
        quicMetadata = NWProtocolQUIC.Metadata()
        opensStream = false
    }

    /* A stream of a QUIC connection, or its datagrams. */
    init(flow: QUICFlow, ownsSession: Bool = false, parameters: NWParameters) {
        self.ownsSession = ownsSession
        endpoint = flow.session.remoteEndpoint ?? .hostPort(host: "0.0.0.0", port: 0)
        self.parameters = parameters
        isServer = flow.session.isServer
        isToRelay = false
        firstDatagrams = []
        queue = flow.session.queue
        session = flow.session
        self.flow = flow
        quicMetadata = NWProtocolQUIC.Metadata(flow: flow)
        _localEndpoint = flow.session.localEndpoint
        _remoteEndpoint = flow.session.remoteEndpoint
    }
    /* A stream to be opened on a QUIC connection that may not be ready yet. */
    init(streamOf tunnel: ConnectionCore, parameters: NWParameters) {
        endpoint = tunnel.endpoint
        self.parameters = parameters
        isServer = tunnel.isServer
        isToRelay = false
        firstDatagrams = []
        queue = tunnel.queue
        quicMetadata = NWProtocolQUIC.Metadata()
        self.tunnel = tunnel
        ownsSession = false
    }
    /* A whole QUIC connection, with no stream of its own. */
    init(session: QUICSession, parameters: NWParameters) {
        endpoint = session.remoteEndpoint ?? .hostPort(host: "0.0.0.0", port: 0)
        self.parameters = parameters
        isServer = session.isServer
        isToRelay = false
        firstDatagrams = []
        queue = session.queue
        self.session = session
        quicMetadata = NWProtocolQUIC.Metadata(session: session)
        opensStream = false
        _localEndpoint = session.localEndpoint
        _remoteEndpoint = session.remoteEndpoint
    }

    deinit {
        if let acceptedDescriptor { Darwin.close(acceptedDescriptor) }
        guard let session else { return }
        queue.async { [flow, ownsSession] in
            flow?.close(reset: true)
            if ownsSession { session.release() }
        }
    }

    // MARK: What the app sees

    var state: State { lock.withLock { _state } }
    var userQueue: DispatchQueue? { lock.withLock { _userQueue } }
    var stateHandler: (@Sendable (State) -> Void)? { get { lock.withLock { _stateHandler } } set { lock.withLock { _stateHandler = newValue } } }
    var pathHandler: (@Sendable (NWPath) -> Void)? { get { lock.withLock { _pathHandler } } set { lock.withLock { _pathHandler = newValue } } }
    var viabilityHandler: (@Sendable (Bool) -> Void)? { get { lock.withLock { _viabilityHandler } } set { lock.withLock { _viabilityHandler = newValue } } }
    var betterPathHandler: (@Sendable (Bool) -> Void)? { get { lock.withLock { _betterPathHandler } } set { lock.withLock { _betterPathHandler = newValue } } }
    var localEndpoint: NWEndpoint? { lock.withLock { _localEndpoint } }
    var remoteEndpoint: NWEndpoint? { lock.withLock { _remoteEndpoint } }
    var maximumDatagramSize: Int {
        guard state == .ready, let localEndpoint else { return 1500 }
        return datagramLimit(local: localEndpoint, isTCP: lock.withLock { _relayIsTCP } ?? (parameters.transport == .tcp))
    }
    var path: NWPath? {
        let (local, remote, limited) = lock.withLock { (_localEndpoint, _remoteEndpoint, _limitedPath) }
        if state == .cancelled { return nil }
        if let limited, local == nil || limited.status == .unsatisfied { return limited }
        guard let local else { return nil }
        /* (one that a listener took is on the interface it came by) */
        var path = NWPath.connected(local: local, remote: remote, scoped: limited?.isScoped ?? isServer)
        if isServer, state == .setup { path.isViable = false }
        return path
    }

    /* Calls the app back on its queue, in the order these are made. */
    func notify(_ call: @escaping () -> Void) { (userQueue ?? Self.serial).async(execute: call) }

    private func set(_ state: State) {
        let handler = lock.withLock { () -> (@Sendable (State) -> Void)? in
            _state = state
            return _stateHandler
        }
        /* (what waits can only go on if the app still has it) */
        switch state {
        case .waiting, .failed, .cancelled: queue.async { [self] in if self.state == state { keepAlive = nil } }
        default: break
        }
        notify { [self] in
            handler?(state)
            guard state == .cancelled else { return }
            /* (handlers usually hold their connection; nothing calls them any more) */
            lock.withLock {
                _stateHandler = nil
                _pathHandler = nil
                _viabilityHandler = nil
                _betterPathHandler = nil
            }
        }
        switch state {
        case .ready, .failed, .cancelled: queue.async { [weak self] in self?.releaseWaiters() }
        default: break
        }
    }

    // MARK: Starting

    func start(queue userQueue: DispatchQueue) {
        let begins = lock.withLock { () -> Bool in
            guard _userQueue == nil, !_abandoned else { return false }
            _userQueue = userQueue
            return true
        }
        guard begins else { return }
        queue.async { [self] in
            keepAlive = self
            connect()
        }
    }

    func restart() {
        queue.async { [self] in
            guard case .waiting = state, !isStopping else { return }
            keepAlive = self
            connect()
        }
    }

    private func connect() {
        guard !isStopping else { return }
        attempt += 1
        startedAt = ProcessInfo.processInfo.systemUptime
        resolutions = []
        endReceived = false
        writeEnded = false
        endWritten = false
        endRead = false
        bothEnded = false
        failure = nil
        failureReported = false
        var limited: NWPath?
        if tunnel == nil, flow == nil, session == nil, acceptedDescriptor == nil, carrier == nil, case let .none(path) = parameters.interface(toward: endpoint) { limited = path }
        lock.withLock { _limitedPath = limited }
        /* (as Apple's: the path comes first, then the state) */
        notify { [self] in if let handler = pathHandler { handler(path ?? NWPath.toward(endpoint)) } }
        /* (no interface that may be used: as Apple's says it) */
        if limited != nil, state == .setup { set(.waiting(networkError(ENETDOWN))) }
        set(.preparing)
        if limited != nil { return fail(networkError(ENETDOWN)) }

        guard !parameters.hasUnsupportedRoutingPolicy else { return fail(networkError(EOPNOTSUPP), permanently: true) }
        if parameters.applicationProtocols.contains(where: { $0 is NWProtocolQUIC.Options }) { return fail(networkError(EPROTONOSUPPORT), permanently: true) }
        if let tunnel { return open(on: tunnel) }
        if flow != nil || (session != nil && isServer) { return join() }

        if let descriptor = acceptedDescriptor {
            acceptedDescriptor = nil
            let socket = SocketTransport(descriptor: descriptor, isDatagram: parameters.transport == .udp, queue: queue)
            if let strangers { socket.accept(only: endpoint, others: strangers) }
            adopt(socket)
            return
        }
        if let carrier, case let .hostPort(host, _) = endpoint {
            self.carrier = nil
            resolvedHost = networkHostName(host)
            return parameters.transport == .quic ? beginQUIC(over: .relay(carrier), attempt: attempt) : adopt(carrier)
        }
        routes = isToRelay ? [nil] : ProxyConfiguration.routes(to: endpoint, parameters)[...]
        guard !isToRelay, routes.count == 1, routes.first! == nil else { return take(routes) }
        let current = attempt
        ProxyConfiguration.systemRoutes(to: endpoint, parameters, queue: queue) { [weak self] found in
            guard let self, self.attempt == current, !self.isStopping else { return }
            self.take(found[...])
        }
    }
    private func take(_ ways: ArraySlice<ProxyConfiguration?>) {
        routes = ways
        proxyConfigured = routes.contains { $0 != nil }
        if proxyConfigured { isByName = true }
        takeRoute()
    }

    /* Goes to the endpoint, or to the proxy it's reached through. */
    private func takeRoute(authorizing: Bool = false) {
        if !authorizing { proxy = routes.popFirst() ?? nil }
        proxyAuthorizes = authorizing
        proxyLayers = []
        if case let .relay(hops)? = proxy?.kind { return openRelays(hops) }
        guard proxy == nil || proxy?.server != nil else { return fail(networkError(EOPNOTSUPP)) }
        let current = attempt
        let resolveStart = ProcessInfo.processInfo.systemUptime
        resolve(proxy?.server?.endpoint ?? endpoint, socketType: socketType, using: queue) { [weak self] result in
            guard let self, self.attempt == current, !self.isStopping else { return }
            self.resolvedHost = result.host
            if self.proxy != nil, case let .hostPort(host, _) = self.endpoint { self.resolvedHost = networkHostName(host) }
            self.proxyHost = self.proxy == nil ? nil : result.host
            guard let first = result.addresses.first else {
                /* (as Apple's: a name that resolves to nothing waits, with DNS's no-such-record) */
                return self.fail(result.error ?? .dns(-65554))
            }
            if self.proxy == nil, result.wasLookedUp, let preferred = networkEndpoint(for: first.storage) {
                self.resolutions = [.init(source: .query, duration: ProcessInfo.processInfo.systemUptime - resolveStart,
                                          endpointCount: result.addresses.count, successfulEndpoint: preferred, preferredEndpoint: preferred)]
            }
            self.tryAddresses(result.addresses[...], attempt: current, lastError: EHOSTUNREACH)
        }
    }

    private func openRelays(_ hops: [ProxyConfiguration.RelayHop]) {
        guard case let .hostPort(host, port) = endpoint else { return fail(networkError(EINVAL)) }
        let purpose: RelayPurpose
        switch parameters.transport {
        case .tcp: purpose = .tcp(host: host, port: port.rawValue)
        case .udp, .quic: purpose = .udp(host: host, port: port.rawValue)
        case .customIP: return fail(networkError(EOPNOTSUPP))
        }
        resolvedHost = networkHostName(host)
        let current = attempt, route = RelayRoute(hops: hops, purpose: purpose, credential: proxy?.credential.value, parameters: parameters, queue: queue)
        relayRoute = route
        route.open { [weak self] result in
            guard let self, self.attempt == current, !self.isStopping else {
                if case let .success(tunnels) = result { tunnels.last?.close(reset: true) }
                return
            }
            self.relayRoute = nil
            switch result {
            case let .failure(error): self.fail(error)
            case let .success(tunnels):
                self.relays = tunnels
                self.lock.withLock { self._relayIsTCP = !tunnels[0].isHTTP3 }
                if self.parameters.transport == .quic { self.beginQUIC(over: .relay(tunnels.last!), attempt: current) } else { self.adopt(tunnels.last!) }
            }
        }
    }

    /* Whether what goes wrong is between here and the proxy. */
    private var isAtProxy: Bool { proxy != nil && state == .preparing && relays.isEmpty && proxyLayers.last?.isReady != true }

    /* Lets go of a proxy, and goes on to the next way there is or asks the same one again. */
    private func leaveProxy(_ error: NWError?, authorizing: Bool) {
        tearDown(error)
        let current = attempt
        queue.async { [weak self] in
            guard let self, self.attempt == current, !self.isStopping, self.state == .preparing else { return }
            self.takeRoute(authorizing: authorizing)
        }
    }
    func askProxyAgain() { leaveProxy(nil, authorizing: true) }

    /* The QUIC connection is there already, or being made. */
    private func join() {
        guard let session else { return }
        let current = attempt
        let settled: (NWError?) -> Void = { [weak self] error in
            guard let self, self.attempt == current, !self.isStopping else { return }
            if let error { return self.fail(error, permanently: true) }
            if let flow = self.flow { self.adopt(flow) } else { self.stand(on: session) }
        }
        if let flow { flow.whenOpen(settled) } else { session.whenSettled(settled) }
    }

    private func open(on tunnel: ConnectionCore) {
        tunnel.whenSettled { [self, tunnel] in
            guard !isStopping, state == .preparing, flow == nil else { return }
            self.tunnel = nil
            guard tunnel.state == .ready, let session = tunnel.session else { return fail(networkError(ENETDOWN), permanently: true) }
            let options = parameters.transportOptions as? NWProtocolQUIC.Options
            let flow = QUICFlow(session: session, unidirectional: options?.direction == .unidirectional, datagrams: options?.isDatagram == true)
            self.flow = flow
            self.session = session
            quicMetadata.begin(session, flow)
            join()
        }
    }

    /* Ready with the connection alone. */
    private func stand(on session: QUICSession) {
        lock.withLock {
            _localEndpoint = session.localEndpoint
            _remoteEndpoint = session.remoteEndpoint
        }
        session.whenEnded { [weak self, weak session] error in if let self, self.session === session { self.fail(error) } }
        becomeReady()
    }

    private enum PacketPath { case socket(Int32), relay(RelayTunnel) }
    /* A new QUIC connection on a connected UDP socket, or through a relay. */
    private func beginQUIC(over path: PacketPath, attempt current: Int, rest: ArraySlice<NetworkSocketAddress> = []) {
        guard let options = parameters.transportOptions as? NWProtocolQUIC.Options else { return fail(networkError(EINVAL), permanently: true) }
        let session: QUICSession
        do {
            switch path {
            case let .socket(descriptor): session = try QUICSession(descriptor: descriptor, options: options, serverName: resolvedHost, queue: queue)
            case let .relay(tunnel): session = try QUICSession(carrier: tunnel, options: options, serverName: resolvedHost, queue: queue)
            }
        } catch { return fail(error as? NWError ?? networkError(EIO), permanently: true) }
        self.session = session
        quicMetadata.begin(session)
        session.whenSettled { [weak self, weak session] error in
            guard let self, let session, self.attempt == current, !self.isStopping else { return }
            if let error {
                /* (nobody there: another of its addresses may do) */
                if case let .posix(code) = error, [.ECONNREFUSED, .ETIMEDOUT, .EHOSTUNREACH, .ENETUNREACH].contains(code) {
                    return self.tryAddresses(rest, attempt: current, lastError: code.rawValue)
                }
                return self.fail(error)
            }
            guard self.opensStream else { return self.stand(on: session) }
            let flow = QUICFlow(session: session, unidirectional: options.direction == .unidirectional, datagrams: options.isDatagram)
            self.quicMetadata.begin(session, flow)
            flow.whenOpen { [weak self] error in
                guard let self, self.attempt == current, !self.isStopping else { return }
                if let error { self.fail(error) } else { self.adopt(flow) }
            }
        }
        session.begin()
    }

    /* Gives up on the address being tried and goes on to the next. */
    func tryNextEndpoint() {
        queue.async { [self] in
            guard state == .preparing, let next = nextAddresses else { return }
            attempt += 1
            transport?.close()
            transport = nil
            closeSession()
            tryAddresses(next, attempt: attempt, lastError: ECANCELED)
        }
    }

    private var socketType: Int32 {
        switch parameters.transport {
        case .udp, .quic: return SOCK_DGRAM
        case .customIP: return SOCK_RAW
        default: return SOCK_STREAM
        }
    }

    private func tryAddresses(_ addresses: ArraySlice<NetworkSocketAddress>, attempt current: Int, lastError: Int32) {
        guard attempt == current, !isStopping else { return }
        guard let address = addresses.first else {
            /* (as Apple's: a refusal, timeout or unreachable network waits for a better path or
               a restart; other errors fail) */
            let transient: Set<Int32> = [ECONNREFUSED, ETIMEDOUT, ENETUNREACH, EHOSTUNREACH, ENETDOWN, EHOSTDOWN, EADDRNOTAVAIL, ENOENT]
            return fail(networkError(lastError), permanently: !transient.contains(lastError))
        }
        let rest = addresses.dropFirst()
        nextAddresses = rest
        let wire: Int32
        switch parameters.transport {
        case .udp, .quic: wire = IPPROTO_UDP
        case let .customIP(number): wire = Int32(number)
        default: wire = IPPROTO_TCP
        }
        let descriptor = socket(address.family, socketType, address.family == AF_UNIX ? 0 : wire)
        guard descriptor >= 0 else { return tryAddresses(rest, attempt: current, lastError: errno) }
        setSocketNonblocking(descriptor)
        configureSocket(descriptor, parameters: parameters, family: address.family)
        /* (a name may turn out to be this computer, or a proxy be on another interface than its endpoint) */
        var isLimited = true
        switch networkEndpoint(for: address.storage).map(parameters.interface) {
        case .any?: break
        case nil: isLimited = !parameters.limitsInterfaces
        case let .only(interface)?:
            isLimited = limitSocket(descriptor, to: interface, family: address.family)
            let isScoped = parameters.requiredInterface != nil || parameters.requiredInterfaceType != .other
            lock.withLock { _limitedPath = NWPath.toward(endpoint).limited(to: interface, scoped: isScoped) }
        case let .none(path)?:
            isLimited = false
            lock.withLock { _limitedPath = path }
        }
        guard isLimited else {
            Darwin.close(descriptor)
            return tryAddresses(rest, attempt: current, lastError: ENETDOWN)
        }
        guard bindLocal(descriptor, family: address.family) else {
            let code = errno
            Darwin.close(descriptor)
            return tryAddresses(rest, attempt: current, lastError: code)
        }
        let result = address.withSockaddr { Darwin.connect(descriptor, $0, address.length) }
        let code = errno
        /* (a connection that ends up waiting still tells which way it tried) */
        lock.withLock {
            _localEndpoint = result != 0 && code != EINPROGRESS && _limitedPath != nil ? nil : socketEndpoint(descriptor, peer: false)
            _remoteEndpoint = networkEndpoint(for: address.storage) ?? endpoint
        }
        if parameters.transport == .quic {
            if result == 0 { return beginQUIC(over: .socket(descriptor), attempt: current, rest: rest) }
            Darwin.close(descriptor)
            return tryAddresses(rest, attempt: current, lastError: code)
        }
        let candidate = SocketTransport(descriptor: descriptor, isDatagram: parameters.transport != .tcp, queue: queue)
        if result == 0 { return adopt(candidate) }
        guard code == EINPROGRESS else {
            candidate.close()
            return tryAddresses(rest, attempt: current, lastError: code)
        }
        transport = candidate
        candidate.waitUntilWritable { [weak self] in
            guard let self, self.attempt == current, !self.isStopping else { return }
            var error: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            _ = getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &error, &length)
            if error == 0 { return self.adopt(candidate) }
            self.transport = nil
            candidate.close()
            self.tryAddresses(rest, attempt: current, lastError: error)
        }
    }

    private func bindLocal(_ descriptor: Int32, family: Int32) -> Bool {
        guard let local = parameters.requiredLocalEndpoint else { return true }
        guard let address = numericAddresses(for: local)?.first(where: { $0.family == family }) else {
            errno = EADDRNOTAVAIL
            return false
        }
        return address.withSockaddr { bind(descriptor, $0, address.length) } == 0
    }

    /* The socket is connected, or the stream open: put the protocols over it. */
    private func adopt(_ socket: ContentTransport) {
        transport = socket
        connectedAt = ProcessInfo.processInfo.systemUptime
        let descriptor = (socket as? SocketTransport)?.descriptor
        let tunnel = socket as? RelayTunnel
        let local = descriptor.map { socketEndpoint($0, peer: false) } ?? tunnel?.localEndpoint ?? session?.localEndpoint
        let remote = descriptor.map { socketEndpoint($0, peer: true) } ?? tunnel?.remoteEndpoint ?? session?.remoteEndpoint
        lock.withLock {
            _localEndpoint = local
            _remoteEndpoint = remote ?? endpoint
        }
        socket.onRead = { [unowned self] in receiveFromSocket(Data($0)) }
        socket.onEnd = { [unowned self] in
            endRead = true
            if let first = layers.first { first.receiveEnd() } else { deliverEnd(from: nil) }
            serve()
            endIfBothEnded()
        }
        socket.onError = { [unowned self] code, writing in
            let error = networkError(code)
            if socket.isDatagram {
                datagramError = error
                if writing || code == ECONNREFUSED { return }
            }
            fail(error)
        }
        layers = []
        do {
            if let proxy, relays.isEmpty, case let .hostPort(host, port) = endpoint {
                if let tls = proxy.server?.tls { proxyLayers.append(try TLSLayer(core: self, options: tls, serverName: proxyHost)) }
                proxyLayers.append(ProxyLayer(core: self, proxy: proxy, host: host, port: port.rawValue, authorizes: proxyAuthorizes))
                layers = proxyLayers
            }
            for options in parameters.applicationProtocols.reversed() { layers.append(try makeLayer(options)) }
        } catch {
            return fail(error as? NWError ?? networkError(EPROTONOSUPPORT), permanently: true)
        }
        socket.startReading()
        if let first = layers.first { startLayer(first) } else { becomeReady() }
        let waiting = firstDatagrams
        firstDatagrams = []
        waiting.forEach { receiveFromSocket($0) }
    }

    private func makeLayer(_ options: NWProtocolOptions) throws -> ProtocolLayer {
        switch options {
        case let tls as NWProtocolTLS.Options:
            return parameters.transport == .udp ? try DTLSLayer(core: self, options: tls) : try TLSLayer(core: self, options: tls)
        case let webSocket as NWProtocolWebSocket.Options: return WebSocketLayer(core: self, options: webSocket)
        case let framer as NWProtocolFramer.Options: return FramerLayer(core: self, options: framer)
        default: throw networkError(EPROTONOSUPPORT)
        }
    }

    /* A datagram the listener's socket took for this connection. */
    func inject(_ data: Data) {
        queue.async { [self] in
            if transport != nil { receiveFromSocket(data) } else if state != .cancelled { firstDatagrams.append(data) }
        }
    }

    /* A framer adds a protocol above itself, before it's ready. */
    func insert(_ options: NWProtocolOptions, above layer: ProtocolLayer) throws {
        guard !layer.isReady, let index = layers.firstIndex(where: { $0 === layer }) else { throw networkError(EINVAL) }
        layers.insert(try makeLayer(options), at: index + 1)
    }

    private func startLayer(_ layer: ProtocolLayer) {
        layer.startedAt = ProcessInfo.processInfo.systemUptime
        layer.start()
        transport?.flush()
    }

    func layerIsReady(_ layer: ProtocolLayer) {
        guard failure == nil, let index = layers.firstIndex(where: { $0 === layer }) else { return }
        if index + 1 < layers.count { startLayer(layers[index + 1]) } else { becomeReady() }
    }

    private func becomeReady() {
        guard state == .preparing, !isStopping else { return }
        readyAt = ProcessInfo.processInfo.systemUptime
        set(.ready)
        notify { [self] in viabilityHandler?(true) }
        pump()
        serve()
    }

    // MARK: Between the layers

    /* Whether the app connected to a name. (As Apple's: there may be more than one way to it, so
       what comes is a flow's, and a try that fails leaves the app's receives waiting.) */
    private(set) lazy var isByName: Bool = {  /* (or through a proxy) */
        guard !isServer, parameters.transport != .quic else { return false }
        switch endpoint {
        case let .hostPort(host, _): if case .name = host { return true } else { return false }
        case .service: return true
        default: return false
        }
    }()

    var transportMetadata: [NWProtocolMetadata] {
        switch parameters.transport {
        case .udp: return [udpMetadata]
        case .customIP: return [ipMetadata]
        case .quic: return [quicMetadata]
        case .tcp: return [tcpMetadata]
        }
    }
    private lazy var transportName = parameters.transport == .quic ? "quic" : isByName ? "endpoint_flow" : "socket"
    private lazy var socketStreamContext = Context(identifier: transportName, priority: 0, isFinal: true, metadata: transportMetadata)
    private lazy var datagramContext = Context(identifier: transportName, priority: 0, isFinal: false, metadata: transportMetadata)

    private func receiveFromSocket(_ data: Data) {
        let isDatagram = transport?.isDatagram == true
        if let first = layers.first { first.receive(data, complete: isDatagram) }
        else { deliver(data, context: isDatagram ? datagramContext : socketStreamContext, complete: isDatagram, from: nil) }
        guard transport?.endFollows != true else { return }
        transport?.flush()
        serve()
    }

    private func above(_ layer: ProtocolLayer?) -> ProtocolLayer? {
        guard let layer else { return layers.first }
        guard let index = layers.firstIndex(where: { $0 === layer }), index + 1 < layers.count else { return nil }
        return layers[index + 1]
    }
    private func below(_ layer: ProtocolLayer) -> ProtocolLayer? {
        guard let index = layers.firstIndex(where: { $0 === layer }), index > 0 else { return nil }
        return layers[index - 1]
    }

    func deliver(_ data: Data, context: Context, complete: Bool, from layer: ProtocolLayer?) {
        if let next = above(layer) { return next.receive(data, complete: complete) }
        bufferedBytes += data.count
        receivedContent += UInt64(data.count)
        if let last = segments.last, last.context === context, !last.isComplete {
            segments[segments.count - 1].data.append(data)
            segments[segments.count - 1].isComplete = complete
        } else {
            segments.append(Segment(data: data, context: context, isComplete: complete))
        }
    }

    func deliverEnd(from layer: ProtocolLayer?) {
        if let next = above(layer) { return next.receiveEnd() }
        guard !endReceived else { return }
        endReceived = true
        let isStream = !(layers.last?.deliversMessages ?? (transport?.isDatagram == true))
        if let last = segments.last, !last.isComplete { segments[segments.count - 1].isComplete = true; if isStream { return } }
        segments.append(Segment(data: Data(), context: isStream && (receivedContent > 0 || parameters.transport == .quic) ? layers.last?.streamContext ?? socketStreamContext : .finalMessage, isComplete: true))
    }

    func write(_ data: Data, complete: Bool, from layer: ProtocolLayer) {
        if let next = below(layer) {
            do { try next.send(data, context: .defaultMessage, complete: complete) }
            catch { fail(error as? NWError ?? networkError(EIO)) }
        } else {
            transport?.write(data)
        }
    }

    func writeEnd(from layer: ProtocolLayer) {
        if let next = below(layer) { next.sendEnd() } else { writeTransportEnd() }
    }
    private func writeTransportEnd() {
        transport?.writeEnd()
        transport?.whenWritten { [unowned self] in
            endWritten = true
            queue.async { [weak self] in self?.endIfBothEnded() }
        }
    }
    /* (as Apple's: once both sides have finished, the connection has failed with ENETDOWN;
       what has come can still be read) */
    private func endIfBothEnded() {
        guard parameters.transport != .quic, endRead, endWritten, failure == nil, !isStopping, state == .ready else { return }
        bothEnded = true
        fail(networkError(ENETDOWN))
    }

    /* Work a layer started itself (a timer, an async block) has finished. */
    func settle() {
        transport?.flush()
        serve()
    }

    // MARK: Sending

    func send(content: Data?, context: Context, isComplete: Bool, completion: ((NWError?) -> Void)?) {
        queue.async { [self] in
            if isStopping || state == .cancelled { return notify { completion?(networkError(ECANCELED)) } }
            if failure != nil, case .failed = state { return notify { completion?(networkError(ENOTCONN)) } }
            sends.append(Send(content: content, context: context, isComplete: isComplete, completion: completion))
            pump()
        }
    }

    private func pump() {
        guard !pumping else { return }
        pumping = true
        defer { pumping = false }
        let hasMessages = layers.last?.deliversMessages ?? false
        while state == .ready, !isStopping, !sends.isEmpty {
            /* (one message at a time: another waits until the open one is complete) */
            var index = 0
            if hasMessages, let openContext {
                guard let next = sends.firstIndex(where: { $0.context === openContext }) else { break }
                index = next
            }
            let item = sends.remove(at: index)
            openContext = item.isComplete ? nil : item.context
            let completion = item.completion
            guard !writeEnded else {
                notify { completion?(networkError(EPIPE)) }
                continue
            }
            let content = item.content ?? Data()
            if let top = layers.last {
                if item.content != nil || hasMessages {
                    do { try top.send(content, context: item.context, complete: item.isComplete) }
                    catch {
                        let error = error as? NWError ?? networkError(EIO)
                        /* (a datagram that can't go is only that datagram's trouble) */
                        if top is DTLSLayer, case .posix = error {
                            openContext = nil
                            notify { completion?(error) }
                            continue
                        }
                        failing(error)
                        notify { completion?(error) }
                        return finishFailing(error)
                    }
                }
            } else if item.content != nil {
                transport?.write(content)
            }
            guard failure == nil else { return notify { completion?(networkError(ENOTCONN)) } }
            sentContent += UInt64(content.count)
            if item.isComplete && item.context.isFinal && transport?.isDatagram != true {
                writeEnded = true
                if let top = layers.last { top.sendEnd() } else { writeTransportEnd() }
            }
            pendingCompletions += 1
            let written = SendMarker(completion)
            markers.append(written)
            transport?.whenWritten { [unowned self] in
                pendingCompletions -= 1
                markers.removeFirst()
                if let completion = written.take() { notify { completion(nil) } }
            }
        }
        transport?.flush()
    }

    private final class SendMarker {
        private var completion: ((NWError?) -> Void)?
        init(_ completion: ((NWError?) -> Void)?) { self.completion = completion }
        func take() -> ((NWError?) -> Void)? { defer { completion = nil }; return completion }
    }
    private var pendingCompletions = 0
    private var markers: [SendMarker] = []

    private func endSends(_ error: NWError) {
        let unfinished = markers.compactMap { $0.take() } + sends.compactMap(\.completion)
        markers = []
        sends = []
        openContext = nil
        unfinished.forEach { completion in notify { completion(error) } }
    }

    // MARK: Receiving

    func receive(minimum: Int, maximum: Int, wholeMessage: Bool, completion: @escaping ReceiveCompletion) {
        queue.async { [self] in
            if isStopping || state == .cancelled { return notify { completion(nil, nil, false, networkError(ECANCELED)) } }
            receives.append(Receive(minimum: max(1, min(minimum, maximum)), maximum: max(1, maximum), wholeMessage: wholeMessage, completion: completion))
            serve()
        }
    }

    private func serve() {
        while let next = receives.first {
            guard var segment = segments.first else {
                if case .failed = state {
                    let error = failureReported ? networkError(ENOTCONN) : failure ?? networkError(ENOTCONN)
                    let first = !failureReported
                    failureReported = true
                    receives.removeFirst()
                    if bothEnded { notify { next.completion(nil, nil, false, networkError(ENOTCONN)) } }
                    else { notify { next.completion(nil, .finalMessage, first, error) } }
                    continue
                }
                guard endReceived else { break }
                receives.removeFirst()
                notify { next.completion(nil, nil, false, networkError(ENODATA)) }
                continue
            }
            guard state != .preparing, state != .setup else { break }
            let hasFailed = failure != nil
            let count = segment.data.count
            /* (another message has begun, though this one was never finished) */
            let isAbandoned = segments.count > 1 && !segment.isComplete
            if isAbandoned && count == 0 {
                segments.removeFirst()
                continue
            }
            if !segment.isComplete && !hasFailed && !isAbandoned {
                if count == 0 || next.wholeMessage || count < next.minimum { break }
            }
            let taken = min(count, next.maximum)
            let content = taken == 0 ? nil : Data(segment.data.prefix(taken))
            let isComplete = segment.isComplete && taken == count
            if isComplete || ((hasFailed || isAbandoned) && taken == count) {
                segments.removeFirst()
            } else {
                segment.data = taken == count ? Data() : segment.data.dropFirst(taken)
                segments[0] = segment
            }
            bufferedBytes -= taken
            receives.removeFirst()
            /* (what came whole is delivered as usual; the error comes with the part, or after) */
            let isCut = hasFailed && !segment.isComplete && taken == count
            if isCut { failureReported = true }
            let error = isCut ? failure : nil
            let context = segment.context
            notify { next.completion(content, context, isComplete || isCut, error) }
        }
        transport?.isPaused = receives.isEmpty && bufferedBytes > Self.bufferLimit
    }

    private func endReceives(context: Context?, complete: Bool, error: NWError?) {
        let pending = receives
        receives = []
        pending.forEach { item in notify { item.completion(nil, context, complete, error) } }
    }

    // MARK: Ending

    /* Something went wrong. Before it's ready, a connection the app opened waits; an accepted
       one, or a ready one, fails. */
    func fail(_ error: NWError, permanently: Bool = false) {
        guard failure == nil, !isStopping else { return }
        /* (a direct way that has others after it: the parameters prefer no proxy) */
        let isNowhere = proxy == nil && state == .preparing && transport == nil && session == nil
        if isAtProxy || isNowhere, !permanently, !routes.isEmpty { return leaveProxy(error, authorizing: false) }
        failing(error, permanently: permanently)
        finishFailing(error, permanently: permanently)
    }

    private func failing(_ error: NWError, permanently: Bool = false) {
        guard failure == nil else { return }
        failure = error
        transport?.flush()
        /* (of what was partly read before, nothing is left) */
        if parameters.transport == .quic, segments.allSatisfy({ $0.data.isEmpty && !$0.isComplete }) { segments = [] }
        let waits = isByName && state == .preparing && !permanently
        if !receives.isEmpty, segments.isEmpty, !waits {
            failureReported = true
            endReceives(context: parameters.transport == .quic && receivedContent > 0 ? socketStreamContext : .finalMessage, complete: true, error: error)
        }
    }

    private func finishFailing(_ error: NWError, permanently: Bool = false) {
        let waits = state == .preparing && !isServer && !permanently
        tearDown(error)
        if waits {
            segments = []
            bufferedBytes = 0
            return set(.waiting(error))
        }
        endSends(networkError(ENOTCONN))
        set(.failed(error))
        serve()
    }

    private func tearDown(_ error: NWError?, reset: Bool = false) {
        attempt += 1
        let ended = layers
        layers = []
        ended.reversed().forEach { $0.finish(error) }
        relayRoute?.cancel()
        relayRoute = nil
        if transport == nil, session == nil { relays.last?.close(reset: true) }
        relays = []
        carrier?.close(reset: true)
        carrier = nil
        transport?.close(reset: reset)
        transport = nil
        closeSession()
        if let acceptedDescriptor { Darwin.close(acceptedDescriptor) }
        acceptedDescriptor = nil
    }

    /* Lets the QUIC connection go, if it's this one's; other streams' connections still have it. */
    private func closeSession() {
        guard let session, ownsSession else { return }
        session.release()
        if !isServer { self.session = nil }
    }

    func cancel(force: Bool = false) {
        let started = lock.withLock { () -> Bool in
            if _userQueue == nil { _abandoned = true }
            return _userQueue != nil
        }
        queue.async { [self] in
            guard started else {
                /* (as Apple's: one never started just stops; nothing is called) */
                receives = []
                sends = []
                return
            }
            guard state != .cancelled, force || !isStopping else { return }
            let wasStopping = isStopping
            isStopping = true
            if force || wasStopping || failure != nil || state != .ready { return finishCancelling(force: force) }
            stopLayers(layers.count - 1)
        }
    }

    private func stopLayers(_ index: Int) {
        guard index >= 0, index < layers.count else { return finishCancelling(force: false) }
        layers[index].stop { [self] in
            guard state != .cancelled else { return }
            transport?.flush()
            stopLayers(index - 1)
        }
    }

    private func finishCancelling(force: Bool) {
        guard state != .cancelled else { return }
        let wasReady = state == .ready, isDatagram = transport?.isDatagram == true
        tearDown(networkError(ECANCELED), reset: force && wasReady)
        if !wasReady { endReceives(context: nil, complete: false, error: networkError(ECANCELED)) }
        endSends(networkError(ECANCELED))
        if wasReady && !force && (parameters.transport != .quic || isDatagram) { endReceives(context: .finalMessage, complete: true, error: parameters.tlsOptions == nil ? datagramError : nil) }
        else { endReceives(context: nil, complete: false, error: networkError(ECANCELED)) }
        segments = []
        bufferedBytes = 0
        set(.cancelled)
    }

    // MARK: Reports and metadata

    /* Waits for the connection's queue, which never blocks. (A framer's code is on it already.) */
    private func onQueue<T>(_ body: () -> T) -> T {
        QUICSession.isOn(queue) ? body() : queue.sync(execute: body)
    }
    func metadata(definition: NWProtocolDefinition) -> NWProtocolMetadata? {
        onQueue {
            if definition == NWProtocolQUIC.definition, parameters.transport == .quic {
                /* (as Apple's: it still says why the connection failed) */
                if case .failed = state, readyAt > 0 { return quicMetadata }
                return state == .ready ? quicMetadata : nil
            }
            guard state == .ready else { return nil }
            if let transport = transport as? SocketTransport, definition == NWProtocolTCP.definition, parameters.transport == .tcp {
                var value: Int32 = 0
                if ioctl(transport.descriptor, UInt(FIONREAD_), &value) == 0 { tcpMetadata.availableReceiveBuffer = UInt32(max(0, value)) }
                var length = socklen_t(MemoryLayout<Int32>.size)
                if getsockopt(transport.descriptor, SOL_SOCKET, SO_NWRITE, &value, &length) == 0 { tcpMetadata.availableSendBuffer = UInt32(max(0, value)) }
                return tcpMetadata
            }
            if transport is RelayTunnel, definition == NWProtocolTCP.definition, parameters.transport == .tcp { return tcpMetadata }
            if definition == NWProtocolUDP.definition, parameters.transport == .udp { return udpMetadata }
            return layers.dropFirst(proxyLayers.count).last { !($0 is FramerLayer) && $0.metadata?.definition == definition }?.metadata
        }
    }

    private var readyWaiters: [() -> Void] = []
    /* Calls back on the connection's queue once it's ready, or has failed or been cancelled. */
    func whenSettled(_ call: @escaping () -> Void) {
        queue.async { [self] in
            switch state {
            case .setup, .preparing, .waiting: readyWaiters.append(call)
            default: call()
            }
        }
    }
    private func releaseWaiters() {
        let waiting = readyWaiters
        readyWaiters = []
        waiting.forEach { $0() }
    }

    func establishmentReport(_ completion: @escaping (NWConnection.EstablishmentReport?) -> Void) {
        queue.async { [self] in
            guard readyAt > 0 else { return completion(nil) }
            completion(.init(duration: readyAt - startedAt, attemptStartedAfterInterval: 0, previousAttemptCount: 0, usedProxy: proxy != nil,
                             proxyConfigured: proxyConfigured, proxyEndpoint: proxy?.server?.endpoint ?? relays.first?.core.endpoint,
                             resolutions: resolutions, handshakes: handshakes))
        }
    }
    private static let masque = NWProtocolDefinition(name: "masque")
    /* (on the queue) */
    private var handshakes: [NWConnection.EstablishmentReport.Handshake] {
        var handshakes: [NWConnection.EstablishmentReport.Handshake] = relays.flatMap { tunnel in
            let asked = max(0, tunnel.openedAt - tunnel.connectedAt)
            return tunnel.core.handshakes + [.init(definition: Self.masque, handshakeDuration: asked, handshakeRTT: asked)]
        }
        if parameters.transport == .tcp, lock.withLock({ _relayIsTCP }) == nil { // (also once it has ended, and has no transport)
            let duration = max(0, connectedAt - startedAt)
            handshakes.append(.init(definition: NWProtocolTCP.definition, handshakeDuration: duration, handshakeRTT: duration))
        }
        if parameters.transport == .quic, let session, session.establishedAt > 0 {
            handshakes.append(.init(definition: NWProtocolQUIC.definition, handshakeDuration: max(0, session.establishedAt - session.startedAt),
                                    handshakeRTT: Double(session.info.smoothedRTT) / 1e9))
        }
        for layer in layers {
            guard let definition = (layer as? FramerLayer)?.framerOptions.protocolDefinition ?? (layer as? ProxyLayer)?.handshakeDefinition ?? layer.metadata?.definition else { continue }
            let duration = max(0, layer.readyAt - layer.startedAt)
            handshakes.append(.init(definition: definition, handshakeDuration: duration, handshakeRTT: 0))
        }
        return handshakes
    }

    struct Counters {
        var date: TimeInterval = 0
        var receivedContent: UInt64 = 0, sentContent: UInt64 = 0
        var tcp: tcp_connection_info?
        var receivedBytes: UInt64 = 0, sentBytes: UInt64 = 0
    }

    func counters(_ completion: @escaping (Counters) -> Void) {
        queue.async { [self] in
            var counters = Counters(date: ProcessInfo.processInfo.systemUptime, receivedContent: receivedContent, sentContent: sentContent)
            if let transport {
                counters.receivedBytes = transport.receivedBytes
                counters.sentBytes = transport.sentBytes
                if let transport = transport as? SocketTransport, parameters.transport == .tcp {
                    var info = tcp_connection_info()
                    var length = socklen_t(MemoryLayout<tcp_connection_info>.size)
                    if getsockopt(transport.descriptor, IPPROTO_TCP, TCP_CONNECTION_INFO, &info, &length) == 0 { counters.tcp = info }
                }
            }
            completion(counters)
        }
    }
}

private let FIONREAD_: UInt32 = 0x4004_667f

// MARK: - TLS

private typealias TLSRead = @convention(c) (UnsafeRawPointer, UnsafeMutableRawPointer, UnsafeMutablePointer<Int>) -> Int32
private typealias TLSWrite = @convention(c) (UnsafeRawPointer, UnsafeRawPointer, UnsafeMutablePointer<Int>) -> Int32

@_silgen_name("SSLCreateContext")
private func tlsCreate(_ allocator: CFAllocator?, _ side: Int32, _ type: Int32) -> UnsafeMutableRawPointer?
@_silgen_name("SSLSetIOFuncs")
private func tlsSetIO(_ context: UnsafeMutableRawPointer, _ read: TLSRead, _ write: TLSWrite) -> Int32
@_silgen_name("SSLSetConnection")
private func tlsSetConnection(_ context: UnsafeMutableRawPointer, _ connection: UnsafeRawPointer?) -> Int32
@_silgen_name("SSLHandshake")
private func tlsHandshake(_ context: UnsafeMutableRawPointer) -> Int32
@_silgen_name("SSLWrite")
private func tlsWrite(_ context: UnsafeMutableRawPointer, _ data: UnsafeRawPointer?, _ length: Int, _ processed: UnsafeMutablePointer<Int>) -> Int32
@_silgen_name("SSLRead")
private func tlsRead(_ context: UnsafeMutableRawPointer, _ data: UnsafeMutableRawPointer, _ length: Int, _ processed: UnsafeMutablePointer<Int>) -> Int32
@_silgen_name("_FinchSSLRefusePeer")
private func tlsRefuse(_ context: UnsafeMutableRawPointer)
@_silgen_name("_FinchSSLGetTimeout")
private func tlsTimeout(_ context: UnsafeMutableRawPointer, _ seconds: UnsafeMutablePointer<Double>) -> Bool
@_silgen_name("_FinchSSLEndWriting")
private func tlsEndWriting(_ context: UnsafeMutableRawPointer) -> Int32
@_silgen_name("_FinchSecProtocolOptionsApply")
private func tlsApply(_ options: sec_protocol_options_t, _ context: UnsafeMutableRawPointer, _ serverName: UnsafePointer<CChar>?) -> Int32
@_silgen_name("_FinchSecProtocolOptionsApplyServer")
private func tlsApplyServer(_ options: sec_protocol_options_t, _ context: UnsafeMutableRawPointer) -> Int32
@_silgen_name("_FinchSecProtocolOptionsVerifyPeerAsync")
private func tlsVerify(_ options: sec_protocol_options_t, _ metadata: sec_protocol_metadata_t, _ context: UnsafeMutableRawPointer,
                       _ decided: @escaping @convention(block) (Bool) -> Void) -> Bool
@_silgen_name("_FinchSecProtocolSetResumeHandler")
private func tlsSetResume(_ context: UnsafeMutableRawPointer, _ resume: (@convention(block) () -> Void)?)
@_silgen_name("_FinchSecProtocolMetadataPopulate")
private func tlsPopulate(_ metadata: sec_protocol_metadata_t, _ context: UnsafeMutableRawPointer, _ serverName: UnsafePointer<CChar>?) -> Int32

private let tlsReadBuffer: TLSRead = { connection, data, length in
    Unmanaged<TLSLayer>.fromOpaque(connection).takeUnretainedValue().take(into: data, length)
}
private let tlsWriteBuffer: TLSWrite = { connection, data, length in
    let layer = Unmanaged<TLSLayer>.fromOpaque(connection).takeUnretainedValue()
    layer.core.write(Data(bytes: data, count: length.pointee), complete: false, from: layer)
    return noErr
}

/* TLS, by Secure Transport over buffers: the socket's data in, records out. */
class TLSLayer: ProtocolLayer {
    private let options: NWProtocolTLS.Options
    fileprivate let context: UnsafeMutableRawPointer
    private let tls = NWProtocolTLS.Metadata()
    private var input = Data()
    private var inputEnded = false
    fileprivate var endDelivered = false
    fileprivate private(set) var isDeciding = false
    fileprivate var isFinished = false

    init(core: ConnectionCore, options: NWProtocolTLS.Options, serverName: String? = nil) throws {
        guard let context = tlsCreate(nil, core.isServer ? 0 : 1, core.parameters.transport == .udp ? 1 : 0) else { throw NWError.tls(errSecAllocate) }
        self.options = options
        self.context = context
        super.init(core: core, name: "tls")
        var status = tlsSetIO(context, tlsReadBuffer, tlsWriteBuffer)
        if status == noErr { status = tlsSetConnection(context, Unmanaged.passUnretained(self).toOpaque()) }
        if status == noErr {
            if core.isServer {
                status = tlsApply(options.securityProtocolOptions, context, nil)
                if status == noErr { status = tlsApplyServer(options.securityProtocolOptions, context) }
            } else if let name = serverName ?? core.resolvedHost {
                status = name.withCString { tlsApply(options.securityProtocolOptions, context, $0) }
            } else {
                status = errSSLBadConfiguration
            }
        }
        guard status == noErr else { throw NWError.tls(status) }
        let queue = core.queue
        tlsSetResume(context) { [weak self] in queue.async { self?.resume() } }
    }

    deinit {
        tlsSetResume(context, nil)
        Unmanaged<AnyObject>.fromOpaque(context).release()
    }

    override var metadata: NWProtocolMetadata? { tls }

    fileprivate func take(into data: UnsafeMutableRawPointer, _ length: UnsafeMutablePointer<Int>) -> Int32 {
        let count = min(length.pointee, input.count)
        let wanted = length.pointee
        length.pointee = count
        if count > 0 {
            input.copyBytes(to: UnsafeMutableRawBufferPointer(start: data, count: count), count: count)
            input = count == input.count ? Data() : input.dropFirst(count)
        }
        if count == wanted { return noErr }
        return inputEnded ? errSSLClosedGraceful : errSSLWouldBlock
    }

    private func resume() {
        guard !isFinished else { return }
        step()
        core.settle()
    }

    override func start() { step() }

    fileprivate func step() {
        guard !isReady, !isDeciding, !isFinished else { return }
        let status = tlsHandshake(context)
        switch status {
        case noErr:
            _ = tlsPopulate(tls.securityProtocolMetadata, context, nil)
            markReady()
            if !isFinished { drain() }
        case errSSLWouldBlock:
            break
        case errSSLPeerAuthCompleted:
            _ = tlsPopulate(tls.securityProtocolMetadata, context, nil)
            isDeciding = true
            let queue = core.queue
            let asked = tlsVerify(options.securityProtocolOptions, tls.securityProtocolMetadata, context) { [weak self] accepted in
                queue.async {
                    guard let self, !self.isFinished, self.isDeciding else { return }
                    self.isDeciding = false
                    if !accepted { tlsRefuse(self.context) }
                    self.resume()
                }
            }
            if !asked {
                isDeciding = false
                /* (a client that needn't give a certificate gave none) */
                if core.isServer { step() } else { core.fail(.tls(errSSLBadCert)) }
            }
        default:
            /* (as Apple's: whatever was wrong with the certificate, it's a bad certificate) */
            let judgements = [errSSLXCertChainInvalid, errSSLUnknownRootCert, errSSLNoRootCert, errSSLCertExpired, errSSLCertNotYetValid, errSSLHostNameMismatch]
            if judgements.contains(status) { return core.fail(.tls(errSSLBadCert)) }
            /* (and the other side's bad_certificate and certificate_unknown go by these names) */
            core.fail(.tls(status == errSSLPeerBadCert ? errSSLBadCert : status == errSSLPeerCertUnknown ? errSSLPeerBadCert : status))
        }
    }

    override func receive(_ data: Data, complete: Bool) {
        input.append(data)
        if isReady { drain() } else { step() }
    }

    override func receiveEnd() {
        inputEnded = true
        if isReady { drain() } else { step() }
    }

    fileprivate func drain() {
        while !isFinished, !endDelivered {
            var processed = 0
            var chunk = Data(count: 32_768)
            let status = chunk.withUnsafeMutableBytes { tlsRead(context, $0.baseAddress!, $0.count, &processed) }
            if processed > 0 { core.deliver(chunk.prefix(processed), context: streamContext, complete: false, from: self) }
            if status == noErr { continue }
            if status == errSSLWouldBlock { break }
            /* (a stream that ends without TLS's own goodbye still just ends) */
            if status == errSSLClosedGraceful || (inputEnded && (status == errSSLClosedAbort || status == errSSLClosedNoNotify)) {
                endDelivered = true
                core.deliverEnd(from: self)
            } else {
                core.fail(.tls(status))
            }
            break
        }
    }

    override func send(_ data: Data, context: NWConnection.ContentContext, complete: Bool) throws {
        guard !data.isEmpty else { return }
        var processed = 0
        let status = data.withUnsafeBytes { tlsWrite(self.context, $0.baseAddress, $0.count, &processed) }
        guard status == noErr else { throw NWError.tls(status) }
    }

    override func sendEnd() {
        _ = tlsEndWriting(context)
        super.sendEnd()
    }
    override func stop(_ done: @escaping () -> Void) {
        _ = tlsEndWriting(context)
        done()
    }
    override func finish(_ error: NWError?) { isFinished = true }
}

/* DTLS: every datagram is taken by itself, and every message is a record in a datagram of its own.
   What the handshake loses is sent again. */
final class DTLSLayer: TLSLayer {
    static let largestMessage = 16_384
    /* (more than one while the app judges a certificate) */
    private var datagrams: ArraySlice<Data> = []
    private var timer: DispatchSourceTimer?
    private lazy var messageContext = NWConnection.ContentContext(identifier: core.isByName ? "endpoint_flow" : name, priority: 0, isFinal: false,
                                                                  metadata: metadata.map { [$0] } ?? [])

    deinit { timer?.cancel() }

    override var deliversMessages: Bool { true }

    override fileprivate func take(into data: UnsafeMutableRawPointer, _ length: UnsafeMutablePointer<Int>) -> Int32 {
        guard let next = datagrams.popFirst() else {
            length.pointee = 0
            return errSSLWouldBlock
        }
        let count = min(length.pointee, next.count)
        next.copyBytes(to: UnsafeMutableRawBufferPointer(start: data, count: length.pointee), count: count)
        length.pointee = count
        return noErr
    }

    override fileprivate func step() {
        super.step()
        schedule()
    }

    private func schedule() {
        timer?.cancel()
        timer = nil
        var seconds = 0.0
        /* (while the app judges, the handshake goes no further, whatever the time) */
        guard !isReady, !isDeciding, !isFinished, tlsTimeout(context, &seconds) else { return }
        let timer = DispatchSource.makeTimerSource(queue: core.queue)
        timer.schedule(deadline: .now() + max(seconds, 0.001))
        timer.setEventHandler { [weak self] in
            guard let self, !self.isFinished else { return }
            self.step()
            self.core.settle()
        }
        self.timer = timer
        timer.resume()
    }

    override func receive(_ data: Data, complete: Bool) {
        guard !data.isEmpty, datagrams.count < 64 else { return }
        datagrams.append(data)
        if isReady { drain() } else { step() }
    }

    override fileprivate func drain() {
        while !isFinished, !endDelivered {
            var processed = 0
            var message = Data(count: Self.largestMessage)
            let status = message.withUnsafeMutableBytes { tlsRead(context, $0.baseAddress!, $0.count, &processed) }
            if status == noErr {
                core.deliver(message.prefix(processed), context: messageContext, complete: true, from: self)
            } else if status == errSSLClosedGraceful {
                endDelivered = true
                core.deliverEnd(from: self)
            } else if status != errSSLWouldBlock {
                core.fail(.tls(status))
            } else {
                return
            }
        }
    }

    override func send(_ data: Data, context: NWConnection.ContentContext, complete: Bool) throws {
        guard complete else { throw networkError(ENOTSUP) }
        guard data.count <= Self.largestMessage else { throw networkError(EMSGSIZE) }
        try super.send(data, context: context, complete: complete)
    }

    override func finish(_ error: NWError?) {
        super.finish(error)
        timer?.cancel()
        timer = nil
    }
}
