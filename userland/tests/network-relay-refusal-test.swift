// SPDX-License-Identifier: MIT OR Apache-2.0
// Relays, over loopback: what isn't compared with Apple's. Finch's alone, for one of these reasons:
// a relay asks for a password (macOS might ask the user), Apple's does it another way (it goes to
// DNS for a chain of an HTTP/3 and an HTTP/2 relay, and for a connection with an Oblivious HTTP
// configuration), or takes minutes. Nothing here may be reached without its relay.
import Darwin
import Foundation
import Network
import Security

let queue = DispatchQueue(label: "test")
let tcpEcho = EchoServer(udp: false), udpEcho = EchoServer(udp: true)
let first = TestRelay("first"), second = TestRelay("second")

@discardableResult
func through(_ title: String, _ relays: [TestRelay], _ configurations: [ProxyConfiguration], _ base: NWParameters = .tcp, fails: Bool = true, logs: Bool = true,
             _ body: (NWConnection, Log) -> Void = { _, _ in }) -> TimeInterval {
    section(title)
    relays.forEach { $0.log.reset() }
    let log = Log("client"), context = NWParameters.PrivacyContext(description: "relays"), began = Date()
    context.proxyConfigurations = configurations
    base.setPrivacyContext(context)
    let connection = NWConnection(host: "example.test", port: .init(rawValue: base.isUDP ? udpEcho.port : tcpEcho.port)!, using: base)
    connection.stateUpdateHandler = { log.add("state \(describe($0))") }
    connection.start(queue: queue)
    log.wait(fails ? "state waiting" : "state ready", timeout: 15)
    let took = Date().timeIntervalSince(began)
    body(connection, log)
    connection.cancel()
    log.wait("state cancelled")
    usleep(100_000)
    if logs { dump([log] + relays.map(\.log)) }
    return took
}
extension NWParameters { var isUDP: Bool { defaultProtocolStack.transportProtocol is NWProtocolUDP.Options } }
func relays(_ hops: ProxyConfiguration.RelayHop...) -> ProxyConfiguration { ProxyConfiguration(relayHops: hops) }

func hello(_ connection: NWConnection, _ log: Log) {
    connection.send(content: Data("hello".utf8), completion: .contentProcessed { log.add("sent \($0?.debugDescription ?? "hello")") })
    connection.receive(minimumIncompleteLength: 1, maximumLength: 100) { data, _, _, error in log.add("got \(text(data)) \(error?.debugDescription ?? "")") }
    log.wait("got")
}

setvbuf(stdout, nil, _IOLBF, 0)
guard dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_FinchSSLRefusePeer") != nil else {
    print("not Finch's frameworks: nothing run")
    exit(1)
}
setvbuf(stdout, nil, _IOLBF, 0)

for versions in [TestRelay.Versions.h3, .h2] {
    first.answer(407)
    through("\(versions), it wants a password", [first], [relays(first.hop(versions))])
    var withPassword = relays(first.hop(versions))
    withPassword.applyCredential(username: "user", password: "secret")
    through("\(versions), it wants a password, and there's a wrong one", [first], [withPassword])
    first.password("user:other")
    through("\(versions), the app's own field is what it says", [first], [{
        var own = relays(first.hop(versions, relayTLS(), ["Proxy-Authorization": "Bearer x"]))
        own.applyCredential(username: "user", password: "secret")
        return own
    }()])
    first.answer(200)
    first.password("user:secret")
    through("\(versions), it wants a password, and there's one", [first], [withPassword], fails: false, hello)
    second.password("user:secret")
    var both = relays(first.hop(versions), second.hop(versions))
    both.applyCredential(username: "user", password: "secret")
    through("\(versions), two that want one", [first, second], [both], fails: false, hello)
    first.password(nil)
    second.password(nil)
}
through("two, HTTP/3 then HTTP/2", [first, second], [relays(first.hop(.h3), second.hop(.h2))], fails: false, hello)
through("two, HTTP/2 then HTTP/3", [first, second], [relays(first.hop(.h2), second.hop(.h3))], fails: false, hello)
through("two, UDP over HTTP/2 then HTTP/3", [first, second], [relays(first.hop(.h2), second.hop(.h3))], .udp, fails: false, hello)

