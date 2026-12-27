// SPDX-License-Identifier: MIT OR Apache-2.0
// QUIC connections: Security's engine (userland/Security/SecQUIC_Finch.h) on a UDP socket. A
// session is one QUIC connection. Its streams, and its datagrams, are flows, which NWConnections
// use as they use sockets. Everything of a session, its flows and their connections happens on the
// session's queue.
import Darwin
import Dispatch
import Foundation
import Security

// MARK: - The engine

private typealias Engine = OpaquePointer

private struct EngineEvent {
    var type: UInt64 = 0
    var stream: Int64 = 0
    var code: UInt64 = 0
    var flag: UInt64 = 0
    var data: UnsafePointer<UInt8>?
    var length: UInt64 = 0
}

struct QUICInfo {
    var remoteIdleTimeout: UInt64 = 0
    var streamsLeftBidirectional: UInt64 = 0, streamsLeftUnidirectional: UInt64 = 0
    var usableDatagram: UInt64 = 0
    var smoothedRTT: UInt64 = 0, minimumRTT: UInt64 = 0, varianceRTT: UInt64 = 0
    var packetsSent: UInt64 = 0, packetsReceived: UInt64 = 0, bytesSent: UInt64 = 0, bytesReceived: UInt64 = 0, bytesLost: UInt64 = 0
    var closePeriod: UInt64 = 0
    var maximumPacket: UInt64 = 0
}

@_silgen_name("_FinchQUICCreateClient")
private func engineClient(_ options: sec_protocol_options_t, _ serverName: UnsafePointer<CChar>?, _ alpn: CFArray?, _ settings: UnsafePointer<UInt64>,
                          _ local: UnsafePointer<sockaddr_storage>, _ remote: UnsafePointer<sockaddr_storage>, _ status: UnsafeMutablePointer<Int32>) -> Engine?
@_silgen_name("_FinchQUICPacketID")
private func enginePacketID(_ packet: UnsafePointer<UInt8>, _ length: Int, _ identifier: UnsafeMutablePointer<UInt8>, _ identifierLength: UnsafeMutablePointer<Int>) -> Bool
@_silgen_name("_FinchQUICServerTakes")
private func engineTakes(_ packet: UnsafePointer<UInt8>, _ length: Int, _ remote: UnsafePointer<sockaddr_storage>, _ retry: Bool,
                         _ reply: UnsafeMutablePointer<UInt8>, _ capacity: Int, _ replyLength: UnsafeMutablePointer<Int>) -> Int32
@_silgen_name("_FinchQUICCreateServer")
private func engineServer(_ options: sec_protocol_options_t, _ alpn: CFArray?, _ settings: UnsafePointer<UInt64>, _ local: UnsafePointer<sockaddr_storage>,
                          _ remote: UnsafePointer<sockaddr_storage>, _ packet: UnsafePointer<UInt8>, _ length: Int, _ status: UnsafeMutablePointer<Int32>) -> Engine?
@_silgen_name("_FinchQUICFree") private func engineFree(_ engine: Engine)
@_silgen_name("_FinchQUICReceive")
private func engineReceive(_ engine: Engine, _ packet: UnsafePointer<UInt8>?, _ length: Int, _ local: UnsafePointer<sockaddr_storage>?, _ remote: UnsafePointer<sockaddr_storage>?)
@_silgen_name("_FinchQUICRefused") private func engineRefused(_ engine: Engine) -> Int32
@_silgen_name("_FinchQUICNextEvent") private func engineNextEvent(_ engine: Engine, _ event: UnsafeMutablePointer<EngineEvent>) -> Bool
@_silgen_name("_FinchQUICSend")
private func engineSend(_ engine: Engine, _ packet: UnsafeMutablePointer<UInt8>, _ capacity: Int, _ local: UnsafeMutablePointer<sockaddr_storage>,
                        _ remote: UnsafeMutablePointer<sockaddr_storage>) -> Int
@_silgen_name("_FinchQUICTimeout") private func engineTimeout(_ engine: Engine) -> UInt64
@_silgen_name("_FinchQUICTimerFired") private func engineTimerFired(_ engine: Engine)
@_silgen_name("_FinchQUICGetTLS") private func engineTLS(_ engine: Engine) -> UnsafeMutableRawPointer
@_silgen_name("_FinchQUICAnswer") private func engineAnswer(_ engine: Engine, _ accepted: Bool)
@_silgen_name("_FinchQUICResume") private func engineResume(_ engine: Engine)
@_silgen_name("_FinchQUICOpenStream") private func engineOpenStream(_ engine: Engine, _ unidirectional: Bool) -> Int64
@_silgen_name("_FinchQUICWrite") private func engineWrite(_ engine: Engine, _ stream: Int64, _ data: UnsafeRawPointer?, _ length: Int, _ end: Bool) -> Bool
@_silgen_name("_FinchQUICWritten") private func engineWritten(_ engine: Engine, _ stream: Int64) -> UInt64
@_silgen_name("_FinchQUICSettled") private func engineSettled(_ engine: Engine) -> Bool
@_silgen_name("_FinchQUICConsumed") private func engineConsumed(_ engine: Engine, _ stream: Int64, _ length: Int)
@_silgen_name("_FinchQUICResetStream") private func engineResetStream(_ engine: Engine, _ stream: Int64, _ code: UInt64)
@_silgen_name("_FinchQUICStopStream") private func engineStopStream(_ engine: Engine, _ stream: Int64, _ code: UInt64)
@_silgen_name("_FinchQUICSendDatagram") private func engineSendDatagram(_ engine: Engine, _ data: UnsafeRawPointer?, _ length: Int) -> Bool
@_silgen_name("_FinchQUICSetKeepAlive") private func engineSetKeepAlive(_ engine: Engine, _ milliseconds: UInt64)
@_silgen_name("_FinchQUICAllowStreams") private func engineAllowStreams(_ engine: Engine, _ unidirectional: Bool, _ more: UInt64)
@_silgen_name("_FinchQUICClose") private func engineClose(_ engine: Engine, _ application: Bool, _ code: UInt64, _ reason: UnsafePointer<CChar>?)
@_silgen_name("_FinchQUICGetInfo") private func engineInfo(_ engine: Engine, _ info: UnsafeMutablePointer<QUICInfo>)

