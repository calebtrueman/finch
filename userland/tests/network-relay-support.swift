// SPDX-License-Identifier: MIT OR Apache-2.0
// Shared by the relay tests: relays (relay-test-server.c) with their logs, and the servers behind them.
import Darwin
import Dispatch
import Foundation
import Network
import Security

@_silgen_name("relay_test_start") private func relayStart(_ say: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>) -> Void, _ context: UnsafeMutableRawPointer?) -> OpaquePointer?
@_silgen_name("relay_test_port") private func relayPort(_ relay: OpaquePointer) -> Int32
@_silgen_name("relay_test_answer") private func relayAnswer(_ relay: OpaquePointer, _ status: Int32)
@_silgen_name("relay_test_authorization") private func relayAuthorization(_ relay: OpaquePointer, _ value: UnsafePointer<CChar>)
@_silgen_name("relay_test_without") private func relayWithout(_ relay: OpaquePointer, _ udp: Int32, _ h3: Int32, _ h2: Int32)
@_silgen_name("relay_test_gateway_key") private func relayGatewayKey(_ relay: OpaquePointer) -> UnsafePointer<UInt8>
@_silgen_name("relay_test_spoil") private func relaySpoil(_ relay: OpaquePointer, _ how: Int32)

nonisolated(unsafe) var knownPorts: [String: String] = [:]
let trustQueue = DispatchQueue(label: "trust")

/// Accepts the relay's own certificate, or refuses it, or leaves it to the system (which refuses it).
func relayTLS(_ accepts: Bool? = true) -> NWProtocolTLS.Options {
    let options = NWProtocolTLS.Options()
    if let accepts { sec_protocol_options_set_verify_block(options.securityProtocolOptions, { _, _, complete in complete(accepts) }, trustQueue) }
    return options
}

final class TestRelay: @unchecked Sendable {
    let log: Log
    let port: UInt16
    private var relay: OpaquePointer!
    init(_ name: String = "relay") {
        log = Log(name)
        relay = relayStart({ context, line in
            Unmanaged<Log>.fromOpaque(context!).takeUnretainedValue().add(String(cString: line))
        }, Unmanaged.passRetained(log).toOpaque())!
        port = UInt16(relayPort(relay))
        knownPorts[String(port)] = "RELAY"
    }
    var endpoint: NWEndpoint { .hostPort(host: "127.0.0.1", port: .init(rawValue: port)!) }
    func answer(_ status: Int32) { relayAnswer(relay, status) }
    /* (a user's name and password; nil for anybody) */
    func password(_ pair: String?) { relayAuthorization(relay, pair.map { "Basic " + Data($0.utf8).base64EncodedString() } ?? "") }
    func without(udp: Bool = false, h3: Bool = false, h2: Bool = false) { relayWithout(relay, udp ? 1 : 0, h3 ? 1 : 0, h2 ? 1 : 0) }
    func spoil(_ how: Int32) { relaySpoil(relay, how) }
    /* RFC 9458, 3.1: number 1, X25519, HKDF-SHA256 with AES-128-GCM */
    var gatewayKeys: Data { Data([1, 0, 32]) + Data(bytes: relayGatewayKey(relay), count: 32) + Data([0, 4, 0, 1, 0, 1]) }
    enum Versions { case h3, h2, both }
    func hop(_ versions: Versions, _ tls: NWProtocolTLS.Options = relayTLS(), _ fields: [String: String] = [:]) -> ProxyConfiguration.RelayHop {
        switch versions {
        case .h3: return .init(http3RelayEndpoint: endpoint, tlsOptions: tls, additionalHTTPHeaderFields: fields)
        case .h2: return .init(http2RelayEndpoint: endpoint, tlsOptions: tls, additionalHTTPHeaderFields: fields)
        case .both: return .init(http3RelayEndpoint: endpoint, http2RelayEndpoint: endpoint, tlsOptions: tls, additionalHTTPHeaderFields: fields)
        }
    }
}

/// Answers whatever comes with the same, over TCP or UDP.
final class EchoServer: @unchecked Sendable {
    let port: UInt16
    private let descriptor: Int32
    init(udp: Bool) {
        let descriptor = socket(AF_INET, udp ? SOCK_DGRAM : SOCK_STREAM, 0)
        self.descriptor = descriptor
        var address = PlainSocket.loopback(0), length = socklen_t(16)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, 16) + getsockname(descriptor, $0, &length) }
        }
        precondition(bound == 0 && (udp || listen(descriptor, 16) == 0))
        port = UInt16(bigEndian: address.sin_port)
        knownPorts[String(port)] = "PORT"
        Thread.detachNewThread {
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while udp {
                var from = sockaddr_in(), size = socklen_t(16)
                withUnsafeMutablePointer(to: &from) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        let count = recvfrom(descriptor, &buffer, buffer.count, 0, $0, &size)
                        if count >= 0 { sendto(descriptor, buffer, count, 0, $0, size) }
                    }
                }
            }
            while case let connection = accept(descriptor, nil, nil), connection >= 0 {
                /* (it reads whether or not anyone takes the answer, so nothing before it has to wait) */
                let writer = DispatchQueue(label: "echo")
                Thread.detachNewThread {
                    var buffer = [UInt8](repeating: 0, count: 65_536), one: Int32 = 1
                    setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &one, 4)
                    while case let count = recv(connection, &buffer, buffer.count, 0), count > 0 {
                        let part = Data(buffer.prefix(count))
                        writer.async {
                            var sent = 0
                            while sent < part.count, case let n = part.withUnsafeBytes({ send(connection, $0.baseAddress! + sent, part.count - sent, 0) }), n > 0 { sent += n }
                        }
                    }
                    writer.async { close(connection) }
                }
            }
        }
    }
}

/// Log lines with this run's ports by name, and without what the two may well do differently: how a
/// connection that is let go of ends at the relay, and Apple's offer to have it forward QUIC's packets.
func dump(_ logs: [Log]) {
    fflush(stdout)
    let pipe = Pipe(), saved = dup(1)
    dup2(pipe.fileHandleForWriting.fileDescriptor, 1)
    logs.forEach { $0.dump() }
    fflush(stdout)
    dup2(saved, 1)
    close(saved)
    try? pipe.fileHandleForWriting.close()
    var text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    for (port, name) in knownPorts { text = text.replacingOccurrences(of: ":\(port)", with: ":\(name)").replacingOccurrences(of: "/\(port)/", with: "/\(name)/") }
    text = text.replacingOccurrences(of: "proxy-quic-forwarding: ?1|", with: "")
    for line in text.split(separator: "\n") where ![" ended it", " reset it"].contains(where: line.hasSuffix) && !line.contains("another capsule") { print(line) }
}
