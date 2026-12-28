// SPDX-License-Identifier: MIT OR Apache-2.0
// Shared by the Network comparison tests: which image is loaded, ordered event logs, and a
// plain-socket peer that shows the bytes a framework connection writes.
import Darwin
import Dispatch
import Foundation
import Network

func printLoadedImage() {
    setvbuf(stdout, nil, _IOLBF, 0)
    var info = Dl_info()
    let pointer = unsafeBitCast(NWConnection.self, to: UnsafeRawPointer.self)
    let found = dladdr(pointer, &info) != 0 && info.dli_fname != nil
    print("Network loaded: \(found ? String(cString: info.dli_fname) : "unknown")")
}

/// How long to wait for what must come: some tests know what doesn't by its not coming, and the
/// others set this to a minute, as an emulated computer may be a few hundred times slower than a Mac.
nonisolated(unsafe) var patience: TimeInterval = 5

/// Lines from one party, in the order they happened; `wait` blocks until one appears.
final class Log: @unchecked Sendable {
    private let condition = NSCondition()
    private var lines: [String] = []
    private var scanned = 0
    let name: String
    init(_ name: String) { self.name = name }
    func add(_ line: String) {
        condition.lock()
        lines.append(line)
        if getenv("LOG_LIVE") != nil { fputs("\(name): \(line)\n", stderr) }
        condition.broadcast()
        condition.unlock()
    }
    /// Puts these two lines in this order when they came next to each other the other way round.
    func settle(_ first: String, before second: String) {
        condition.lock()
        defer { condition.unlock() }
        if let i = lines.firstIndex(of: second), i + 1 < lines.count, lines[i + 1] == first { lines.swapAt(i, i + 1) }
    }
    @discardableResult
    func wait(_ prefix: String, count: Int = 1, timeout: TimeInterval = patience) -> Bool {
        let limit = Date(timeIntervalSinceNow: timeout)
        condition.lock()
        defer { condition.unlock() }
        while lines.filter({ $0.hasPrefix(prefix) }).count < count {
            if !condition.wait(until: limit) {
                lines.append("(timed out waiting for '\(prefix)')")
                return false
            }
        }
        return true
    }
    var all: [String] { condition.withLock { lines } }
    func reset() {
        condition.lock()
        lines = []
        condition.unlock()
    }
    func dump() {
        condition.lock()
        defer { condition.unlock() }
        /* (states and results come through different callbacks, whose order against each other
           isn't fixed on Apple's either; each kind keeps its own order) */
        for line in lines where line.hasPrefix("state ") { print("  \(name): \(line)") }
        for line in lines where line.hasPrefix("sent ") { print("  \(name): \(line)") }
        for line in lines where !line.hasPrefix("state ") && !line.hasPrefix("sent ") { print("  \(name): \(line)") }
    }
}

/// The system judges certificates while a connection goes on: what the app does then is done.
/// (Finch's reads its trust settings for that, here from a pipe that nobody writes to until `body`
/// has returned; macOS's takes no notice of it and has refused by then.)
func whileJudged(_ body: () -> Void) {
    var root = Array("/tmp/finch-network-judged.XXXXXX".utf8CString)
    guard mkdtemp(&root) != nil else { return print("  no folder") }
    let folder = String(cString: root), pipe = folder + "/Library/Security/Trust Settings/Admin.plist"
    try? FileManager.default.createDirectory(atPath: (pipe as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    mkfifo(pipe, 0o600)
    setenv("FINCH_TRUST_SETTINGS_ROOT", folder, 1)
    body()
    /* (whoever reads it goes on) */
    for _ in 0..<20 {
        let end = open(pipe, O_WRONLY | O_NONBLOCK)
        if end >= 0 { close(end) }
        usleep(10_000)
    }
    unsetenv("FINCH_TRUST_SETTINGS_ROOT")
    try? FileManager.default.removeItem(atPath: folder)
}

func section(_ title: String) { print("== \(title)") }

func text(_ data: Data?) -> String {
    guard let data else { return "nil" }
    if data.count > 64 { return "\(data.count) bytes" }
    if let string = String(data: data, encoding: .utf8), string.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value < 127 }) {
        return "'\(string)'"
    }
    return "<" + data.map { String(format: "%02x", $0) }.joined(separator: " ") + ">"
}

/// A blocking TCP socket on the loopback interface, driven by the test's own threads.
final class PlainSocket: @unchecked Sendable {
    let fd: Int32
    init(_ fd: Int32) {
        self.fd = fd
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4)
        var limit = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
    }
    static func loopback(_ port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = UInt32(0x7f000001).bigEndian
        return address
    }
    static func connected(to port: UInt16) -> PlainSocket {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var address = loopback(port)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        precondition(result == 0, "connect")
        return PlainSocket(fd)
    }
    static func listening() -> (PlainSocket, UInt16) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var address = loopback(0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) + listen(fd, 16) + getsockname(fd, $0, &length) }
        }
        precondition(result == 0, "listen")
        return (PlainSocket(fd), UInt16(bigEndian: address.sin_port))
    }
    func accept() -> PlainSocket { PlainSocket(Darwin.accept(fd, nil, nil)) }
    func write(_ data: Data) { data.withUnsafeBytes { _ = Darwin.send(fd, $0.baseAddress, $0.count, 0) } }
    func write(_ bytes: [UInt8]) { write(Data(bytes)) }
    /// Exactly `count` bytes, or fewer at the end of the stream.
    func read(_ count: Int) -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: max(count, 1))
        while data.count < count {
            let got = recv(fd, &buffer, count - data.count, 0)
            if got <= 0 { break }
            data.append(contentsOf: buffer.prefix(got))
        }
        return data
    }
    func readHead() -> String {
        var data = Data()
        while !data.suffix(4).elementsEqual([13, 10, 13, 10]) {
            let next = read(1)
            if next.isEmpty { break }
            data.append(next)
        }
        return String(decoding: data, as: UTF8.self)
    }
    /// What follows until the peer ends the stream: "eof", "reset", "timeout" or data.
    func ending() -> String {
        var byte: UInt8 = 0
        let got = recv(fd, &byte, 1, 0)
        if got == 0 { return "eof" }
        if got > 0 { return "data \(byte)" }
        return errno == ECONNRESET ? "reset" : errno == EAGAIN ? "timeout" : "error \(errno)"
    }
    func close() { Darwin.close(fd) }
}

func describe(_ state: NWConnection.State) -> String {
    switch state {
    case .setup: return "setup"
    case .waiting(let error): return "waiting \(error.debugDescription)"
    case .preparing: return "preparing"
    case .ready: return "ready"
    case .failed(let error): return "failed \(error.debugDescription)"
    case .cancelled: return "cancelled"
    @unknown default: return "unknown"
    }
}
