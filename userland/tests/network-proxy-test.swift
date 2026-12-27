// SPDX-License-Identifier: MIT OR Apache-2.0
// Proxies in Network.framework (HTTP CONNECT and SOCKS 5), over loopback: what the proxy is told,
// what the app sees, which connections go through which proxy, TLS through a proxy, and a proxy
// that is reached over TLS.
// The same output against Apple's Network.framework and Finch's (the first line names the image).
//
// This runs on Apple's frameworks, so no proxy here may ask for a password that wasn't given, or
// refuse one: macOS then asks the user, with a dialog. network-proxy-auth-test has those cases,
// for Finch's alone. Nor may a name be left to be looked up: that would ask outside servers.
import Darwin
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

func httpConnect() {
    func one(_ title: String, _ scripts: [[[UInt8]]], host: NWEndpoint.Host = "example.test", fails: Bool = false, _ set: (inout ProxyConfiguration) -> Void = { _ in }) {
        let proxy = ScriptedProxy(scripts)
        through(title, [connect(proxy, set)], [proxy], host: host, fails: fails)
    }
    let password: (inout ProxyConfiguration) -> Void = { $0.applyCredential(username: "user", password: "pass") }
    one("HTTP CONNECT", [[accepted]])
    one("to an address", [[accepted]], host: "192.0.2.1")
    one("a password nobody asks for", [[accepted]], password)
    one("a password asked for", [[asksPassword, accepted]], password)
    one("a password asked for, on a new connection", [[bytes("HTTP/1.1 407 No\r\nProxy-Authenticate: Basic realm=\"test\"\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"), []], [accepted]], password)
    one("the server speaks first", [[accepted + bytes("early")]])
    one("an old proxy", [[bytes("HTTP/1.0 200 Connection established\r\nVia: test\r\n\r\n")]])
    one("forbidden", [[bytes("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n")]], fails: true)
    one("bad gateway", [[bytes("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n")]], fails: true)
    one("closed", [[[]]], fails: true)
}

func socks5() {
    func one(_ title: String, _ script: [[UInt8]], host: NWEndpoint.Host = "example.test", fails: Bool = false, _ set: (inout ProxyConfiguration) -> Void = { _ in }) {
        let proxy = ScriptedProxy([script])
        through(title, [socks(proxy, set)], [proxy], host: host, fails: fails)
    }
    one("SOCKS", [[5, 0], bound])
    one("SOCKS to an IPv4 address", [[5, 0], bound], host: "192.0.2.1")
    one("SOCKS to an IPv6 address", [[5, 0], bound], host: "2001:db8::1")
    one("SOCKS with a password", [[5, 2], [1, 0], bound]) { $0.applyCredential(username: "user", password: "pass") }
    one("SOCKS, a password nobody asks for", [[5, 0], bound]) { $0.applyCredential(username: "user", password: "pass") }
    one("SOCKS, a name in the answer", [[5, 0], [5, 0, 0, 3, 3, 97, 98, 99, 0, 1]])
    for code in [1, 2, 4, 5, 8] as [UInt8] { one("SOCKS, refused with \(code)", [[5, 0], [5, code, 0, 1, 0, 0, 0, 0, 0, 0]], fails: true) }
    one("not SOCKS 5", [[4, 0]], fails: true)
}

func rules() {
    func pair(_ title: String, host: NWEndpoint.Host, _ first: (inout ProxyConfiguration) -> Void) {
        let one = ScriptedProxy([[accepted]], name: "first"), two = ScriptedProxy([[accepted]], name: "second")
        through(title, [connect(one, first), connect(two)], [one, two], host: host)
    }
    /* (the second takes what the first isn't for) */
    pair("two proxies", host: "example.test") { _ in }
    pair("its domain", host: "example.test") { $0.matchDomains = ["example.test"] }
    pair("under its domain", host: "a.example.test") { $0.matchDomains = ["example.test"] }
    pair("a dot before the domain", host: "a.example.test") { $0.matchDomains = [".example.test"] }
    pair("a star before the domain", host: "a.example.test") { $0.matchDomains = ["*.example.test"] }
    pair("capitals", host: "A.Example.test") { $0.matchDomains = ["example.TEST"] }
    pair("not a whole label", host: "myexample.test") { $0.matchDomains = ["example.test"] }
    pair("another domain", host: "example.test") { $0.matchDomains = ["other.test"] }
    pair("excluded", host: "a.example.test") { $0.excludedDomains = ["example.test"] }
    pair("excluded and matched", host: "example.test") { $0.matchDomains = ["example.test"]; $0.excludedDomains = ["example.test"] }

    let proxy = ScriptedProxy([[accepted]])
    let nobody = NWEndpoint.hostPort(host: "127.0.0.1", port: 9)
    through("the first proxy isn't there", [ProxyConfiguration(httpCONNECTProxy: nobody), connect(proxy)], [proxy])
    through("the only proxy isn't there", [ProxyConfiguration(socksv5Proxy: nobody)], [], fails: true)

    /* this computer itself is never behind a proxy */
    let direct = ScriptedProxy([[bytes("direct")]], name: "direct"), unused = ScriptedProxy([[accepted]], name: "unused")
    guard case let .hostPort(_, port) = direct.endpoint else { return }
    for host in ["127.0.0.1", "localhost"] as [NWEndpoint.Host] { through("to \(host)", [connect(unused)], [direct, unused], host: host, port: port) }
}

