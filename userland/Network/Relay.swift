// SPDX-License-Identifier: MIT OR Apache-2.0
// Connections through relays (ProxyConfiguration's relay hops, "MASQUE"): TCP by CONNECT and UDP by
// connect-udp (RFC 9298, with RFC 9297's datagrams and capsules), over HTTP/2 (RFC 8441) or HTTP/3
// (RFC 9220). A tunnel through a relay is a transport like a socket is, so the app's protocols
// stand on it as on any other, and so does the connection to the next relay.

import Darwin
import Foundation

@_silgen_name("finch_relay_create")
private func httpCreate(_ streams: UnsafePointer<Int64>?, _ context: UnsafeMutableRawPointer,
                        _ event: @convention(c) (UnsafeMutableRawPointer, Int32, UInt64, UnsafePointer<UInt8>?, Int) -> Void) -> OpaquePointer?
@_silgen_name("finch_relay_free") private func httpFree(_ session: OpaquePointer)
@_silgen_name("finch_relay_request") private func httpRequest(_ session: OpaquePointer, _ stream: Int64, _ fields: NSArray) -> Bool
@_silgen_name("finch_relay_receive")
private func httpReceive(_ session: OpaquePointer, _ stream: Int64, _ data: UnsafePointer<UInt8>?, _ length: Int, _ ends: Bool) -> Bool
@_silgen_name("finch_relay_output")
private func httpOutput(_ session: OpaquePointer, _ stream: UnsafeMutablePointer<Int64>, _ ends: UnsafeMutablePointer<Bool>, _ data: UnsafeMutablePointer<UnsafePointer<UInt8>?>) -> Int
@_silgen_name("finch_relay_sent") private func httpSent(_ session: OpaquePointer, _ stream: Int64, _ length: Int) -> Bool
@_silgen_name("finch_relay_write") private func httpWrite(_ session: OpaquePointer, _ data: UnsafePointer<UInt8>?, _ length: Int, _ ends: Bool)
@_silgen_name("finch_relay_unsent") private func httpUnsent(_ session: OpaquePointer) -> Int
@_silgen_name("finch_relay_cancel") private func httpCancel(_ session: OpaquePointer)

/* QUIC's integers (RFC 9000, 16). */
func quicInteger(_ value: UInt64) -> [UInt8] {
    let size = value < 1 << 6 ? 1 : value < 1 << 14 ? 2 : value < 1 << 30 ? 4 : 8
    var bytes = (0..<size).map { UInt8(truncatingIfNeeded: value >> (8 * (size - 1 - $0))) }
    bytes[0] |= [1: 0, 2: 0x40, 4: 0x80, 8: 0xc0][size]!
    return bytes
}
/* The integer that `data` begins with, and its length; nil if it isn't all there. */
func quicInteger<Bytes: RandomAccessCollection>(in data: Bytes) -> (value: UInt64, length: Int)? where Bytes.Element == UInt8 {
    guard let first = data.first else { return nil }
    let size = 1 << Int(first >> 6)
    guard data.count >= size else { return nil }
    return (data.dropFirst().prefix(size - 1).reduce(UInt64(first & 63)) { $0 << 8 | UInt64($1) }, size)
}

/* The datagrams in a stream of capsules. */
struct CapsuleReader {
    static let largestDatagram = 65_527
    private var input = Data()
    private var skipping: UInt64 = 0

    /* Those that are whole by now; nil if one is longer than a datagram can be. */
    mutating func read(_ data: Data) -> [Data]? {
        input.append(data)
        var found: [Data] = []
        while true {
            if skipping > 0 {
                let count = Int(min(skipping, UInt64(input.count)))
                input = Data(input.dropFirst(count))
                skipping -= UInt64(count)
                if skipping > 0 { return found }
            }
            guard let type = quicInteger(in: input), let length = quicInteger(in: input.dropFirst(type.length)) else { return found }
            let head = type.length + length.length
            /* (as RFC 9297 has it, a capsule nobody knows is passed over) */
            guard type.value == 0 else {
                input = Data(input.dropFirst(head))
                skipping = length.value
                continue
            }
            guard length.value <= UInt64(Self.largestDatagram + 8) else { return nil }
            guard input.count >= head + Int(length.value) else { return found }
            if let datagram = Self.payload(input.dropFirst(head).prefix(Int(length.value))) { found.append(datagram) }
            input = Data(input.dropFirst(head + Int(length.value)))
        }
    }
    /* What an HTTP datagram carries, if that is a UDP packet: context 0. */
    static func payload(_ datagram: Data) -> Data? {
        guard let context = quicInteger(in: datagram), context.value == 0 else { return nil }
        return Data(datagram.dropFirst(context.length))
    }
    static func capsule(_ payload: Data) -> Data { Data([0] + quicInteger(UInt64(payload.count + 1)) + [0]) + payload }
}