@_silgen_name("_FinchSecProtocolOptionsVerifyPeerAsync")
private func tlsVerify(_ options: sec_protocol_options_t, _ metadata: sec_protocol_metadata_t, _ context: UnsafeMutableRawPointer,
                       _ decided: @escaping @convention(block) (Bool) -> Void) -> Bool
@_silgen_name("_FinchSecProtocolSetResumeHandler")
private func tlsSetResume(_ context: UnsafeMutableRawPointer, _ resume: (@convention(block) () -> Void)?)
@_silgen_name("_FinchSecProtocolMetadataPopulate")
private func tlsPopulate(_ metadata: sec_protocol_metadata_t, _ context: UnsafeMutableRawPointer, _ serverName: UnsafePointer<CChar>?) -> Int32

@_silgen_name("finch_network_udp_prepare")
private func udpPrepare(_ descriptor: Int32, _ family: Int32)
@_silgen_name("finch_network_udp_receive")
private func udpReceive(_ descriptor: Int32, _ data: UnsafeMutablePointer<UInt8>, _ capacity: Int, _ remote: UnsafeMutablePointer<sockaddr_storage>,
                        _ local: UnsafeMutablePointer<sockaddr_storage>) -> Int
@_silgen_name("finch_network_udp_send")
private func udpSend(_ descriptor: Int32, _ data: UnsafePointer<UInt8>, _ length: Int, _ remote: UnsafePointer<sockaddr_storage>, _ local: UnsafePointer<sockaddr_storage>?) -> Int

private let packetCapacity = 65_536

extension NWProtocolQUIC.Options {
    /* What was asked for, or what Apple's gives when nothing was, in the engine's order. */
    fileprivate var engineSettings: [UInt64] {
        func value(_ asked: Int?, _ usual: UInt64) -> UInt64 { asked.map { UInt64(max(0, $0)) } ?? usual }
        return [idleTimeout == Int(UInt32.max) ? 30_000 : UInt64(max(0, idleTimeout)),
                value(limits.initialMaxData, 4 << 20),
                value(limits.initialMaxStreamDataBidirectionalLocal, 1 << 20), value(limits.initialMaxStreamDataBidirectionalRemote, 1 << 20),
                value(limits.initialMaxStreamDataUnidirectional, 1 << 20),
                value(limits.initialMaxStreamsBidirectional, 8), value(limits.initialMaxStreamsUnidirectional, 8),
                UInt64(max(0, maxUDPPayloadSize)), UInt64(max(0, maxDatagramFrameSize))]
    }
    fileprivate var protocolNames: CFArray? { alpn.isEmpty ? nil : alpn as CFArray }
}

// MARK: - A listener's socket

/* One UDP socket for all of a listener's connections, told apart by the connection IDs in their
   packets. It stays open for them when the listener is cancelled. */
final class QUICPort: @unchecked Sendable {
    let descriptor: Int32
    private let bound: sockaddr_storage
    private let queue = DispatchQueue(label: "com.finch.network.quic.port")
    private let options: NWProtocolQUIC.Options
    private let source: DispatchSourceRead
    private let lock = NSLock()
    private var sessions: [Data: QUICSession] = [:]
    private var count = 0
    private var handshaking = 0
    /* Whether another connection from this address may be made; nil once the listener has gone. */
    private var admits: ((sockaddr_storage) -> Bool)?
    private var arrived: ((QUICSession) -> Void)?

    /* (past this many unfinished handshakes, clients show that their address is theirs first) */
    private static let handshakesBeforeRetry = 64

    init(descriptor: Int32, options: NWProtocolQUIC.Options, admits: @escaping (sockaddr_storage) -> Bool, arrived: @escaping (QUICSession) -> Void) {
        self.descriptor = descriptor
        self.options = options
        self.admits = admits
        self.arrived = arrived
        bound = quicSocketName(descriptor)
        udpPrepare(descriptor, Int32(bound.ss_family))
        source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { [unowned self] in read() }
        source.setCancelHandler { [descriptor] in Darwin.close(descriptor) }
        source.resume()
    }

    func close() {
        let isIdle = lock.withLock { () -> Bool in
            defer { admits = nil; arrived = nil }
            return admits != nil && count == 0
        }
        if isIdle { source.cancel() }
    }

    fileprivate func add(_ identifier: Data, for session: QUICSession) { lock.withLock { sessions[identifier] = session } }
    fileprivate func remove(_ identifier: Data) { lock.withLock { _ = sessions.removeValue(forKey: identifier) } }
    fileprivate func handshakeEnded() { lock.withLock { handshaking -= 1 } }
    fileprivate func ended(_ identifiers: Set<Data>) {
        let isLast = lock.withLock { () -> Bool in
            identifiers.forEach { sessions.removeValue(forKey: $0) }
            count -= 1
            return count == 0 && admits == nil
        }
        if isLast { source.cancel() }
    }

