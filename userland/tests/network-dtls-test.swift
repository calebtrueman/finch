// SPDX-License-Identifier: MIT OR Apache-2.0
// DTLS and pre-shared keys in Network.framework, over loopback: messages and their sizes, versions,
// refused certificates and keys as both sides see them, packets lost, doubled, late and made up;
// Secure Transport's own DTLS, with its cookie; then the exchange again between two processes, of
// which the second has the system's own frameworks (on a Mac that is Apple's, so under Finch's
// frameworks this is Finch with Apple, both ways).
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

func identity() -> SecIdentity {
    var key: UnsafeMutablePointer<UInt8>?, certificate: UnsafeMutablePointer<UInt8>?
    var keyLength: Int32 = 0, certificateLength: Int32 = 0
    precondition(makeIdentity(&key, &keyLength, &certificate, &certificateLength) == 0, "no identity")
    let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary
    let secKey = SecKeyCreateWithData(Data(bytes: key!, count: Int(keyLength)) as CFData, attributes, nil)!
    let secCertificate = SecCertificateCreateWithData(nil, Data(bytes: certificate!, count: Int(certificateLength)) as CFData)!
    return identityCreate(nil, secCertificate, secKey)!.takeRetainedValue()
}

typealias Options = sec_protocol_options_t
typealias Setting = (Options) -> Void
let queue = DispatchQueue(label: "test")
let local = identity()
let kept = Kept()
final class Kept: @unchecked Sendable {
    private let lock = NSLock()
    private var objects: [Any] = []
    func add(_ object: Any) { lock.withLock { objects.append(object) } }
}

let own: Setting = { sec_protocol_options_set_local_identity($0, sec_identity_create(local)!) }
func judge(_ accept: Bool) -> Setting { { sec_protocol_options_set_verify_block($0, { _, _, complete in complete(accept) }, queue) } }
func all(_ settings: Setting...) -> Setting { { options in settings.forEach { $0(options) } } }
func dispatchData(_ string: String) -> __DispatchData { string.utf8.withContiguousStorageIfAvailable { DispatchData(bytes: UnsafeRawBufferPointer($0)) }! as __DispatchData }
func bytes(_ data: __DispatchData?) -> Data? { data.map { Data($0 as DispatchData) } }
func key(_ key: String, _ identity: String, suite: UInt16? = 0x00a8) -> Setting {
    { options in
        sec_protocol_options_add_pre_shared_key(options, dispatchData(key), dispatchData(identity))
        if let suite { sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: suite)!) }
    }
}
func alpn(_ names: String...) -> Setting { { options in names.forEach { sec_protocol_options_add_tls_application_protocol(options, $0) } } }
func versions(_ low: tls_protocol_version_t, _ high: tls_protocol_version_t) -> Setting {
    { sec_protocol_options_set_min_tls_protocol_version($0, low); sec_protocol_options_set_max_tls_protocol_version($0, high) }
}
func parameters(_ setting: Setting, udp: Bool = true) -> NWParameters {
    let options = NWProtocolTLS.Options()
    setting(options.securityProtocolOptions)
    return udp ? NWParameters(dtls: options) : NWParameters(tls: options)
}

func describe(_ connection: NWConnection) -> String {
    guard let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else { return "no metadata" }
    let security = metadata.securityProtocolMetadata
    var keys = ""
    if sec_protocol_metadata_access_pre_shared_keys(security, { keys += " \(text(bytes($0))) of \(text(bytes($1)))" }) { keys = ", keys" + keys }
    let name = sec_protocol_metadata_copy_negotiated_protocol(security)
    return String(sec_protocol_metadata_get_negotiated_tls_protocol_version(security).rawValue, radix: 16) + " suite " +
        String(sec_protocol_metadata_get_negotiated_tls_ciphersuite(security).rawValue, radix: 16) + " alpn \(name.map { String(cString: $0) } ?? "none") size \(connection.maximumDatagramSize)" + keys
}

