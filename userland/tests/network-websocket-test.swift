// SPDX-License-Identifier: MIT OR Apache-2.0
// WebSocket with Network.framework, as client and server, against a plain socket and against
// itself: the frames on the wire, states, results and close codes. The same output against
// Apple's Network.framework and Finch's (the first line names the image).
import CommonCrypto
import Darwin
import Dispatch
import Foundation
import Network

typealias WS = NWProtocolWebSocket

func parameters(_ options: WS.Options) -> NWParameters {
    let parameters = NWParameters.tcp
    parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
    return parameters
}
func describe(_ code: WS.CloseCode) -> String {
    switch code {
    case .protocolCode(let c): return "protocol \(c.rawValue)"
    case .applicationCode(let c): return "application \(c)"
    case .privateCode(let c): return "private \(c)"
    @unknown default: return "?"
    }
}
func describe(_ data: Data?, _ context: NWConnection.ContentContext?, _ complete: Bool, _ error: NWError?) -> String {
    var line = "\(text(data)) complete \(complete)"
    if let context {
        line +=
            " context '\(context.identifier)' final \(context.isFinal) priority \(context.relativePriority) antecedent \(context.antecedent?.identifier ?? "nil") metadata \(context.protocolMetadata.count)"
        if let ws = context.protocolMetadata(definition: WS.definition) as? WS.Metadata {
            line += " opcode \(ws.opcode) close \(describe(ws.closeCode)) sub \(ws.selectedSubprotocol ?? "nil")"
        }
    } else {
        line += " no context"
    }
    if let error { line += " error \(error)" }
    return line
}
func receiveAll(_ c: NWConnection, _ log: Log, echo: Bool = false) {
    c.receiveMessage { data, context, complete, error in
        /* (after a close the end may come with it or on its own, on Apple's) */
        if (context?.protocolMetadata(definition: WS.definition) as? WS.Metadata)?.opcode == .close {
            log.add("received " + describe(data, context, complete, nil))
            return
        }
        log.add("received " + describe(data, context, complete, error))
        if echo, error == nil, let data, let m = context?.protocolMetadata(definition: WS.definition) as? WS.Metadata,
            m.opcode == .text || m.opcode == .binary
        {
            c.send(
                content: data, contentContext: .init(identifier: "echo", metadata: [WS.Metadata(opcode: m.opcode)]),
                completion: .contentProcessed { e in log.add("echoed \(e.map { "\($0)" } ?? "ok")") })
        }
        if error == nil, context != nil, !(context?.isFinal ?? true) { receiveAll(c, log, echo: echo) }
    }
}
func send(_ c: NWConnection, _ log: Log, _ opcode: WS.Opcode, _ data: Data?, complete: Bool = true, setup: (WS.Metadata) -> Void = { _ in })
{
    let m = WS.Metadata(opcode: opcode)
    setup(m)
    c.send(
        content: data, contentContext: .init(identifier: "out", metadata: [m]), isComplete: complete,
        completion: .contentProcessed { e in log.add("sent \(opcode) \(e.map { "\($0)" } ?? "ok")") })
}
let queue = DispatchQueue(label: "ws-test")
func watch(_ c: NWConnection, _ log: Log) { c.stateUpdateHandler = { log.add("state \(describe($0))") } }
struct Server {
    let listener: NWListener
    let log: Log
    let port: NWEndpoint.Port
}
final class Kept: @unchecked Sendable { var c: [NWConnection] = [] }
let kept = Kept()
func serve(_ options: WS.Options, echo: Bool = true, receive: Bool = true) -> Server {
    let log = Log("server")
    let l = try! NWListener(using: parameters(options), on: .any)
    let ready = DispatchSemaphore(value: 0)
    l.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
    l.newConnectionHandler = { c in
        log.add("new connection")
        kept.c.append(c)
        watch(c, log)
        if receive { receiveAll(c, log, echo: echo) }
        c.start(queue: queue)
    }
    l.start(queue: queue)
    _ = ready.wait(timeout: .now() + 5)
    return Server(listener: l, log: log, port: l.port!)
}
func url(_ port: NWEndpoint.Port, _ rest: String = "/") -> NWEndpoint { .url(URL(string: "ws://127.0.0.1:\(port.rawValue)\(rest)")!) }
printLoadedImage()