    private func read() {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: packetCapacity) { buffer in
            let packet = buffer.baseAddress!
            for _ in 0..<64 {
                var remote = sockaddr_storage(), local = bound
                let length = udpReceive(descriptor, packet, buffer.count, &remote, &local)
                if length < 0 {
                    if errno == EINTR || errno == ECONNREFUSED { continue }
                    return
                }
                handle(packet, length, remote, local)
            }
        }
    }

    private func handle(_ packet: UnsafePointer<UInt8>, _ length: Int, _ remote: sockaddr_storage, _ local: sockaddr_storage) {
        var identifier = [UInt8](repeating: 0, count: 20), identifierLength = 0
        guard length > 0, enginePacketID(packet, length, &identifier, &identifierLength) else { return }
        let key = Data(identifier.prefix(identifierLength))
        let (known, admits, retries) = lock.withLock { (sessions[key], self.admits, handshaking >= Self.handshakesBeforeRetry) }
        if let known { return known.arrive(Data(bytes: packet, count: length), from: remote, to: local) }
        var remote = remote, local = local
        var reply = [UInt8](repeating: 0, count: 1500), replyLength = 0
        let takes = engineTakes(packet, length, &remote, retries, &reply, reply.count, &replyLength)
        if replyLength > 0 { _ = udpSend(descriptor, reply, replyLength, &remote, &local) }
        guard takes != 0, let admits else { return }
        guard let session = QUICSession(port: self, options: options, packet: packet, length: length, local: local, remote: remote) else { return }
        let refused = session.takeFirst(packet, length)
        if refused != 0 {
            /* (nobody's connection; the app hears nothing of it) */
            if refused == 2 { _ = engineTakes(packet, length, &remote, true, &reply, reply.count, &replyLength) }
            if refused == 2, replyLength > 0 { _ = udpSend(descriptor, reply, replyLength, &remote, &local) }
            return
        }
        guard admits(remote) else { return session.abandon() }
        let arrived = lock.withLock { () -> ((QUICSession) -> Void)? in
            count += 1
            handshaking += 1
            return self.arrived
        }
        session.begin()
        arrived?(session)
    }
}

private func quicSocketName(_ descriptor: Int32) -> sockaddr_storage {
    var address = sockaddr_storage()
    var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
    _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) } }
    return address
}

// MARK: - A connection

final class QUICSession: @unchecked Sendable {
    let queue: DispatchQueue
    let isServer: Bool
    let options: NWProtocolQUIC.Options
    private(set) var localEndpoint: NWEndpoint?
    private(set) var remoteEndpoint: NWEndpoint?

    private var engine: Engine?
    private let port: QUICPort?             // a server's
    private var descriptor: Int32 = -1      // a client's
    private var carrier: RelayTunnel?       // a client's through a relay, instead
    private var source: DispatchSourceRead?
    private var local = sockaddr_storage(), remote = sockaddr_storage()
    private var timer: DispatchSourceTimer?
    private var identifiers: Set<Data> = []
    private var keepSelf: QUICSession?      // until it's over

    private enum Phase { case handshaking, connected, ended(NWError) }
    private var phase = Phase.handshaking
    private var isPumping = false, pumpsAgain = false
    private var isIgnoring = false          // closed here: only the peer is still to be told
    private var closing: (code: UInt64, reason: String?, since: UInt64)?
    private var settled: [(NWError?) -> Void] = []
    private var flows: [Int64: QUICFlow] = [:]
    private var waitingToOpen: [QUICFlow] = []
    private(set) weak var datagramFlow: QUICFlow?
    private var earlyDatagrams: [Data] = []
    private var unclaimed: [QUICFlow] = []
    private var isHeld = true
    private var replaceable: Set<Int64> = []
    private var openedBidirectional: UInt64 = 0, openedUnidirectional: UInt64 = 0
    private var arrivals = 0
    private let arrivalLock = NSLock()

    let tls = NWProtocolTLS.Metadata()
    private(set) var negotiatedALPN: String?
    private(set) var establishedAt: TimeInterval = 0
    let startedAt = ProcessInfo.processInfo.systemUptime
    /* Set by the app for the peer, or by the peer. */
    var applicationError: NWProtocolQUIC.ApplicationError?
    private(set) var keepAlive = NWProtocolQUIC.Metadata.KeepAliveBehavior.off
    private var allowedBidirectional = 0, allowedUnidirectional = 0

    /* The peer's streams, as they open; kept until someone asks. */
    var onStream: ((QUICFlow) -> Void)? {
        didSet {
            guard let onStream else { return }
            let waiting = unclaimed
            unclaimed = []
            waiting.forEach(onStream)
        }
    }
    /* Datagrams that no flow takes. */
    var onDatagram: ((Data) -> Void)? {
        didSet {
            guard let onDatagram else { return }
            let waiting = earlyDatagrams
            earlyDatagrams = []
            waiting.forEach(onDatagram)
        }
    }

    private static let onQueue = DispatchSpecificKey<ObjectIdentifier>()