/* What a relay is asked for. */
enum RelayPurpose {
    case tcp(host: NWEndpoint.Host, port: UInt16)
    case udp(host: NWEndpoint.Host, port: UInt16)
    /* one request with an answer, once the relay is there (RelayTunnel.post) */
    case post

    var isUDP: Bool { if case .udp = self { return true } else { return false } }

    /* The request's fields, names and values in turn; nil if there's no saying it in HTTP. */
    func fields(relay: String, extra: [String: String]) -> [String]? {
        let fields: [String]
        switch self {
        case let .tcp(host, port):
            guard let target = Self.name(host) else { return nil }
            fields = [":method", "CONNECT", ":authority", "\(target):\(port)", "priority", "i"]
        case let .udp(host, port):
            guard Self.name(host) != nil else { return nil }
            let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
            guard let target = networkHostName(host).addingPercentEncoding(withAllowedCharacters: unreserved) else { return nil }
            fields = [":method", "CONNECT", ":scheme", "https", ":authority", relay, ":path", "/.well-known/masque/udp/\(target)/\(port)/",
                      ":protocol", "connect-udp", "capsule-protocol", "?1", "priority", "i"]
        case .post: return nil
        }
        return Self.with(extra, fields)
    }
    static func post(relay: String, path: String, contentType: String, length: Int, extra: [String: String]) -> [String]? {
        guard path.hasPrefix("/"), path.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) else { return nil }
        return with(extra, [":method", "POST", ":scheme", "https", ":authority", relay, ":path", path, "content-type", contentType, "content-length", "\(length)"])
    }

    private static func with(_ extra: [String: String], _ own: [String]) -> [String]? {
        var fields = own
        for (name, value) in extra.sorted(by: { $0.key < $1.key }) {
            let token = CharacterSet(charactersIn: "!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyz"), name = name.lowercased()
            guard !name.isEmpty, name.unicodeScalars.allSatisfy(token.contains) else { return nil }
            /* (as Apple's: what would end a line is a space) */
            let line = String(String.UnicodeScalarView(value.unicodeScalars.map { $0.value < 32 && $0 != "\t" || $0.value == 127 ? " " : $0 }))
            let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            /* the app's own word goes before ours, except on what the body is */
            if let index = stride(from: 0, to: fields.count, by: 2).first(where: { fields[$0] == name }) {
                if !name.hasPrefix("content-") { fields[index + 1] = trimmed }
            } else {
                fields += [name, trimmed]
            }
        }
        return fields
    }

    /* A host as an authority has it. (A name is the app's, or a server's: nothing but a name.) */
    private static func name(_ host: NWEndpoint.Host) -> String? {
        let name = networkHostName(host)
        guard !name.isEmpty, name.utf8.allSatisfy({ $0 > 32 && $0 != 127 }) else { return nil }
        if case .ipv6 = host { return "[\(name)]" }
        return name
    }
}

/* One request to one relay, with a connection of its own, and what goes through it. Everything here
   is on the queue of the connection that it's for. */
@available(macOS 14.0, *)
final class RelayTunnel: ContentTransport {
    let core: ConnectionCore
    let isHTTP3: Bool
    private let hop: ProxyConfiguration.RelayHop
    private var extra: [String: String]
    private let purpose: RelayPurpose
    private let queue: DispatchQueue
    private let authority: String
    private var settled: ((NWError?) -> Void)?
    private(set) var status = 0
    /* The relay itself has said no, so there's no use in asking it another way. */
    private(set) var isRefusal = false
    /* It said no for want of a password, and takes one as it is (Basic). */
    private(set) var wantsPassword = false
    private var offersBasic = false
    private(set) var openedAt: TimeInterval = 0, connectedAt: TimeInterval = 0