func echoes() {
    section("echo, negotiation, ping and close")
    let so = WS.Options()
    so.setSubprotocols(["chat", "v2"])
    let requests = Log("request")
    so.setClientRequestHandler(queue) { subs, headers in
        requests.add("subprotocols \(subs)")
        for h in headers.sorted(by: { $0.name < $1.name }) {
            requests.add("header \(h.name): \(["Sec-WebSocket-Key"].contains(h.name) ? "..." : h.name == "Host" ? "host" : h.value)")
        }
        return .init(status: .accept, subprotocol: "v2", additionalHeaders: [("X-Server", "yes"), ("X-Two", "2")])
    }
    let s = serve(so)
    let co = WS.Options()
    co.setSubprotocols(["v1", "v2"])
    co.setAdditionalHeaders([("X-Client", "a b"), ("Origin", "http://test")])
    let log = Log("client")
    let c = NWConnection(to: url(s.port, "/path?q=1"), using: parameters(co))
    watch(c, log)
    c.start(queue: queue)
    log.wait("state ready")
    s.log.wait("state ready")
    if let m = c.metadata(definition: WS.definition) as? WS.Metadata {
        log.add(
            "metadata opcode \(m.opcode) close \(describe(m.closeCode)) sub \(m.selectedSubprotocol ?? "nil") headers \(m.additionalServerHeaders.map { $0.sorted { $0.0 < $1.0 }.map { h in ["Date","Sec-WebSocket-Accept"].contains(h.0) ? h.0 : "\(h.0)=\(h.1)" } }.map { "\($0)" } ?? "nil")"
        )
    } else {
        log.add("no metadata")
    }
    if let m = kept.c.last?.metadata(definition: WS.definition) as? WS.Metadata {
        s.log.add(
            "metadata opcode \(m.opcode) close \(describe(m.closeCode)) sub \(m.selectedSubprotocol ?? "nil") headers \(m.additionalServerHeaders.map { "\($0)" } ?? "nil")"
        )
    }
    log.add("max datagram \(c.maximumDatagramSize)")
    receiveAll(c, log)
    send(c, log, .text, Data("hello".utf8))
    log.wait("received", count: 1)
    log.wait("sent text")
    send(c, log, .binary, Data([0, 1, 2, 255]))
    log.wait("received", count: 2)
    send(c, log, .text, Data(repeating: 65, count: 100_000))
    log.wait("received", count: 3)
    send(c, log, .text, nil)
    s.log.wait("received", count: 4)
    send(c, log, .text, Data())
    s.log.wait("received", count: 5)
    send(c, log, .ping, Data("p1".utf8)) { $0.setPongHandler(queue) { log.add("pong \($0.map { "\($0)" } ?? "ok")") } }
    log.wait("pong", timeout: 2)
    s.log.wait("received '", count: 1)
    send(c, log, .close, Data("bye".utf8)) { $0.closeCode = .protocolCode(.goingAway) }
    log.wait("sent close")
    usleep(500_000)
    log.add("final state \(describe(c.state))")
    s.log.add("final state \(describe(kept.c.last!.state))")
    c.cancel()
    log.wait("state cancelled")
    usleep(100_000)
    s.listener.cancel()
    kept.c.last?.cancel()
    s.log.wait("state cancelled")
    requests.dump()
    log.dump()
    s.log.dump()
}