    /* A client on a connected UDP socket, which becomes the session's. */
    init(descriptor: Int32, options: NWProtocolQUIC.Options, serverName: String?, queue: DispatchQueue) throws {
        self.queue = queue
        self.options = options
        isServer = false
        port = nil
        self.descriptor = descriptor
        local = quicSocketName(descriptor)
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        _ = withUnsafeMutablePointer(to: &remote) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(descriptor, $0, &length) } }
        udpPrepare(descriptor, Int32(remote.ss_family))
        var status: Int32 = 0
        engine = engineClient(options.securityProtocolOptions, serverName, options.protocolNames, options.engineSettings, &local, &remote, &status)
        guard engine != nil else {
            Darwin.close(descriptor)
            throw NWError.tls(status)
        }
        setUp()
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { [weak self] in self?.read() }
        source.setCancelHandler { Darwin.close(descriptor) }
        self.source = source
        source.resume()
    }

    /* A client through a relay, whose tunnel takes its packets and becomes the session's. */
    init(carrier: RelayTunnel, options: NWProtocolQUIC.Options, serverName: String?, queue: DispatchQueue) throws {
        self.queue = queue
        self.options = options
        isServer = false
        port = nil
        /* (there's one path, whatever it's called) */
        for (address, number) in [(\QUICSession.local, UInt16(1)), (\QUICSession.remote, UInt16(2))] {
            var name = sockaddr_in()
            name.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            name.sin_family = sa_family_t(AF_INET)
            name.sin_port = number.bigEndian
            name.sin_addr.s_addr = UInt32(0x7f00_0001).bigEndian
            withUnsafeMutableBytes(of: &self[keyPath: address]) { bytes in withUnsafeBytes(of: name) { bytes.copyMemory(from: $0) } }
        }
        /* (packets that fit in a packet of the relay's, or else the least there can be, in its stream) */
        var settings = options.engineSettings, status: Int32 = 0
        settings[7] = min(settings[7], UInt64(max(1200, carrier.datagramCapacity)))
        engine = engineClient(options.securityProtocolOptions, serverName, options.protocolNames, settings, &local, &remote, &status)
        guard engine != nil else { throw NWError.tls(status) }
        self.carrier = carrier
        setUp()
        localEndpoint = carrier.localEndpoint
        remoteEndpoint = carrier.remoteEndpoint
        carrier.onRead = { [weak self] packet in
            guard let self, let engine = self.engine else { return }
            engineReceive(engine, packet.bindMemory(to: UInt8.self).baseAddress, packet.count, nil, nil)
            self.pumpSoon()
        }
        carrier.onError = { [weak self] code, _ in
            self?.end(networkError(code))
            self?.discard()
        }
        carrier.startReading()
    }
    private var pumpIsDue = false
    /* (once for all the packets that came together) */
    private func pumpSoon() {
        guard !pumpIsDue else { return }
        pumpIsDue = true
        queue.async { [weak self] in
            self?.pumpIsDue = false
            self?.pump()
        }
    }

    fileprivate init?(port: QUICPort, options: NWProtocolQUIC.Options, packet: UnsafePointer<UInt8>, length: Int, local: sockaddr_storage, remote: sockaddr_storage) {
        queue = DispatchQueue(label: "com.finch.network.quic")
        self.options = options
        isServer = true
        self.port = port
        self.local = local
        self.remote = remote
        var status: Int32 = 0
        engine = engineServer(options.securityProtocolOptions, options.protocolNames, options.engineSettings, &self.local, &self.remote, packet, length, &status)
        guard engine != nil else { return nil }
        setUp()
    }

    private func setUp() {
        Self.mark(queue)
        localEndpoint = networkEndpoint(for: local)
        remoteEndpoint = networkEndpoint(for: remote)
        let settings = options.engineSettings
        allowedBidirectional = Int(clamping: settings[5])
        allowedUnidirectional = Int(clamping: settings[6])
        keepSelf = self
        let queue = queue
        tlsSetResume(engineTLS(engine!)) { [weak self] in
            queue.async {
                guard let self, let engine = self.engine else { return }
                engineResume(engine)
                self.pump()
            }
        }
    }

    deinit { if let engine { engineFree(engine) } }

    static func mark(_ queue: DispatchQueue) { queue.setSpecific(key: onQueue, value: ObjectIdentifier(queue)) }
    static func isOn(_ queue: DispatchQueue) -> Bool { DispatchQueue.getSpecific(key: onQueue) == ObjectIdentifier(queue) }
    /* (the session's queue never blocks) */
    func sync<T>(_ body: () -> T) -> T { Self.isOn(queue) ? body() : queue.sync(execute: body) }

    // MARK: Packets

    /* A server's first packet; what's wrong with it, if anything (_FinchQUICRefused). */
    fileprivate func takeFirst(_ packet: UnsafePointer<UInt8>, _ length: Int) -> Int32 {
        let refused = queue.sync { () -> Int32 in
            guard let engine else { return 1 }
            engineReceive(engine, packet, length, &local, &remote)
            return engineRefused(engine)
        }
        if refused != 0 { abandon() }
        return refused
    }
    /* One the port hasn't counted, and nobody has heard of. */
    fileprivate func abandon() {
        queue.sync {
            if let engine { tlsSetResume(engineTLS(engine), nil) }
            keepSelf = nil
        }
    }
    /* A client's first packets, or the server's answer. */
    func begin() {
        guard isServer else { return pump() }
        /* (its connection IDs are the port's to know before another packet comes) */
        queue.sync { pump() }
    }

    fileprivate func arrive(_ packet: Data, from remote: sockaddr_storage, to local: sockaddr_storage) {
        /* (a session that can't keep up loses packets, as a full socket would) */
        let takes = arrivalLock.withLock { () -> Bool in
            guard arrivals < 4096 else { return false }
            arrivals += 1
            return true
        }
        guard takes else { return }
        queue.async { [self] in
            let left = arrivalLock.withLock { () -> Int in
                arrivals -= 1
                return arrivals
            }
            guard let engine else { return }
            var remote = remote, local = local
            packet.withUnsafeBytes { engineReceive(engine, $0.bindMemory(to: UInt8.self).baseAddress, $0.count, &local, &remote) }
            if left == 0 { pump() } else { takeEvents() }
        }
    }

    private func read() {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: packetCapacity) { buffer in
            for _ in 0..<64 {
                guard let engine else { return }
                let length = recv(descriptor, buffer.baseAddress, buffer.count, 0)
                if length < 0 {
                    let code = errno
                    if code == EINTR { continue }
                    if code != EAGAIN { socketFailed(code) }
                    break
                }
                engineReceive(engine, buffer.baseAddress, length, nil, nil)
            }
        }
        pump()
    }

    /* (nothing vouches for an ICMP message, so it only ends a connection that hasn't begun) */
    private func socketFailed(_ code: Int32) {
        guard case .handshaking = phase else { return }
        end(networkError(code))
        discard()
    }

    private func send() {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: packetCapacity) { buffer in
            while let engine {
                var from = sockaddr_storage(), to = sockaddr_storage()
                let length = engineSend(engine, buffer.baseAddress!, buffer.count, &from, &to)
                guard length > 0 else {
                    carrier?.flush()
                    return
                }
                /* (one that can't be sent is lost, and goes again as lost packets do) */
                if let carrier { carrier.write(Data(bytes: buffer.baseAddress!, count: length)) }
                else if let port { _ = udpSend(port.descriptor, buffer.baseAddress!, length, &to, &from) }
                else if Darwin.send(descriptor, buffer.baseAddress, length, 0) < 0, errno == ECONNREFUSED || errno == ENETUNREACH || errno == EHOSTUNREACH {
                    socketFailed(errno)
                }
            }
        }
    }

    /* Reads the engine's events, writes its packets, and waits for its clock. */
    func pump() {
        guard !isPumping else {
            pumpsAgain = true
            return
        }
        isPumping = true
        repeat {
            pumpsAgain = false
            takeEvents()
            closeIfSettled()
            send()
            takeEvents()
            flows.values.forEach { $0.reportWritten() }
            datagramFlow?.reportWritten()
        } while pumpsAgain
        isPumping = false
        schedule()
    }

    private func schedule() {
        guard let engine else { return }
        var wait = engineTimeout(engine)
        if closing != nil { wait = min(wait, 20_000_000) }
        if timer == nil {
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
            timer.setEventHandler { [weak self] in
                guard let self, let engine = self.engine else { return }
                if case .ended = self.phase, self.closing == nil { return self.discard() }
                engineTimerFired(engine)
                self.pump()
            }
            self.timer = timer
            timer.schedule(deadline: .distantFuture)
            timer.resume()
        }
        if case .ended = phase, closing == nil { return }
        timer?.schedule(deadline: wait == .max ? .distantFuture : .now() + .nanoseconds(Int(min(wait, 1 << 60))), leeway: .microseconds(100))
    }

    // MARK: Events

    private func takeEvents() {
        while let engine {
            var event = EngineEvent()
            guard engineNextEvent(engine, &event) else { return }
            let data = event.length > 0 ? Data(bytes: event.data!, count: Int(event.length)) : Data()
            switch event.type {
            case 1: connected()
            case 2: verify()
            case 3: opened(event.stream)
            case 4: flows[event.stream]?.arrived(data, isEnd: event.flag != 0)
            case 5: flows[event.stream]?.wasReset(event.code)
            case 6: flows[event.stream]?.wasStopped(event.code)
            case 7:
                flows[event.stream]?.isOver = true
                if replaceable.remove(event.stream) != nil { replace(event.stream) }
            case 8: openWaiting()
            case 9: datagram(data)
            case 10:
                identifiers.insert(data)
                port?.add(data, for: self)
            case 11:
                identifiers.remove(data)
                port?.remove(data)
            case 12: closed(how: event.flag, code: event.code, reason: String(decoding: data, as: UTF8.self))
            default: break
            }
        }
    }

    private func verify() {
        guard let engine else { return }
        let context = engineTLS(engine), queue = queue
        _ = tlsPopulate(tls.securityProtocolMetadata, context, nil)
        let asked = tlsVerify(options.securityProtocolOptions, tls.securityProtocolMetadata, context) { [weak self] accepted in
            queue.async {
                guard let self, let engine = self.engine else { return }
                engineAnswer(engine, accepted)
                self.pump()
            }
        }
        /* (a client that needn't give a certificate gave none) */
        if !asked { engineAnswer(engine, isServer) }
    }

    private func connected() {
        guard case .handshaking = phase, let engine else { return }
        phase = .connected
        port?.handshakeEnded()
        establishedAt = ProcessInfo.processInfo.systemUptime
        _ = tlsPopulate(tls.securityProtocolMetadata, engineTLS(engine), nil)
        if let name = sec_protocol_metadata_copy_negotiated_protocol(tls.securityProtocolMetadata) {
            negotiatedALPN = String(cString: name)
            free(UnsafeMutableRawPointer(mutating: name))
        }
        applyKeepAlive()
        let waiting = settled
        settled = []
        waiting.forEach { $0(nil) }
    }

    private func opened(_ stream: Int64) {
        guard !isIgnoring else { return }
        let flow = QUICFlow(session: self, inbound: stream)
        flows[stream] = flow
        if let onStream { onStream(flow) } else { unclaimed.append(flow) }
    }

    private func datagram(_ data: Data) {
        if let datagramFlow { datagramFlow.arrived(data, isEnd: false) }
        else if let onDatagram { onDatagram(data) }
        else if earlyDatagrams.count < 64 { earlyDatagrams.append(data) }
    }

    private func closed(how: UInt64, code: UInt64, reason: String) {
        var error = networkError(ENOTCONN)
        switch how {
        case 1:
            applicationError = .init(code: code, reason: reason)
        case 3: error = networkError(ECONNABORTED)
        case 4:
            /* (as Apple's: whatever was wrong with a certificate, it's a bad certificate, and
               anything else wrong with the handshake ends it here) */
            let judgements = [errSSLBadCert, errSSLXCertChainInvalid, errSSLUnknownRootCert, errSSLNoRootCert, errSSLCertExpired,
                              errSSLCertNotYetValid, errSSLHostNameMismatch]
            error = judgements.contains(Int32(truncatingIfNeeded: code)) ? .tls(errSSLBadCert) : networkError(ECONNABORTED)
        case 5: error = networkError(ETIMEDOUT)
        case 6: error = networkError(ECONNRESET)
        case 7: error = networkError(EPROTONOSUPPORT)
        default: break
        }
        end(error)
        linger()
    }

    /* Nothing more comes to the app. */
    private func end(_ error: NWError) {
        if case .ended = phase { return }
        if case .handshaking = phase { port?.handshakeEnded() }
        phase = .ended(error)
        closing = nil
        let waiting = settled, over = Array(flows.values) + waitingToOpen + (datagramFlow.map { [$0] } ?? [])
        settled = []
        flows = [:]
        waitingToOpen = []
        unclaimed = []
        waiting.forEach { $0(error) }
        over.sorted { $0.identifier < $1.identifier }.forEach { $0.sessionEnded(error) }
        let ended = endHandlers
        endHandlers = []
        ended.forEach { $0(error) }
        onStream = nil
        onDatagram = nil
    }
    private var endHandlers: [(NWError) -> Void] = []
    func whenEnded(_ call: @escaping (NWError) -> Void) {
        if let error { call(error) } else { endHandlers.append(call) }
    }

    /* Stays a little while to answer packets that crossed the end (RFC 9000, 10.2). */
    private func linger() {
        guard let engine else { return }
        var info = QUICInfo()
        engineInfo(engine, &info)
        schedule()
        timer?.schedule(deadline: .now() + .nanoseconds(Int(clamping: min(max(info.closePeriod, 10_000_000), 3_000_000_000))))
    }

    private func discard() {
        guard let engine else { return }
        tlsSetResume(engineTLS(engine), nil)
        self.engine = nil
        engineFree(engine)
        timer?.cancel()
        timer = nil
        source?.cancel()
        source = nil
        carrier?.close()
        carrier = nil
        port?.ended(identifiers)
        identifiers = []
        keepSelf = nil
    }

    // MARK: What flows and connections do

    var error: NWError? { if case let .ended(error) = phase { return error } else { return nil } }

    func whenSettled(_ call: @escaping (NWError?) -> Void) {
        switch phase {
        case .handshaking: settled.append(call)
        case .connected: call(nil)
        case let .ended(error): call(error)
        }
    }

    /* The connection for the whole is done with it: it ends with the last of the streams' connections. */
    func release() {
        isHeld = false
        closeIfUnused()
    }
    private func closeIfUnused() {
        guard !isHeld, waitingToOpen.isEmpty, datagramFlow?.isInUse != true, !flows.values.contains(where: \.isInUse) else { return }
        close()
    }

    /* Ends the connection, once the peer has what was sent on streams that ended (a lost packet
       is still sent again), or in two seconds. */
    func close() {
        guard closing == nil, let engine else { return }
        if case .ended = phase { return }
        let error = applicationError ?? .init(code: 0)
        if case .handshaking = phase {
            engineClose(engine, true, 0, nil)
        } else {
            isIgnoring = true
            closing = (error.code == .max ? 0 : error.code, error.reason, DispatchTime.now().uptimeNanoseconds)
        }
        pump()
    }

    private func closeIfSettled() {
        guard let (code, reason, since) = closing, let engine else { return }
        guard engineSettled(engine) || DispatchTime.now().uptimeNanoseconds - since > 2_000_000_000 else { return }
        send()      // (what else was to be said, such as a stream's reset)
        closing = nil
        engineClose(engine, true, code, reason)
        takeEvents()
    }

    func open(_ flow: QUICFlow) {
        guard engine != nil, !isIgnoring else { return flow.opened(networkError(ENETDOWN)) }
        waitingToOpen.append(flow)
        openWaiting()
    }

    /* (in turn: each kind waits for the peer to allow another) */
    private func openWaiting() {
        guard let engine else { return }
        var opened: [QUICFlow] = [], blocked = Set<Bool>()
        waitingToOpen.removeAll { flow in
            guard !blocked.contains(flow.isUnidirectional) else { return false }
            let stream = engineOpenStream(engine, flow.isUnidirectional)
            guard stream >= 0 else {
                blocked.insert(flow.isUnidirectional)
                return false
            }
            if flow.isUnidirectional { openedUnidirectional += 1 } else { openedBidirectional += 1 }
            flow.identifier = stream
            flows[stream] = flow
            opened.append(flow)
            return true
        }
        opened.forEach { $0.opened(nil) }
    }

    func use(datagrams flow: QUICFlow) {
        datagramFlow = flow
        let waiting = earlyDatagrams
        earlyDatagrams = []
        waiting.forEach { flow.arrived($0, isEnd: false) }
    }

    func write(_ data: Data, to stream: Int64, isEnd: Bool) -> Bool {
        guard let engine else { return false }
        return data.withUnsafeBytes { engineWrite(engine, stream, $0.baseAddress, $0.count, isEnd) }
    }
    func written(_ stream: Int64) -> UInt64 { engine.map { engineWritten($0, stream) } ?? .max }
    func consumed(_ count: Int, of stream: Int64) {
        guard let engine, count > 0 else { return }
        engineConsumed(engine, stream, count)
    }
    func reset(_ stream: Int64, _ code: UInt64) { if let engine { engineResetStream(engine, stream, code) } }
    func stop(_ stream: Int64, _ code: UInt64) { if let engine { engineStopStream(engine, stream, code) } }
    func forget(_ flow: QUICFlow) {
        flows[flow.identifier] = nil
        waitingToOpen.removeAll { $0 === flow }
        if flow.isInbound {
            if flow.isOver { replace(flow.identifier) } else { replaceable.insert(flow.identifier) }
        }
        closeIfUnused()
    }
    /* The peer may open another stream for each that both sides and the app have finished with. */
    private func replace(_ stream: Int64) {
        if let engine { engineAllowStreams(engine, stream & 2 != 0, 1) }
    }
    func send(datagram: Data) -> Bool {
        guard let engine else { return false }
        return datagram.withUnsafeBytes { engineSendDatagram(engine, $0.baseAddress, $0.count) }
    }

    // MARK: What it says of itself

    var remoteIdleTimeout: UInt64 { isOpen ? info.remoteIdleTimeout : 0 }

    var info: QUICInfo {
        var info = QUICInfo()
        if let engine { engineInfo(engine, &info) }
        return info
    }
    private var isOpen: Bool { if case .connected = phase { return true } else { return false } }
    var remoteMaxStreams: (bidirectional: Int, unidirectional: Int) {
        guard isOpen else { return (0, 0) }
        let info = info
        return (Int(clamping: info.streamsLeftBidirectional + openedBidirectional), Int(clamping: info.streamsLeftUnidirectional + openedUnidirectional))
    }
    var localMaxStreams: (bidirectional: Int, unidirectional: Int) { isOpen ? (allowedBidirectional, allowedUnidirectional) : (0, 0) }
    /* (a limit is only ever raised: RFC 9000, 4.6) */
    func allowStreams(_ limit: Int, unidirectional: Bool) {
        let current = unidirectional ? allowedUnidirectional : allowedBidirectional
        guard let engine, limit > current else { return }
        engineAllowStreams(engine, unidirectional, UInt64(limit - current))
        if unidirectional { allowedUnidirectional = limit } else { allowedBidirectional = limit }
        pump()
    }
    func setKeepAlive(_ behavior: NWProtocolQUIC.Metadata.KeepAliveBehavior) {
        keepAlive = behavior
        applyKeepAlive()
        pump()
    }
    private func applyKeepAlive() {
        guard let engine, isOpen else { return }
        switch keepAlive {
        case .off: engineSetKeepAlive(engine, 0)
        case let .seconds(seconds): engineSetKeepAlive(engine, UInt64(max(0, seconds)) * 1000)
        case .on:
            /* (often enough for either side's timeout, and for what keeps a path open) */
            let timeouts = [options.engineSettings[0], info.remoteIdleTimeout].filter { $0 > 0 }
            engineSetKeepAlive(engine, max(1, min(timeouts.min() ?? .max, 40_000) / 2))
        }
    }
}

