// SPDX-License-Identifier: MIT OR Apache-2.0
// Oblivious HTTP for URL loads (RFC 9458): a request is written as binary HTTP (RFC 9292), sealed for
// the gateway, and posted to the relay, so that the relay doesn't see what is asked and the gateway
// doesn't see who asks. Foundation loads as it does over any connection: it has a socket that takes
// one HTTP/1.1 request, whose other end is here, in the same process.

import Darwin
import Foundation

@_silgen_name("finch_oblivious_seal")
private func obliviousSeal(_ header: UnsafePointer<UInt8>, _ key: UnsafePointer<UInt8>, _ request: NSData, _ secret: UnsafeMutablePointer<UInt8>) -> Unmanaged<NSData>?
@_silgen_name("finch_oblivious_open")
private func obliviousOpen(_ header: UnsafePointer<UInt8>, _ encapsulated: UnsafePointer<UInt8>, _ secret: UnsafePointer<UInt8>, _ answer: NSData) -> Unmanaged<NSData>?

/* A gateway's key, and with what it's used (RFC 9458, 3.1): the first one that Finch can use, of a
   configuration or of several with their lengths before them. */
struct ObliviousKey {
    let header: [UInt8]         /* number, KEM, KDF, AEAD, as a request begins */
    let key: [UInt8]

    init?(_ data: Data) {
        let bytes = [UInt8](data)
        var listed: [ArraySlice<UInt8>] = [], rest = bytes[...]
        while rest.count >= 2 {
            let length = Int(rest[rest.startIndex]) << 8 | Int(rest[rest.startIndex + 1])
            guard rest.count >= 2 + length else { break }
            listed.append(rest.dropFirst(2).prefix(length))
            rest = rest.dropFirst(2 + length)
        }
        let found = rest.isEmpty && !listed.isEmpty ? listed.lazy.compactMap(Self.read).first : nil
        guard let (header, key) = found ?? Self.read(bytes[...]) else { return nil }
        self.header = header
        self.key = key
    }

    private static func read(_ slice: ArraySlice<UInt8>) -> ([UInt8], [UInt8])? {
        let bytes = Array(slice)
        /* X25519; then HKDF-SHA256 with AES-GCM */
        guard bytes.count >= 1 + 2 + 32 + 2 + 4, bytes[1] == 0, bytes[2] == 0x20 else { return nil }
        let length = Int(bytes[35]) << 8 | Int(bytes[36])
        guard length % 4 == 0, bytes.count == 37 + length else { return nil }
        for at in stride(from: 37, to: bytes.count, by: 4) where bytes[at] == 0 && bytes[at + 1] == 1 && bytes[at + 2] == 0 && (1...2).contains(bytes[at + 3]) {
            return (Array(bytes[..<3]) + bytes[at..<at + 4], Array(bytes[3..<35]))
        }
        return nil
    }
}

/* Requests and answers in binary HTTP. */
enum BinaryHTTP {
    struct Answer {
        var status = 0
        var fields: [(name: [UInt8], value: [UInt8])] = []
        var content = Data()
    }

    private static func string(_ bytes: some Collection<UInt8>) -> [UInt8] { quicInteger(UInt64(bytes.count)) + bytes }
    private static let hopByHop: Set<String> = ["host", "connection", "keep-alive", "proxy-connection", "proxy-authorization", "te", "transfer-encoding", "upgrade"]

    static func request(method: String, scheme: String, authority: String, path: String, fields: [(String, String)], content: Data) -> Data {
        var lines: [UInt8] = []
        for (name, value) in fields where !hopByHop.contains(name.lowercased()) { lines += string(name.lowercased().utf8) + string(value.utf8) }
        var out = Data([0] + string(method.utf8) + string(scheme.utf8) + string(authority.utf8) + string(path.utf8) + string(lines))
        out += quicInteger(UInt64(content.count))
        out += content
        /* no trailers; then zeros, so that its length says less of what is asked */
        return out + Data(count: 1 + Int.random(in: 0..<16))
    }