func accept(_ key: String) -> String {
    var h = [UInt8](repeating: 0, count: 20)
    let d = Array((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8)
    CC_SHA1(d, CC_LONG(d.count), &h)
    return Data(h).base64EncodedString()
}
func frame(_ s: PlainSocket) -> String {
    let h = [UInt8](s.read(2))
    if h.count < 2 { return "end of stream" }
    var n = Int(h[1] & 0x7f)
    if n == 126 { n = s.read(2).reduce(0) { $0 << 8 | Int($1) } } else if n == 127 { n = s.read(8).reduce(0) { $0 << 8 | Int($1) } }
    let masked = h[1] & 0x80 != 0
    let mask = masked ? [UInt8](s.read(4)) : [0, 0, 0, 0]
    let d = [UInt8](s.read(n)).enumerated().map { $1 ^ mask[$0 % 4] }
    return "frame fin \(h[0] >> 7) rsv \(h[0] >> 4 & 7) opcode \(h[0] & 15) masked \(masked) length \(n) \(text(Data(d)))"
}
func raw(_ op: UInt8, _ d: [UInt8], fin: Bool = true, mask: Bool = false, rsv: UInt8 = 0) -> [UInt8] {
    var o: [UInt8] = [(fin ? 0x80 : 0) | rsv << 4 | op]
    let m: UInt8 = mask ? 0x80 : 0
    if d.count < 126 { o.append(m | UInt8(d.count)) } else { o += [m | 126, UInt8(d.count >> 8), UInt8(d.count & 255)] }
    if mask {
        let k: [UInt8] = [1, 2, 3, 4]
        return o + k + d.enumerated().map { $1 ^ k[$0 % 4] }
    }
    return o + d
}
/// The request or status line, then the headers sorted: Apple's come in no fixed order.
func masked(_ head: String) -> String {
    let lines = head.components(separatedBy: "\r\n")
    return ([lines[0]] + lines.dropFirst().filter { !$0.isEmpty }.sorted()).map { l in
        for k in ["Sec-WebSocket-Key", "Date", "Sec-WebSocket-Accept"] where l.hasPrefix(k) { return k + ": ..." }
        if l.hasPrefix("Host: ") { return "Host: " + (l.contains("127.0.0.1:") ? "address:port" : String(l.dropFirst(6))) }
        return String(l)
    }.joined(separator: "|")
}
func key(_ head: String) -> String {
    head.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("sec-websocket-key: ") }.map { String($0.dropFirst(19)) } ?? ""
}