// MARK: - Streams and datagrams

/* One stream, or all of a connection's datagrams, as a transport for a connection's layers. */
final class QUICFlow: ContentTransport {
    let session: QUICSession
    let isUnidirectional: Bool
    let isInbound: Bool
    fileprivate(set) var identifier: Int64 = -1
    /* What ends a stream that's cancelled, or what the peer ended it with. */
    var applicationErrorCode: UInt64?
    fileprivate var isOver = false
    fileprivate var isInUse: Bool { isReading && !isClosed }

    private var early: [Data] = []
    private var isReading = false, isCaughtUp = false, isActive = false, isClosed = false
    private var endArrived = false, endGiven = false, endWritten = false
    private var failure: NWError?
    private var stopCode: UInt64?
    private var opening: [(NWError?) -> Void] = []
    private var queued: UInt64 = 0
    private var held = 0
    private var markers: [(target: UInt64, handler: () -> Void)] = []

    init(session: QUICSession, unidirectional: Bool = false, datagrams: Bool = false) {
        self.session = session
        isUnidirectional = unidirectional
        isInbound = false
        super.init(isDatagram: datagrams)
    }
    fileprivate init(session: QUICSession, inbound stream: Int64) {
        self.session = session
        isUnidirectional = stream & 2 != 0
        isInbound = true
        super.init(isDatagram: false)
        identifier = stream
    }

