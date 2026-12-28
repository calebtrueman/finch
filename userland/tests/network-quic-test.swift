// SPDX-License-Identifier: MIT OR Apache-2.0
// QUIC in Network.framework, over loopback: connections, groups and their streams, datagrams,
// application errors, limits, refused certificates, the C API and the structured API; then all of
// it again between two processes, of which the second has the system's own frameworks (on a Mac
// that is Apple's, so under Finch's frameworks this is Finch's QUIC with Apple's, both ways).
// The same output against Apple's Network.framework and Finch's (the first line names the image).
import Darwin
import Dispatch
import Foundation
import Network
import Security

@_silgen_name("finch_test_make_identity")
func makeIdentity(_ key: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>, _ keyLength: UnsafeMutablePointer<Int32>,
                  _ certificate: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>, _ certificateLength: UnsafeMutablePointer<Int32>) -> Int32
@_silgen_name("SecIdentityCreate")
func identityCreate(_ allocator: CFAllocator?, _ certificate: SecCertificate, _ key: SecKey) -> Unmanaged<SecIdentity>?

func identity() -> sec_identity_t {
    var key: UnsafeMutablePointer<UInt8>?, certificate: UnsafeMutablePointer<UInt8>?
    var keyLength: Int32 = 0, certificateLength: Int32 = 0
    precondition(makeIdentity(&key, &keyLength, &certificate, &certificateLength) == 0, "no identity")
    let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary
    let secKey = SecKeyCreateWithData(Data(bytes: key!, count: Int(keyLength)) as CFData, attributes, nil)!
    let secCertificate = SecCertificateCreateWithData(nil, Data(bytes: certificate!, count: Int(certificateLength)) as CFData)!
    return sec_identity_create(identityCreate(nil, secCertificate, secKey)!.takeRetainedValue())!
}

let queue = DispatchQueue(label: "test")
let local = identity()
let kept = Kept()
final class Kept: @unchecked Sendable {
    private let lock = NSLock()
    private var objects: [Any] = []
    /* (from the test's thread and the handlers' queue) */
    func add(_ object: Any) { lock.withLock { objects.append(object) } }
}

func options(server: Bool, alpn: [String] = ["finch"], accept: Bool? = true, _ set: (NWProtocolQUIC.Options) -> Void = { _ in }) -> NWProtocolQUIC.Options {
    let options = NWProtocolQUIC.Options(alpn: alpn)
    if server { sec_protocol_options_set_local_identity(options.securityProtocolOptions, local) }
    else if let accept { sec_protocol_options_set_verify_block(options.securityProtocolOptions, { _, _, complete in complete(accept) }, queue) }
    set(options)
    return options
}
func quic(_ metadata: NWProtocolMetadata?) -> NWProtocolQUIC.Metadata? { metadata as? NWProtocolQUIC.Metadata }
func quic(_ connection: NWConnection) -> NWProtocolQUIC.Metadata? { quic(connection.metadata(definition: NWProtocolQUIC.definition)) }

func name(_ error: NWError?) -> String {
    switch error {
    case nil: return "none"
    case let .posix(code)?: return "posix \(code.rawValue)"
    case let .tls(status)?: return "tls \(status)"
    case let .dns(code)?: return "dns \(code)"
    default: return "other"
    }
}
func name(_ state: NWConnection.State) -> String {
    switch state {
    case .setup: return "setup"
    case .preparing: return "preparing"
    case .ready: return "ready"
    case .cancelled: return "cancelled"
    case let .waiting(error): return "waiting, \(name(error))"
    case let .failed(error): return "failed, \(name(error))"
    @unknown default: return "?"
    }
}
func describe(_ metadata: NWProtocolQUIC.Metadata?) -> String {
    guard let metadata else { return "no metadata" }
    let security = metadata.securityProtocolMetadata
    let error = metadata.applicationError.code == .max ? "no error" : "error \(metadata.applicationError.code)"
    return "alpn \(metadata.negotiatedALPN ?? "none") id \(metadata.streamIdentifier) idle \(metadata.remoteIdleTimeout) " +
        "own limits \(metadata.localMaxStreamsBidirectional) \(metadata.localMaxStreamsUnidirectional) datagram \(metadata.usableDatagramFrameSize) \(error) " +
        "tls \(String(sec_protocol_metadata_get_negotiated_tls_protocol_version(security).rawValue, radix: 16))"
}