/// A framework client against a plain server: `respond` gets the socket after the handshake request.
func client(
    _ title: String, _ options: WS.Options = .init(), endpoint: ((UInt16) -> NWEndpoint)? = nil, receive: Bool = true,
    settle: UInt32 = 100_000, _ body: (PlainSocket, String, NWConnection, Log, Log) -> Void
) {
    section(title)
    let (l, port) = PlainSocket.listening()
    let log = Log("client")
    let peer = Log("peer")
    let c = NWConnection(to: endpoint?(port) ?? url(.init(rawValue: port)!), using: parameters(options))
    watch(c, log)
    c.start(queue: queue)
    let s = l.accept()
    let head = options.skipHandshake ? "" : s.readHead()
    body(s, head, c, log, peer)
    usleep(settle)
    log.add("final state \(describe(c.state))")
    c.cancel()
    log.wait("state cancelled")
    s.close()
    l.close()
    peer.dump()
    log.dump()
}
let ok = { (s: PlainSocket, head: String, extra: String) in
    s.write(
        Data(
            "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept(key(head)))\r\n\(extra)\r\n"
                .utf8))
}
func clients() {
    let o = WS.Options()
    o.setSubprotocols(["a", "b"])
    o.setAdditionalHeaders([("X-A", "1"), ("X-B", "2")])
    client("client request", o, endpoint: { url(.init(rawValue: $0)!, "/x/y?z=1") }) { s, h, c, log, peer in
        peer.add(masked(h))
        ok(s, h, "Sec-WebSocket-Protocol: b\r\n")
        log.wait("state ready")
        log.add("sub \((c.metadata(definition: WS.definition) as? WS.Metadata)?.selectedSubprotocol ?? "nil")")
    }
    client("client request to host and port", endpoint: { .hostPort(host: "127.0.0.1", port: .init(rawValue: $0)!) }) {
        s, h, c, log, peer in
        peer.add(masked(h))
        ok(s, h, "")
        log.wait("state ready")
    }
    client("client frames") { s, h, c, log, peer in
        ok(s, h, "")
        log.wait("state ready")
        receiveAll(c, log)
        send(c, log, .text, Data("hi".utf8))
        peer.add(frame(s))
        let parts = NWConnection.ContentContext(identifier: "parts", metadata: [WS.Metadata(opcode: .text)])
        for (i, p) in ["part1", "part2", "part3"].enumerated() {
            c.send(
                content: Data(p.utf8), contentContext: parts, isComplete: i == 2,
                completion: .contentProcessed { e in log.add("sent \(p) \(e.map { "\($0)" } ?? "ok")") })
            peer.add(frame(s))
        }
        send(c, log, .binary, Data(repeating: 1, count: 200))
        peer.add(frame(s))
        send(c, log, .binary, Data(repeating: 1, count: 70000))
        peer.add(frame(s))
        send(c, log, .ping, nil) { $0.setPongHandler(queue) { log.add("pong \($0.map { "\($0)" } ?? "ok")") } }
        peer.add(frame(s))
        s.write(raw(10, []))
        log.wait("pong")
        send(c, log, .ping, Data("q".utf8)) { $0.setPongHandler(queue) { log.add("pong \($0.map { "\($0)" } ?? "ok")") } }
        peer.add(frame(s))
        s.write(raw(10, Array("q".utf8)))
        log.wait("pong", count: 2)
        send(c, log, .pong, Data("un".utf8))
        peer.add(frame(s))
        send(c, log, .close, nil) { $0.closeCode = .protocolCode(.normalClosure) }
        peer.add(frame(s))
        s.write(raw(8, [3, 232]))
        log.wait("state failed", timeout: 1)
        peer.add(frame(s))
    }
    client("continuation of nothing") { s, h, c, log, peer in
        ok(s, h, "")
        log.wait("state ready")
        send(c, log, .cont, Data("cont".utf8))
        peer.add(frame(s))
    }
    client("text without metadata") { s, h, c, log, peer in
        ok(s, h, "")
        log.wait("state ready")
        c.send(
            content: Data("plain".utf8),
            completion: .contentProcessed { e in log.add("sent without metadata \(e.map { "\($0)" } ?? "ok")") })
        peer.add(frame(s))
    }
}
func clients2() {
    client(
        "server frames",
        {
            let o = WS.Options()
            o.autoReplyPing = true
            return o
        }()
    ) { s, h, c, log, peer in
        ok(s, h, "")
        log.wait("state ready")
        receiveAll(c, log)
        s.write(raw(1, Array("ab".utf8), fin: false))
        usleep(50_000)
        s.write(raw(0, Array("cd".utf8), fin: false))
        s.write(raw(9, Array("mid".utf8)))
        s.write(raw(0, Array("ef".utf8)))
        log.wait("received")
        peer.add(frame(s))
        s.write(raw(9, []))
        peer.add(frame(s))
        s.write(raw(2, []))
        log.wait("received", count: 2)
        s.write(raw(8, []))
        log.wait("state failed", timeout: 1)
        peer.add(frame(s))
    }
    client("partial receive") { s, h, c, log, peer in
        ok(s, h, "")
        log.wait("state ready")
        func part(_ min: Int, _ max: Int) {
            c.receive(minimumIncompleteLength: min, maximumLength: max) { d, x, f, e in
                log.add("part(\(min),\(max)) " + describe(d, x, f, e))
            }
        }
        part(1, 3)
        s.write(raw(1, Array("abcdefgh".utf8)))
        log.wait("part")
        part(2, 3)
        log.wait("part", count: 2)
        part(1, 100)
        log.wait("part", count: 3)
        part(1, 100)
        s.write(raw(1, Array("xy".utf8), fin: false))
        log.wait("part", count: 4)
        part(1, 100)
        s.write(raw(0, Array("z".utf8)))
        log.wait("part", count: 5)
        part(100, 100)
        s.write(raw(1, Array("short".utf8)))
        log.wait("part", count: 6)
        c.receiveMessage { d, x, f, e in log.add("message " + describe(d, x, f, e)) }
        part(1, 10)
        s.write(raw(1, Array("one".utf8)) + raw(2, Array("two".utf8)))
        log.wait("part", count: 7)
    }
    client("peer ends the stream", receive: false) { s, h, c, log, peer in
        ok(s, h, "")
        log.wait("state ready")
        receiveAll(c, log)
        shutdown(s.fd, SHUT_WR)
        log.wait("state failed", timeout: 1)
        peer.add(frame(s))
    }
    client("cancel sends", receive: false) { s, h, c, log, peer in
        ok(s, h, "")
        log.wait("state ready")
        c.cancel()
        log.wait("state cancelled")
        peer.add(frame(s))
    }
    client("final message", receive: false) { s, h, c, log, peer in
        ok(s, h, "")
        log.wait("state ready")
        receiveAll(c, log)
        c.send(
            content: Data("last".utf8), contentContext: .finalMessage,
            completion: .contentProcessed { e in log.add("sent \(e.map { "\($0)" } ?? "ok")") })
        peer.add(frame(s))
        peer.add(frame(s))
    }
    client(
        "too big",
        {
            let o = WS.Options()
            o.maximumMessageSize = 4
            return o
        }()
    ) { s, h, c, log, peer in
        ok(s, h, "")
        log.wait("state ready")
        receiveAll(c, log)
        s.write(raw(1, Array("four".utf8)))
        log.wait("received")
        s.write(raw(1, Array("fives".utf8)))
        log.wait("state failed", timeout: 1)
        peer.add(frame(s))
    }
    for (t, f) in [
        ("masked frame from a server", raw(1, [65], mask: true)), ("reserved bits", raw(1, [65], rsv: 4)), ("unknown opcode", raw(3, [65])),
        ("continuation first", raw(0, [65])), ("bad UTF-8", raw(1, [0xff, 0xfe])), ("long ping", raw(9, [UInt8](repeating: 1, count: 126))),
        ("fragmented ping", raw(9, [1], fin: false)), ("one-byte close", raw(8, [3])), ("close with a bad code", raw(8, [0, 5])),
        ("close 1005", raw(8, [3, 237])), ("close 3001", raw(8, [0x0b, 0xb9])),
        ("new message inside another", raw(1, [65], fin: false) + raw(1, [66])),
    ] {
        client(t) { s, h, c, log, peer in
            ok(s, h, "")
            log.wait("state ready")
            receiveAll(c, log)
            s.write(f)
            log.wait("state failed", timeout: 0.7)
            peer.add(frame(s))
        }
    }
    for (t, r) in [
        ("status 200", "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n"),
        ("status 403", "HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n"),
        (
            "wrong accept",
            "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: AAAA\r\n\r\n"
        ), ("no accept", "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n"),
        ("garbage", "hello\r\n\r\n"), ("redirect", "HTTP/1.1 302 Found\r\nLocation: ws://127.0.0.1:1/\r\n\r\n"),
    ] {
        client(t) { s, h, c, log, peer in
            s.write(Data(r.utf8))
            log.wait("state ready", timeout: 0.7)
            peer.add(frame(s))
        }
    }
    client("hang up in the handshake") { s, h, c, log, peer in
        shutdown(s.fd, SHUT_WR)
        log.wait("state ready", timeout: 0.7)
    }
    client("unoffered subprotocol") { s, h, c, log, peer in
        ok(s, h, "Sec-WebSocket-Protocol: zz\r\n")
        log.wait("state ready", timeout: 0.7)
        log.add("sub \((c.metadata(definition: WS.definition) as? WS.Metadata)?.selectedSubprotocol ?? "nil")")
    }
    client("no upgrade header") { s, h, c, log, peer in
        s.write(Data("HTTP/1.1 101 Switching Protocols\r\nSec-WebSocket-Accept: \(accept(key(h)))\r\n\r\n".utf8))
        log.wait("state ready", timeout: 0.7)
    }
    client("response and frame together") { s, h, c, log, peer in
        s.write(
            Data(
                "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept(key(h)))\r\n\r\n"
                    .utf8) + Data(raw(1, [65])))
        log.wait("state ready")
        receiveAll(c, log)
        log.wait("received")
    }
    client(
        "skip the handshake",
        {
            let o = WS.Options()
            o.skipHandshake = true
            return o
        }(), endpoint: { .hostPort(host: "127.0.0.1", port: .init(rawValue: $0)!) }
    ) { s, h, c, log, peer in
        log.wait("state ready")
        receiveAll(c, log)
        send(c, log, .text, Data("x".utf8))
        peer.add(frame(s))
        s.write(raw(1, [65]))
        log.wait("received")
    }
}