    private var canWrite: Bool { !isDatagram && !(isInbound && isUnidirectional) }
    private var canRead: Bool { !isDatagram && !(!isInbound && isUnidirectional) }

    /* Calls back once there's a stream: the handshake is done, and the peer allows one or has begun it. */
    func whenOpen(_ call: @escaping (NWError?) -> Void) {
        session.whenSettled { [self] error in
            if let error { return call(failure ?? error) }
            if isDatagram {
                session.use(datagrams: self)
                return call(nil)
            }
            if isInbound ? isActive : identifier >= 0 { return call(nil) }
            if let failure { return call(failure) }
            opening.append(call)
            if !isInbound && opening.count == 1 { session.open(self) }
        }
    }
    fileprivate func opened(_ error: NWError?) {
        let waiting = opening
        opening = []
        waiting.forEach { $0(error) }
    }

    // MARK: From the peer

    fileprivate func arrived(_ data: Data, isEnd: Bool) {
        receivedBytes += UInt64(data.count)
        if isEnd { endArrived = true }
        if isCaughtUp {
            endFollows = isEnd && !isDatagram
            give(data)
        } else if isDatagram || !data.isEmpty { early.append(data) }
        if isCaughtUp { giveEnd() }
        becomeActive()
    }
    private func becomeActive() {
        guard !isActive else { return }
        isActive = true
        if isInbound { opened(nil) }
    }
    private func give(_ data: Data) {
        guard isDatagram || !data.isEmpty else { return }
        data.withUnsafeBytes { onRead?($0) }
        guard !isDatagram else { return }
        held += data.count
        release()
    }
    /* (the peer may send more only as the app takes what came) */
    private func release() {
        guard !isPaused, held > 0 else { return }
        session.consumed(held, of: identifier)
        held = 0
    }
    private func giveEnd() {
        endFollows = false
        if endArrived, !endGiven {
            endGiven = true
            onEnd?()
            if stopCode != nil, failure == nil { failure = networkError(ENETDOWN) }
        }
        if let failure, !isClosed { fail(failure) }
    }
    private func fail(_ error: NWError) {
        failure = error
        guard isCaughtUp || !isReading else { return }       // (said after what came before it)
        guard isReading, let onError else { return opened(error) }
        guard case let .posix(code) = error else { return }
        onError(code.rawValue, false)
    }

