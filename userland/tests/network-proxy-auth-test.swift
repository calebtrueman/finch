// SPDX-License-Identifier: MIT OR Apache-2.0
// Proxies that ask for a password nobody gave, or refuse the one they got, and answers no proxy
// should give. Finch's frameworks only: macOS's ask the user for a password then, in a dialog over
// whatever the user is doing, so the test stops at once if they're the ones loaded.
import Darwin
import Foundation
import Network

setvbuf(stdout, nil, _IOLBF, 0)
guard dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_FinchSSLRefusePeer") != nil else {
    print("not Finch's frameworks: nothing run")
    exit(1)
}
func one(_ title: String, _ scripts: [[[UInt8]]], socks isSOCKS: Bool = false, host: NWEndpoint.Host = "example.test", fails: Bool = true, password: String? = nil) {
    let proxy = ScriptedProxy(scripts)
    let set: (inout ProxyConfiguration) -> Void = { if let password { $0.applyCredential(username: "user", password: password) } }
    through(title, [isSOCKS ? socks(proxy, set) : connect(proxy, set)], [proxy], host: host, fails: fails)
}
one("a password asked for, none given", [[asksPassword]])
one("a password refused", [[asksPassword, asksPassword]], password: "wrong")
one("a password refused on a new connection", [[bytes("HTTP/1.1 407 No\r\nProxy-Authenticate: Basic realm=\"test\"\r\n\r\n"), []], [asksPassword]], password: "wrong")
one("another way of asking", [[bytes("HTTP/1.1 407 No\r\nProxy-Authenticate: Digest realm=\"test\"\r\nContent-Length: 0\r\n\r\n")]], password: "pass")
one("SOCKS, a password refused", [[[5, 2], [1, 1]]], socks: true, password: "wrong")
one("SOCKS, a password asked for, none given", [[[5, 2]]], socks: true)
one("SOCKS, no way in", [[[5, 255]]], socks: true)
/* a relay, which Finch has none of: nothing may go past it, on any transport */
for (name, parameters) in [("TCP", .tcp), ("UDP", .udp), ("QUIC", NWParameters(quic: .init(alpn: ["test"])))] as [(String, NWParameters)] {
    let relay = ProxyConfiguration.RelayHop(http3RelayEndpoint: .hostPort(host: "127.0.0.1", port: 9))
    through("\(name) through a relay", [ProxyConfiguration(relayHops: [relay])], [], host: "192.0.2.1", parameters: parameters, fails: true)
}
/* what macOS's does otherwise */
one("to an IPv6 address", [[accepted]], host: "2001:db8::1", fails: false)
one("no HTTP", [[bytes("nonsense\r\n\r\n")]])
one("a head without end", [[bytes("HTTP/1.1 200 OK\r\nX: " + String(repeating: "x", count: 70_000))]])
one("a name with a line break", [[accepted]], host: .name("example.test\r\nX-Added: 1", nil))
one("SOCKS, the server speaks first", [[[5, 0], bound + bytes("early")]], socks: true, fails: false)