func req(
    _ extra: String = "", path: String = "/", method: String = "GET", version: String = "13", host: Bool = true, up: Bool = true,
    key: String? = "dGhlIHNhbXBsZSBub25jZQ=="
) -> Data {
    Data(
        ("\(method) \(path) HTTP/1.1\r\n" + (host ? "Host: h\r\n" : "") + (up ? "Upgrade: websocket\r\nConnection: Upgrade\r\n" : "")
            + (key.map { "Sec-WebSocket-Key: \($0)\r\n" } ?? "") + "Sec-WebSocket-Version: \(version)\r\n\(extra)\r\n").utf8)
}
func server(
    _ title: String, _ options: WS.Options = .init(), receive: Bool = true, settle: UInt32 = 100_000,
    _ body: (PlainSocket, Server, Log) -> Void
) {
    section(title)
    kept.c = []
    let s = serve(options, echo: false, receive: receive)
    let p = PlainSocket.connected(to: s.port.rawValue)
    let peer = Log("peer")
    body(p, s, peer)
    usleep(settle)
    if let c = kept.c.last {
        s.log.add("final state \(describe(c.state))")
        c.cancel()
        s.log.wait("state cancelled")
    }
    p.close()
    s.listener.cancel()
    peer.dump()
    s.log.dump()
}
func servers() {
    server("server response") { p, s, peer in
        p.write(req())
        peer.add(masked(p.readHead()))
        s.log.wait("state ready")
        p.write(raw(1, Array("m".utf8), mask: true))
        s.log.wait("received")
        if let c = kept.c.last {
            send(c, s.log, .text, Data("srv".utf8))
            peer.add(frame(p))
            if case .hostPort = c.endpoint { s.log.add("endpoint is hostPort") }
            let m = c.metadata(definition: WS.definition) as? WS.Metadata
            s.log.add("sub \(m?.selectedSubprotocol ?? "nil") headers \(m?.additionalServerHeaders.map { "\($0)" } ?? "nil")")
        }
        p.write(raw(9, Array("pi".utf8), mask: true))
        s.log.wait("received", count: 2)
        p.write(raw(8, [3, 232], mask: true))
        peer.add(frame(p))
    }
    server("subprotocol offered, none supported") { p, s, peer in
        p.write(req("Sec-WebSocket-Protocol: x, y\r\n"))
        peer.add(masked(p.readHead()))
    }
    server(
        "subprotocol offered and supported",
        {
            let o = WS.Options()
            o.setSubprotocols(["y", "x"])
            return o
        }()
    ) { p, s, peer in
        p.write(req("Sec-WebSocket-Protocol: x, y\r\n"))
        peer.add(masked(p.readHead()))
        s.log.wait("state ready", timeout: 1)
        s.log.add("sub \((kept.c.last?.metadata(definition: WS.definition) as? WS.Metadata)?.selectedSubprotocol ?? "nil")")
    }
    server(
        "subprotocol supported, none offered",
        {
            let o = WS.Options()
            o.setSubprotocols(["y", "x"])
            return o
        }()
    ) { p, s, peer in
        p.write(req())
        peer.add(masked(p.readHead()))
    }
    server(
        "server additional headers",
        {
            let o = WS.Options()
            o.setAdditionalHeaders([("X-S", "1")])
            return o
        }()
    ) { p, s, peer in
        p.write(req())
        peer.add(masked(p.readHead()))
    }
    server(
        "reject",
        {
            let o = WS.Options()
            o.setClientRequestHandler(queue) { _, _ in .init(status: .reject, subprotocol: nil, additionalHeaders: [("X-Why", "no")]) }
            return o
        }()
    ) { p, s, peer in
        p.write(req())
        peer.add(masked(p.readHead()))
    }
    server(
        "accept with an unoffered subprotocol",
        {
            let o = WS.Options()
            o.setClientRequestHandler(queue) { a, _ in .init(status: .accept, subprotocol: "zz") }
            return o
        }()
    ) { p, s, peer in
        p.write(req("Sec-WebSocket-Protocol: x, y\r\n"))
        peer.add(masked(p.readHead()))
    }
    server("unmasked client frame") { p, s, peer in
        p.write(req())
        _ = p.readHead()
        p.write(raw(1, [65]))
        peer.add(frame(p))
    }
    for (t, r) in [
        ("version 8", req(version: "8")), ("POST", req(method: "POST")), ("no host", req(host: false)), ("no upgrade", req(up: false)),
        ("no key", req(key: nil)), ("short key", req(key: "AAAA")), ("garbage request", Data("hello\r\n\r\n".utf8)),
        ("request path", req(path: "/deep?x=1")),
    ] {
        server(t) { p, s, peer in
            p.write(r)
            peer.add(masked(p.readHead()))
        }
    }
    server("client hangs up") { p, s, peer in
        p.write(req())
        _ = p.readHead()
        s.log.wait("state ready")
        shutdown(p.fd, SHUT_WR)
    }
    server("server cancels") { p, s, peer in
        p.write(req())
        _ = p.readHead()
        s.log.wait("state ready")
        kept.c.last?.cancel()
        peer.add(frame(p))
    }
    server("server sends then cancels") { p, s, peer in
        p.write(req())
        _ = p.readHead()
        s.log.wait("state ready")
        send(kept.c.last!, s.log, .text, Data(repeating: 66, count: 500))
        s.log.wait("sent text")
        kept.c.last?.cancel()
        peer.add(frame(p))
        peer.add(frame(p))
    }
    server("server closes") { p, s, peer in
        p.write(req())
        _ = p.readHead()
        s.log.wait("state ready")
        send(kept.c.last!, s.log, .close, Data("x".utf8)) { $0.closeCode = .privateCode(4001) }
        peer.add(frame(p))
        s.log.wait("sent close")
        send(kept.c.last!, s.log, .text, Data("after".utf8))
        usleep(100_000)
        s.log.add("state is \(describe(kept.c.last!.state))")
        p.write(raw(8, [0x0f, 0xa1], mask: true))
        peer.add(frame(p))
    }
}