    /* nil if it isn't an answer that is whole, or has something in it that HTTP can't. */
    static func answer(_ data: Data) -> Answer? {
        var rest = data[...]
        func integer() -> Int? {
            guard let (value, length) = quicInteger(in: rest), let count = Int(exactly: value) else { return nil }
            rest = rest.dropFirst(length)
            return count
        }
        func string() -> Data.SubSequence? {
            guard let count = integer(), count <= rest.count else { return nil }
            defer { rest = rest.dropFirst(count) }
            return rest.prefix(count)
        }
        guard let framing = integer(), framing == 1 || framing == 3 else { return nil }
        /* (parts that are of known length, or go on until an empty one) */
        func fields() -> [(name: [UInt8], value: [UInt8])]? {
            var found: [(name: [UInt8], value: [UInt8])] = []
            var after = rest
            if framing == 1 {
                guard let all = string() else { return nil }
                after = rest
                rest = all
            }
            while framing == 3 || !rest.isEmpty {
                guard let name = string() else { return nil }
                if framing == 3 && name.isEmpty { after = rest; break }
                guard let value = string(), !name.isEmpty, name.allSatisfy({ $0 > 32 && $0 < 127 && $0 != 58 }),
                      value.allSatisfy({ $0 != 0 && $0 != 10 && $0 != 13 }) else { return nil }
                found.append((Array(name), Array(value)))
            }
            rest = after
            return found
        }
        var answer = Answer()
        repeat {
            guard let status = integer(), 100...599 ~= status, let found = fields() else { return nil }
            answer.status = status
            answer.fields = found
        } while answer.status < 200
        /* (what is missing at the end is empty: RFC 9292, 3.8) */
        if rest.isEmpty { return answer }
        if framing == 1 {
            guard let content = string() else { return nil }
            answer.content = Data(content)
        } else {
            while true {
                guard let part = string() else { return nil }
                if part.isEmpty { break }
                answer.content.append(part)
            }
        }
        return rest.isEmpty || fields() != nil ? answer : nil
    }
}

/* One request on its way: read from Foundation's end, asked, and answered there. */
@available(macOS 14.0, *)
private final class ObliviousExchange: @unchecked Sendable {
    /* Why a socket was closed with no answer on it, until Foundation asks. */
    private static let lock = NSLock()
    nonisolated(unsafe) private static var failures: [Int32: Int] = [:]
    static func failure(of socket: Int32) -> Int { lock.withLock { failures.removeValue(forKey: socket) ?? 0 } }
    static func forget(_ socket: Int32) { lock.withLock { failures[socket] = nil } }

    private let socket: Int32, theirs: Int32, tunnel: RelayTunnel, key: ObliviousKey, path: String, scheme: String, queue: DispatchQueue
    private let readable: DispatchSourceRead, writable: DispatchSourceWrite
    private var input = Data(), isAsked = false, isHEAD = false, isWriting = false, isOver = false
    private var encapsulated: [UInt8] = [], secret = [UInt8](repeating: 0, count: 32)
    private var answer = Data(), output = Data()

    init(_ socket: Int32, theirs: Int32, tunnel: RelayTunnel, key: ObliviousKey, path: String, scheme: String, queue: DispatchQueue) {
        self.socket = socket
        self.theirs = theirs
        self.tunnel = tunnel
        self.key = key
        self.path = path
        self.scheme = scheme
        self.queue = queue
        readable = DispatchSource.makeReadSource(fileDescriptor: socket, queue: queue)
        writable = DispatchSource.makeWriteSource(fileDescriptor: socket, queue: queue)
    }

    func start() {
        let closing = DispatchGroup()
        for source in [readable as DispatchSourceProtocol, writable] {
            closing.enter()
            source.setCancelHandler { closing.leave() }
        }
        closing.notify(queue: queue) { [socket] in close(socket) }
        /* (the sources keep this until it's over) */
        readable.setEventHandler { self.read() }
        writable.setEventHandler { self.write() }
        tunnel.onRead = { [weak self] in self?.answer.append(contentsOf: $0) }
        tunnel.onEnd = { [weak self] in self?.answered() }
        tunnel.onError = { [weak self] _, _ in self?.finish(NSURLErrorNetworkConnectionLost) }
        tunnel.startReading()
        readable.activate()
    }

    private func finish(_ error: Int = 0) {
        guard !isOver else { return }
        isOver = true
        if error != 0 { Self.lock.withLock { Self.failures[theirs] = error } }
        tunnel.close(reset: !tunnel.isAnswered)
        readable.cancel()
        writable.cancel()
        if !isWriting { writable.activate() }
        _ = secret.withUnsafeMutableBytes { memset_s($0.baseAddress, $0.count, 0, $0.count) }
    }

    private func read() {
        guard !isOver else { return }
        var buffer = [UInt8](repeating: 0, count: 65_536)
        let count = Darwin.read(socket, &buffer, buffer.count)
        if count < 0 && (errno == EAGAIN || errno == EINTR) { return }
        /* (Foundation closes it when the load is cancelled or late, or has its answer) */
        guard count > 0 else { return finish() }
        guard !isAsked else { return }
        input.append(contentsOf: buffer.prefix(count))
        ask()
    }

