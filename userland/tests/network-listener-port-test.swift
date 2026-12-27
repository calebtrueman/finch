// SPDX-License-Identifier: MIT OR Apache-2.0
// A listener never shares its port with somebody's IPv4 socket, whether the system chooses the port
// or the app does: the other would get what is sent to the listener. The same output against
// Apple's Network.framework and Finch's (the first line names the image).
import Darwin
import Dispatch
import Foundation
import Network

func hold(_ type: Int32, everywhere: Bool, sharing: Bool = false) -> (descriptor: Int32, port: UInt16) {
    let descriptor = socket(AF_INET, type, 0)
    precondition(descriptor >= 0)
    var one: Int32 = 1
    if sharing {
        setsockopt(descriptor, SOL_SOCKET, SO_REUSEPORT, &one, 4)
        setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &one, 4)
    }
    var address = sockaddr_in(), length = socklen_t(16)
    address.sin_len = 16
    address.sin_family = sa_family_t(AF_INET)
    if !everywhere { address.sin_addr.s_addr = UInt32(0x7f00_0001).bigEndian }
    withUnsafeMutablePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            precondition(bind(descriptor, $0, 16) == 0 && getsockname(descriptor, $0, &length) == 0)
        }
    }
    return (descriptor, UInt16(bigEndian: address.sin_port))
}
func start(_ parameters: NWParameters, on port: NWEndpoint.Port = .any) -> (NWListener, String) {
    let listener = try! NWListener(using: parameters, on: port), settled = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var said = "nothing"
    listener.newConnectionHandler = { $0.cancel() }
    listener.stateUpdateHandler = { state in
        switch state {
        case .ready: said = "ready"
        case let .failed(error): said = "failed, \(error.debugDescription)"
        case let .waiting(error): said = "waiting, \(error.debugDescription)"
        default: return
        }
        settled.signal()
    }
    listener.start(queue: .global())
    _ = settled.wait(timeout: .now() + 5)
    return (listener, said)
}

printLoadedImage()
var limit = rlimit(rlim_cur: 6000, rlim_max: 6000)
setrlimit(RLIMIT_NOFILE, &limit)
for (name, type, parameters) in [("UDP", SOCK_DGRAM, NWParameters.udp), ("TCP", SOCK_STREAM, .tcp)] {
    section("\(name), a port the system chooses")
    let held = (0 ..< 3000).map { _ in hold(type, everywhere: false) }
    let ports = Set(held.map(\.port))
    var ready = 0, taken = 0
    for _ in 0 ..< 200 {
        let (listener, said) = start(parameters)
        if said == "ready" { ready += 1 }
        if let port = listener.port?.rawValue, ports.contains(port) { taken += 1 }
        listener.cancel()
    }
    print("  \(ready) listeners, \(taken) on somebody's port")
    held.forEach { close($0.descriptor) }

    section("\(name), a port the app chooses")
    for everywhere in [true, false] {
        for sharing in [false, true] {
            let holder = hold(type, everywhere: everywhere, sharing: sharing)
            let port = NWEndpoint.Port(rawValue: holder.port)!
            let (listener, said) = start(parameters, on: port)
            print("  held \(everywhere ? "everywhere" : "on 127.0.0.1")\(sharing ? ", which would share" : ""): \(said)")
            listener.cancel()
            close(holder.descriptor)
            let (free, then) = start(parameters, on: port)
            print("    let go: \(then)")
            free.cancel()
        }
    }
}
