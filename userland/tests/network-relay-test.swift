// SPDX-License-Identifier: MIT OR Apache-2.0
// Relays in Network.framework (MASQUE), over loopback: TCP and UDP through one relay and through two,
// over HTTP/2 and HTTP/3; what the relay is asked, what the app sees, TLS and QUIC to a server behind
// a relay; and that a relay that refuses, or can't be trusted, or isn't there, is never gone around.
// The same output against Apple's Network.framework and Finch's (the first line names the image).
//
// No relay here asks for a password: macOS might ask the user. Nor may a name be left to be looked up.
import Darwin
import Foundation
import Network
import Security

let queue = DispatchQueue(label: "test")
let tcpEcho = EchoServer(udp: false), udpEcho = EchoServer(udp: true)
let first = TestRelay("first"), second = TestRelay("second")

func parameters(_ base: NWParameters, _ hops: [ProxyConfiguration.RelayHop], _ set: (inout ProxyConfiguration) -> Void = { _ in }) -> NWParameters {
    let context = NWParameters.PrivacyContext(description: "relays")
    var configuration = ProxyConfiguration(relayHops: hops)
    set(&configuration)
    context.proxyConfigurations = [configuration]
    base.setPrivacyContext(context)
    return base
}

func start(_ host: NWEndpoint.Host, _ port: UInt16, _ parameters: NWParameters, _ log: Log, either: [String] = []) -> NWConnection {
    let connection = NWConnection(host: host, port: .init(rawValue: port)!, using: parameters)
    connection.stateUpdateHandler = {
        let state = describe($0)
        log.add("state \(either.contains { "waiting \($0)" == state } ? "waiting \(either.joined(separator: " or "))" : state)")
    }
    connection.start(queue: queue)
    return connection
}
func end(_ connection: NWConnection, _ log: Log, _ relays: [TestRelay]) {
    connection.cancel()
    log.wait("state cancelled")
    usleep(100_000)
    dump([log] + relays.map(\.log))
}

/// One connection that says hello to the echo server behind the relays, or fails to get there. Where
/// two things end it at once (its TLS, and the relay before it), `either` may come first, on macOS too.
func through(_ title: String, _ relays: [TestRelay], _ hops: [ProxyConfiguration.RelayHop], udp: Bool = false, host: NWEndpoint.Host = "example.test",
             fails: Bool = false, either: [String] = [], _ set: (inout ProxyConfiguration) -> Void = { _ in }) {
    section(title)
    relays.forEach { $0.log.reset() }
    let log = Log("client")
    let connection = start(host, udp ? udpEcho.port : tcpEcho.port, parameters(udp ? .udp : .tcp, hops, set), log, either: either)
    if fails {
        log.wait("state waiting")
    } else if log.wait("state ready") {
        log.add("to \(connection.currentPath?.remoteEndpoint?.debugDescription ?? "nowhere"), datagrams of \(connection.maximumDatagramSize)")
        connection.send(content: Data("hello".utf8), completion: .contentProcessed { log.add("sent \($0?.debugDescription ?? "hello")") })
        connection.receive(minimumIncompleteLength: 1, maximumLength: 100) { data, _, complete, error in
            log.add("got \(text(data)) \(complete) \(error?.debugDescription ?? "")")
        }
        log.wait("got")
        connection.requestEstablishmentReport(queue: queue) {
            log.add("report \($0?.usedProxy ?? false) \($0?.proxyConfigured ?? false) \($0?.proxyEndpoint?.debugDescription ?? "none")")
        }
        log.wait("report")
    }
    end(connection, log, relays)
}

func plain() {
    through("TCP over HTTP/3", [first], [first.hop(.h3)])
    through("TCP over HTTP/2", [first], [first.hop(.h2)])
    through("either", [first], [first.hop(.both)])
    first.without(h3: true)
    through("either, but there's no HTTP/3", [first], [first.hop(.both)])
    first.without()
    through("to an address", [first], [first.hop(.h2)], host: "192.0.2.1")
    through("to an IPv6 address", [first], [first.hop(.h3)], host: "2001:db8::1")
    through("a field of the app's", [first], [first.hop(.h3, relayTLS(), ["X-Test": " One\r\ntwo: 2"])])
    through("a password nobody asks for", [first], [first.hop(.h2)]) { $0.applyCredential(username: "user", password: "pass") }
    through("UDP over HTTP/3", [first], [first.hop(.h3)], udp: true)
    through("UDP over HTTP/2", [first], [first.hop(.h2)], udp: true)
    through("UDP to an IPv6 address", [first], [first.hop(.h3)], udp: true, host: "2001:db8::1")
}

func twoHops() {
    through("two, HTTP/3", [first, second], [first.hop(.h3), second.hop(.h3)])
    through("two, HTTP/2", [first, second], [first.hop(.h2), second.hop(.h2)])
    through("two, UDP over HTTP/3", [first, second], [first.hop(.h3), second.hop(.h3)], udp: true)
    second.answer(403)
    through("the second refuses", [first, second], [first.hop(.h2), second.hop(.h2)], fails: true)
    second.answer(200)
    through("the second isn't to be trusted", [first, second], [first.hop(.h3), second.hop(.h3, relayTLS(false))], fails: true,
            either: ["-9808: bad certificate format", "POSIXErrorCode(rawValue: 53): Software caused connection abort"])
}