    private var http: OpaquePointer?
    private var events: [(kind: Int32, value: UInt64, data: Data)] = []
    private var isWorking = false
    private var asked = false, isOpen = false, isOver = false, isClosed = false
    private var flows: [QUICFlow] = []              /* HTTP/3's: control, QPACK's two, the request */
    private var relayFlows: [QUICFlow] = []
    private var inFlight = 0, isReceiving = false
    private var queued = 0, endQueued = false
    private var markers: [(target: Int, handler: () -> Void)] = []
    private var capsules = CapsuleReader()
    private var early: [Data] = [], isReading = false, isCaughtUp = false, endArrived = false, endGiven = false
    private var failure: Int32?
    private var keepSelf: RelayTunnel?

    private static let mostInFlight = 1 << 20

    /* Through `carrier`, the tunnel through the relay before this one, if there is one. */
    init?(hop: ProxyConfiguration.RelayHop, http3: Bool, purpose: RelayPurpose, carrier: RelayTunnel?, authorization: String? = nil, parameters: NWParameters, queue: DispatchQueue) {
        guard case let .hostPort(host, port)? = (http3 ? hop.http3Endpoint : hop.http2Endpoint)?.resolved.withHostAndPort else { return nil }
        self.hop = hop
        extra = hop.headerFields
        if let authorization { extra["proxy-authorization"] = authorization }
        self.purpose = purpose
        self.queue = queue
        isHTTP3 = http3
        var name = networkHostName(host)
        if case .ipv6 = host { name = "[\(name)]" }
        authority = port.rawValue == 443 ? name : "\(name):\(port.rawValue)"

        let own = parameters.copy()
        own.applicationProtocols = []
        own.customIPProtocol = nil
        own.privacyContext = nil
        if carrier != nil { own.requiredLocalEndpoint = nil }
        let tls = hop.tlsOptions.copy()
        if http3 {
            let quic = NWProtocolQUIC.Options(tls: tls, alpn: ["h3"])
            quic.maxDatagramFrameSize = 65_535
            quic.initialMaxStreamsUnidirectional = 16
            own.transportOptions = quic
        } else {
            sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "h2")
            own.transportOptions = NWProtocolTCP.Options()
            own.applicationProtocols = [tls]
        }
        core = ConnectionCore(toRelay: .hostPort(host: host, port: port), parameters: own, queue: queue, carrier: carrier)
        super.init(isDatagram: purpose.isUDP)
    }

    deinit {
        if let http { httpFree(http) }
        core.cancel()
    }

    /* The ends of the connection that carries it all: the first relay is what's connected to. */
    var localEndpoint: NWEndpoint? { core.localEndpoint }
    var remoteEndpoint: NWEndpoint? { core.remoteEndpoint }

    // MARK: Opening

    func open(_ settled: @escaping (NWError?) -> Void) {
        self.settled = settled
        core.stateHandler = { [weak self] state in
            guard let self, !self.isClosed else { return }
            switch state {
            case .ready: self.begin()
            case let .waiting(error), let .failed(error): self.fail(error)
            default: break
            }
        }
        core.start(queue: queue)
    }

    private func begin() {
        connectedAt = ProcessInfo.processInfo.systemUptime
        guard isHTTP3 else {
            guard let tls = core.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata,
                  let name = sec_protocol_metadata_copy_negotiated_protocol(tls.securityProtocolMetadata) else { return fail(networkError(EPROTONOSUPPORT)) }
            defer { free(UnsafeMutableRawPointer(mutating: name)) }
            guard String(cString: name) == "h2" else { return fail(networkError(EPROTONOSUPPORT)) }
            start(streams: nil)
            return receiveMore()
        }
        guard let session = core.session, session.negotiatedALPN == "h3" else { return fail(networkError(EPROTONOSUPPORT)) }
        flows = [true, true, true, false].map { QUICFlow(session: session, unidirectional: $0) }
        var left = flows.count
        for flow in flows {
            flow.whenOpen { [weak self] error in
                guard let self, !self.isClosed, !self.isOver else { return }
                if let error { return self.fail(error) }
                left -= 1
                if left == 0 { self.beginHTTP3(session) }
            }
        }
    }

    private func beginHTTP3(_ session: QUICSession) {
        listen(to: flows[3])
        start(streams: flows.prefix(3).map(\.identifier))
        session.onStream = { [weak self] flow in
            guard let self, !self.isClosed else { return }
            self.relayFlows.append(flow)
            self.listen(to: flow)
        }
        session.onDatagram = { [weak self] datagram in
            guard let self, self.isDatagram, let quarter = quicInteger(in: datagram), Int64(quarter.value) == self.flows[3].identifier / 4,
                  let payload = CapsuleReader.payload(datagram.dropFirst(quarter.length)) else { return }
            self.arrived(payload)
        }
    }

    private func listen(to flow: QUICFlow) {
        flow.onRead = { [weak self, unowned flow] in self?.received($0, stream: flow.identifier) }
        flow.onEnd = { [weak self, unowned flow] in self?.received(UnsafeRawBufferPointer(start: nil, count: 0), stream: flow.identifier, ends: true) }
        flow.onError = { [weak self, unowned flow] code, writing in
            guard let self, flow === self.flows[3], !writing else { return }
            if flow.applicationErrorCode != nil { self.wasReset() } else { self.fail(networkError(code)) }
        }
        flow.startReading()
    }

    private func start(streams: [Int64]?) {
        http = httpCreate(streams, Unmanaged.passUnretained(self).toOpaque()) { context, kind, value, data, length in
            /* (dealt with once the call that says it is over) */
            Unmanaged<RelayTunnel>.fromOpaque(context).takeUnretainedValue().events.append((kind, value, data.map { Data(bytes: $0, count: length) } ?? Data()))
        }
        guard http != nil else { return fail(networkError(ENOMEM)) }
        switch purpose {
        case .tcp: ask(purpose.fields(relay: authority, extra: extra))
        case .udp: break        /* (whether it can be asked for is in the relay's settings) */
        case .post: settle(nil)
        }
        work()
    }

    func post(_ body: Data, to path: String, contentType: String) {
        ask(RelayPurpose.post(relay: authority, path: path, contentType: contentType, length: body.count, extra: extra))
        write(body)
        writeEnd()
        work()
    }
    var isAnswered: Bool { endArrived }

    private func ask(_ fields: [String]?) {
        guard !asked, !isOver, let http else { return }
        asked = true
        guard let fields, httpRequest(http, flows.last?.identifier ?? -1, fields as NSArray) else { return fail(networkError(EINVAL), refused: true) }
    }

    // MARK: HTTP

    private func received(_ bytes: UnsafeRawBufferPointer, stream: Int64 = -1, ends: Bool = false) {
        guard let http, !isOver else { return }
        receivedBytes += UInt64(bytes.count)
        if !httpReceive(http, stream, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, ends) { return fail(networkError(EPROTO)) }
        work()
    }

    /* Does what the relay has said, and sends what there is to send. */
    private func work() {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        repeat {
            while !events.isEmpty, !isOver {
                let (kind, value, data) = events.removeFirst()
                handle(kind, value, data)
            }
            transmit()
        } while !events.isEmpty && !isOver
    }

    private func handle(_ kind: Int32, _ value: UInt64, _ data: Data) {
        switch kind {
        case 1:
            guard purpose.isUDP, !asked else { return }
            /* (as Apple's says it) */
            if value & 1 == 0 { return fail(networkError(isHTTP3 ? ENOTCONN : ECONNRESET), refused: true) }
            ask(purpose.fields(relay: authority, extra: extra))
        case 2:
            guard status < 200 else { return }
            status = Int(value)
            guard status >= 200 else { return }
            if case .post = purpose { return }
            if status == 407 { return }         /* (what it asks for comes next) */
            if status >= 300 { return fail(networkError(ECONNREFUSED), refused: true) }
            settle(nil)
        case 3:
            guard let field = String(data: data, encoding: .utf8), field.utf8.count >= Int(value), status == 407 else { return }
            let name = String(decoding: field.utf8.prefix(Int(value)), as: UTF8.self), offer = String(decoding: field.utf8.dropFirst(Int(value)), as: UTF8.self)
            if name == "proxy-authenticate", ProxyHandshake.offersBasic(offer) { offersBasic = true }
        case 7:
            guard status == 407, !isOpen else { return }
            if case .post = purpose { return }
            wantsPassword = offersBasic && !extra.keys.contains { $0.lowercased() == "proxy-authorization" }
            fail(networkError(EAUTH), refused: true)
        case 4:
            guard isOpen else { return }
            guard isDatagram else { return arrived(data) }
            guard let datagrams = capsules.read(data) else { return fail(networkError(EMSGSIZE)) }
            datagrams.forEach(arrived)
        case 5:
            guard isOpen else { return fail(networkError(ECONNRESET)) }
            if isDatagram { return fail(networkError(ECONNRESET)) }
            endArrived = true
            giveEnd()
        case 6: wasReset()
        default: break
        }
    }
    private func wasReset() { fail(networkError(isOpen ? ECONNRESET : EAGAIN), refused: true) }

    private func settle(_ error: NWError?) {
        guard let call = settled else { return }
        settled = nil
        if error == nil {
            isOpen = true
            openedAt = ProcessInfo.processInfo.systemUptime
        }
        call(error)
    }

    private func fail(_ error: NWError, refused: Bool = false) {
        guard !isOver, !isClosed else { return }
        isOver = true
        isRefusal = refused
        guard isOpen else { return settle(error) }
        if case let .posix(code) = error { failure = code.rawValue } else { failure = ECONNABORTED }
        giveEnd()
    }

    private func transmit() {
        guard let http else { return }
        while inFlight < Self.mostInFlight {
            var stream: Int64 = -1, ends = false, bytes: UnsafePointer<UInt8>?
            let count = httpOutput(http, &stream, &ends, &bytes)
            if count < 0 { return fail(networkError(EPROTO)) }
            let data = count > 0 ? Data(bytes: bytes!, count: count) : Data()
            guard isHTTP3 else {
                guard count > 0 else { break }
                inFlight += count
                core.send(content: data, context: .defaultMessage, isComplete: true) { [weak self] _ in
                    guard let self else { return }
                    self.inFlight -= count
                    self.work()
                    self.reportWritten()
                }
                continue
            }
            guard stream >= 0, let flow = flows.first(where: { $0.identifier == stream }) else { break }
            if count > 0 { flow.write(data) }
            if ends { flow.writeEnd() }
            guard httpSent(http, stream, count) else { return fail(networkError(EPROTO)) }
        }
        if isHTTP3 { core.session?.pump() }
        reportWritten()
    }

    /* (HTTP/2) */
    private func receiveMore() {
        guard !isReceiving, !isPaused, !isOver, !isHTTP3 else { return }
        isReceiving = true
        core.receive(minimum: 1, maximum: 65_536, wholeMessage: false) { [weak self] data, _, complete, error in
            guard let self else { return }
            self.isReceiving = false
            if let data, !data.isEmpty { data.withUnsafeBytes { self.received($0) } }
            if complete || error != nil {
                /* (over: whatever was still to come won't) */
                if !self.endArrived || self.isDatagram { self.fail(error ?? networkError(ECONNRESET)) }
                self.isOver = true
                return self.finishClosing()
            }
            self.receiveMore()
        }
    }

    // MARK: To whoever stands on it

    private func arrived(_ data: Data) {
        guard isDatagram || !data.isEmpty, !isClosed else { return }
        if isCaughtUp { data.withUnsafeBytes { onRead?($0) } }
        else if !isDatagram || early.count < 64 { early.append(data) }
    }
    private func giveEnd() {
        guard isCaughtUp, !endGiven, !isClosed else { return }
        if endArrived {
            endGiven = true
            onEnd?()
        } else if let failure {
            endGiven = true
            onError?(failure, false)
        }
    }

    override func startReading() {
        guard !isReading else { return }
        isReading = true
        queue.async { [self] in
            let waiting = early
            early = []
            isCaughtUp = true
            waiting.forEach { $0.withUnsafeBytes { onRead?($0) } }
            giveEnd()
        }
    }
    override var isPaused: Bool {
        didSet {
            guard isPaused != oldValue else { return }
            if isHTTP3 { flows.last?.isPaused = isPaused } else { receiveMore() }
        }
    }

    /* The longest datagram that needn't go in the stream. */
    var datagramCapacity: Int {
        guard isHTTP3, let session = core.session else { return 0 }
        return max(0, Int(clamping: session.info.usableDatagram) - quicInteger(UInt64(max(0, flows.last?.identifier ?? 0)) / 4).count - 1)
    }

    override func write(_ data: Data) {
        guard let http, !isOver, !isClosed, !endQueued else { return }
        guard isDatagram else {
            queued += data.count
            sentBytes += UInt64(data.count)
            return data.withUnsafeBytes { httpWrite(http, $0.bindMemory(to: UInt8.self).baseAddress, $0.count, false) }
        }
        guard data.count <= CapsuleReader.largestDatagram else { return }
        if isHTTP3, let session = core.session, session.send(datagram: Data(quicInteger(UInt64(flows[3].identifier) / 4) + [0]) + data) {
            sentBytes += UInt64(data.count)
            return
        }
        /* One that's too long for a packet goes in the stream (RFC 9297, 3.5), unless that's behind:
           a datagram may be lost, but not wait for ever. */
        guard httpUnsent(http) < Self.mostInFlight else { return }
        let capsule = CapsuleReader.capsule(data)
        queued += capsule.count
        sentBytes += UInt64(data.count)
        capsule.withUnsafeBytes { httpWrite(http, $0.bindMemory(to: UInt8.self).baseAddress, $0.count, false) }
    }
    override func writeEnd() {
        guard let http, !endQueued else { return }
        endQueued = true
        if !isOver { httpWrite(http, nil, 0, true) }
    }
    override func whenWritten(_ handler: @escaping () -> Void) { markers.append((queued, handler)) }
    override func flush() { work() }

    private func reportWritten() {
        guard let http else { return }
        let written = queued - httpUnsent(http)
        while let next = markers.first, isDatagram || next.target <= written {
            markers.removeFirst()
            next.handler()
        }
        finishClosing()
    }

    /* As a socket's close: what was written still goes, then the end. */
    override func close(reset: Bool = false) {
        guard !isClosed else { return }
        onRead = nil
        onEnd = nil
        onError = nil
        early = []
        settled = nil
        guard !reset, isOpen, !isOver, let http else {
            isClosed = true
            markers = []
            if let http, isOpen, !isOver, !isHTTP3 {
                httpCancel(http)
                transmit()
            }
            return end()
        }
        writeEnd()
        isClosed = true
        markers = []
        keepSelf = self
        work()
        if httpUnsent(http) > 0 || inFlight > 0 {
            queue.asyncAfter(deadline: .now() + 2) { [weak self] in self?.end() }
        }
    }
    private func finishClosing() {
        guard isClosed, keepSelf != nil, let http, isOver || (httpUnsent(http) == 0 && inFlight == 0) else { return }
        end()
    }
    private func end() {
        isOver = true
        for flow in flows {
            flow.applicationErrorCode = 0x10c       /* H3_REQUEST_CANCELLED, if it hasn't ended */
            flow.close(reset: false)
        }
        relayFlows.forEach { $0.close(reset: false) }
        relayFlows = []
        core.cancel()
        /* (what called this may be a call of its own) */
        queue.async { [self] in keepSelf = nil }
    }
}