/// Logs what a connection does, and answers what comes if it's a server.
func watch(_ connection: NWConnection, _ log: Log, answers: Bool = false, size: Int = 1500) {
    kept.add(connection)
    connection.stateUpdateHandler = { [unowned connection] state in log.add("state \(describe(state))" + (state == .ready ? ", \(describe(connection))" : "")) }
    /* (what a receive gets when the app cancels isn't always the same on macOS) */
    func take(_ data: Data?, _ context: NWConnection.ContentContext?, _ isComplete: Bool, _ error: NWError?) {
        if data == nil, !answers, error == nil || error == .posix(.ECANCELED) { return }
        log.add("got \(text(data)) in '\(context?.identifier ?? "nothing")' final \(context?.isFinal ?? false) complete \(isComplete)" + (error.map { " error \($0.debugDescription)" } ?? ""))
        if answers, let data { connection.send(content: data, completion: .idempotent) }
        if data != nil { next() }
    }
    func next() {
        if connection.parameters.defaultProtocolStack.transportProtocol is NWProtocolUDP.Options { connection.receiveMessage(completion: take) }
        else { connection.receive(minimumIncompleteLength: 1, maximumLength: 1000, completion: take) }
    }
    next()
}

func listen(_ parameters: NWParameters, _ accept: @escaping (NWConnection) -> Void) -> NWListener {
    let listener = try! NWListener(using: parameters)
    let ready = DispatchSemaphore(value: 0)
    listener.stateUpdateHandler = { if $0 == .ready { ready.signal() } }
    listener.newConnectionHandler = { accept($0); $0.start(queue: queue) }
    listener.start(queue: queue)
    ready.wait()
    kept.add(listener)
    return listener
}

/// A connection, a word each way, and what `then` does; or how it fails, on both sides.
func exchange(_ title: String, udp: Bool = true, server: Setting = own, client: Setting = judge(true), relay: Relay? = nil, fails: Bool = false, _ then: (NWConnection, Log) -> Void = { _, _ in }) {
    section(title)
    let served = Log("server"), asked = Log("client")
    let listener = listen(parameters(server, udp: udp)) { watch($0, served, answers: true) }
    relay?.start(to: listener.port!.rawValue)
    let port = relay.map { NWEndpoint.Port(rawValue: $0.port)! } ?? listener.port!
    talk(NWConnection(host: "127.0.0.1", port: port, using: parameters(client, udp: udp)), asked, fails: fails, then)
    served.wait(fails ? "state failed" : "got nil")
    asked.dump()
    served.dump()
    listener.cancel()
    relay?.stop()
}
func talk(_ connection: NWConnection, _ log: Log, fails: Bool, _ then: (NWConnection, Log) -> Void) {
    watch(connection, log)
    connection.start(queue: queue)
    if fails {
        log.wait("state waiting")
        connection.cancel()
        log.wait("state cancelled")
        return
    }
    log.wait("state ready")
    connection.send(content: Data("hello".utf8), completion: .contentProcessed { log.add("sent \($0.map(\.debugDescription) ?? "hello")") })
    log.wait("got 'hello'")
    then(connection, log)
    connection.cancel()
    log.wait("state cancelled")
}

/// Passes datagrams between a client and a server, or does what the test says with them.
final class Relay: @unchecked Sendable {
    enum Fate { case pass, lose, double, hold }
    private let decide: (_ index: Int, _ fromClient: Bool) -> Fate
    private(set) var port: UInt16 = 0
    private var front: Int32 = -1, back: Int32 = -1
    private let lock = NSLock()
    private var client = sockaddr_in()
    init(_ decide: @escaping (_ index: Int, _ fromClient: Bool) -> Fate) { self.decide = decide }

