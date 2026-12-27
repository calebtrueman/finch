// SPDX-License-Identifier: MIT OR Apache-2.0
// URL sessions through proxies, over loopback: proxyConfigurations (Network's) and
// connectionProxyDictionary, what the proxy is told, what the app sees, which loads go through
// which proxy, and that nothing goes around a proxy that fails.
// The same output against Apple's frameworks and Finch's (the first line names the images).
//
// This runs on Apple's frameworks, so no proxy here may ask for a password that wasn't given, or
// refuse one: macOS may then ask the user, with a dialog. urlsession-proxy-auth-test has those
// cases, for Finch's alone. Nor may a name be left to be looked up: that would ask outside servers.
import Darwin
import Foundation
import Network

let accepted = answer("200 OK")
let asks = answer("407 Proxy Authentication Required", ["Proxy-Authenticate: Basic realm=\"test\""], "no")
let page = answer("200 OK", ["Content-Type: text/plain"], "page")
let closing = answer("200 OK", ["Content-Type: text/plain", "Connection: close"], "page")
let bound: [UInt8] = [5, 0, 0, 1, 127, 0, 0, 1, 1, 2]
let http = "http://example.test/a?b", https = "https://example.test/a?b"

func configurations() {
    func one(_ title: String, _ urls: [String], _ scripts: [[[UInt8]]], socks: Bool = false, to: Int? = nil, trusts: Bool = true, _ set: (inout ProxyConfiguration) -> Void = { _ in }) {
        let proxy = Scripted("proxy", scripts, to: to)
        load(title, urls, [proxy], trusts: trusts) {
            var configuration = socks ? ProxyConfiguration(socksv5Proxy: at(proxy)) : ProxyConfiguration(httpCONNECTProxy: at(proxy))
            set(&configuration)
            $0.proxyConfigurations = [configuration]
        }
    }
    let password: (inout ProxyConfiguration) -> Void = { $0.applyCredential(username: "user", password: "pass") }
    one("http by CONNECT", [http], [[accepted, page]])
    one("http by CONNECT, twice", [http, http], [[accepted, page, page]])
    one("a port of its own", ["http://example.test:8080/"], [[accepted, page]])
    one("http by SOCKS", [http], [[[5, 0], bound, page]], socks: true)
    one("a password asked for", [http], [[asks, accepted, page]], password)
    one("SOCKS with a password", [http], [[[5, 2], [1, 0], bound, page]], socks: true, password)
    one("forbidden", [http], [[answer("403 Forbidden", [], "refused by the proxy")]])
    one("bad gateway", [http], [[answer("502 Bad Gateway")]])
    one("closed", [http], [[[]]])
    one("not SOCKS", [http], [[bytes("what?\r\n\r\n")]], socks: true)
    one("SOCKS, refused", [http], [[[5, 0], [5, 5, 0, 1, 0, 0, 0, 0, 0, 0]]], socks: true)

    let site = Scripted("site", [[page]]), secure = Unwrapping(to: site.port)
    one("https by CONNECT", [https], [[accepted]], to: secure.port)
    site.log.dump()
    one("https by CONNECT, the server not trusted", [https], [[accepted]], to: secure.port, trusts: false)
    one("https, forbidden", [https], [[answer("403 Forbidden", [], "refused by the proxy")]])
    one("https by SOCKS", [https], [[[5, 0], bound]], socks: true, to: secure.port)

    let tunnel = Scripted("proxy behind TLS", [[accepted, page]]), wrapped = Unwrapping(to: tunnel.port)
    for accept in [true, false] {
        load("a proxy over TLS" + (accept ? "" : ", not trusted"), [http], [tunnel]) {
            let options = NWProtocolTLS.Options()
            sec_protocol_options_set_verify_block(options.securityProtocolOptions, { _, _, complete in complete(accept) }, queue)
            $0.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: at(wrapped.port), tlsOptions: options)]
        }
    }
}