    fileprivate func wasReset(_ code: UInt64) {
        applicationErrorCode = code
        isActive = true
        if isInbound && !opening.isEmpty { opened(nil) }
        fail(networkError(ECONNRESET))
    }
    /* The peer won't read any more. What it says still comes, so only writing fails. */
    fileprivate func wasStopped(_ code: UInt64) {
        becomeActive()
        /* (as Apple's: with the peer finished both ways, the stream is just over) */
        if endArrived { return fail(networkError(ENETDOWN)) }
        stopCode = code
        guard !canRead else { return }
        if applicationErrorCode == nil { applicationErrorCode = code }
        fail(networkError(ECONNRESET))
    }
    fileprivate func sessionEnded(_ error: NWError) {
        fail(error)
    }

    // MARK: From the app

    override func startReading() {
        guard !isReading else { return }
        isReading = true
        /* (after the connection has put its layers in place) */
        session.queue.async { [self] in
            let waiting = early
            early = []
            isCaughtUp = true
            for (index, data) in waiting.enumerated() {
                endFollows = endArrived && index == waiting.count - 1
                give(data)
            }
            giveEnd()
        }
    }
    override var isPaused: Bool {
        didSet {
            guard oldValue, !isPaused else { return }
            release()
            session.pump()
        }
    }

