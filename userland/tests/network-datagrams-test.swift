// SPDX-License-Identifier: MIT OR Apache-2.0
// A UDP listener whose peers all send at once, each a single datagram: every one has to reach its own
// connection, also when it came to another's socket late (network-datagrams-late.c), and when the
// process has no descriptors left for a while. The peers are plain sockets, so nothing is sent again.
// For Finch's Network.framework only: of forty peers at once macOS's leaves some without an answer.
// It fails if one is missing (stderr names the image).
import Darwin
import Dispatch
import Foundation
import Network

/* How many first reads of a new connection's socket find nothing (atomic in C; set while nothing runs). */
@_silgen_name("finch_test_late") func late(_ reads: Int32) -> Int32

func address(_ port: UInt16) -> sockaddr_in {
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    return address
}

func exchange(_ title: String, count: Int, on queue: DispatchQueue, lateReads: Int32 = 0, spare: Int? = nil) {
    print("== \(title)")
    let kept = Kept(), served = Log("server")
    let listener = try! NWListener(using: .udp)
    let ready = DispatchSemaphore(value: 0)
    listener.stateUpdateHandler = { if $0 == .ready { ready.signal() } }
    listener.newConnectionHandler = { connection in
        kept.add(connection)
        connection.receiveMessage { data, _, _, _ in
            served.add("got \(String(decoding: data ?? Data(), as: UTF8.self))")
            connection.send(content: data, completion: .idempotent)
        }
        connection.start(queue: queue)
    }
    listener.start(queue: queue)
    ready.wait()

    var to = address(listener.port!.rawValue)
    let sockets = (0 ..< count).map { _ -> Int32 in
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        var limit = timeval(tv_sec: Int(patience), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        let result = withUnsafePointer(to: &to) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        precondition(fd >= 0 && result == 0, "no socket")
        return fd
    }
    var before = rlimit()
    getrlimit(RLIMIT_NOFILE, &before)
    if let spare {
        var few = before
        few.rlim_cur = rlim_t(Int(sockets.max()!) + 1 + spare)
        precondition(setrlimit(RLIMIT_NOFILE, &few) == 0, "no limit")
    }
    _ = late(lateReads)
    DispatchQueue.concurrentPerform(iterations: count) { index in
        let word = "number \(index)"
        _ = word.withCString { send(sockets[index], $0, strlen($0), 0) }
        usleep(1000)
    }
    if spare != nil {
        usleep(500_000)
        setrlimit(RLIMIT_NOFILE, &before)
    }
    var right = 0, wrong = 0, missing = false
    for (index, fd) in sockets.enumerated() {
        var buffer = [UInt8](repeating: 0, count: 100)
        /* (after one that waited in vain the others have waited as long) */
        let length = recv(fd, &buffer, buffer.count, missing ? MSG_DONTWAIT : 0)
        if length < 0 { missing = true; continue }
        if String(decoding: buffer.prefix(length), as: UTF8.self) == "number \(index)" { right += 1 } else { wrong += 1 }
    }
    print("  answered: \(right) of \(count), wrongly: \(wrong), taken: \(Set(served.all).count)")
    let lateSockets = late(0)
    if right != count || (lateReads > 0) != (lateSockets > 0) {
        print("  FAIL (sockets with late datagrams: \(lateSockets))")
        failures += 1
    }
    kept.cancel()
    listener.cancel()
    sockets.forEach { close($0) }
}

final class Kept: @unchecked Sendable {
    private let lock = NSLock()
    private var connections: [NWConnection] = []
    func add(_ connection: NWConnection) { lock.withLock { connections.append(connection) } }
    func cancel() { lock.withLock { connections }.forEach { $0.cancel() } }
}

setvbuf(stdout, nil, _IOLBF, 0)
patience = 60
var image = Dl_info()
dladdr(unsafeBitCast(NWListener.self, to: UnsafeRawPointer.self), &image)
fputs("Network loaded: \(String(cString: image.dli_fname))\n", stderr)
nonisolated(unsafe) var failures = 0
let queue = DispatchQueue(label: "test")
exchange("all at once", count: 40, on: queue)
exchange("others' come late", count: 40, on: queue, lateReads: 1)
exchange("others' come later", count: 40, on: queue, lateReads: 3)
exchange("others' come late, on a queue that does several things at once", count: 40, on: .global(), lateReads: 1)
exchange("no descriptors left for a while", count: 20, on: queue, spare: 5)
exchange("no descriptors left, and others' come late", count: 20, on: queue, lateReads: 1, spare: 5)
exit(failures == 0 ? 0 : 1)