func rules() {
    func pair(_ title: String, _ url: String, _ first: (inout ProxyConfiguration) -> Void) {
        let one = Scripted("first", [[accepted, page]]), two = Scripted("second", [[accepted, page]])
        load(title, [url], [one, two]) {
            var configuration = ProxyConfiguration(httpCONNECTProxy: at(one))
            first(&configuration)
            $0.proxyConfigurations = [configuration, ProxyConfiguration(httpCONNECTProxy: at(two))]
        }
    }
    pair("two proxies", http) { _ in }
    pair("another domain", http) { $0.matchDomains = ["other.test"] }
    pair("its domain", "http://a.example.test/") { $0.matchDomains = ["example.test"] }
    pair("excluded", http) { $0.excludedDomains = ["example.test"] }
    let proxy = Scripted("proxy", [[accepted, page]])
    load("the first proxy isn't there", [http], [proxy]) {
        $0.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: at(9)), ProxyConfiguration(httpCONNECTProxy: at(proxy))]
    }
    load("the only proxy isn't there", [http], []) { $0.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: at(9))] }
    let direct = Scripted("direct", [[page]]), unused = Scripted("unused", [[accepted, page]])
    for host in ["127.0.0.1", "localhost"] {
        load("to \(host)", ["http://\(host):\(direct.port)/"], [direct, unused]) { $0.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: at(unused))] }
    }
    let dictionary = Scripted("dictionary", [[page]]), configured = Scripted("configured", [[accepted, page]])
    load("both", [http], [dictionary, configured]) {
        $0.connectionProxyDictionary = ["HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": dictionary.port]
        $0.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: at(configured))]
    }
    load("a dictionary that isn't for it, and a configuration", [http], [dictionary, configured]) {
        $0.connectionProxyDictionary = ["HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": 9]
        $0.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: at(configured))]
    }
    let c = URLSessionConfiguration.ephemeral
    print("== the property")
    print("  at first \(c.proxyConfigurations.count)")
    c.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: at(1)), ProxyConfiguration(socksv5Proxy: at(2))]
    c.proxyConfigurations[0].matchDomains = ["a.test"]
    let copy = c.copy() as! URLSessionConfiguration, session = URLSession(configuration: c)
    c.proxyConfigurations = []
    print("  of a copy \(copy.proxyConfigurations.map { "\($0.matchDomains)" }), of the session \(session.configuration.proxyConfigurations.count), then \(c.proxyConfigurations.count)")
}

func dictionaries() {
    func one(_ title: String, _ urls: [String], _ kind: String, _ scripts: [[[UInt8]]], to: Int? = nil, trusts: Bool = true, _ more: [String: Any] = [:]) {
        let proxy = Scripted("proxy", scripts, to: to)
        load(title, urls, [proxy], trusts: trusts) {
            $0.connectionProxyDictionary = ["\(kind)Enable": 1, "\(kind)Proxy": "127.0.0.1", "\(kind)Port": proxy.port].merging(more) { $1 }
        }
    }
    one("dictionary: http", [http], "HTTP", [[page]])
    one("dictionary: http, twice, two hosts", [http, http, "http://other.test/"], "HTTP", [[page, page, page]])
    one("dictionary: http with a port and a fragment", ["http://example.test:8080/x#y"], "HTTP", [[page]])
    one("dictionary: a refusal", [http], "HTTP", [[answer("403 Forbidden", [], "refused")]])
    one("dictionary: closed", [http], "HTTP", [[[]]])
    one("dictionary: SOCKS", [http], "SOCKS", [[[5, 0], bound, page]])
    one("dictionary: SOCKS, with a name and password", [http], "SOCKS", [[[5, 2], [1, 0], bound, page]], ["SOCKSUser": "user", "SOCKSPassword": "pass"])
    one("dictionary: SOCKS, with the streams' name and password", [http], "SOCKS", [[[5, 0], bound, page]], [kCFStreamPropertySOCKSUser as String: "user", kCFStreamPropertySOCKSPassword as String: "pass"])
    one("dictionary: HTTP, with a name and password", [http], "HTTP", [[page]], ["HTTPUser": "user", "HTTPPassword": "pass", kCFProxyUsernameKey as String: "user2", kCFProxyPasswordKey as String: "pass2"])
    one("dictionary: SOCKS, refused", [http], "SOCKS", [[[5, 0], [5, 5, 0, 1, 0, 0, 0, 0, 0, 0]]])
    let site = Scripted("site", [[page]]), secure = Unwrapping(to: site.port)
    one("dictionary: https", [https], "HTTPS", [[accepted]], to: secure.port)
    site.log.dump()
    one("dictionary: https, not trusted", [https], "HTTPS", [[accepted]], to: secure.port, trusts: false)
    one("dictionary: https, forbidden", [https], "HTTPS", [[answer("403 Forbidden", [], "refused by the proxy")]])
    one("dictionary: https by SOCKS", [https], "SOCKS", [[[5, 0], bound]], to: secure.port)
    load("dictionary: not there", [http], []) { $0.connectionProxyDictionary = ["HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": 9] }

    let direct = Scripted("direct", [[page]]), unused = Scripted("unused", [[page]])
    func around(_ title: String, _ url: String, _ dictionary: [String: Any]) {
        load(title, [url], [direct, unused]) { $0.connectionProxyDictionary = ["HTTPProxy": "127.0.0.1", "HTTPPort": unused.port].merging(dictionary) { $1 } }
    }
    let here = "http://127.0.0.1:\(direct.port)/", named = "http://localhost:\(direct.port)/"
    around("dictionary: this computer", here, ["HTTPEnable": 1])
    around("dictionary: localhost", named, ["HTTPEnable": 1])
    around("dictionary: not enabled", here, ["HTTPEnable": 0])
    around("dictionary: nothing says enabled", here, [:])
    around("dictionary: excepted", here, ["HTTPEnable": 1, "ExceptionsList": ["127.0.0.1"]])
    for (title, url, kind, script) in [("http", http, "HTTP", [page]), ("https", https, "HTTPS", [accepted])] {
        let proxy = Scripted("proxy", [script], to: title == "http" ? nil : secure.port)  /* (macOS tells the server too; Finch doesn't) */
        load("dictionary: \(title), with the app's own Proxy-Authorization", [url], [proxy]) {
            $0.connectionProxyDictionary = ["\(kind)Enable": 1, "\(kind)Proxy": "127.0.0.1", "\(kind)Port": proxy.port]
            $0.httpAdditionalHeaders = ["Proxy-Authorization": "Basic own"]
        }
    }
    func both(_ title: String, _ url: String, _ dictionary: [String: Any]) {
        let one = Scripted("HTTP", [[page]]), two = Scripted("SOCKS", [[[5, 0], bound, page]])
        load(title, [url], [one, two]) {
            $0.connectionProxyDictionary = ["HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": one.port, "SOCKSEnable": 1, "SOCKSProxy": "127.0.0.1",
                                            "SOCKSPort": two.port].merging(dictionary) { $1 }
        }
    }
    both("dictionary: HTTP and SOCKS", http, [:])
    both("dictionary: only SOCKS left", http, ["HTTPPort": 9])
}