first.without(h3: true)
let took = through("no HTTP/3, and it says nothing", [first], [relays(first.hop(.both))], fails: false)
print("  within three seconds: \(took < 3)")
first.without()
first.answer(403)
through("a refusal over HTTP/3 isn't asked again over HTTP/2", [first], [relays(first.hop(.both))])
first.answer(200)

through("no relays", [], [relays()])
for name in [":path", "a b", "a\r\nb", ""] {
    through("a field called \(name.debugDescription)", [first], [relays(first.hop(.h2, relayTLS(), [name: "x"]))])
}
var allowed = relays(first.hop(.h2, relayTLS(false)))
through("not to be trusted, and then another", [first, second], [allowed, relays(second.hop(.h2))], fails: false, hello)
through("a relay before a proxy that isn't there", [first], [relays(first.hop(.h2, relayTLS(false))), ProxyConfiguration(socksv5Proxy: .hostPort(host: "127.0.0.1", port: 1))])

let oblivious = ProxyConfiguration(obliviousHTTPRelay: first.hop(.h2), relayResourcePath: "/relay", gatewayKeyConfig: first.gatewayKeys, matchDomains: ["example.test"])
through("Oblivious HTTP is for requests, not connections", [first], [oblivious])
through("nor for UDP", [first], [oblivious], .udp)

for versions in [TestRelay.Versions.h3, .h2] {
    through("\(versions), to its end", [first], [relays(first.hop(versions))], fails: false, logs: false) { connection, log in
        let bytes = Data((0..<(8 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 8) })
        connection.send(content: bytes, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { log.add("sent \($0?.debugDescription ?? "all")") })
        nonisolated(unsafe) var back = Data()
        func more() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, complete, error in
                back.append(data ?? Data())
                if complete || error != nil { log.add("back: \(back.count), \(back == bytes ? "the same" : "not the same"), ended \(complete)") } else { more() }
            }
        }
        more()
        log.wait("back", timeout: 30)
        for line in log.all where !line.hasPrefix("state") { print("  \(line)") }
    }
    through("\(versions), long datagrams", [first], [relays(first.hop(versions))], .udp, fails: false, logs: false) { connection, log in
        for size in [1400, 9000] {
            connection.send(content: Data(repeating: 7, count: size), completion: .idempotent)
            connection.receiveMessage { data, _, complete, _ in log.add("got \(data?.count ?? -1) \(complete)") }
            log.wait("got \(size)")
        }
        for line in log.all where line.hasPrefix("got") { print("  \(line)") }
    }
    /* Whether each lets go of what it had: many, one after another. */
    let before = descriptors()
    section("\(versions), a hundred")
    nonisolated(unsafe) var ready = 0
    for _ in 0..<100 {
        let log = Log("client"), base = NWParameters.tcp, context = NWParameters.PrivacyContext(description: "relays")
        context.proxyConfigurations = [relays(first.hop(versions))]
        base.setPrivacyContext(context)
        let connection = NWConnection(host: "example.test", port: .init(rawValue: tcpEcho.port)!, using: base)
        connection.stateUpdateHandler = { log.add("state \(describe($0))") }
        connection.start(queue: queue)
        if log.wait("state ready") { hello(connection, log); ready += 1 }
        connection.cancel()
        log.wait("state cancelled")
    }
    let limit = Date(timeIntervalSinceNow: 10)
    while descriptors() > before + 5, Date() < limit { usleep(100_000) }
    print("  ready: \(ready), descriptors left: \(descriptors() <= before + 5 ? "none" : String(descriptors() - before))")
}
func descriptors() -> Int { (0..<Int32(getdtablesize())).filter { fcntl($0, F_GETFD) >= 0 }.count }
