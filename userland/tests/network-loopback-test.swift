// SPDX-License-Identifier: MIT OR Apache-2.0
// Connections to this machine itself go through lo0 whatever other interfaces there are:
// their paths are satisfied and data arrives, on a machine with no network too. The same
// output against Apple's Network.framework and Finch's (the first line names the image).
// With --monitor the general path is printed as well, which does depend on the network.
import Darwin
import Dispatch
import Foundation
import Network

func image() -> String {
    var info = Dl_info()
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "nw_connection_create"), dladdr(symbol, &info) != 0,
          let name = info.dli_fname else { return "unknown" }
    return String(cString: name)
}

func describe(_ path: NWPath?) -> String {
    guard let path else { return "no path" }
    return "\(path.status) through \(path.availableInterfaces.map(\.name)) loopback \(path.usesInterfaceType(.loopback)) " +
        "ipv4 \(path.supportsIPv4) ipv6 \(path.supportsIPv6) dns \(path.supportsDNS)"
}

final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    private var accepted: [NWConnection] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    func keep(_ connection: NWConnection) { lock.withLock { accepted.append(connection) } }
    func dump() { lock.withLock { lines.forEach { print("  \($0)") } } }
    func cancelAccepted() { lock.withLock { accepted.forEach { $0.cancel() } } }
}

func exchange(_ title: String, _ host: String, _ parameters: NWParameters, bound: Bool = false) {
    print("\(title) \(host)\(bound ? ", listening there only" : "")")
    let queue = DispatchQueue(label: "test"), client = Lines(), server = Lines()
    let listening = DispatchSemaphore(value: 0), served = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
    let local = parameters.copy()
    if bound { local.requiredLocalEndpoint = .hostPort(host: .init(host), port: .any) }
    guard let listener = try? NWListener(using: local) else { return print("  no listener") }
    listener.stateUpdateHandler = { state in
        if case let .failed(error) = state { server.add("listener failed \(error)") }
        if case .ready = state { listening.signal() }
    }
    listener.newConnectionHandler = { connection in
        server.keep(connection)
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 5, maximumLength: 5) { data, _, _, error in
            server.add("server received \(data.map { String(decoding: $0, as: UTF8.self) } ?? "nothing") error \(error.map { "\($0)" } ?? "none")")
            server.add("server path \(describe(connection.currentPath))")
            connection.send(content: Data("reply".utf8), completion: .contentProcessed { error in
                server.add("server sent, error \(error.map { "\($0)" } ?? "none")")
                served.signal()
            })
        }
    }
    listener.start(queue: queue)
    guard listening.wait(timeout: .now() + 5) == .success, let port = listener.port else { server.dump(); return print("  listener not ready") }

    let connection = NWConnection(host: .init(host), port: port, using: parameters)
    connection.pathUpdateHandler = { client.add("path update \(describe($0))") }
    connection.stateUpdateHandler = { state in
        client.add("state \(state)")
        if case .ready = state { client.add("client path \(describe(connection.currentPath))") }
    }
    connection.start(queue: queue)
    connection.send(content: Data("hello".utf8), completion: .contentProcessed { _ in })
    connection.receive(minimumIncompleteLength: 5, maximumLength: 5) { data, _, _, error in
        client.add("client received \(data.map { String(decoding: $0, as: UTF8.self) } ?? "nothing") error \(error.map { "\($0)" } ?? "none")")
        done.signal()
    }
    let finished = done.wait(timeout: .now() + 5) == .success && served.wait(timeout: .now() + 5) == .success
    queue.sync {}
    connection.stateUpdateHandler = nil
    connection.pathUpdateHandler = nil
    connection.cancel()
    server.cancelAccepted()
    listener.cancel()
    queue.sync {}
    client.dump()
    server.dump()
    if !finished { print("  timed out") }
}

print("Network loaded: \(image())")
for host in ["127.0.0.1", "::1", "localhost"] {
    exchange("tcp", host, .tcp)
    exchange("udp", host, .udp)
}
exchange("tcp", "127.0.0.1", .tcp, bound: true)
exchange("tcp", "::1", .tcp, bound: true)
if CommandLine.arguments.contains("--monitor") {
    let monitor = NWPathMonitor(), seen = DispatchSemaphore(value: 0)
    monitor.pathUpdateHandler = { print("monitor \($0.status) interfaces \($0.availableInterfaces.count)"); seen.signal() }
    monitor.start(queue: DispatchQueue(label: "monitor"))
    _ = seen.wait(timeout: .now() + 5)
    monitor.cancel()
}
