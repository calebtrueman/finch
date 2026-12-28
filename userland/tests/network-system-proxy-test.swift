// SPDX-License-Identifier: MIT OR Apache-2.0
// The system's proxy settings and Network's connections, against proxies on loopback. The settings
// are the test's, in its own process (system-proxies.c). Finch's frameworks only: macOS's Network has
// its settings from the kernel, so there the user's would have to be changed.
import Darwin
import Foundation
import Network

@_silgen_name("test_system_proxies") func systemProxies(_ settings: CFDictionary?)

setvbuf(stdout, nil, _IOLBF, 0)
patience = 60
guard dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_FinchSSLRefusePeer") != nil else {
    print("not Finch's frameworks: nothing run")
    exit(1)
}
extension ScriptedProxy {
    var port: Int { if case let .hostPort(_, port) = endpoint { return Int(port.rawValue) } else { return 0 } }
}
func https(_ proxy: ScriptedProxy, _ more: [String: Any] = [:]) -> [String: Any] {
    ["HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": proxy.port].merging(more) { $1 }
}
func socks(_ proxy: ScriptedProxy, _ more: [String: Any] = [:]) -> [String: Any] {
    ["SOCKSEnable": 1, "SOCKSProxy": "127.0.0.1", "SOCKSPort": proxy.port].merging(more) { $1 }
}
func one(_ title: String, _ settings: [String: Any], _ watched: [ScriptedProxy], host: NWEndpoint.Host = "example.test", port: NWEndpoint.Port = 4242,
         own: [ProxyConfiguration] = [], parameters: NWParameters = .tcp, fails: Bool = false) {
    systemProxies(settings as CFDictionary)
    through(title, own, watched, host: host, port: port, parameters: parameters, fails: fails)
}
func proxy(_ scripts: [[UInt8]]..., name: String = "proxy") -> ScriptedProxy { ScriptedProxy(scripts, name: name) }

var a = proxy([accepted])
one("an HTTPS proxy", https(a), [a])
a = proxy([[5, 0], bound])
one("a SOCKS proxy", socks(a), [a])
a = proxy([[5, 2], [1, 0], bound])
one("a SOCKS proxy with a password", socks(a, ["SOCKSUser": "user", "SOCKSPassword": "secret"]), [a])
a = proxy([asksPassword])
one("a password asked for, which the settings don't have", https(a), [a], fails: true)
a = proxy([bytes("HTTP/1.1 503 No\r\nContent-Length: 0\r\n\r\n")])
one("a proxy that says no isn't gone around", https(a), [a], fails: true)
one("nor is one that isn't there", ["HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": 1], [], fails: true)
one("one without a name is none", ["HTTPSEnable": 1], [], fails: true)

/* a server that says back what it's told */
let (listener, echo) = PlainSocket.listening(), port = NWEndpoint.Port(rawValue: echo)!
Thread.detachNewThread {
    while true {
        let connection = listener.accept()
        Thread.detachNewThread { while case let data = connection.some(), !data.isEmpty { connection.write(data) } }
    }
}
a = proxy([accepted])
one("this computer", https(a), [a], host: "127.0.0.1", port: port)
one("this computer, by name", https(a), [a], host: "localhost", port: port)
one("switched off", https(a, ["HTTPSEnable": 0]), [a], fails: true)
one("only for http", ["HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": a.port], [a], fails: true)
one("an exception", https(a, ["ExceptionsList": ["*.test"]]), [a], fails: true)
a = proxy([accepted])
one("another name's exception", https(a, ["ExceptionsList": ["*.example"]]), [a])

a = proxy([accepted])
one("a script that names a proxy", ["ProxyAutoConfigEnable": 1, "ProxyAutoConfigJavaScript": "function FindProxyForURL(url, host) { return \"PROXY 127.0.0.1:\(a.port)\"; }"], [a])
one("a script that can't be fetched", ["ProxyAutoConfigEnable": 1, "ProxyAutoConfigURLString": "http://127.0.0.1:1/proxy.pac"], [], fails: true)

let ownProxy = proxy([accepted], name: "own")
a = proxy([accepted])
one("the connection's own proxy goes before it", https(a), [a, ownProxy], own: [connect(ownProxy)])
let none = ProxyConfiguration.RelayHop(http3RelayEndpoint: .hostPort(host: "127.0.0.1", port: 9))
one("and is not replaced by it", https(a), [a], own: [ProxyConfiguration(relayHops: [none])], fails: true)

let parameters = NWParameters.tcp
parameters.preferNoProxies = true
a = proxy([accepted])
one("no proxy preferred, and there is no way without", https(a), [a], parameters: parameters)

/* (an address that there's a way to on a computer without a network too, and that isn't one of those
   that never go through a proxy, as TCP shows) */
let reachable = NWEndpoint.Host.ipv6(IPv6Address("::ffff:127.0.0.1")!)
a = proxy([accepted])
one("TCP to an address goes through these", https(a), [a], host: reachable, port: 9)
section("UDP to it doesn't")
let log = Log("client"), connection = NWConnection(host: reachable, port: 9, using: .udp)
a = proxy([accepted])
systemProxies(https(a) as CFDictionary)
connection.stateUpdateHandler = { log.add("state \(describe($0))") }
connection.start(queue: queue)
log.wait("state ready")
connection.cancel()
log.wait("state cancelled")
log.dump()
print("  the proxy was asked: \(!a.log.all.isEmpty)")