/// Logs what a connection does; what it receives is told whole, when it has ended.
func watch(_ connection: NWConnection, _ log: Log, echo: Bool = false, shows: Bool = true, starts: Bool = true) {
    kept.add(connection)
    connection.stateUpdateHandler = { state in
        log.add("state \(name(state))" + (state == .ready && shows ? ", \(describe(quic(connection)))" : ""))
    }
    var received = Data()
    func next() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, context, isComplete, error in
            received.append(data ?? Data())
            if echo, error == nil {
                if let data { connection.send(content: data, completion: .idempotent) }
                if isComplete { connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .idempotent) }
            }
            if error == nil && !isComplete { return next() }
            let shown = received.count > 64 ? "\(received.count) bytes" : "'\(String(decoding: received, as: UTF8.self))'"
            log.add("received \(shown), context \(context?.identifier ?? "none"), final \(context?.isFinal == true), complete \(isComplete), \(name(error))")
        }
    }
    next()
    if starts { connection.start(queue: queue) }
}

func listen(_ options: NWProtocolQUIC.Options, port: NWEndpoint.Port = .any, group: ((NWConnectionGroup) -> Void)? = nil, connection: ((NWConnection) -> Void)? = nil) -> NWListener {
    let listener = try! NWListener(using: NWParameters(quic: options), on: port), ready = DispatchSemaphore(value: 0)
    listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
    if let group { listener.newConnectionGroupHandler = { kept.add($0); group($0) } }
    if let connection { listener.newConnectionHandler = connection }
    listener.start(queue: queue)
    ready.wait()
    kept.add(listener)
    return listener
}
func connect(_ port: NWEndpoint.Port, _ options: NWProtocolQUIC.Options) -> NWConnection {
    NWConnection(host: "127.0.0.1", port: port, using: NWParameters(quic: options))
}
func pause(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }
func show(_ title: String, _ logs: Log...) {
    section(title)
    logs.forEach { $0.dump() }
}

/* The listener gives a connection for the client's whole connection first, and then one for each stream. */
final class Server {
    let whole = Log("server"), streams = [Log("stream 1"), Log("stream 2")]
    private var count = 0
    lazy var accept: (NWConnection) -> Void = { [self] connection in
        defer { count += 1 }
        watch(connection, count == 0 ? whole : streams[min(count - 1, 1)], echo: count > 0)
    }
}

// MARK: - One stream