    static func address<T>(_ address: inout sockaddr_in, _ call: (UnsafeMutablePointer<sockaddr>) -> T) -> T {
        withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1, call) }
    }
    func start(to server: UInt16) {
        front = socket(AF_INET, SOCK_DGRAM, 0)
        back = socket(AF_INET, SOCK_DGRAM, 0)
        var here = PlainSocket.loopback(0), there = PlainSocket.loopback(server), length = socklen_t(16)
        precondition(Self.address(&here) { bind(front, $0, 16) + getsockname(front, $0, &length) } == 0)
        precondition(Self.address(&there) { connect(back, $0, 16) } == 0)
        port = UInt16(bigEndian: here.sin_port)
        for fromClient in [true, false] { Thread.detachNewThread { self.run(fromClient) } }
    }
    func stop() { [front, back].forEach { shutdown($0, SHUT_RDWR); Darwin.close($0) } }
    private func pass(_ data: Data, _ fromClient: Bool) {
        data.withUnsafeBytes { bytes in
            if fromClient { _ = send(back, bytes.baseAddress, bytes.count, 0); return }
            var to = lock.withLock { client }
            _ = Self.address(&to) { sendto(front, bytes.baseAddress, bytes.count, 0, $0, 16) }
        }
    }
    private func run(_ fromClient: Bool) {
        var buffer = [UInt8](repeating: 0, count: 65_536), index = 0
        var held: Data?
        while true {
            var from = sockaddr_in(), length = socklen_t(16)
            let count = Self.address(&from) { recvfrom(fromClient ? front : back, &buffer, buffer.count, 0, $0, &length) }
            if count < 0 {
                if errno == ECONNREFUSED { continue }
                return
            }
            if fromClient { lock.withLock { client = from } }
            let data = Data(buffer.prefix(count))
            defer { index += 1 }
            switch decide(index, fromClient) {
            case .lose: continue
            case .hold: held = data; continue
            case .double: pass(data, fromClient)
            case .pass: break
            }
            pass(data, fromClient)
            if let late = held { pass(late, fromClient); held = nil }
        }
    }
    /// A datagram that neither side sent, to the server as if from the client.
    func forge(_ data: Data) { pass(data, true) }
}

// MARK: - The sections

