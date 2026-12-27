// SPDX-License-Identifier: MIT OR Apache-2.0
// The server's name in a TLS client's first message: a name, never an address (RFC 6066, 3), from URL
// loads, streams and Network's connections. A socket of the test's own takes the message and closes.
// The same output against Apple's frameworks and Finch's (the first line names the image).
import Darwin
import Foundation
import Network

printLoadedImage()
/* The names in a ClientHello, or why there are none to be read. */
func names(in hello: Data) -> String {
    var at = 5 + 4 + 2 + 32
    let bytes = [UInt8](hello)
    func number(_ size: Int) -> Int {
        guard at + size <= bytes.count else { at = bytes.count + 1; return 0 }
        defer { at += size }
        return bytes[at ..< at + size].reduce(0) { $0 << 8 | Int($1) }
    }
    guard bytes.first == 22 else { return "no TLS" }
    at += number(1)
    at += number(2)
    at += number(1)
    let end = number(2) + at
    while at < end, at < bytes.count {
        let kind = number(2), length = number(2)
        if kind == 0 {
            at += 3
            let size = number(2)
            return at + size <= bytes.count ? "'\(String(decoding: bytes[at ..< at + size], as: UTF8.self))'" : "cut short"
        }
        at += length
    }
    return "none"
}
final class Taker: @unchecked Sendable {
    private(set) var port: UInt16 = 0
    private let descriptor: Int32, taken = DispatchSemaphore(value: 0)
    private var hello = Data()
    init() {
        descriptor = socket(AF_INET6, SOCK_STREAM, 0)
        var none: Int32 = 0, address = sockaddr_in6(), length = socklen_t(28)
        setsockopt(descriptor, IPPROTO_IPV6, IPV6_V6ONLY, &none, 4)
        address.sin6_len = 28
        address.sin6_family = sa_family_t(AF_INET6)
        withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                precondition(bind(descriptor, $0, 28) == 0 && listen(descriptor, 5) == 0 && getsockname(descriptor, $0, &length) == 0)
            }
        }
        port = UInt16(bigEndian: address.sin6_port)
        Thread.detachNewThread { [self] in
            let connection = accept(descriptor, nil, nil)
            var buffer = [UInt8](repeating: 0, count: 4096)
            while hello.count < 5 || hello.count < 5 + Int(hello[3]) << 8 + Int(hello[4]) {
                let count = read(connection, &buffer, buffer.count)
                if count <= 0 { break }
                hello.append(contentsOf: buffer.prefix(count))
            }
            close(connection)
            close(descriptor)       /* (nobody tries again) */
            taken.signal()
        }
    }
    func said() -> String { taken.wait(timeout: .now() + 10) == .timedOut ? "nothing came" : names(in: hello) }
}
for host in ["localhost", "127.0.0.1", "::1"] {
    section(host)
    let url = host.contains(":") ? "[\(host)]" : host
    var taker = Taker()
    let session = URLSession(configuration: .ephemeral)
    session.dataTask(with: URL(string: "https://\(url):\(taker.port)/")!) { _, _, _ in }.resume()
    print("  a URL load: \(taker.said())")
    session.invalidateAndCancel()

    taker = Taker()
    var input: InputStream?, output: OutputStream?
    Stream.getStreamsToHost(withName: host, port: Int(taker.port), inputStream: &input, outputStream: &output)
    input!.setProperty(StreamSocketSecurityLevel.negotiatedSSL, forKey: .socketSecurityLevelKey)
    for stream in [input! as Stream, output!] {
        stream.schedule(in: .main, forMode: .default)
        stream.open()
    }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
    print("  a stream: \(taker.said())")
    input!.close()
    output!.close()

    taker = Taker()
    let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: taker.port)!, using: .tls)
    connection.start(queue: .global())
    print("  a connection: \(taker.said())")
    connection.cancel()
}