func single(_ title: String, port: NWEndpoint.Port?) {
    let server = Server(), client = Log("client")
    let listener = port == nil ? listen(options(server: true), connection: server.accept) : nil
    let connection = connect(port ?? listener!.port!, options(server: false))
    watch(connection, client)
    client.wait("state ready")
    connection.send(content: Data("hello ".utf8), completion: .contentProcessed { client.add("sent \(name($0))") })
    client.wait("sent ")
    pause(0.1)
    connection.send(content: Data("and goodbye".utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { client.add("sent \(name($0))") })
    client.wait("received ")
    connection.cancel()
    client.wait("state cancelled")
    if listener != nil {
        server.whole.wait("state failed")
        server.streams[0].wait("state failed")
        show(title, client, server.whole, server.streams[0])
    } else {
        show(title, client)
    }
    listener?.cancel()
}

func refusals() {
    func attempt(_ title: String, server serverOptions: NWProtocolQUIC.Options, client clientOptions: NWProtocolQUIC.Options, clientEnds: String = "state waiting", serverEnds: String = "state failed") {
        let server = Server(), client = Log("client")
        let listener = listen(serverOptions, connection: server.accept)
        let connection = connect(listener.port!, clientOptions)
        connection.send(content: Data("a secret".utf8), completion: .idempotent)
        /* (a server's refusal may come before the ready connection is asked about itself) */
        watch(connection, client, shows: clientEnds != "state failed")
        client.wait(clientEnds)
        server.whole.wait(serverEnds)
        pause(0.1)
        show(title, client, server.whole, server.streams[0])
        if clientEnds == "state failed" { print("  the client's, once it's over: \(describe(quic(connection)))") }
        connection.cancel()
        listener.cancel()
    }
    attempt("the app refuses the certificate", server: options(server: true), client: options(server: false, accept: false))
    attempt("nobody trusts the certificate", server: options(server: true), client: options(server: false, accept: nil))
    attempt("no protocol in common", server: options(server: true), client: options(server: false, alpn: ["other"]))

    /* the server judges the client */
    func judge(_ options: NWProtocolQUIC.Options, _ accepts: Bool) {
        sec_protocol_options_set_peer_authentication_required(options.securityProtocolOptions, true)
        sec_protocol_options_set_verify_block(options.securityProtocolOptions, { _, _, complete in complete(accepts) }, queue)
    }
    func identify(_ options: NWProtocolQUIC.Options) { sec_protocol_options_set_local_identity(options.securityProtocolOptions, local) }
    attempt("the client's certificate is accepted", server: options(server: true) { judge($0, true) }, client: options(server: false, identify), clientEnds: "state ready", serverEnds: "state ready")
    attempt("the client's certificate is refused", server: options(server: true) { judge($0, false) }, client: options(server: false, identify), clientEnds: "state failed")
    attempt("the client's certificate is refused by the system", server: options(server: true) { sec_protocol_options_set_peer_authentication_required($0.securityProtocolOptions, true) },
            client: options(server: false, identify), clientEnds: "state failed")
    attempt("the client gives no certificate", server: options(server: true) { judge($0, true) }, client: options(server: false), clientEnds: "state failed")

    let port: NWEndpoint.Port = {
        let listener = listen(options(server: true), connection: { _ in })
        defer { listener.cancel() }
        return listener.port!
    }()
    pause(0.2)
    let client = Log("client"), connection = connect(port, options(server: false))
    watch(connection, client)
    client.wait("state waiting")
    show("nobody listens", client)
    connection.cancel()
}

func cancelledWhileJudged() {
    for byServer in [false, true] {
        whileJudged {
            let server = Server(), client = Log("client")
            let listener = listen(options(server: true) { if byServer { sec_protocol_options_set_peer_authentication_required($0.securityProtocolOptions, true) } }, connection: server.accept)
            let connection = connect(listener.port!, options(server: false, accept: byServer ? true : nil) { sec_protocol_options_set_local_identity($0.securityProtocolOptions, local) })
            watch(connection, client)
            pause(0.5)
            connection.cancel()
            let cancelled = client.wait("state cancelled")
            section("cancelled while the \(byServer ? "client" : "server")'s certificate is judged")
            print("  cancelled: \(cancelled), the server's app heard of a stream: \(server.streams.contains { !$0.all.isEmpty })")
            /* the listener goes on with others meanwhile */
            let other = Log("client"), another = connect(listener.port!, options(server: false))
            watch(another, other)
            let end = byServer ? "state failed" : "state ready"     // (it has no certificate to give)
            print("  another's end is \(end): \(other.wait(end))")
            another.cancel()
            listener.cancel()
        }
    }
}

func resets() {
    for serverCancels in [false, true] {
        let client = Log("client"), server = Log("server"), started = DispatchSemaphore(value: 0)
        var streams: [NWConnection] = []
        let listener = listen(options(server: true), connection: { connection in
            streams.append(connection)
            if streams.count == 1 { return watch(connection, server) }
            watch(connection, Log("stream"), shows: false)
            started.signal()
        })
        let connection = connect(listener.port!, options(server: false))
        watch(connection, client, shows: false)
        connection.send(content: Data("half a message".utf8), completion: .idempotent)
        started.wait()
        pause(0.2)
        let (canceller, other) = queue.sync { serverCancels ? (streams[1], connection) : (connection, streams[1]) }
        quic(canceller)?.streamApplicationErrorCode = 77
        canceller.cancel()
        server.wait("state failed")
        pause(0.2)
        show("\(serverCancels ? "the server" : "the client") cancels a stream", client)
        print("  the other side: \(name(other.state)), stream error \(quic(other)?.streamApplicationErrorCode ?? 0)")
        listener.cancel()
    }
}

// MARK: - Groups

func limits(_ options: NWProtocolQUIC.Options) {
    options.initialMaxStreamsBidirectional = 200
    options.initialMaxStreamsUnidirectional = 20
    options.initialMaxData = 1 << 24
    options.initialMaxStreamDataBidirectionalLocal = 1 << 20
    options.initialMaxStreamDataBidirectionalRemote = 1 << 20
    options.initialMaxStreamDataUnidirectional = 1 << 20
}
func watch(_ group: NWConnectionGroup, _ log: Log) {
    kept.add(group)
    group.stateUpdateHandler = { state in
        switch state {
        case let .waiting(error): log.add("state waiting, \(name(error))")
        case .ready: log.add("state ready, \(describe(quic(group.metadata(definition: NWProtocolQUIC.definition))))")
        case .cancelled: log.add("state cancelled")
        default: break      // (how soon the server hears of the end isn't fixed)
        }
    }
}
func makeGroup(_ port: NWEndpoint.Port, _ options: NWProtocolQUIC.Options) -> NWConnectionGroup {
    NWConnectionGroup(with: NWMultiplexGroup(to: .hostPort(host: "127.0.0.1", port: port)), using: NWParameters(quic: options))
}

final class GroupServer {
    let log = Log("server")
    var group: NWConnectionGroup?
    var streams = 0
    lazy var accept: (NWConnectionGroup) -> Void = { [self] group in
        self.group = group
        watch(group, log)
        group.newConnectionHandler = { [self] connection in
            streams += 1
            watch(connection, Log("stream"), echo: true, shows: false)
        }
        group.start(queue: queue)
    }
}

func groups(_ title: String, port: NWEndpoint.Port?) {
    let server = GroupServer(), client = Log("client")
    let listener = port == nil ? listen(options(server: true, limits), group: server.accept) : nil
    let group = makeGroup(port ?? listener!.port!, options(server: false, limits))
    watch(group, client)
    let inbound = Log("from the server")
    group.newConnectionHandler = { watch($0, inbound) }
    group.start(queue: queue)
    client.wait("state ready")

    /* many streams at once, each with data of its own */
    let count = 100, done = DispatchSemaphore(value: 0), lock = NSLock()
    var right = 0, identifiers = Set<UInt64>(), streams: [NWConnection] = [], unfinished: [Int: Int] = [:], came = 0
    for index in 0..<count {
        let stream = NWConnection(from: group)!, content = Data((0..<20_000 + index).map { UInt8(truncatingIfNeeded: $0 &* (index + 3)) })
        kept.add(stream)
        streams.append(stream)
        lock.withLock { unfinished[index] = 0 }
        var received = Data()
        func next() {
            stream.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                received.append(data ?? Data())
                lock.withLock {
                    unfinished[index] = received.count
                    came += data?.count ?? 0
                }
                if !isComplete && error == nil { return next() }
                lock.withLock {
                    unfinished[index] = nil
                    if received == content && error == nil { right += 1 }
                    if let id = quic(stream)?.streamIdentifier { identifiers.insert(id) }
                }
                stream.cancel()
                done.signal()
            }
        }
        next()
        stream.start(queue: queue)
        stream.send(content: content, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
    }
    /* (they take turns, so on a slow machine they all end late, and together: only when nothing
       has come for a minute is one lost) */
    let began = ProcessInfo.processInfo.systemUptime
    var ended = 0, before = -1
    while ended < count {
        if done.wait(timeout: .now() + 60) == .success { ended += 1; continue }
        let now = lock.withLock { came }
        if now == before { break }
        before = now
    }
    let took = ProcessInfo.processInfo.systemUptime - began
    if took > 20 { fputs("\(title): the streams took \(Int(took)) seconds\n", stderr) }
    section(title)
    let lost = lock.withLock { unfinished }.sorted { $0.key < $1.key }
    for (index, length) in lost { print("  lost: stream \(quic(streams[index])?.streamIdentifier ?? 0), \(name(streams[index].state)), with \(length) of \(20_000 + index) bytes") }
    lock.withLock {
        print("  \(right) of \(count) streams echoed, \(identifiers.count) identifiers from \(identifiers.min() ?? 0) by fours \(identifiers.allSatisfy { $0 % 4 == 0 })")
    }

    if listener != nil {
        /* the server opens a stream, and ends it with an error */
        let stream = NWConnection(from: server.group!)!, log = Log("server's stream")
        watch(stream, log)
        stream.send(content: Data("from the server".utf8), completion: .idempotent)
        inbound.wait("state ready")
        pause(0.2)
        quic(stream)?.streamApplicationErrorCode = 9
        stream.cancel()
        inbound.wait("state failed")
        log.wait("state cancelled")
        log.wait("received ")
        log.dump()
    }
    quic(group.metadata(definition: NWProtocolQUIC.definition))?.applicationError = .init(code: 42, reason: "enough")
    group.cancel()
    client.wait("state cancelled")
    client.dump()
    if listener != nil {
        inbound.dump()
        server.log.dump()
    }
    print("  extracted after: \(group.extract() == nil ? "nothing" : "a connection")")
    listener?.cancel()
}

/* A group whose streams have one direction each. */
func oneWay(_ title: String, port: NWEndpoint.Port?) {
    let server = GroupServer(), received = Log("server's stream"), client = Log("client")
    let listener = port == nil ? listen(options(server: true, limits), group: { group in
        server.group = group
        group.newConnectionHandler = { watch($0, received) }
        group.start(queue: queue)
    }) : nil
    let group = makeGroup(port ?? listener!.port!, options(server: false, limits))
    let ready = DispatchSemaphore(value: 0)
    kept.add(group)
    group.stateUpdateHandler = { if $0 == .ready { ready.signal() } }
    group.newConnectionHandler = { _ in }       // (Apple's is never ready without)
    group.start(queue: queue)
    ready.wait()
    let own = group.parameters.defaultProtocolStack.transportProtocol as! NWProtocolQUIC.Options
    own.direction = .unidirectional
    let stream = NWConnection(from: group, using: own)!
    kept.add(stream)
    stream.stateUpdateHandler = { client.add("state \(name($0))" + ($0 == .ready ? ", id \(quic(stream)?.streamIdentifier ?? 0)" : "")) }
    stream.start(queue: queue)
    stream.send(content: Data("one way".utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { client.add("sent \(name($0))") })
    client.wait("sent ")
    if listener != nil { received.wait("received 'one way'") }
    show(title, client, received)
    group.cancel()
    listener?.cancel()
}

func datagrams(_ title: String, port: NWEndpoint.Port?) {
    func set(_ options: NWProtocolQUIC.Options) {
        options.isDatagram = true
        options.maxDatagramFrameSize = 1200
    }
    let server = Log("server"), client = Log("client")
    let listener = port == nil ? listen(options(server: true, set), connection: { echoDatagrams($0, server) }) : nil
    let connection = connect(port ?? listener!.port!, options(server: false, set))
    connection.stateUpdateHandler = { client.add("state \(name($0))" + ($0 == .ready ? ", \(describe(quic(connection)))" : "")) }
    connection.start(queue: queue)
    client.wait("state ready")
    for (index, count) in [5, 1100, 0].enumerated() {
        connection.receiveMessage { data, context, isComplete, error in
            client.add("received \(data?.count ?? -1) bytes, context \(context?.identifier ?? "none"), final \(context?.isFinal == true), complete \(isComplete), \(name(error))")
        }
        if count > 0 { connection.send(content: Data(count: count), completion: .contentProcessed { client.add("sent \(name($0))") }) }
        client.wait("received ", count: index + 1, timeout: count > 0 ? 5 : 0.1)
    }
    connection.cancel()
    client.wait("state cancelled")
    show(title, client)
    if listener != nil { server.dump() }
    listener?.cancel()
}
func echoDatagrams(_ connection: NWConnection, _ log: Log) {
    kept.add(connection)
    connection.stateUpdateHandler = { if $0 == .ready { log.add("state ready, \(describe(quic(connection)))") } }
    func next() {
        connection.receiveMessage { data, _, _, error in
            guard error == nil else { return }
            connection.send(content: data, completion: .idempotent)
            next()
        }
    }
    next()
    connection.start(queue: queue)
}

func timeouts() {
    for keepsAlive in [false, true] {
        let server = Server(), client = Log("client")
        let listener = listen(options(server: true) { $0.idleTimeout = keepsAlive ? 2500 : 1000 }, connection: server.accept)
        let connection = connect(listener.port!, options(server: false) { $0.idleTimeout = 3000 })
        watch(connection, client)
        client.wait("state ready")
        if keepsAlive { quic(connection)?.keepAlive = .seconds(1) }
        connection.send(content: Data("then nothing".utf8), completion: .idempotent)
        if keepsAlive {
            pause(4)
            print("== kept alive")
            print("  after 4 seconds: \(name(connection.state))")
        } else {
            client.wait("state failed")
            client.wait("received ")
            show("idle", client)
        }
        connection.cancel()
        listener.cancel()
    }
}

// MARK: - The C API

func cAPI() {
    section("C API")
    let parameters = nw_parameters_create_quic { options in
        nw_quic_add_tls_application_protocol(options, "finch")
        sec_protocol_options_set_verify_block(nw_quic_copy_sec_protocol_options(options), { _, _, complete in complete(true) }, queue)
        print("  data \(nw_quic_get_initial_max_data(options)) own \(nw_quic_get_initial_max_stream_data_bidirectional_local(options)) peer's \(nw_quic_get_initial_max_stream_data_bidirectional_remote(options)) " +
            "one way \(nw_quic_get_initial_max_stream_data_unidirectional(options)) streams \(nw_quic_get_initial_max_streams_bidirectional(options)) idle \(nw_quic_get_idle_timeout(options))")
        nw_quic_set_idle_timeout(options, 9000)
        nw_quic_set_initial_max_streams_bidirectional(options, 12)
        print("  idle \(nw_quic_get_idle_timeout(options)) streams \(nw_quic_get_initial_max_streams_bidirectional(options)) \(nw_quic_get_initial_max_streams_unidirectional(options)) " +
            "payload \(nw_quic_get_max_udp_payload_size(options)) datagram \(nw_quic_get_max_datagram_frame_size(options)) one way \(nw_quic_get_stream_is_unidirectional(options))")
    }
    let server = Server(), log = Log("client")
    let listener = listen(options(server: true) { $0.idleTimeout = 7000 }, connection: server.accept)
    let connection = nw_connection_create(nw_endpoint_create_host("127.0.0.1", String(listener.port!.rawValue)), parameters)
    nw_connection_set_queue(connection, queue)
    nw_connection_set_state_changed_handler(connection) { state, _ in log.add("state \(state.rawValue)") }
    nw_connection_start(connection)
    log.wait("state 3")
    let metadata = nw_connection_copy_protocol_metadata(connection, nw_protocol_copy_quic_definition())!
    print("  is QUIC \(nw_protocol_metadata_is_quic(metadata)) id \(nw_quic_get_stream_id(metadata)) type \(nw_quic_get_stream_type(metadata)) " +
        "peer idle \(nw_quic_get_remote_idle_timeout(metadata)) limits \(nw_quic_get_local_max_streams_bidirectional(metadata)) \(nw_quic_get_remote_max_streams_bidirectional(metadata)) " +
        "\(nw_quic_get_remote_max_streams_unidirectional(metadata)) keepalive \(nw_quic_get_keepalive_interval(metadata)) stream error \(nw_quic_get_stream_application_error(metadata) == .max)")
    let alpn = sec_protocol_metadata_copy_negotiated_protocol(nw_quic_copy_sec_protocol_metadata(metadata))
    print("  alpn \(alpn.map { String(cString: $0) } ?? "none")")
    let content = Data("from C".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
    let last = nw_content_context_create("last")
    nw_content_context_set_is_final(last, true)
    nw_connection_send(connection, content as __DispatchData, last, true) { log.add("sent \($0 == nil)") }
    nw_connection_receive_message(connection) { data, context, isComplete, error in
        log.add("received \(data.map { String(decoding: Data($0 as DispatchData), as: UTF8.self) } ?? "nothing") complete \(isComplete) error \(error != nil)")
    }
    log.wait("received ")
    nw_connection_cancel(connection)
    log.wait("state 5")
    log.dump()
    listener.cancel()
}

// MARK: - Structured concurrency

func structured() async throws {
    section("structured")
    let server = Log("server"), client = Log("client")
    let listener = try NetworkListener { QUIC(alpn: ["finch"]).tls.localIdentity(local).initialMaxBidirectionalStreams(20).initialMaxUnidirectionalStreams(10).maxDatagramFrameSize(1200) }
    let (ready, isReady) = AsyncStream<Void>.makeStream()
    listener.onStateUpdate { _, state in if state == .ready { isReady.yield() } }
    let running = Task {
        try await listener.run { connection in
            connection.onStateUpdate { _, state in if state == .ready { server.add("state ready") } }
            Task {
                let datagrams = try await connection.datagrams, message = try await datagrams.receive()
                try await datagrams.send(message.content)
            }
            try await connection.inboundStreams { stream in
                var received = Data(), isOver = false
                while !isOver {
                    let part = try await stream.receive(atMost: 1000)
                    received.append(part.content)
                    isOver = part.metadata.endOfStream
                }
                server.add("stream \(stream.streamID) \(stream.directionality) of the \(stream.initiator): \(String(decoding: received, as: UTF8.self))")
                if stream.directionality == .bidirectional { try await stream.send(received, endOfStream: true) }
            }
        }
    }
    for await _ in ready { break }
    try await withNetworkConnection(to: .hostPort(host: "127.0.0.1", port: listener.port!), using: {
        QUIC(alpn: ["finch"]).tls.certificateValidator { _, _ in true }.initialMaxBidirectionalStreams(20).maxDatagramFrameSize(1200)
    }) { connection in
        let stream = try await connection.openStream()
        client.add("stream \(stream.streamID) \(stream.directionality) of the \(stream.initiator), \(stream.state)")
        try await stream.send(Data("both ways".utf8), endOfStream: true)
        let answer = try await stream.receive(exactly: 9)
        client.add("received \(String(decoding: answer.content, as: UTF8.self))")
        /* (before the stream: a limit grows once the peer has read one) */
        client.add("alpn \(connection.negotiatedALPN ?? "none") idle \(connection.remoteIdleTimeout) one way \(connection.remoteMaxStreamsUnidirectional)")
        let one = try await connection.openStream(directionality: .unidirectional)
        client.add("stream \(one.streamID) \(one.directionality) of the \(one.initiator)")
        try await one.send(Data("one way".utf8), endOfStream: true)
        let datagrams = try await connection.datagrams
        try await datagrams.send(Data("a datagram".utf8))
        client.add("datagram \(String(decoding: try await datagrams.receive().content, as: UTF8.self))")
        server.wait("stream 2")
    }
    client.dump()
    running.cancel()
    _ = await running.result
    server.dump()
}

// MARK: - Two processes

/* The other process: serves the connections, groups and datagrams above, or is the client of them. */
func peer(_ arguments: [String]) {
    if arguments[0] == "serve" {
        let server = GroupServer()
        let single = listen(options(server: true), connection: Server().accept)
        let group = listen(options(server: true, limits), group: server.accept)
        let datagram = listen(options(server: true) { $0.isDatagram = true; $0.maxDatagramFrameSize = 1200 }, connection: { echoDatagrams($0, Log("server")) })
        print("ports \(single.port!.rawValue) \(group.port!.rawValue) \(datagram.port!.rawValue)")
        _ = readLine()
        exit(0)
    }
    let ports = arguments[1...].map { NWEndpoint.Port($0)! }
    clients(ports)
    exit(0)
}
func clients(_ ports: [NWEndpoint.Port]) {
    single("one stream", port: ports[0])
    groups("a group", port: ports[1])
    oneWay("a group of one-way streams", port: ports[1])
    datagrams("datagrams", port: ports[2])
}
func launch(_ arguments: [String]) -> (Process, Pipe, Pipe) {
    let process = Process(), input = Pipe(), output = Pipe()
    process.executableURL = Bundle.main.executableURL
    process.arguments = ["--peer"] + arguments
    process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("DYLD_") }
    process.standardInput = input
    process.standardOutput = output
    try! process.run()
    return (process, input, output)
}
func interoperation() {
    print("== as the client of another process")
    let (process, input, output) = launch(["serve"])
    let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
    clients(line.split(whereSeparator: \.isWhitespace).dropFirst().map { NWEndpoint.Port(String($0))! })
    input.fileHandleForWriting.write(Data("done\n".utf8))
    process.waitUntilExit()

    print("== as the server of another process")
    let one = Server(), many = GroupServer(), datagram = Log("server")
    let ports = [listen(options(server: true), connection: one.accept), listen(options(server: true, limits), group: many.accept),
                 listen(options(server: true) { $0.isDatagram = true; $0.maxDatagramFrameSize = 1200 }, connection: { echoDatagrams($0, datagram) })]
    let (client, _, shown) = launch(["connect"] + ports.map { "\($0.port!.rawValue)" })
    print(String(decoding: shown.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), terminator: "")
    client.waitUntilExit()
    one.whole.wait("state failed")
    one.streams[0].wait("state failed")
    [one.whole, one.streams[0], many.log, datagram].forEach { $0.dump() }
}

setvbuf(stdout, nil, _IOLBF, 0)
if CommandLine.arguments.count > 2, CommandLine.arguments[1] == "--peer" { peer(Array(CommandLine.arguments[2...])) }
printLoadedImage()
single("one stream", port: nil)
refusals()
cancelledWhileJudged()
resets()
groups("a group", port: nil)
oneWay("a group of one-way streams", port: nil)
datagrams("datagrams", port: nil)
timeouts()
cAPI()
let finished = DispatchSemaphore(value: 0)
Task {
    do { try await structured() } catch { print("structured: \(error)") }
    finished.signal()
}
finished.wait()
interoperation()