    override func write(_ data: Data) {
        if isDatagram {
            /* (as Apple's: one that's too long is lost without a word) */
            if session.send(datagram: data) { sentBytes += UInt64(data.count) }
            return
        }
        guard !data.isEmpty, !endWritten, !isClosed else { return }
        /* (writing on a stream that only the peer writes is a mistake that stays here) */
        guard canWrite else { onError?(EPIPE, true); return }
        guard session.write(data, to: identifier, isEnd: false) else { return }
        queued += UInt64(data.count)
        sentBytes += UInt64(data.count)
    }
    override func writeEnd() {
        guard canWrite, !endWritten, !isClosed else { return }
        endWritten = true
        if session.write(Data(), to: identifier, isEnd: true) { queued += 1 }
    }
    override func whenWritten(_ handler: @escaping () -> Void) { markers.append((queued, handler)) }
    override func flush() { session.pump() }

    fileprivate func reportWritten() {
        guard !markers.isEmpty else { return }
        let written = identifier < 0 ? 0 : session.written(identifier)
        while let next = markers.first, isDatagram || next.target <= written {
            markers.removeFirst()
            next.handler()
        }
    }

    override func close(reset: Bool) {
        guard !isClosed else { return }
        isClosed = true
        onRead = nil
        onEnd = nil
        onError = nil
        let unread = early.reduce(0) { $0 + $1.count }
        markers = []
        early = []
        opening = []
        if identifier >= 0, session.error == nil {
            let code = applicationErrorCode ?? 0
            if canWrite && !endWritten { session.reset(identifier, code) }
            if canRead && !endArrived { session.stop(identifier, code) }
            else { session.consumed(held + unread, of: identifier) }
        }
        session.forget(self)
        session.pump()
    }
}
