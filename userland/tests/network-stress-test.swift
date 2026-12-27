// SPDX-License-Identifier: MIT OR Apache-2.0
// Many Network.framework connections at once over 127.0.0.1, while dispatch's shared worker
// threads are kept busy by the app: all must finish, and nothing may be left behind (file
// descriptors, connection objects). The same output against Apple's Network.framework and
// Finch's (the first line names the image).
import Darwin
import Dispatch
import Foundation
import Network

final class Tally: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    private var accepted: [ObjectIdentifier: NWConnection] = [:]
    func add(_ key: String) { lock.withLock { counts[key, default: 0] += 1 } }
    subscript(_ key: String) -> Int { lock.withLock { counts[key] ?? 0 } }
    func keep(_ connection: NWConnection) { lock.withLock { accepted[ObjectIdentifier(connection)] = connection } }
    func drop(_ connection: NWConnection) { lock.withLock { accepted[ObjectIdentifier(connection)] = nil } }
}
/// Goes with the closures that hold it, and so shows whether a connection let go of them.
final class Token: @unchecked Sendable {
    static let live = Tally()
    init() { Self.live.add("made") }
    deinit { Self.live.add("gone") }
}

func openDescriptors() -> Int { (0..<getdtablesize()).filter { fcntl($0, F_GETFD) != -1 }.count }
func settles(within seconds: Double = 10, _ condition: () -> Bool) -> Bool {
    let limit = Date(timeIntervalSinceNow: seconds)
    while !condition() {
        if Date() > limit { return false }
        usleep(20_000)
    }
    return true
}

func run(_ title: String, _ count: Int, _ parameters: @escaping () -> NWParameters, webSocket: Bool = false, busy: Bool = false) {
    let tally = Tally(), listening = DispatchSemaphore(value: 0), serverQueue = DispatchQueue(label: "server")
    let before = openDescriptors(), made = Token.live["made"], gone = Token.live["gone"]
    let listener = try! NWListener(using: parameters())
    listener.stateUpdateHandler = { if case .ready = $0 { listening.signal() } }
    listener.newConnectionHandler = { connection in
        tally.keep(connection)
        connection.stateUpdateHandler = { [weak connection] state in
            if case .cancelled = state, let connection { tally.drop(connection) }
        }
        connection.start(queue: serverQueue)
        @Sendable func echo() {
            connection.receiveMessageOrData(webSocket) { data, context in
                guard let data else { return connection.cancel() }
                connection.send(content: data, contentContext: context, completion: .contentProcessed { _ in })
                echo()
            }
        }
        echo()
    }
    listener.start(queue: serverQueue)
    listening.wait()

    /* every worker thread dispatch will give for this priority, blocked by the app */
    let release = DispatchSemaphore(value: 0)
    if busy { for _ in 0..<80 { DispatchQueue.global().async { release.wait() } } }

    let port = listener.port!
    let endpoint: NWEndpoint = webSocket ? .url(URL(string: "ws://127.0.0.1:\(port.rawValue)/")!) : .hostPort(host: "127.0.0.1", port: port)
    for index in 0..<count {
        let token = Token(), queue = DispatchQueue(label: "client", qos: .userInitiated)
        let connection = NWConnection(to: endpoint, using: parameters())
        let sent = Data("message \(index) ".utf8) + Data(repeating: UInt8(index & 255), count: 4000)
        connection.stateUpdateHandler = { state in
            _ = token
            switch state {
            case .failed: tally.add("failed")
            case .cancelled: tally.add("cancelled")
            default: break
            }
        }
        let context = webSocket ? NWConnection.ContentContext(identifier: "m", metadata: [NWProtocolWebSocket.Metadata(opcode: .binary)]) : .defaultMessage
        connection.start(queue: queue)
        connection.send(content: sent, contentContext: context, completion: .contentProcessed { _ in _ = token })
        let finish: @Sendable (Data?, NWConnection.ContentContext?, Bool, NWError?) -> Void = { data, _, _, _ in
            tally.add(data == sent ? "answered" : "wrong")
            _ = token
            connection.cancel()
        }
        if webSocket { connection.receiveMessage(completion: finish) }
        else { connection.receive(minimumIncompleteLength: sent.count, maximumLength: sent.count, completion: finish) }
    }
    let finished = settles(within: 30) { tally["cancelled"] == count }
    if busy { for _ in 0..<80 { release.signal() } }
    print("\(title): \(tally["answered"]) of \(count) answered, \(tally["wrong"]) wrong, \(tally["failed"]) failed, all finished \(finished)")
    let released = settles { Token.live["gone"] - gone == Token.live["made"] - made }
    listener.cancel()
    /* (a few for the system's own use may stay, but not one a connection) */
    let closed = settles { openDescriptors() <= before + 8 }
    print("  handlers released \(released), sockets closed \(closed)")
}

extension NWConnection {
    fileprivate func receiveMessageOrData(_ isMessage: Bool, _ handler: @escaping @Sendable (Data?, ContentContext) -> Void) {
        let completion: @Sendable (Data?, ContentContext?, Bool, NWError?) -> Void = { data, _, _, error in
            handler(error == nil ? data : nil, isMessage ? .init(identifier: "echo", metadata: [NWProtocolWebSocket.Metadata(opcode: .binary)]) : .defaultMessage)
        }
        if isMessage { receiveMessage(completion: completion) } else { receive(minimumIncompleteLength: 1, maximumLength: 65536, completion: completion) }
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
var info = Dl_info()
print("Network loaded: \(dladdr(unsafeBitCast(NWConnection.self, to: UnsafeRawPointer.self), &info) != 0 ? String(cString: info.dli_fname) : "unknown")")
var limit = rlimit()
getrlimit(RLIMIT_NOFILE, &limit)
limit.rlim_cur = min(4096, limit.rlim_max)
setrlimit(RLIMIT_NOFILE, &limit)
func webSocketParameters() -> NWParameters {
    let parameters = NWParameters.tcp
    parameters.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
    return parameters
}
run("tcp", 100, { .tcp })
run("tcp, workers busy", 100, { .tcp }, busy: true)
run("websocket", 100, webSocketParameters, webSocket: true)
run("websocket, workers busy", 100, webSocketParameters, webSocket: true, busy: true)
for round in 1...3 { run("tcp again \(round)", 100, { .tcp }) }