    private func ask() {
        guard let end = input.range(of: Data("\r\n\r\n".utf8)) else { return }
        let lines = String(decoding: input[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].components(separatedBy: " ")
        var fields: [(String, String)] = [], authority = "", length = 0
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return finish(NSURLErrorBadURL) }
            let name = String(line[..<colon]), value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if name.lowercased() == "host" { authority = value }
            if name.lowercased() == "content-length" { length = Int(value) ?? 0 }
            fields.append((name, value))
        }
        guard first.count == 3, !authority.isEmpty else { return finish(NSURLErrorBadURL) }
        guard input.count - end.upperBound >= length else { return }
        isAsked = true
        isHEAD = first[0] == "HEAD"
        let plain = BinaryHTTP.request(method: first[0], scheme: scheme, authority: authority, path: first[1], fields: fields, content: input[end.upperBound...])
        input = Data()
        guard let sealed = obliviousSeal(key.header, key.key, plain as NSData, &secret)?.takeUnretainedValue() as Data? else { return finish(NSURLErrorBadURL) }
        encapsulated = Array(sealed.dropFirst(key.header.count).prefix(32))
        tunnel.post(sealed, to: path, contentType: "message/ohttp-req")
    }

    private func answered() {
        guard !isOver, isAsked else { return finish(NSURLErrorNetworkConnectionLost) }
        /* (as Apple's: what the relay says for itself is the answer, without what it says of it) */
        guard tunnel.status == 200 else {
            output = Data("HTTP/1.1 \(tunnel.status) \r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
            return write()
        }
        guard let opened = obliviousOpen(key.header, encapsulated, secret, answer as NSData)?.takeUnretainedValue() as Data?,
              let said = BinaryHTTP.answer(opened) else { return finish(NSURLErrorUserAuthenticationRequired) }
        answer = Data()
        output = Data("HTTP/1.1 \(said.status) \r\n".utf8)
        for (name, value) in said.fields {
            switch String(decoding: name, as: UTF8.self).lowercased() {
            case "connection", "transfer-encoding", "keep-alive", "upgrade", "proxy-connection": continue
            case "content-length" where !isHEAD: continue
            default: output += name + Array(": ".utf8) + value + [13, 10]
            }
        }
        if !isHEAD, said.status != 204, said.status != 304 { output += Data("Content-Length: \(said.content.count)\r\n".utf8) }
        output += Data("Connection: close\r\n\r\n".utf8)
        if !isHEAD { output += said.content }
        write()
    }

    private func write() {
        guard !isOver else { return }
        while !output.isEmpty {
            let count = output.withUnsafeBytes { Darwin.write(socket, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            if count < 0, errno == EAGAIN {
                if !isWriting { isWriting = true; writable.activate() }
                return
            }
            if count <= 0 { return finish() }
            output = output.dropFirst(count)
        }
        finish()
    }
}

@available(macOS 14.0, *)
extension NWConcreteProxyConfig {
    /* A socket for one HTTP/1.1 request to a server, which goes there obliviously. */
    @objc(finchObliviousForScheme:timeout:peer:peerPort:urlError:)
    func oblivious(for scheme: String, timeout: Double, peer: AutoreleasingUnsafeMutablePointer<NSString?>, peerPort: UnsafeMutablePointer<Int32>,
                   urlError: UnsafeMutablePointer<Int>) -> Int32 {
        /* (as Apple's, a relay is named by a URL here) */
        guard case let .obliviousHTTP(hop, path, keyConfiguration) = configuration.kind, let key = ObliviousKey(keyConfiguration),
              case .url? = (hop.http3Endpoint ?? hop.http2Endpoint)?.resolved else {
            urlError.pointee = NSURLErrorBadURL
            return -1
        }
        let queue = DispatchQueue(label: "org.finch.network.oblivious"), settled = DispatchSemaphore(value: 0)
        QUICSession.mark(queue)
        let route = RelayRoute(hops: [hop], purpose: .post, parameters: .tcp, queue: queue)
        nonisolated(unsafe) var result: Result<[RelayTunnel], NWError>?
        queue.async {
            route.open {
                result = $0
                settled.signal()
            }
        }
        let late = settled.wait(timeout: .now() + max(timeout, 1)) == .timedOut
        return queue.sync {
            let tunnel: RelayTunnel
            switch result {
            case let .success(tunnels)?: tunnel = tunnels[0]
            case let .failure(error)?:
                urlError.pointee = Self.urlError(error)
                return -1
            case nil:
                route.cancel()
                urlError.pointee = late ? NSURLErrorTimedOut : NSURLErrorCannotConnectToHost
                return -1
            }
            guard let ends = Self.socketPair(timeout: timeout) else {
                tunnel.close(reset: true)
                urlError.pointee = NSURLErrorCannotConnectToHost
                return -1
            }
            if case let .hostPort(host, port)? = tunnel.remoteEndpoint {
                peer.pointee = networkHostName(host) as NSString
                peerPort.pointee = Int32(port.rawValue)
            }
            ObliviousExchange.forget(ends.theirs)
            ObliviousExchange(ends.ours, theirs: ends.theirs, tunnel: tunnel, key: key, path: path, scheme: scheme, queue: queue).start()
            return ends.theirs
        }
    }

    /* Why there was no answer on such a socket (0: nothing is known of it), before it's closed. */
    @objc(finchObliviousFailureOf:)
    class func obliviousFailure(of socket: Int32) -> Int { ObliviousExchange.failure(of: socket) }
}