func tls() {
    let own = identity()
    func serving() -> NWProtocolTLS.Options {
        let options = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(options.securityProtocolOptions, own)
        return options
    }
    func judging(_ accept: Bool, _ name: String) -> NWProtocolTLS.Options {
        let options = NWProtocolTLS.Options()
        sec_protocol_options_set_verify_block(options.securityProtocolOptions, { metadata, _, complete in
            let server = sec_protocol_metadata_copy_server_name(metadata).map { String(cString: $0) } ?? "none"
            print("  \(name) judged, as \(server)")
            complete(accept)
        }, queue)
        return options
    }
    func listen(_ parameters: NWParameters, _ handler: @escaping (NWConnection) -> Void) -> (NWListener, UInt16) {
        let listener = try! NWListener(using: parameters), ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if $0 == .ready { ready.signal() } }
        listener.newConnectionHandler = { handler($0); $0.start(queue: queue) }
        listener.start(queue: queue)
        ready.wait()
        return (listener, listener.port!.rawValue)
    }
    var held: [NWConnection] = []
    let (server, port) = listen(NWParameters(tls: serving())) { connection in
        held.append(connection)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 100) { data, _, _, _ in connection.send(content: data, completion: .idempotent) }
    }
    let proxy = ScriptedProxy([[accepted]], to: port)
    through("TLS through a proxy", [connect(proxy)], [proxy], parameters: NWParameters(tls: judging(true, "the server")))
    let other = ScriptedProxy([[[5, 0], bound]], to: port)
    through("TLS through a proxy, refused", [socks(other)], [other], parameters: NWParameters(tls: judging(false, "the server")), fails: true)

    /* a proxy over TLS: this server takes it off, and the proxy behind it follows its script */
    func wrapped(_ behind: ScriptedProxy) -> (NWListener, NWEndpoint) {
        let (listener, port) = listen(NWParameters(tls: serving())) { outer in
            let inner = NWConnection(to: behind.endpoint, using: .tcp)
            held += [outer, inner]
            func copy(_ from: NWConnection, _ to: NWConnection) {
                from.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                    if let data { to.send(content: data, completion: .idempotent) }
                    if isComplete || error != nil { to.cancel() } else { copy(from, to) }
                }
            }
            copy(outer, inner)
            copy(inner, outer)
            inner.start(queue: queue)
        }
        return (listener, .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!))
    }
    for accept in [true, false] {
        let behind = ScriptedProxy([[accepted]], to: port)
        let (listener, endpoint) = wrapped(behind)
        through("a proxy over TLS" + (accept ? "" : ", refused"), [ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: judging(accept, "the proxy"))], [behind],
                parameters: NWParameters(tls: judging(true, "the server")), fails: !accept)
        listener.cancel()
    }
    server.cancel()
}

func cAPI() {
    section("C API")
    let proxy = ScriptedProxy([[accepted]])
    guard case let .hostPort(_, port) = proxy.endpoint else { return }
    let configuration = nw_proxy_config_create_http_connect(nw_endpoint_create_host("127.0.0.1", "\(port)"), nil)
    nw_proxy_config_set_username_and_password(configuration, "user", "pass")
    nw_proxy_config_add_match_domain(configuration, "test")
    let context = nw_privacy_context_create("test")
    nw_privacy_context_add_proxy(context, configuration)
    let parameters = nw_parameters_create_secure_tcp({ _ in }, { _ in })
    let stack = nw_parameters_copy_default_protocol_stack(parameters)
    nw_protocol_stack_clear_application_protocols(stack)
    nw_parameters_set_privacy_context(parameters, context)
    let log = Log("client"), connection = nw_connection_create(nw_endpoint_create_host("example.test", "4242"), parameters)
    nw_connection_set_queue(connection, queue)
    nw_connection_set_state_changed_handler(connection) { state, _ in log.add("state \(state.rawValue)") }
    nw_connection_start(connection)
    log.wait("state 3")
    nw_connection_access_establishment_report(connection, queue) { report in
        if let report { log.add("report: used \(nw_establishment_report_get_used_proxy(report)), configured \(nw_establishment_report_get_proxy_configured(report))") }
    }
    log.wait("report")
    nw_connection_cancel(connection)
    log.wait("state 5")
    log.dump()
    proxy.log.wait("carried")
    proxy.log.dump()
}

printLoadedImage()
httpConnect()
socks5()
rules()
tls()
cAPI()