func refusals() {
    for versions in [TestRelay.Versions.h3, .h2] {
        for status in [403, 502, 0] as [Int32] {
            first.answer(status)
            through("\(versions), it answers \(status == 0 ? "with a reset" : String(status))", [first], [first.hop(versions)], fails: true)
        }
        first.answer(403)
        through("\(versions), no UDP for this one", [first], [first.hop(versions)], udp: true, fails: true)
        first.answer(200)
        first.without(udp: true)
        through("\(versions), it has no UDP", [first], [first.hop(versions)], udp: true, fails: true)
        first.without()
        through("\(versions), the app doesn't trust it", [first], [first.hop(versions, relayTLS(false))], fails: true)
        through("\(versions), the system doesn't trust it", [first], [first.hop(versions, relayTLS(nil))], fails: true)
    }
    through("nobody there", [], [.init(http2RelayEndpoint: .hostPort(host: "127.0.0.1", port: 1), tlsOptions: relayTLS())], fails: true)
}

/// A stream through a relay both ways at once, and which bytes came. (That it ends is for
/// network-relay-refusal-test: Apple's says so a minute later over HTTP/2.)
func large() {
    for versions in [TestRelay.Versions.h3, .h2] {
        section("\(versions), 2 MB there and back")
        let log = Log("client")
        let connection = start("example.test", tcpEcho.port, parameters(.tcp, [first.hop(versions)]), log)
        guard log.wait("state ready") else { return end(connection, log, []) }
        var bytes = Data(count: 2 << 20)
        for index in stride(from: 0, to: bytes.count, by: 1021) { bytes[index] = UInt8(truncatingIfNeeded: index / 1021) }
        connection.send(content: bytes, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { log.add("sent \($0?.debugDescription ?? "all")") })
        nonisolated(unsafe) var back = Data()
        func more() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, complete, error in
                back.append(data ?? Data())
                if back.count >= bytes.count || complete || error != nil { log.add("back: \(back.count), \(back == bytes ? "the same" : "not the same")") } else { more() }
            }
        }
        more()
        log.wait("back", timeout: 60)
        connection.cancel()
        log.wait("state cancelled")
        for line in log.all where !line.hasPrefix("state") { print("  \(line)") }
    }
}

/// UDP datagrams through a relay, each its own whatever its size.
func datagrams() {
    for versions in [TestRelay.Versions.h3, .h2] {
        section("\(versions), datagrams")
        let log = Log("client")
        let connection = start("example.test", udpEcho.port, parameters(.udp, [first.hop(versions)]), log)
        guard log.wait("state ready") else { return end(connection, log, []) }
        for size in [1, 60, 500, 1100] {
            connection.send(content: Data(repeating: UInt8(truncatingIfNeeded: size), count: size), completion: .idempotent)
            connection.receiveMessage { data, _, complete, error in log.add("got \(data?.count ?? -1), all \(data?.first ?? 0): \(data.map { Set($0).count == 1 } ?? false) \(complete)") }
            log.wait("got \(size),")
        }
        connection.cancel()
        log.wait("state cancelled")
        for line in log.all where line.hasPrefix("got") { print("  \(line)") }
    }
}

/// The app's own TLS and QUIC, to a server that is behind the relays: the second one, as itself.
func behind() {
    for (title, hops) in [("one", [first.hop(.h3)]), ("one over HTTP/2", [first.hop(.h2)])] {
        for trusted in [true, false] {
            let tls = relayTLS(trusted), quic = NWProtocolQUIC.Options(alpn: ["h3"])
            sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "h2")
            sec_protocol_options_set_verify_block(quic.securityProtocolOptions, { _, _, complete in complete(trusted) }, trustQueue)
            for (name, base) in [("TLS", NWParameters(tls: tls)), ("QUIC", NWParameters(quic: quic))] {
                section("\(name) behind \(title), \(trusted ? "trusted" : "not trusted")")
                let log = Log("client")
                first.log.reset()
                second.log.reset()
                let connection = start("example.test", second.port, parameters(base, hops), log)
                if trusted { log.wait("state ready") } else { log.wait("state waiting") }
                usleep(100_000)
                /* (Apple's keeps a connection to a relay for the next tunnel) */
                for line in first.log.all where line.contains(" asked ") { log.add("the relay: " + line) }
                end(connection, log, trusted ? [second] : [])
            }
        }
    }
}

func rules() {
    /* (the second takes what the first isn't for) */
    for (title, domain) in [("its domain", "example.test"), ("another's domain", "elsewhere.test")] {
        section(title)
        first.log.reset()
        second.log.reset()
        let log = Log("client"), base = parameters(.udp, [first.hop(.h2)]) { $0.matchDomains = [domain] }
        let context = NWParameters.PrivacyContext(description: "both")
        var one = ProxyConfiguration(relayHops: [first.hop(.h2)])
        one.matchDomains = [domain]
        context.proxyConfigurations = [one, ProxyConfiguration(relayHops: [second.hop(.h2)])]
        base.setPrivacyContext(context)
        let connection = start("example.test", udpEcho.port, base, log)
        log.wait("state ready")
        end(connection, log, [first, second])
    }
    section("not for this computer")
    first.log.reset()
    let log = Log("client"), connection = start("127.0.0.1", tcpEcho.port, parameters(.tcp, [first.hop(.h2)]), log)
    log.wait("state ready")
    end(connection, log, [first])
}

printLoadedImage()
setvbuf(stdout, nil, _IOLBF, 0)
plain()
twoHops()
refusals()
large()
datagrams()
behind()
rules()