/// WebSocket and stream tasks: what the proxy hears of them.
func sockets() {
    func one(_ title: String, _ scripts: [[[UInt8]]], _ start: (URLSession, Log, DispatchSemaphore) -> URLSessionTask, _ set: (URLSessionConfiguration, Scripted) -> Void) {
        print("== \(title)")
        let proxy = Scripted("proxy", scripts), configuration = URLSessionConfiguration.ephemeral, log = Log("client"), done = DispatchSemaphore(value: 0)
        configuration.timeoutIntervalForRequest = 5
        set(configuration, proxy)
        let session = URLSession(configuration: configuration), task = start(session, log, done)
        task.resume()
        if done.wait(timeout: .now() + 12) == .timedOut { log.add("nothing for 12 seconds") }
        session.invalidateAndCancel()
        usleep(50_000)
        log.dump()
        proxy.log.dump()
    }
    func webSocket(_ session: URLSession, _ log: Log, _ done: DispatchSemaphore) -> URLSessionTask {
        let task = session.webSocketTask(with: URL(string: "ws://example.test/socket")!)
        task.receive { result in
            if case let .failure(error) = result { log.add("receive failed: \((error as NSError).code)") }
            done.signal()
        }
        return task
    }
    func stream(_ session: URLSession, _ log: Log, _ done: DispatchSemaphore) -> URLSessionTask {
        let task = session.streamTask(withHostName: "example.test", port: 4242)
        task.write(Data("Hello".utf8), timeout: 5) { if let error = $0 as NSError? { log.add("write failed: \(error.domain) \(error.code)") } }
        task.readData(ofMinLength: 1, maxLength: 100, timeout: 5) { data, _, error in
            log.add(data.map { "read \(String(decoding: $0, as: UTF8.self))" } ?? "read failed: \((error as NSError?)?.domain ?? "") \((error as NSError?)?.code ?? 0)")
            done.signal()
        }
        return task
    }
    let no = answer("403 Forbidden"), back = bytes("back")
    one("WebSocket by CONNECT", [[accepted, no]], webSocket) { $0.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: at($1))] }
    one("WebSocket, dictionary, the HTTP proxy", [[accepted, no]], webSocket) { $0.connectionProxyDictionary = ["HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": $1.port, "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": 9] }
    one("WebSocket, dictionary, the HTTPS proxy", [[accepted, no]], webSocket) { $0.connectionProxyDictionary = ["HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": $1.port, "HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": 9] }
    one("WebSocket, dictionary, SOCKS", [[[5, 0], bound, no]], webSocket) { $0.connectionProxyDictionary = ["SOCKSEnable": 1, "SOCKSProxy": "127.0.0.1", "SOCKSPort": $1.port] }
    one("stream by CONNECT", [[accepted, back]], stream) { $0.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: at($1))] }
    one("stream, dictionary, SOCKS", [[[5, 0], bound, back]], stream) { $0.connectionProxyDictionary = ["SOCKSEnable": 1, "SOCKSProxy": "127.0.0.1", "SOCKSPort": $1.port] }
    one("stream, dictionary, HTTPS", [[accepted, back]], stream) { $0.connectionProxyDictionary = ["HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": $1.port] }
}

printLoadedImages()
configurations()
rules()
dictionaries()
sockets()
