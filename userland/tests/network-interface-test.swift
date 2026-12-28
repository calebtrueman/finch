// SPDX-License-Identifier: MIT OR Apache-2.0
// The interfaces a connection or a listener must or mustn't use, with loopback alone, so that it is the
// same on any computer: what goes over lo0, what may not, and what a listener that may not is sent.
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
let identity: sec_identity_t = {
    var key: UnsafeMutablePointer<UInt8>?, certificate: UnsafeMutablePointer<UInt8>?
    var keyLength: Int32 = 0, certificateLength: Int32 = 0
    precondition(makeIdentity(&key, &keyLength, &certificate, &certificateLength) == 0, "no identity")
    let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary
    let secKey = SecKeyCreateWithData(Data(bytes: key!, count: Int(keyLength)) as CFData, attributes, nil)!
    let secCertificate = SecCertificateCreateWithData(nil, Data(bytes: certificate!, count: Int(certificateLength)) as CFData)!
    return sec_identity_create(identityCreate(nil, secCertificate, secKey)!.takeRetainedValue())!
}()

let queue = DispatchQueue(label: "test")
func shown(_ endpoint: NWEndpoint?) -> String { if case let .hostPort(host, _)? = endpoint { return "\(host)" } else { return "none" } }
func shown(_ path: NWPath?) -> String {
    guard let path else { return "none" }
    return "\(path), uses loopback \(path.usesInterfaceType(.loopback)), from \(shown(path.localEndpoint)) to \(shown(path.remoteEndpoint))"
}
func quic(server: Bool) -> NWParameters {
    let options = NWProtocolQUIC.Options(alpn: ["finch"])
    if server { sec_protocol_options_set_local_identity(options.securityProtocolOptions, identity) }
    else { sec_protocol_options_set_verify_block(options.securityProtocolOptions, { _, _, complete in complete(true) }, queue) }
    return NWParameters(quic: options)
}
let kinds: [(name: String, make: (_ server: Bool) -> NWParameters)] = [("TCP", { _ in .tcp }), ("UDP", { _ in .udp }), ("QUIC", quic)]

/// A listener that echoes, and which peers it has had.
final class Server {
    let listener: NWListener, log = Log("server")
    init(_ parameters: NWParameters) {
        listener = try! NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if $0 == .ready { ready.signal() } }
        listener.newConnectionHandler = { [log] connection in
            connection.stateUpdateHandler = { if $0 == .ready { log.add("served, path \(shown(connection.currentPath))") } }
            connection.receive(minimumIncompleteLength: 1, maximumLength: 100) { data, _, _, _ in connection.send(content: data, completion: .idempotent) }
            connection.start(queue: queue)
        }
        listener.start(queue: queue)
        ready.wait()
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
patience = 60
printLoadedImage()

section("the monitor's interface")
let found = DispatchSemaphore(value: 0), monitor = NWPathMonitor(requiredInterfaceType: .loopback)
nonisolated(unsafe) var lo0: NWInterface!
monitor.pathUpdateHandler = {
    if lo0 == nil, let first = $0.availableInterfaces.first {
        print("  \($0.status) \(first) \(first.type) \(first.index)")
        lo0 = first
        found.signal()
    }
}
monitor.start(queue: queue)
guard found.wait(timeout: .now() + patience) == .success else { print("  none"); exit(1) }
monitor.cancel()

let limits: [(name: String, set: (NWParameters) -> Void)] = [
    ("nothing said", { _ in }),
    ("loopback required", { $0.requiredInterfaceType = .loopback }),
    ("lo0 required", { $0.requiredInterface = lo0 }),
    ("cellular required", { $0.requiredInterfaceType = .cellular }),     // (which no Mac has)
    ("lo0 and cellular required", { $0.requiredInterface = lo0; $0.requiredInterfaceType = .cellular }),
    ("loopback prohibited", { $0.prohibitedInterfaceTypes = [.loopback] }),
    ("lo0 prohibited", { $0.prohibitedInterfaces = [lo0] }),
    ("lo0 required and prohibited", { $0.requiredInterface = lo0; $0.prohibitedInterfaces = [lo0] }),
    ("cellular prohibited", { $0.prohibitedInterfaceTypes = [.cellular] }),
]
for (kind, make) in kinds {
    let server = Server(make(true)), port = server.listener.port!
    for (name, set) in limits {
        for host in ["127.0.0.1", "localhost"] + (name.hasSuffix("0 required") || name.hasSuffix("loopback required") ? ["192.0.2.1"] : []) {
            section("\(kind) to \(host), \(name)")
            server.log.reset()
            let parameters = make(false), log = Log("client")
            set(parameters)
            let connection = NWConnection(host: .init(host), port: port, using: parameters)
            connection.stateUpdateHandler = { state in
                log.add("state \(describe(state))")
                if case .waiting = state { log.add("over \(log.all.count)") } else if state == .ready { log.add("over") }
            }
            connection.start(queue: queue)
            /* (one that has no interface waits, prepares, and waits again) */
            log.wait("over")
            usleep(100_000)
            let isReady = log.all.contains("state ready")
            if isReady {
                connection.send(content: Data("hello".utf8), completion: .idempotent)
                connection.receive(minimumIncompleteLength: 1, maximumLength: 100) { data, _, _, _ in log.add("got \(text(data))") }
                log.wait("got ")
            }
            for line in log.all where !line.hasPrefix("over") { print("  \(line)") }
            /* (which of localhost's two addresses comes first isn't fixed) */
            print("  path \(shown(connection.currentPath).replacingOccurrences(of: "::1", with: host == "localhost" ? "127.0.0.1" : "::1"))")
            if !isReady { print("  the server heard of it: \(!server.log.all.isEmpty)") }
            connection.cancel()
        }
    }
    server.listener.cancel()
}
for (kind, make) in kinds {
    for (name, set) in limits {
        section("a \(kind) listener, \(name)")
        let parameters = make(true)
        set(parameters)
        let server = Server(parameters), log = Log("client")
        let connection = NWConnection(host: "127.0.0.1", port: server.listener.port!, using: make(false))
        connection.stateUpdateHandler = { if $0 == .ready { connection.send(content: Data("hello".utf8), completion: .idempotent) } }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 100) { data, _, _, _ in if let data { log.add("got \(text(data))") } }
        connection.start(queue: queue)
        /* (nothing that says no has one answer on both: a client is refused, or let go, or hears nothing) */
        let isOpen = ["nothing said", "loopback required", "lo0 required", "cellular prohibited"].contains(name)
        if isOpen { log.wait("got ") } else { usleep(700_000) }
        print("  answered: \(log.all.contains("got 'hello'")), \(server.log.all.first ?? "not served")")
        connection.cancel()
        server.listener.cancel()
    }
}