func messages() {
    exchange("messages") { connection, log in
        for size in [1200, 1400, 9000, 16_384, 16_385, 20_000] {
            connection.send(content: Data(repeating: 65, count: size), completion: .contentProcessed { log.add("sent \(size): \($0?.debugDescription ?? "ok")") })
            log.wait("sent \(size)")
            if size <= 9000 { log.wait("got \(size)") }
        }
        connection.send(content: Data("part".utf8), isComplete: false, completion: .contentProcessed { log.add("sent part: \($0?.debugDescription ?? "ok")") })
        log.wait("sent part")
        connection.send(content: Data("final".utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { log.add("sent final: \($0?.debugDescription ?? "ok")") })
        connection.send(content: Data("after".utf8), completion: .contentProcessed { log.add("sent after: \($0?.debugDescription ?? "ok")") })
        log.wait("got 'after'")
    }
    exchange("DTLS 1.0", server: all(own, versions(.DTLSv10, .DTLSv12)), client: all(judge(true), versions(.DTLSv10, .DTLSv10)))
    exchange("TLS versions say nothing about DTLS", server: all(own, versions(.TLSv12, .TLSv13)), client: all(judge(true), versions(.TLSv13, .TLSv13)))
    exchange("application protocols", server: all(own, alpn("one", "two")), client: all(judge(true), alpn("two")))
    exchange("a client's certificate", server: all(own, judge(true), { sec_protocol_options_set_peer_authentication_required($0, true) }), client: all(judge(true), own))
}

func refusals() {
    exchange("refused by the app", client: judge(false), fails: true)
    exchange("refused by SecTrust", client: { _ in }, fails: true)
    exchange("no certificate from the client", server: all(own, judge(true), { sec_protocol_options_set_peer_authentication_required($0, true) }), fails: true)
    exchange("no identity", server: { _ in }, fails: true)
    exchange("over TCP, refused by the app", udp: false, client: judge(false), fails: true)
    exchange("over TCP, refused by SecTrust", udp: false, client: { _ in }, fails: true)
}

func preSharedKeys() {
    for udp in [true, false] {
        let how = udp ? "DTLS" : "TLS"
        exchange("\(how), a key", udp: udp, server: key("secret", "me"), client: key("secret", "me"))
        exchange("\(how), a key and no suite", udp: udp, server: key("secret", "me", suite: nil), client: key("secret", "me", suite: nil))
        exchange("\(how), the second of two", udp: udp, server: all(key("first", "1"), key("second", "2")), client: key("second", "2"))
        exchange("\(how), an unknown identity", udp: udp, server: key("secret", "me"), client: key("secret", "you"), fails: true)
        exchange("\(how), a server with a certificate alone", udp: udp, client: key("secret", "me"), fails: true)
        exchange("\(how), a client without a key", udp: udp, server: all(own, key("secret", "me")), fails: true)
        let hints = Log("selection")
        func choose(_ answer: String?) -> Setting {
            { sec_protocol_options_set_pre_shared_key_selection_block($0, { _, hint, complete in
                hints.add("hint \(text(bytes(hint)))")
                complete(answer.map(dispatchData))
            }, queue) }
        }
        let server = all(key("first", "1"), key("second", "2"), { sec_protocol_options_set_tls_pre_shared_key_identity_hint($0, dispatchData("a hint")) })
        exchange("\(how), an identity chosen", udp: udp, server: server, client: all(key("first", "1"), key("second", "2"), choose("2")))
        exchange("\(how), none chosen", udp: udp, server: server, client: all(key("first", "1"), choose(nil)), fails: true)
        exchange("\(how), a stranger chosen", udp: udp, server: server, client: all(key("first", "1"), choose("9")), fails: true)
        hints.dump()
    }
    exchange("TLS, another key", udp: false, server: key("secret", "me"), client: key("other", "me"), fails: true)
    for suite in [0x00a9, 0x00ae, 0x008c, 0x008d, 0xc035, 0xccac] as [UInt16] {
        exchange("TLS, suite \(String(suite, radix: 16))", udp: false, server: key("secret", "me", suite: suite), client: key("secret", "me", suite: suite))
    }
    /* (records that don't verify are ignored, so nothing says the keys differ) */
    section("DTLS, another key")
    let served = Log("server"), asked = Log("client")
    let listener = listen(parameters(key("secret", "me"))) { watch($0, served) }
    let connection = NWConnection(host: "127.0.0.1", port: listener.port!, using: parameters(key("other", "me")))
    watch(connection, asked)
    connection.start(queue: queue)
    served.wait("state preparing")
    usleep(500_000)
    connection.cancel()
    asked.wait("state cancelled")
    asked.dump()
    served.dump()
    listener.cancel()
}

/// The system judges certificates while a connection goes on: what the app says then is done.
/// (Finch's reads its trust settings for that, here from a pipe that nobody has written to yet;
/// macOS's takes no notice of it and has refused by then.)
func cancelledWhileJudged() {
    for udp in [true, false] {
        section("cancelled while the certificate is judged, \(udp ? "DTLS" : "TLS")")
        var root = Array("/tmp/finch-network-dtls.XXXXXX".utf8CString)
        guard mkdtemp(&root) != nil else { return print("  no folder") }
        let folder = String(cString: root), pipe = folder + "/Library/Security/Trust Settings/Admin.plist"
        try? FileManager.default.createDirectory(atPath: (pipe as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        mkfifo(pipe, 0o600)
        setenv("FINCH_TRUST_SETTINGS_ROOT", folder, 1)
        let served = Log("server"), asked = Log("client")
        let listener = listen(parameters(own, udp: udp)) { watch($0, served) }
        let connection = NWConnection(host: "127.0.0.1", port: listener.port!, using: parameters({ _ in }, udp: udp))
        watch(connection, asked)
        connection.start(queue: queue)
        served.wait("state preparing")
        usleep(500_000)
        connection.cancel()
        print("  cancelled: \(asked.wait("state cancelled")), was ready: \(asked.all.contains { $0.hasPrefix("state ready") })")
        /* (whoever reads it goes on) */
        for _ in 0..<20 {
            let end = open(pipe, O_WRONLY | O_NONBLOCK)
            if end >= 0 { close(end) }
            usleep(10_000)
        }
        unsetenv("FINCH_TRUST_SETTINGS_ROOT")
        try? FileManager.default.removeItem(atPath: folder)
        listener.cancel()
    }
}

func losses() {
    exchange("the first packet lost", relay: Relay { index, fromClient in fromClient && index == 0 ? .lose : .pass })
    exchange("the server's last flight lost", relay: Relay { index, fromClient in !fromClient && index == 1 ? .lose : .pass })
    exchange("everything doubled", relay: Relay { _, _ in .double }) { connection, log in
        for word in ["one", "two"] { connection.send(content: Data(word.utf8), completion: .idempotent); log.wait("got '\(word)'") }
    }
    exchange("a message overtaken", relay: Relay { index, fromClient in fromClient && index == 3 ? .hold : .pass }) { connection, log in
        for word in ["early", "late"] { connection.send(content: Data(word.utf8), completion: .contentProcessed { _ in }) }
        log.wait("got '", count: 3)
    }
    let relay = Relay { _, _ in .pass }
    exchange("forged and broken packets", relay: relay) { connection, log in
        let header: [UInt8] = [23, 0xfe, 0xfd, 0, 1, 0, 0, 0, 0, 0, 9]
        relay.forge(Data([1]))
        relay.forge(Data(header + [0, 40] + [UInt8](repeating: 7, count: 40)))
        relay.forge(Data(header + [255, 255, 1, 2, 3]))
        relay.forge(Data([21, 0xfe, 0xfd, 0, 0, 0, 0, 0, 0, 0, 9, 0, 2, 2, 40]))
        relay.forge(Data(repeating: 0xff, count: 1500))
        connection.send(content: Data("still here".utf8), completion: .contentProcessed { _ in })
        log.wait("got 'still here'")
    }
}

func many() {
    section("many at once")
    let served = Log("server"), asked = Log("clients")
    let listener = listen(parameters(own)) { connection in
        kept.add(connection)
        connection.receiveMessage { data, _, _, _ in connection.send(content: data, completion: .idempotent); served.add("got") }
    }
    let connections = (0..<50).map { index in
        let connection = NWConnection(host: "127.0.0.1", port: listener.port!, using: parameters(judge(true)))
        connection.receiveMessage { data, _, _, _ in asked.add(data == Data("number \(index)".utf8) ? "right" : "wrong") }
        connection.start(queue: queue)
        connection.send(content: Data("number \(index)".utf8), completion: .idempotent)
        return connection
    }
    print("  all answered: \(asked.wait("right", count: 50, timeout: 2 * patience)), taken: \(served.wait("got", count: 50))")
    connections.forEach { $0.cancel() }
    listener.cancel()

    /* Without DTLS nothing is sent again, so each one's first datagram has to reach its own connection. */
    section("many at once, plain")
    let heard = Log("server"), told = Log("clients")
    let plain = listen(.udp) { connection in
        kept.add(connection)
        connection.receiveMessage { data, _, _, _ in connection.send(content: data, completion: .idempotent); heard.add("got") }
    }
    let peers = (0..<100).map { index in
        let connection = NWConnection(host: "127.0.0.1", port: plain.port!, using: .udp)
        connection.receiveMessage { data, _, _, _ in told.add(data == Data("number \(index)".utf8) ? "right" : "wrong") }
        connection.start(queue: queue)
        connection.send(content: Data("number \(index)".utf8), completion: .idempotent)
        return connection
    }
    print("  all answered: \(told.wait("right", count: 100)), wrongly: \(told.all.filter { $0 == "wrong" }.count)")
    peers.forEach { $0.cancel() }
    plain.cancel()
}

func cAPI() {
    section("C API")
    let log = Log("client"), served = Log("server")
    let listener = listen(parameters(own)) { watch($0, served, answers: true) }
    let made = nw_parameters_create_secure_udp({ judge(true)(nw_tls_copy_sec_protocol_options($0)) }, { _ in })
    let connection = nw_connection_create(nw_endpoint_create_host("127.0.0.1", String(listener.port!.rawValue)), made)
    nw_connection_set_queue(connection, queue)
    nw_connection_set_state_changed_handler(connection) { state, _ in log.add("state \(state.rawValue)") }
    nw_connection_start(connection)
    guard log.wait("state 3"), let metadata = nw_connection_copy_protocol_metadata(connection, nw_protocol_copy_tls_definition()) else {
        print("  not ready, or without TLS's metadata")
        nw_connection_cancel(connection)
        listener.cancel()
        return log.dump()
    }
    print("  is TLS \(nw_protocol_metadata_is_tls(metadata)) version \(String(sec_protocol_metadata_get_negotiated_tls_protocol_version(nw_tls_copy_sec_protocol_metadata(metadata)).rawValue, radix: 16))")
    nw_connection_receive_message(connection) { data, _, isComplete, _ in log.add("got \(text(bytes(data))) complete \(isComplete)") }
    nw_connection_send(connection, dispatchData("from C"), nw_content_context_create("one"), true) { log.add("sent \($0 == nil)") }
    log.wait("got ")
    nw_connection_cancel(connection)
    log.wait("state 5")
    log.dump()
    listener.cancel()
}

// MARK: - Secure Transport

/// One end of an exchange held in memory. (macOS reads a record's header by itself, then the rest.)
final class End {
    var inbox = Data()
    var outbox: (Data) -> Void = { _ in }
    let context: SSLContext
    init(_ side: SSLProtocolSide) {
        context = SSLCreateContext(nil, side, .datagramType)!
        SSLSetIOFuncs(context, { connection, data, length in
            let end = Unmanaged<End>.fromOpaque(connection).takeUnretainedValue()
            let count = min(end.inbox.count, length.pointee)
            end.inbox.copyBytes(to: data.assumingMemoryBound(to: UInt8.self), count: count)
            end.inbox = Data(end.inbox.dropFirst(count))
            let isShort = count < length.pointee
            length.pointee = count
            return isShort ? errSSLWouldBlock : noErr
        }, { connection, data, length in
            Unmanaged<End>.fromOpaque(connection).takeUnretainedValue().outbox(Data(bytes: data, count: length.pointee))
            return noErr
        })
        SSLSetConnection(context, Unmanaged.passUnretained(self).toOpaque())
        SSLSetProtocolVersionMin(context, .dtlsProtocol12)
        SSLSetProtocolVersionMax(context, .dtlsProtocol12)
    }
}
func secureTransport() {
    section("Secure Transport")
    let client = End(.clientSide), server = End(.serverSide)
    client.outbox = { server.inbox.append($0) }
    server.outbox = { client.inbox.append($0) }
    SSLSetCertificate(server.context, [local] as CFArray)
    print("  cookie \(SSLSetDatagramHelloCookie(server.context, "a cookie", 8)), too long \(SSLSetDatagramHelloCookie(server.context, [UInt8](repeating: 0, count: 33), 33))")
    var size = 0
    print("  record size \(SSLSetMaxDatagramRecordSize(client.context, 1200)) \(SSLGetMaxDatagramRecordSize(client.context, &size)) \(size)")
    print("  a TLS version \(SSLSetProtocolVersionMax(client.context, .tlsProtocol12))")
    SSLSetSessionOption(client.context, .breakOnServerAuth, true)
    var ours: OSStatus = errSSLWouldBlock, theirs: OSStatus = errSSLWouldBlock, judged = 0
    for _ in 0..<50 where ours != noErr || theirs != noErr {
        if ours != noErr { ours = SSLHandshake(client.context) }
        if ours == errSSLPeerAuthCompleted { judged += 1 }
        if theirs != noErr { theirs = SSLHandshake(server.context) }
    }
    /* (macOS's stays at DTLS 1.0 and never asks for the cookie; Finch's does what was set) */
    print("  handshake \(ours) \(theirs), judged \(judged)")
    var done = 0
    for word in ["one", "two"] { print("  write \(SSLWrite(client.context, word, 3, &done)) \(done)") }
    var buffer = [UInt8](repeating: 0, count: 100)
    for _ in 0..<3 {
        let status = SSLRead(server.context, &buffer, 100, &done)
        print("  read \(status) \(text(Data(buffer.prefix(done))))")
    }
    print("  close \(SSLClose(client.context)), then read \(SSLRead(server.context, &buffer, 100, &done))")
}

// MARK: - Two processes

/* The other process: a server with a certificate and one with a key, or the client of them. */
func servers(_ log: Log) -> [NWListener] {
    [listen(parameters(all(own, alpn("finch")))) { watch($0, log, answers: true) }, listen(parameters(key("secret", "me"))) { watch($0, log, answers: true) },
     listen(parameters(key("secret", "me"), udp: false)) { watch($0, log, answers: true) }]
}
func clients(_ ports: [NWEndpoint.Port]) {
    /* one refused, first: macOS takes up an accepted session again without asking */
    let log = Log("client")
    talk(NWConnection(host: "127.0.0.1", port: ports[0], using: parameters(judge(false))), log, fails: true) { _, _ in }
    log.dump()
    for (port, setting, udp) in [(ports[0], all(judge(true), alpn("finch")), true), (ports[1], key("secret", "me"), true), (ports[2], key("secret", "me"), false)] {
        let log = Log("client")
        talk(NWConnection(host: "127.0.0.1", port: port, using: parameters(setting, udp: udp)), log, fails: false) { connection, log in
            guard udp else { return }
            connection.send(content: Data(repeating: 65, count: 5000), completion: .idempotent)
            log.wait("got 5000")
        }
        log.dump()
    }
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
    section("as the client of another process")
    let (process, input, output) = launch(["serve"])
    let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
    let ports = line.split(whereSeparator: \.isWhitespace).compactMap { NWEndpoint.Port(String($0)) }
    if ports.count == 3 { clients(ports) } else { print("  it has no ports: \(line)") }
    input.fileHandleForWriting.write(Data("done\n".utf8))
    process.waitUntilExit()

    section("as the server of another process")
    let log = Log("server")
    let (client, _, shown) = launch(["connect"] + servers(log).map { "\($0.port!.rawValue)" })
    print(String(decoding: shown.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), terminator: "")
    client.waitUntilExit()
    log.wait("got nil", count: 4)
    log.dump()
}

setvbuf(stdout, nil, _IOLBF, 0)
patience = 60
if CommandLine.arguments.count > 2, CommandLine.arguments[1] == "--peer" {
    if CommandLine.arguments[2] == "serve" {
        let listeners = servers(Log("server"))
        print(listeners.map { "\($0.port!.rawValue)" }.joined(separator: " "))
        _ = readLine()
    } else {
        clients(CommandLine.arguments[3...].map { NWEndpoint.Port($0)! })
    }
    exit(0)
}
printLoadedImage()
messages()
refusals()
cancelledWhileJudged()
preSharedKeys()
losses()
many()
cAPI()
secureTransport()
interoperation()
