// SPDX-License-Identifier: MIT OR Apache-2.0
// Shared by the proxy tests: a proxy on loopback that follows a script and shows what it's told,
// and a connection through it.
import Darwin
import Dispatch
import Foundation
import Network

let queue = DispatchQueue(label: "test")
func bytes(_ string: String) -> [UInt8] { Array(string.utf8) }
func shown(_ data: Data) -> String {
    if data.isEmpty { return "the end" }
    if data.count > 300 { return "many bytes" }
    if data.allSatisfy({ $0 >= 32 && $0 < 127 || $0 == 13 || $0 == 10 }) { return String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "|") }
    return data.map { String(format: "%02x", $0) }.joined(separator: " ")
}
extension PlainSocket {
    func some() -> Data {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        let count = recv(fd, &buffer, buffer.count, 0)
        return count > 0 ? Data(buffer.prefix(count)) : Data()
    }
}

/// For each connection a list of answers, one for each thing read (an empty one closes); then what
/// comes is sent back, or goes to a port of this computer whatever the proxy was asked for.
final class ScriptedProxy: @unchecked Sendable {
    let log: Log, endpoint: NWEndpoint
    init(_ scripts: [[[UInt8]]], name: String = "proxy", to port: UInt16? = nil) {
        log = Log(name)
        let (listener, own) = PlainSocket.listening()
        endpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: own)!)
        Thread.detachNewThread { [log] in
            for index in 0... {
                let connection = listener.accept()
                if connection.fd < 0 { continue }
                Thread.detachNewThread { Self.serve(connection, scripts[min(index, scripts.count - 1)], port, log) }
            }
        }
    }
    private static func serve(_ connection: PlainSocket, _ script: [[UInt8]], _ port: UInt16?, _ log: Log) {
        for answer in script {
            let data = connection.some()
            log.add("read \(shown(data))")
            if data.isEmpty || answer.isEmpty { return connection.close() }
            connection.write(answer)
        }
        let target = port.map(PlainSocket.connected)
        if let target {
            Thread.detachNewThread {
                while case let data = target.some(), !data.isEmpty { connection.write(data) }
                shutdown(connection.fd, SHUT_WR)
            }
        }
        while true {
            let data = connection.some()
            if target == nil { log.add("carried \(shown(data))") }
            if data.isEmpty { break }
            (target ?? connection).write(data)
        }
        if let target { shutdown(target.fd, SHUT_WR) } else { connection.close() }
    }
}

/// A connection through proxies, "hello", and what becomes of them.
func through(_ title: String, _ proxies: [ProxyConfiguration], _ watched: [ScriptedProxy], host: NWEndpoint.Host = "example.test", port: NWEndpoint.Port = 4242,
             parameters: NWParameters = .tcp, fails: Bool = false) {
    section(title)
    let context = NWParameters.PrivacyContext(description: "test")
    context.proxyConfigurations = proxies
    parameters.setPrivacyContext(context)
    /* (the report has a log of its own: it may come before or after "sent") */
    let log = Log("client"), reports = Log("client"), connection = NWConnection(host: host, port: port, using: parameters)
    connection.stateUpdateHandler = { state in
        log.add("state \(describe(state))")
        guard state == .ready else { return }
        connection.requestEstablishmentReport(queue: queue) { report in
            guard let report else { return }
            reports.add("report: used \(report.usedProxy), configured \(report.proxyConfigured), endpoint \(report.proxyEndpoint != nil), " +
                "handshakes \(report.handshakes.map(\.definition.name)), resolutions \(report.resolutions.count)")
        }
    }
    connection.receive(minimumIncompleteLength: 1, maximumLength: 1000) { data, context, isComplete, error in
        log.add("got \(text(data)) in '\(context?.identifier ?? "nothing")' complete \(isComplete)" + (error.map { " error \($0.debugDescription)" } ?? ""))
    }
    connection.start(queue: queue)
    connection.send(content: Data("hello".utf8), completion: .contentProcessed { log.add("sent \($0?.debugDescription ?? "hello")") })
    if fails { log.wait("state waiting") } else {
        log.wait("got ")
        reports.wait("report")
        print("  is still for the endpoint asked for \(connection.endpoint == .hostPort(host: host, port: port)), by the proxy \(watched.contains { $0.endpoint == connection.currentPath?.remoteEndpoint })")
    }
    connection.cancel()
    log.wait("state cancelled")
    log.wait("got ")
    log.wait("sent ")
    log.dump()
    reports.dump()
    usleep(100_000)  /* (for the proxies to see the end) */
    watched.forEach { $0.log.dump() }
}
func connect(_ proxy: ScriptedProxy, tls: NWProtocolTLS.Options? = nil, _ set: (inout ProxyConfiguration) -> Void = { _ in }) -> ProxyConfiguration {
    var configuration = ProxyConfiguration(httpCONNECTProxy: proxy.endpoint, tlsOptions: tls)
    set(&configuration)
    return configuration
}
func socks(_ proxy: ScriptedProxy, _ set: (inout ProxyConfiguration) -> Void = { _ in }) -> ProxyConfiguration {
    var configuration = ProxyConfiguration(socksv5Proxy: proxy.endpoint)
    set(&configuration)
    return configuration
}
let accepted = bytes("HTTP/1.1 200 OK\r\n\r\n")
let asksPassword = bytes("HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm=\"test\"\r\nContent-Length: 4\r\n\r\nbody")
let bound: [UInt8] = [5, 0, 0, 1, 127, 0, 0, 1, 1, 2]