/* The way through all of a configuration's relays: over HTTP/3 where they have it, and over HTTP/2
   as well if that fails or takes long. */
@available(macOS 14.0, *)
final class RelayRoute {
    private let hops: [ProxyConfiguration.RelayHop]
    private let purpose: RelayPurpose
    private let authorization: String?
    private var asking: Set<Int> = []               /* the hops that asked for the password */
    private let parameters: NWParameters
    private let queue: DispatchQueue
    private var settled: ((Result<[RelayTunnel], NWError>) -> Void)?
    private var plans: [[Bool]] = []                /* for each hop, whether it's over HTTP/3 */
    private var attempts: [Int: [RelayTunnel]] = [:]
    private var next = 0
    static let headStart = 1.0

    /* The password is for any of the relays that asks for it, as it is a configuration's. */
    init(hops: [ProxyConfiguration.RelayHop], purpose: RelayPurpose, credential: (username: String, password: String)? = nil, parameters: NWParameters, queue: DispatchQueue) {
        self.hops = hops
        authorization = credential.map { "Basic " + Data("\($0.username):\($0.password)".utf8).base64EncodedString() }
        self.purpose = purpose
        self.parameters = parameters
        self.queue = queue
        let newer = hops.map { $0.http3Endpoint != nil }, older = hops.map { $0.http2Endpoint == nil }
        plans = newer == older ? [newer] : [newer, older]
    }