func closes() {
    for code: WS.CloseCode in [.protocolCode(.goingAway), .protocolCode(.noStatusReceived), .applicationCode(3000), .privateCode(4001)] {
        for reason in [nil, "x"] {
            server("server closes \(describe(code)) \(reason ?? "-")", receive: false) { p, s, peer in
                p.write(req())
                _ = p.readHead()
                s.log.wait("state ready")
                send(kept.c.last!, s.log, .close, reason.map { Data($0.utf8) }) { $0.closeCode = code }
                peer.add(frame(p))
                s.log.wait("sent close")
                usleep(50000)
                s.log.add("state is \(describe(kept.c.last!.state))")
            }
            client("client closes \(describe(code)) \(reason ?? "-")", receive: false) { s, h, c, log, peer in
                ok(s, h, "")
                log.wait("state ready")
                send(c, log, .close, reason.map { Data($0.utf8) }) { $0.closeCode = code }
                peer.add(frame(s))
                log.wait("sent close")
                usleep(50000)
                log.add("state is \(describe(c.state))")
            }
        }
    }
    client("send after close", receive: false) { s, h, c, log, peer in
        ok(s, h, "")
        log.wait("state ready")
        send(c, log, .close, nil) { $0.closeCode = .protocolCode(.normalClosure) }
        peer.add(frame(s))
        log.wait("sent close")
        send(c, log, .text, Data("after".utf8))
        peer.add(frame(s))
        log.wait("sent text", timeout: 1)
        log.add("state is \(describe(c.state))")
        s.write(raw(1, [65]))
        receiveAll(c, log)
        log.wait("received", timeout: 1)
        s.write(raw(8, [3, 232]))
        log.wait("state failed", timeout: 1)
        peer.add(frame(s))
    }
    client("bad utf8 text sent", receive: false) { s, h, c, log, peer in
        ok(s, h, "")
        log.wait("state ready")
        send(c, log, .text, Data([0xff]))
        peer.add(frame(s))
    }
    client("ping while receiving", receive: false) { s, h, c, log, peer in
        ok(s, h, "")
        log.wait("state ready")
        receiveAll(c, log)
        send(c, log, .ping, Data("a".utf8)) { $0.setPongHandler(queue) { log.add("pong \($0.map { "\($0)" } ?? "ok")") } }
        peer.add(frame(s))
        s.write(raw(10, Array("other".utf8)))
        log.wait("pong", timeout: 0.5)
        s.write(raw(10, Array("a".utf8)))
        log.wait("pong ok", timeout: 0.5)
        s.write(raw(10, Array("a".utf8)))
        log.wait("received", count: 2, timeout: 0.5)
    }
    client("long ping sent", receive: false) { s, h, c, log, peer in
        ok(s, h, "")
        log.wait("state ready")
        send(c, log, .ping, Data(repeating: 65, count: 126))
        peer.add(frame(s))
    }
    client("long close sent", receive: false) { s, h, c, log, peer in
        ok(s, h, "")
        log.wait("state ready")
        send(c, log, .close, Data(repeating: 65, count: 126)) { $0.closeCode = .protocolCode(.normalClosure) }
        peer.add(frame(s))
    }
}
echoes()
clients()
clients2()
servers()
closes()
