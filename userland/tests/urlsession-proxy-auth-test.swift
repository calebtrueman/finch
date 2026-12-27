// SPDX-License-Identifier: MIT OR Apache-2.0
// URL sessions and proxies that want a password, refuse one, or misbehave; who gets to see a
// password; and proxies found by a script. For Finch's frameworks alone (against the .expected
// file): macOS may ask the user for a password, with a dialog, so this stops if Apple's are loaded.
import Darwin
import Foundation
import Network

let accepted = answer("200 OK")
let page = answer("200 OK", ["Content-Type: text/plain"], "page")
func asks(_ scheme: String = "Basic realm=\"test\"") -> [UInt8] { answer("407 Proxy Authentication Required", ["Proxy-Authenticate: \(scheme)"], "no") }
let digest = "Digest realm=\"test\", nonce=\"abc\", qop=\"auth\""
let http = "http://example.test/a?b", https = "https://example.test/a?b"
let right = URLCredential(user: "user", password: "pass", persistence: .none), wrong = URLCredential(user: "user", password: "wrong", persistence: .none)
let kept = URLCredential(user: "user", password: "pass", persistence: .forSession)

func dictionary(_ title: String, _ urls: [String], _ kind: String, _ scripts: [[[UInt8]]], to: Int? = nil, credentials: [URLCredential] = [], own: String? = nil) {
    let proxy = Scripted("proxy", scripts, to: to)
    load(title, urls, [proxy], credentials: credentials) {
        $0.connectionProxyDictionary = ["\(kind)Enable": 1, "\(kind)Proxy": "127.0.0.1", "\(kind)Port": proxy.port]
        if let own { $0.httpAdditionalHeaders = ["Proxy-Authorization": own] }
    }
}
func configured(_ title: String, _ scripts: [[[UInt8]]], socks: Bool = false, password: String? = nil, credentials: [URLCredential] = []) {
    let proxy = Scripted("proxy", scripts)
    load(title, [http], [proxy], credentials: credentials) {
        let configuration = socks ? ProxyConfiguration(socksv5Proxy: at(proxy)) : ProxyConfiguration(httpCONNECTProxy: at(proxy))
        if let password { configuration.applyCredential(username: "user", password: password) }
        $0.proxyConfigurations = [configuration]
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
guard URLSession.instancesRespond(to: Selector(("_finchHTTP2Pool"))), dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_FinchSSLRefusePeer") != nil else {
    print("not Finch's frameworks: nothing run")
    exit(1)
}
/* a request that goes to the proxy itself */
dictionary("nobody has a password", [http], "HTTP", [[asks()]])
dictionary("the delegate has", [http], "HTTP", [[asks()], [page]], credentials: [right])
dictionary("the second is right", [http], "HTTP", [[asks()], [asks()], [page]], credentials: [wrong, right])
dictionary("never right", [http], "HTTP", [[asks()]], credentials: Array(repeating: wrong, count: 20))
dictionary("kept for the next", [http, "http://example.test/next"], "HTTP", [[asks()], [page], [asks()], [page]], credentials: [kept])
dictionary("not kept", [http, "http://example.test/next"], "HTTP", [[asks()], [page], [asks()]], credentials: [right])
dictionary("a scheme nobody knows", [http], "HTTP", [[asks("Other realm=\"test\"")]], credentials: [right])

/* a tunnel */
let site = Scripted("site", [[page]]), secure = Unwrapping(to: site.port)
dictionary("a tunnel, nobody has a password", [https], "HTTPS", [[asks()]])
dictionary("a tunnel, the delegate has", [https], "HTTPS", [[asks(), accepted]], to: secure.port, credentials: [right])
dictionary("a tunnel, on a new connection", [https], "HTTPS", [[bytes("HTTP/1.1 407 No\r\nProxy-Authenticate: Basic realm=\"test\"\r\nConnection: close\r\n\r\n"), []], [accepted]],
           to: secure.port, credentials: [right])
dictionary("a tunnel, never right", [https], "HTTPS", [[asks(), asks(), asks(), asks(), asks(), asks(), asks(), asks(), asks(), []]], credentials: Array(repeating: wrong, count: 20))
site.log.dump()

/* Digest, whose answer is worked out here */
final class Digesting: @unchecked Sendable {
    let port: Int
    init(forTunnels: Bool) {
        let (listener, port) = PlainSocket.listening()
        self.port = Int(port)
        Thread.detachNewThread {
            while true {
                let connection = listener.accept()
                if connection.fd < 0 { continue }
                Thread.detachNewThread {
                    var buffer = [UInt8](repeating: 0, count: 65_536)
                    while case let count = recv(connection.fd, &buffer, buffer.count, 0), count > 0 {
                        let head = String(decoding: buffer.prefix(count), as: UTF8.self)
                        let first = head.prefix { $0 != "\r\n" }
                        guard let line = head.components(separatedBy: "\r\n").first(where: { $0.hasPrefix("Proxy-Authorization: Digest ") }) else {
                            connection.write(first.hasPrefix("GET /") ? page : asks(digest))
                            continue
                        }
                        var fields: [String: String] = [:]
                        for part in line.dropFirst(28).components(separatedBy: ", ") {
                            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
                            if pair.count == 2 { fields[pair[0]] = pair[1].trimmingCharacters(in: ["\""]) }
                        }
                        let method = String(first.prefix { $0 != " " })
                        let a = md5("user:test:pass"), b = md5("\(method):\(fields["uri"] ?? "")")
                        let right = md5("\(a):abc:\(fields["nc"] ?? ""):\(fields["cnonce"] ?? ""):auth:\(b)") == fields["response"]
                        print("  \(method), uri \(fields["uri"] ?? "none"), answer \(right ? "right" : "wrong")")
                        connection.write(right ? (forTunnels ? accepted : page) : asks(digest))
                    }
                    connection.close()
                }
            }
        }
    }
}
@_silgen_name("CC_MD5") func commonMD5(_ data: UnsafeRawPointer, _ length: UInt32, _ digest: UnsafeMutablePointer<UInt8>) -> UnsafeMutablePointer<UInt8>?
func md5(_ text: String) -> String {
    var digest = [UInt8](repeating: 0, count: 16)
    _ = Array(text.utf8).withUnsafeBytes { commonMD5($0.baseAddress!, UInt32($0.count), &digest) }
    return digest.map { String(format: "%02x", $0) }.joined()
}
let forward = Digesting(forTunnels: false), tunnels = Digesting(forTunnels: true)
load("Digest", [http], [], credentials: [right]) { $0.connectionProxyDictionary = ["HTTPProxy": "127.0.0.1", "HTTPPort": forward.port] }
/* (the tunnel leads nowhere, so the load fails after it) */
load("Digest, a tunnel", [https], [], credentials: [right]) { $0.connectionProxyDictionary = ["HTTPSProxy": "127.0.0.1", "HTTPSPort": tunnels.port] }

/* a configuration has its own password, or none: the delegate isn't asked */
configured("configured, no password", [[asks()]], credentials: [right])
configured("configured, the wrong password", [[asks(), asks()]], password: "wrong", credentials: [right])
configured("configured, only Digest offered", [[asks(digest)]], password: "pass")
configured("configured, not HTTP", [[bytes("what?\r\n\r\n")]])
configured("configured, SOCKS wants a password nobody has", [[[5, 255]]], socks: true)
configured("configured, SOCKS takes one that wasn't offered", [[[5, 2]]], socks: true)
configured("configured, SOCKS refuses the password", [[[5, 2], [1, 1]]], socks: true, password: "wrong")

/* who doesn't get to see a password */
let server = Scripted("server", [[asks()]])
load("a server that says it's a proxy", ["http://127.0.0.1:\(server.port)/"], [server], credentials: [right]) { $0.connectionProxyDictionary = [:] }
let direct = Scripted("server", [[page]])
load("the app's own Proxy-Authorization, without a proxy", ["http://127.0.0.1:\(direct.port)/"], [direct]) {
    $0.connectionProxyDictionary = [:]
    $0.httpAdditionalHeaders = ["Proxy-Authorization": "Basic own", "X-Test": "yes"]
}
let origin = Scripted("server", [[page]]), front = Unwrapping(to: origin.port)
dictionary("the app's own Proxy-Authorization, with a tunnel", [https], "HTTPS", [[accepted]], to: front.port, own: "Basic own")
origin.log.dump()

/* nobody there (0.0.0.0 is this computer, but isn't taken for it) */
for allowed in [true, false] {
    let direct = Scripted("direct", [[page]])
    load("nobody there, going directly is \(allowed ? "" : "not ")allowed", ["http://0.0.0.0:\(direct.port)/"], [direct]) {
        var proxy = ProxyConfiguration(httpCONNECTProxy: at(9))
        proxy.allowFailover = allowed
        $0.proxyConfigurations = [proxy]
    }
}

/* scripts: what can't be read isn't taken for "no proxy" */
let scripted = Scripted("proxy", [[page]]), around = Scripted("direct", [[page]])
func automatic(_ title: String, _ settings: [String: Any]) {
    load(title, ["http://0.0.0.0:\(around.port)/"], [scripted, around]) { $0.connectionProxyDictionary = settings }
}
automatic("a script", ["ProxyAutoConfigJavaScript": "function FindProxyForURL(url, host) { return \"PROXY 127.0.0.1:\(scripted.port)\"; }"])
automatic("a script that can't be run", ["ProxyAutoConfigJavaScript": "function FindProxyForURL(url, host) { return what(host); }"])
automatic("a script that isn't there", ["ProxyAutoConfigURLString": "file:///nonexistent/proxy.pac"])
automatic("SOCKS 4", ["ProxyAutoConfigJavaScript": "function FindProxyForURL(url, host) { return \"SOCKS4 127.0.0.1:\(scripted.port)\"; }"])
