// SPDX-License-Identifier: MIT OR Apache-2.0
// Network.framework's structured concurrency API (macOS 26): protocol stacks and the bytes they
// write, connections, listeners, TLV, Coder and WebSocket messages, ends and errors. The same
// output against Apple's Network.framework and Finch's (the first line names the image).
import Darwin
import Dispatch
import Foundation
import Network

func describe<P>(_ s: NetworkChannel<P>.State) -> String {
    switch s {
    case .setup: "setup"
    case .waiting(let e): "waiting \(e)"
    case .preparing: "preparing"
    case .ready: "ready"
    case .failed(let e): "failed \(e)"
    case .cancelled: "cancelled"
    }
}
/// The states up to ready: which end is told of the finish first varies, on Apple's too.
func begin<P>(_ s: NetworkChannel<P>.State, _ log: Log) {
    switch s {
    case .failed, .cancelled: break
    default: log.add("state \(describe(s))")
    }
}
func attempt<T>(_ log: Log, _ what: String, _ body: () async throws -> T) async {
    do {
        let r = try await body()
        log.add("\(what): \(r)")
    } catch { log.add("\(what) threw \(error is DecodingError ? "a DecodingError" : "\(type(of: error)) \(error)")") }
}
struct Item: Codable, Sendable, CustomStringConvertible {
    var a: Int
    var b: String
    var description: String { "Item(\(a),\(b))" }
}
func ep(_ p: UInt16) -> NWEndpoint { .hostPort(host: "127.0.0.1", port: .init(rawValue: p)!) }
func raw<P: OneToOneProtocol>(
    _ title: String, @ProtocolStackBuilder<P> _ stack: () -> P, _ body: (PlainSocket, NetworkConnection<P>, Log, Log) async throws -> Void
) async {
    section(title)
    let (l, port) = PlainSocket.listening()
    let log = Log("client")
    let peer = Log("peer")
    do {
        let c = NetworkConnection(to: ep(port), using: stack).onStateUpdate { _, s in log.add("state \(describe(s))") }
        log.add("before: \(describe(c.state)) parameters \(c.parameters.debugDescription)")
        let t = Task.detached { l.accept() }
        do {
            try await body2(t, c, log, peer, body)
        } catch { log.add("body threw \(error)") }
        log.add("state now \(describe(c.state))")
        l.close()
    }
    usleep(200_000)
    peer.dump()
    log.dump()
}
func body2<P: OneToOneProtocol>(
    _ t: Task<PlainSocket, Never>, _ c: NetworkConnection<P>, _ log: Log, _ peer: Log,
    _ body: (PlainSocket, NetworkConnection<P>, Log, Log) async throws -> Void
) async throws {
    try await body(PlainSocket(-1), c, log, peer)
    let s = await t.value
    peer.add("read \(text(s.read(4096 * 0 + 1)))")
    var rest = Data()
    var one = timeval(tv_sec: 0, tv_usec: 200_000)
    setsockopt(s.fd, SOL_SOCKET, SO_RCVTIMEO, &one, 16)
    while true {
        let b = s.read(1)
        if b.isEmpty { break }
        rest.append(b)
    }
    peer.add(
        "rest <\(rest.map { String(format: "%02x", $0) }.joined(separator: " "))> \(String(decoding: rest, as: UTF8.self).debugDescription)"
    )
}
func main() async {
    await raw("tcp", { TCP() }) { s, c, log, peer in
        await attempt(log, "send") { try await c.send(Data("hello".utf8)) }
        await attempt(log, "send int") { try await c.send(UInt32(0x0102_0304)) }
        c.sendIdempotent(Data("idem".utf8))
        await attempt(log, "send end") { try await c.send(Data("end".utf8), endOfStream: true) }
        await attempt(log, "send after end") { try await c.send(Data("x".utf8)) }
    }
    await raw("tlv", { TLV { TCP() } }) { s, c, log, peer in
        await attempt(log, "send") { try await c.send(Data("hello".utf8), type: 7) }
        await attempt(log, "send last") { try await c.send(Data("by".utf8), type: 300, lastMessage: true) }
    }
    await raw("tlv 1/2", { TLV(type: UInt8.self, length: UInt16.self) { TCP() } }) { s, c, log, peer in
        await attempt(log, "send") { try await c.send(Data("hello".utf8), type: 7) }
    }
    await raw("coder json", { Coder(Value.self, using: .json) { TCP() } }) { s, c, log, peer in
        await attempt(log, "send") { try await c.send(Value(a: 1)) }
        await attempt(log, "send2") { try await c.send(Value(a: 2)) }
    }
    await raw("coder plist", { Coder(Item.self, using: .propertyList) { TCP() } }) { s, c, log, peer in
        await attempt(log, "send") { try await c.send(Item(a: 1, b: "x")) }
    }
    func pair<P: OneToOneProtocol>(
        _ title: String, @ProtocolStackBuilder<P> _ stack: @escaping () -> P, client: ((NWEndpoint.Port) -> NWEndpoint)? = nil,
        server: @escaping @Sendable (NetworkConnection<P>, Log) async throws -> Void,
        _ body: @escaping (NetworkConnection<P>, Log) async throws -> Void
    ) async {
        section(title)
        let sl = Log("server")
        let cl = Log("client")
        let ll = Log("listener")
        do {
            let listener = try NetworkListener(using: stack).onStateUpdate { _, s in ll.add("state \(s)") }
            ll.add("port before \(listener.port as Any) limit \(listener.newConnectionLimit) desc \(listener.debugDescription.isEmpty)")
            let t = Task {
                do {
                    try await listener.run { c in
                        // (no state updates: the connection has started, and which of them still come is a race)
                        sl.add("new \(describe(c.state))")
                        do { try await server(c, sl) } catch {
                            sl.add("handler threw")
                            throw error
                        }
                        sl.add("handler done")
                    }
                    ll.add("run returned")
                } catch { ll.add("run threw \(type(of: error)) \(error)") }
            }
            ll.wait("state ready")
            ll.add("port is set \(listener.port != nil)")
            do {
                try await withNetworkConnection(to: client?(listener.port!) ?? ep(listener.port!.rawValue), using: stack) { c in
                    c.onStateUpdate { _, s in begin(s, cl) }
                    try await body(c, cl)
                    cl.add("body done")
                }
                cl.add("with returned")
            } catch { cl.add("with threw \(type(of: error)) \(error)") }
            try? await Task.sleep(nanoseconds: 200_000_000)
            t.cancel()
            await t.value
            try? await Task.sleep(nanoseconds: 100_000_000)
        } catch { ll.add("threw \(error)") }
        ll.dump()
        sl.dump()
        cl.dump()
    }
    await pair(
        "tcp pair", { TCP() },
        server: { c, log in
            await attempt(log, "receive") { try await c.receive(exactly: 5) }
            await attempt(log, "int") { try await c.receive(as: UInt16.self) }
            try await c.send(Data("reply".utf8))
            // (whether the last byte says it ends the stream depends on the end having come by then)
            try await Task.sleep(nanoseconds: 300_000_000)
            await attempt(log, "end") { try await c.receive(atLeast: 1, atMost: 10) }
            await attempt(log, "end2") { try await c.receive(atLeast: 1, atMost: 10) }
            await attempt(log, "endx") { try await c.receive(exactly: 10) }
        }
    ) { c, log in
        try await c.send(Data("hello".utf8))
        try await c.send(UInt16(258))
        await attempt(log, "reply") { try await c.receive(atLeast: 5, atMost: 100) }
        try await c.send(Data("z".utf8), endOfStream: true)
        await attempt(log, "after") { try await c.receive(atLeast: 1, atMost: 5) }
        log.add("ids \(c.id.isEmpty) remote \(c.remoteEndpoint != nil) local \(c.localEndpoint != nil) path \(c.currentPath != nil)")
        let e = try await c.establishmentReport()
        log.add("report \(e.usedProxy) \(e.handshakes.count)")
        let d = try await c.dataTransferReport()
        log.add("transfer \(d.aggregatePathReport.sentApplicationByteCount)")
    }
    await pair(
        "tlv pair", { TLV { TCP() } },
        server: { c, log in
            for try await m in c.messages {
                log.add(
                    "message \(m.content.count) type \(m.metadata.type) complete \(m.metadata.isComplete) last \(m.metadata.lastMessage)")
                try await c.send(m.content, type: m.metadata.type + 1)
            }
            log.add("loop done")
        }
    ) { c, log in
        try await c.send(Data("one".utf8), type: 1)
        await attempt(log, "got") {
            let m = try await c.receive()
            return (text(m.content), m.metadata.type)
        }
        try await c.send(Data(), type: 2)
        await attempt(log, "got") {
            let m = try await c.receive()
            return (text(m.content), m.metadata.type)
        }
        try await c.send(Data("last".utf8), type: 3, lastMessage: true)
        await attempt(log, "got") {
            let m = try await c.receive()
            return (text(m.content), m.metadata.type, m.metadata.lastMessage)
        }
        await attempt(log, "end") { try await c.receive() }
    }
    await pair(
        "coder pair", { Coder(Item.self, using: .json) { TCP() } },
        server: { c, log in
            for try await m in c.messages {
                log.add("message \(m.content) complete \(m.metadata.isComplete) last \(m.metadata.lastMessage)")
                try await c.send(m.content)
            }
            log.add("loop done")
        }
    ) { c, log in
        try await c.send(Item(a: 1, b: "é"))
        await attempt(log, "got") { try await c.receive().content }
    }
    await pair(
        "udp pair", { UDP() },
        server: { c, log in
            let m = try await c.receive()
            log.add("message \(text(m.content))")
            try await c.send(m.content)
        }
    ) { c, log in
        try await c.send(Data("dg".utf8))
        await attempt(log, "got") { text(try await c.receive().content) }
    }
    await pair(
        "coder udp pair", { Coder(Item.self, using: .json) { UDP() } },
        server: { c, log in
            await attempt(log, "m") {
                let m = try await c.receive()
                return (m.content, m.metadata.isComplete, m.metadata.lastMessage)
            }
        }
    ) { c, log in
        try await c.send(Item(a: 9, b: "u"))
        usleep(100_000)
    }
    await pair(
        "websocket pair", { WebSocket { TCP() } }, client: { .url(URL(string: "ws://127.0.0.1:\($0.rawValue)/")!) },
        server: { c, log in
            for try await m in c.messages {
                log.add(
                    "message \(text(m.content)) opcode \(m.metadata.opcode) close \(m.metadata.closeCode as Any) complete \(m.metadata.isComplete) last \(m.metadata.lastMessage)"
                )
                if m.metadata.opcode == .text { try await c.send(String(decoding: m.content, as: UTF8.self)) }
            }
            log.add("loop done")
        }
    ) { c, log in
        try await c.send("text")
        await attempt(log, "got") {
            let m = try await c.receive()
            return (text(m.content), m.metadata.opcode, m.metadata.closeCode as Any, m.metadata.isComplete, m.metadata.lastMessage)
        }
        try await c.send(Data([1, 2]))
        await attempt(log, "ping") { try await c.ping(Data("p".utf8)) }
        await attempt(log, "ping nil") { try await c.ping(nil as Data?) }
        await attempt(log, "pong") { try await c.pong(Data("q".utf8)) }
        await attempt(log, "startSend") {
            try await c.startSend("a") { send in
                try await send("b", false)
                try await send("c", true)
            }
        }
        await attempt(log, "got") { text(try await c.receive().content) }
        await attempt(log, "close") { try await c.close(code: .protocolCode(.goingAway), reason: "done") }
        await attempt(log, "after close") {
            let m = try await c.receive()
            return (text(m.content), m.metadata.opcode, m.metadata.closeCode as Any)
        }
        await attempt(log, "after close") {
            let m = try await c.receive()
            return (text(m.content), m.metadata.opcode, m.metadata.closeCode as Any)
        }
    }
    await pair("handler throws", { TCP() }, server: { c, log in throw NWError.posix(.EPERM) }) { c, log in
        try await c.send(Data("x".utf8))
        await attempt(log, "r") { try await c.receive(exactly: 1) }
    }
    section("refused")
    do {
        let log = Log("client")
        do {
            try await withNetworkConnection(to: ep(1), using: { TCP() }) { c in
                c.onStateUpdate { _, s in begin(s, log) }
                let t = Task { await attempt(log, "send") { try await c.send(Data("x".utf8)) } }
                try await Task.sleep(nanoseconds: 300_000_000)
                t.cancel()
                await t.value
            }
        } catch { log.add("threw \(error)") }
        log.dump()
    }
}
struct Value: Codable, Sendable { var a: Int }
/// Keeps connections open to the end: dropping one closes it.
let holder = NSMutableArray()
func scripted<P: OneToOneProtocol>(
    _ title: String, @ProtocolStackBuilder<P> _ stack: () -> P, _ peerWork: @escaping @Sendable (PlainSocket, Log) -> Void,
    startsInAnyOrder: Bool = false, _ body: (NetworkConnection<P>, Log) async throws -> Void
) async {
    section(title)
    let (l, port) = PlainSocket.listening()
    let log = Log("client")
    let peer = Log("peer")
    let c = NetworkConnection(to: ep(port), using: stack).onStateUpdate { _, s in log.add("state \(s)") }
    holder.add(c)
    print(c.parameters.debugDescription, c.parameters.defaultProtocolStack.applicationProtocols)
    Thread.detachNewThread {
        let s = l.accept()
        peerWork(s, peer)
        usleep(500_000)
        s.close()
    }
    do { try await body(c, log) } catch { log.add("threw \(error)") }
    try? await Task.sleep(nanoseconds: 100_000_000)
    if startsInAnyOrder { log.settle("state preparing", before: "state ready") }
    peer.dump()
    log.dump()
    l.close()
}
let json = Data("{\"a\":5}".utf8)
func eof(_ s: PlainSocket) { shutdown(s.fd, SHUT_WR) }
func ends() async {
    await scripted(
        "coder receive at end", { Coder(Value.self, using: .json) { TCP() } },
        { s, _ in
            s.write([0, 0, 0, 0, 0, 0, 0, 7] + [UInt8](json))
            eof(s)
        }, startsInAnyOrder: true  // (macOS tells "ready" first now and then)
    ) { c, log in
        await attempt(log, "1") {
            let m = try await c.receive()
            return (m.content, m.metadata)
        }
        await attempt(log, "2") { try await c.receive() }
        await attempt(log, "3") { try await c.receive() }
    }
    await scripted(
        "coder bad json", { Coder(Value.self, using: .json) { TCP() } },
        { s, _ in
            s.write([0, 0, 0, 0, 0, 0, 0, 2, 65, 66])
            s.write([0, 0, 0, 0, 0, 0, 0, 7] + [UInt8](json))
        }
    ) { c, log in
        await attempt(log, "1") { try await c.receive() }
        await attempt(log, "2") { try await c.receive().content }
    }
    await scripted(
        "coder cut short", { Coder(Value.self, using: .json) { TCP() } },
        { s, _ in
            s.write([0, 0, 0, 0, 0, 0, 0, 7, 65, 66])
            eof(s)
        }
    ) { c, log in await attempt(log, "1") { try await c.receive() } }
    await scripted("coder empty", { Coder(Value.self, using: .json) { TCP() } }, { s, _ in s.write([0, 0, 0, 0, 0, 0, 0, 0]) }) { c, log in
        await attempt(log, "1") { try await c.receive() }
    }
    await scripted(
        "tlv metadata", { TLV { TCP() } },
        { s, _ in
            s.write([0, 0, 0, 9, 0, 0, 0, 2, 65, 66, 0, 0, 0, 8, 0, 0, 0, 0])
            usleep(100_000)
            s.write([0, 0, 0, 7, 0, 0, 0, 3, 65, 66])
            eof(s)
        }
    ) { c, log in
        for i in 1...5 {
            await attempt(log, "\(i)") {
                let m = try await c.receive()
                return (text(m.content), m.metadata.type, m.metadata.isComplete, m.metadata.lastMessage)
            }
        }
    }
    await scripted(
        "tlv messages at end", { TLV { TCP() } },
        { s, _ in
            s.write([0, 0, 0, 9, 0, 0, 0, 2, 65, 66])
            eof(s)
        }
    ) { c, log in
        for try await m in c.messages { log.add("m \(text(m.content))") }
        log.add("done")
    }
    await scripted(
        "tcp both ends", { TCP() },
        { s, p in
            eof(s)
            p.add(s.ending())
        }
    ) { c, log in
        try await c.send(Data("x".utf8), endOfStream: true)
        await attempt(log, "1") { try await c.receive(atMost: 5) }
        try await Task.sleep(nanoseconds: 200_000_000)
        await attempt(log, "2") { try await c.receive(atMost: 5) }
    }
    await scripted("send with metadata", { TCP() }, { s, p in p.add(text(s.read(2))) }) { c, log in
        try await c.send(Data("ab".utf8)) { NWProtocolIP.Metadata().ecn(.ect0) }
        await attempt(log, "meta") { c.metadata(definition: NWProtocolTCP.definition) as Any }
    }
    await scripted("unstarted report", { TCP() }, { s, p in }) { c, log in
        await attempt(log, "report") { try await c.establishmentReport().handshakes.count }
    }
    section("classic both ends")
    do {
        let (l, port) = PlainSocket.listening()
        let log = Log("client")
        let c = NWConnection(to: ep(port), using: .tcp)
        c.stateUpdateHandler = { log.add("state \($0)") }
        c.start(queue: DispatchQueue(label: "x"))
        let s = l.accept()
        log.wait("state ready")
        c.send(
            content: Data("x".utf8), contentContext: .finalMessage, isComplete: true,
            completion: .contentProcessed { e in log.add("sent \(e as Any)") })
        log.wait("sent")
        shutdown(s.fd, SHUT_WR)
        usleep(100_000)
        c.receive(minimumIncompleteLength: 1, maximumLength: 5) { d, x, f, e in
            log.add("r \(text(d)) \(f) \(x?.identifier ?? "-") \(e as Any)")
        }
        usleep(200_000)
        c.receive(minimumIncompleteLength: 1, maximumLength: 5) { d, x, f, e in
            log.add("r2 \(text(d)) \(f) \(x?.identifier ?? "-") \(e as Any)")
        }
        usleep(200_000)
        log.dump()
        c.cancel()
        s.close()
        l.close()
    }
    section("listener in use")
    do {
        let (l, port) = PlainSocket.listening()
        let log = Log("listener")
        let ln = try NetworkListener(using: NWParametersBuilder<TCP>.parameters { TCP() }.localPort(.init(rawValue: port)!)).onStateUpdate {
            _, s in log.add("state \(s)")
        }
        let t = Task { await attempt(log, "run") { try await ln.run { _ in } } }
        try await Task.sleep(nanoseconds: 300_000_000)
        t.cancel()
        await t.value
        log.dump()
        l.close()
    } catch { print("threw", error) }
    section("limit")
    do {
        let log = Log("listener")
        let ln = try NetworkListener { TCP() }.newConnectionLimit(1).onStateUpdate { _, s in log.add("state \(s)") }
        let t = Task {
            await attempt(log, "run") {
                try await ln.run { c in
                    log.add("new")
                    await attempt(log, "r") { try await c.receive(atMost: 9).content }
                    log.add("limit \(ln.newConnectionLimit)")
                }
            }
        }
        log.wait("state ready")
        let a = PlainSocket.connected(to: ln.port!.rawValue)
        a.write([1])
        usleep(200_000)
        let b = PlainSocket.connected(to: ln.port!.rawValue)
        b.write([1])
        usleep(200_000)
        t.cancel()
        await t.value
        try await Task.sleep(nanoseconds: 100_000_000)
        log.dump()
        print(ln.debugDescription.replacingOccurrences(of: #"port: \d+"#, with: "port: N", options: .regularExpression))
    } catch { print("threw", error) }
}
printLoadedImage()
let done = DispatchSemaphore(value: 0)
Task.detached {
    await main()
    await ends()
    done.signal()
}
if done.wait(timeout: .now() + 60) == .timedOut { print("timed out") }
