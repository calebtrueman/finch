// SPDX-License-Identifier: MIT OR Apache-2.0
// An app's own framer (type, length, body) in Network.framework: its callbacks and their order,
// messages both ways, handshakes, failures and stopping. The same output against Apple's
// Network.framework and Finch's (the first line names the image).
import Darwin
import Dispatch
import Foundation
import Network

let queue = DispatchQueue(label: "framer-test")
let events = Log("framer")
/// 1 type byte, 2 length bytes, then the body.
final class TLVFramer: NWProtocolFramerImplementation {
    static let label = "TLV"
    static let definition = NWProtocolFramer.Definition(implementation: TLVFramer.self)
    static nonisolated(unsafe) var mode = ""
    let id: Int
    init(framer: NWProtocolFramer.Instance) {
        id = 0
        events.add("init \(framer.debugDescription.isEmpty ? "empty" : "described") option \(framer.options["k"] ?? "nil")")
    }
    func start(framer: NWProtocolFramer.Instance) -> NWProtocolFramer.StartResult {
        events.add("start remote \(framer.remote.map { "\($0)".hasPrefix("127.0.0.1") } ?? false) parameters \(framer.parameters != nil)")
        switch Self.mode {
        case "will":
            framer.writeOutput(data: Data("HELLO".utf8))
            return .willMarkReady
        case "wake":
            framer.scheduleWakeup(wakeupTime: .milliseconds(50))
            return .willMarkReady
        case "async":
            framer.async {
                events.add("async ran")
                framer.markReady()
            }
            return .willMarkReady
        case "fail":
            framer.markFailed(error: .posix(.EACCES))
            return .willMarkReady
        case "failnil":
            framer.markFailed(error: nil)
            return .willMarkReady
        case "pass":
            framer.passThroughInput()
            framer.passThroughOutput()
            return .ready
        default: return .ready
        }
    }
    func handleInput(framer: NWProtocolFramer.Instance) -> Int {
        events.add("handleInput")
        if Self.mode == "will" {
            var done = false
            let parsed = framer.parseInput(minimumIncompleteLength: 5, maximumLength: 5) { b, c in
                events.add("handshake parse \(b?.count ?? -1) \(c)")
                if (b?.count ?? 0) < 5 { return 0 }
                done = true
                return 5
            }
            events.add("handshake parsed \(parsed)")
            if done {
                Self.mode = ""
                framer.markReady()
            } else {
                return 5
            }
        }
        while true {
            var type: UInt8 = 0
            var length = 0
            let parsed = framer.parseInput(minimumIncompleteLength: 3, maximumLength: 3) { b, c in
                events.add("parse \(b.map { "\($0.count) bytes" } ?? "nil") complete \(c)")
                guard let b, b.count >= 3 else { return 0 }
                type = b[0]
                length = Int(b[1]) << 8 | Int(b[2])
                return 3
            }
            events.add("parseInput \(parsed)")
            guard parsed else { return 3 }
            if type == 0 { return 0 }
            if type == 9 {
                framer.markFailed(error: .posix(.EBADMSG))
                return 0
            }
            let m = NWProtocolFramer.Message(definition: Self.definition)
            m["type"] = type
            if type == 7 {
                framer.deliverInput(data: Data("made".utf8), message: m, isComplete: true)
                var left = length
                while left > 0 {
                    _ = framer.parseInput(minimumIncompleteLength: 1, maximumLength: left) { b, _ in
                        left -= b?.count ?? 0
                        return b?.count ?? 0
                    }
                }
                continue
            }
            if type == 8 {
                let a = framer.deliverInputNoCopy(length: length, message: m, isComplete: false)
                events.add("deliver part \(a)")
                if !a { return 0 }
                continue
            }
            let ok = framer.deliverInputNoCopy(length: length, message: m, isComplete: true)
            events.add("deliver \(ok)")
            if !ok { return 0 }
        }
    }
    func handleOutput(framer: NWProtocolFramer.Instance, message: NWProtocolFramer.Message, messageLength: Int, isComplete: Bool) {
        events.add("handleOutput type \(message["type"] ?? "nil") length \(messageLength) complete \(isComplete)")
        if Self.mode == "parse" {
            let r = framer.parseOutput(minimumIncompleteLength: 1, maximumLength: 100) { b, c in
                events.add("parseOutput \(b?.count ?? -1) \(c)")
                framer.writeOutput(data: Data((b.map { Array($0) } ?? []).reversed()))
                return b?.count ?? 0
            }
            events.add("parseOutput returned \(r)")
            return
        }
        framer.writeOutput(data: [(message["type"] as? UInt8) ?? 1, UInt8(messageLength >> 8), UInt8(messageLength & 255)])
        do { try framer.writeOutputNoCopy(length: messageLength) } catch { events.add("writeOutputNoCopy \(error)") }
        if Self.mode == "over" { do { try framer.writeOutputNoCopy(length: 1) } catch { events.add("extra writeOutputNoCopy \(error)") } }
    }
    func wakeup(framer: NWProtocolFramer.Instance) {
        events.add("wakeup")
        if Self.mode == "wake" { framer.markReady() }
    }
    func stop(framer: NWProtocolFramer.Instance) -> Bool {
        events.add("stop")
        if Self.mode == "slowstop" {
            framer.async {
                framer.writeOutput(data: Data("BYE".utf8))
                framer.markFailed(error: nil)
            }
            return false
        }
        return true
    }
    func cleanup(framer: NWProtocolFramer.Instance) { events.add("cleanup") }
    deinit { events.add("deinit") }
}
func parameters() -> NWParameters {
    let p = NWParameters.tcp
    let o = NWProtocolFramer.Options(definition: TLVFramer.definition)
    o["k"] = "v"
    p.defaultProtocolStack.applicationProtocols.insert(o, at: 0)
    return p
}
func describe(_ data: Data?, _ context: NWConnection.ContentContext?, _ complete: Bool, _ error: NWError?) -> String {
    var line = "\(text(data)) complete \(complete)"
    if let context {
        line += " context '\(context.identifier)' final \(context.isFinal)"
        if let m = context.protocolMetadata(definition: TLVFramer.definition) as? NWProtocolFramer.Message {
            line += " type \(m["type"] ?? "nil")"
        }
    } else {
        line += " no context"
    }
    if let error { line += " error \(error)" }
    return line
}
func receiveAll(_ c: NWConnection, _ log: Log) {
    c.receiveMessage { d, x, f, e in
        log.add("received " + describe(d, x, f, e))
        if e == nil, x != nil, !(x?.isFinal ?? true) { receiveAll(c, log) }
    }
}
func send(_ c: NWConnection, _ log: Log, _ type: UInt8, _ d: Data?, complete: Bool = true) {
    let m = NWProtocolFramer.Message(definition: TLVFramer.definition)
    m["type"] = type
    c.send(
        content: d, contentContext: .init(identifier: "m", metadata: [m]), isComplete: complete,
        completion: .contentProcessed { e in log.add("sent \(type) \(e.map { "\($0)" } ?? "ok")") })
}
func run(_ title: String, _ mode: String = "", _ body: (PlainSocket, NWConnection, Log, Log) -> Void) {
    section(title)
    TLVFramer.mode = mode
    let (l, port) = PlainSocket.listening()
    let log = Log("client")
    let peer = Log("peer")
    autoreleasepool {
        let c = NWConnection(host: "127.0.0.1", port: .init(rawValue: port)!, using: parameters())
        c.stateUpdateHandler = { log.add("state \(describe($0))") }
        c.start(queue: queue)
        let s = l.accept()
        body(s, c, log, peer)
        usleep(150_000)
        log.add("final state \(describe(c.state))")
        c.cancel()
        log.wait("state cancelled")
        peer.add("then \(s.ending())")
        s.close()
        l.close()
    }
    usleep(100_000)
    peer.dump()
    log.dump()
    events.dump()
    events.reset()
}
printLoadedImage()
let d = TLVFramer.definition
print(d.name, d.debugDescription.replacingOccurrences(of: "[0-9A-F]{8}-[0-9A-F-]*", with: "UUID", options: .regularExpression))
let m0 = NWProtocolFramer.Message(definition: d)
print(m0["x"] as Any)
m0["x"] = 1
m0["y"] = "s"
print(m0["x"] as Any, m0["y"] as? String ?? "nil")
m0["x"] = nil
print(m0["x"] as Any)
run("send and receive") { s, c, log, peer in
    log.wait("state ready")
    receiveAll(c, log)
    send(c, log, 2, Data("hello".utf8))
    peer.add(text(s.read(8)))
    send(c, log, 3, nil)
    peer.add(text(s.read(3)))
    c.send(content: Data("bare".utf8), completion: .contentProcessed { e in log.add("sent bare \(e.map { "\($0)" } ?? "ok")") })
    peer.add(text(s.read(7)))
    s.write([4, 0, 2, 65, 66])
    log.wait("received")
    s.write([4, 0])
    usleep(50_000)
    s.write([3, 67])
    usleep(50_000)
    s.write([68, 69])
    log.wait("received", count: 2)
    s.write([5, 0, 1, 70, 6, 0, 1, 71])
    log.wait("received", count: 4)
    s.write([4, 0, 0])
    log.wait("received", count: 5)
    log.add("metadata \((c.metadata(definition: TLVFramer.definition) as? NWProtocolFramer.Message) != nil)")
}
run("parts") { s, c, log, peer in
    log.wait("state ready")
    s.write([8, 0, 2, 65, 66, 4, 0, 2, 67, 68])
    c.receive(minimumIncompleteLength: 1, maximumLength: 100) { d, x, f, e in log.add("part " + describe(d, x, f, e)) }
    log.wait("part")
    c.receive(minimumIncompleteLength: 1, maximumLength: 100) { d, x, f, e in log.add("part " + describe(d, x, f, e)) }
    log.wait("part", count: 2)
    s.write([7, 0, 2, 65, 66])
    c.receiveMessage { d, x, f, e in log.add("received " + describe(d, x, f, e)) }
    log.wait("received")
}
run("partial send") { s, c, log, peer in
    log.wait("state ready")
    send(c, log, 2, Data("ab".utf8), complete: false)
    send(c, log, 2, Data("cd".utf8), complete: true)
    peer.add(text(s.read(10)))
}
run("input before a receive") { s, c, log, peer in
    log.wait("state ready")
    s.write([4, 0, 2, 65, 66, 4, 0, 1, 67])
    usleep(100_000)
    events.add("-- now receiving")
    receiveAll(c, log)
    log.wait("received", count: 2)
}
run("handshake", "will") { s, c, log, peer in
    peer.add(text(s.read(5)))
    usleep(50_000)
    log.add("state is \(describe(c.state))")
    s.write(Data("HE".utf8))
    usleep(50_000)
    s.write(Data("LLO".utf8))
    log.wait("state ready")
    receiveAll(c, log)
    s.write([4, 0, 1, 65])
    log.wait("received")
}
run("queued send during the handshake", "will") { s, c, log, peer in
    send(c, log, 2, Data("q".utf8))
    receiveAll(c, log)
    peer.add(text(s.read(5)))
    s.write(Data("HELLO".utf8))
    peer.add(text(s.read(4)))
    log.wait("state ready")
}
run("wakeup", "wake") { s, c, log, peer in log.wait("state ready") }
run("async", "async") { s, c, log, peer in log.wait("state ready") }
run("failure at the start", "fail") { s, c, log, peer in log.wait("state failed", timeout: 1) }
run("failure without an error", "failnil") { s, c, log, peer in log.wait("state failed", timeout: 1) }
run("failure in input") { s, c, log, peer in
    log.wait("state ready")
    receiveAll(c, log)
    s.write([9, 0, 0])
    log.wait("state failed", timeout: 1)
    send(c, log, 2, Data("late".utf8))
    log.wait("sent", timeout: 1)
}
run("pass through", "pass") { s, c, log, peer in
    log.wait("state ready")
    c.receive(minimumIncompleteLength: 1, maximumLength: 100) { d, x, f, e in log.add("part " + describe(d, x, f, e)) }
    s.write(Data("raw".utf8))
    log.wait("part")
    c.send(content: Data("out".utf8), completion: .contentProcessed { e in log.add("sent \(e.map { "\($0)" } ?? "ok")") })
    peer.add(text(s.read(3)))
}
run("parse output", "parse") { s, c, log, peer in
    log.wait("state ready")
    send(c, log, 2, Data("abc".utf8))
    peer.add(text(s.read(3)))
}
run("write too much", "over") { s, c, log, peer in
    log.wait("state ready")
    send(c, log, 2, Data("abc".utf8))
    peer.add(text(s.read(6)))
}
run("slow stop", "slowstop") { s, c, log, peer in
    log.wait("state ready")
    c.cancel()
    peer.add(text(s.read(3)))
}
run("peer ends the stream") { s, c, log, peer in
    log.wait("state ready")
    receiveAll(c, log)
    s.write([4, 0, 1, 65])
    shutdown(s.fd, SHUT_WR)
    log.wait("received", count: 2, timeout: 1)
}
run("peer ends the stream inside a message") { s, c, log, peer in
    log.wait("state ready")
    receiveAll(c, log)
    s.write([4, 0, 5, 65])
    shutdown(s.fd, SHUT_WR)
    log.wait("received", count: 1, timeout: 1)
}
run("final message") { s, c, log, peer in
    log.wait("state ready")
    receiveAll(c, log)
    c.send(
        content: Data("x".utf8), contentContext: .finalMessage,
        completion: .contentProcessed { e in log.add("sent \(e.map { "\($0)" } ?? "ok")") })
    peer.add(text(s.read(4)))
    peer.add(s.ending())
    s.write([4, 0, 1, 65])
    log.wait("received", timeout: 1)
}