    func open(_ settled: @escaping (Result<[RelayTunnel], NWError>) -> Void) {
        guard !hops.isEmpty else { return settled(.failure(networkError(EINVAL))) }
        self.settled = settled
        tryNext()
    }
    func cancel() {
        settled = nil
        let made = attempts.values
        attempts = [:]
        made.forEach(Self.close)
    }
    /* (the last stands on the others, and closes them) */
    private static func close(_ tunnels: [RelayTunnel]) { tunnels.last?.close(reset: true) }

    private func tryNext() {
        guard settled != nil, next < plans.count else { return }
        let plan = next
        next += 1
        attempts[plan] = []
        extend(plan)
        if next < plans.count { queue.asyncAfter(deadline: .now() + Self.headStart) { [weak self] in self?.tryNext() } }
    }

    private func extend(_ plan: Int) {
        guard settled != nil, let made = attempts[plan] else { return }
        let index = made.count, versions = plans[plan]
        var purpose = purpose
        if index + 1 < hops.count {
            /* to the next relay: over UDP if it's asked with HTTP/3 */
            let following = hops[index + 1]
            guard case let .hostPort(host, port)? = (versions[index + 1] ? following.http3Endpoint : following.http2Endpoint)?.resolved.withHostAndPort else {
                return failed(plan, networkError(EINVAL), isFinal: true)
            }
            purpose = versions[index + 1] ? .udp(host: host, port: port.rawValue) : .tcp(host: host, port: port.rawValue)
        }
        guard let tunnel = RelayTunnel(hop: hops[index], http3: versions[index], purpose: purpose, carrier: made.last,
                                       authorization: asking.contains(index) ? authorization : nil, parameters: parameters, queue: queue) else {
            return failed(plan, networkError(EINVAL), isFinal: true)
        }
        attempts[plan]!.append(tunnel)
        tunnel.open { [weak self, weak tunnel] error in
            guard let self, self.settled != nil, let tunnel, let made = self.attempts[plan] else { return }
            if tunnel.wantsPassword, self.authorization != nil {
                /* once more, on connections of its own */
                Self.close(made)
                self.asking.insert(index)
                self.attempts[plan] = []
                return self.extend(plan)
            }
            if let error { return self.failed(plan, error, isFinal: tunnel.isRefusal) }
            guard made.count == self.hops.count else { return self.extend(plan) }
            self.attempts[plan] = nil
            self.finish(.success(made))
        }
    }

    private func failed(_ plan: Int, _ error: NWError, isFinal: Bool) {
        if let made = attempts.removeValue(forKey: plan) { Self.close(made) }
        if isFinal || (attempts.isEmpty && next == plans.count) { finish(.failure(error)) } else { tryNext() }
    }

    private func finish(_ result: Result<[RelayTunnel], NWError>) {
        let call = settled
        cancel()
        call?(result)
    }
}

extension NWEndpoint {
    /* An endpoint's host and port, also when a URL has them. */
    var withHostAndPort: NWEndpoint {
        guard case let .url(url) = self, url.scheme?.lowercased() == "https", let host = url.host, let port = NWEndpoint.Port(rawValue: UInt16(exactly: url.port ?? 443) ?? 0) else { return self }
        return .hostPort(host: NWEndpoint.Host(host), port: port)
    }
}
