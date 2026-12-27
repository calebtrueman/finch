// SPDX-License-Identifier: MIT OR Apache-2.0
// proxyConfigurations of URL sessions. Foundation, which this framework is built on, keeps them and
// makes the connections (userland/Foundation/NSURLSessionProxy.m); it asks here which are for a host,
// and for connections through those it can't speak to by itself: a proxy behind TLS, whose options
// are Network's, and relays. Such a connection is Network's, with a socket pair for Foundation's end.

import Darwin
import Foundation

@available(macOS 14.0, *)
extension URLSessionConfiguration {
    /// The proxies for a session's connections, in the order they're tried.
    public var proxyConfigurations: [ProxyConfiguration] {
        get { (value(forKey: "proxyConfigurations") as? [NWConcreteProxyConfig] ?? []).map(\.configuration) }
        set { setValue(newValue.map(NWConcreteProxyConfig.init), forKey: "proxyConfigurations") }
    }
}

@available(macOS 14.0, *)
extension NWConcreteProxyConfig {
    @objc(finchRoutesThrough:toHost:)
    class func routes(through proxies: [Any], to host: String) -> [NSDictionary] {
        let known = proxies.compactMap { $0 as? NWConcreteProxyConfig }
        /* (something else in the list: nothing may go around it) */
        guard known.count == proxies.count else { return [] }
        let parameters = NWParameters.tcp
        parameters.proxyConfigurations = known.map(\.configuration)
        return ProxyConfiguration.routes(to: .hostPort(host: NWEndpoint.Host(host), port: .any), parameters).map { proxy in
            guard let proxy else { return ["kind": "direct"] }
            if case .obliviousHTTP = proxy.kind { return ["kind": "oblivious", "proxy": NWConcreteProxyConfig(proxy)] }
            guard let server = proxy.server, server.tls == nil, case let .hostPort(host, port) = server.endpoint else {
                return ["kind": "tunnel", "proxy": NWConcreteProxyConfig(proxy)]
            }
            let route: NSMutableDictionary = ["kind": "connect", "host": networkHostName(host), "port": Int(port.rawValue)]
            if case .socks = proxy.kind { route["kind"] = "socks" }
            if let credential = proxy.credential.value {
                route["user"] = credential.username
                route["password"] = credential.password
            }
            return route
        }
    }

    @objc(finchTunnelToHost:port:timeout:peer:peerPort:urlError:)
    func tunnel(to host: String, port: Int32, timeout: Double, peer: AutoreleasingUnsafeMutablePointer<NSString?>, peerPort: UnsafeMutablePointer<Int32>,
                urlError: UnsafeMutablePointer<Int>) -> Int32 {
        guard let port = NWEndpoint.Port(rawValue: UInt16(truncatingIfNeeded: port)) else { urlError.pointee = NSURLErrorBadURL; return -1 }
        let parameters = NWParameters.tcp
        var proxy = configuration
        /* (whether this one is for the host, and what comes after it, has been settled) */
        (proxy.matchDomains, proxy.excludedDomains, proxy.allowFailover) = ([], [], false)
        parameters.proxyConfigurations = [proxy]
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: parameters)
        let settled = DispatchSemaphore(value: 0), queue = DispatchQueue(label: "org.finch.network.proxy-tunnel")
        nonisolated(unsafe) var failure: NWError?, isReady = false, isSettled = false
        connection.stateUpdateHandler = { state in
            guard !isSettled else { return }
            switch state {
            case .ready: isReady = true
            case let .waiting(error), let .failed(error): failure = error
            case .cancelled: break
            default: return
            }
            isSettled = true
            settled.signal()
        }
        connection.start(queue: queue)
        let late = settled.wait(timeout: .now() + max(timeout, 1)) == .timedOut
        return queue.sync {
            connection.stateUpdateHandler = nil
            guard isReady else {
                connection.cancel()
                urlError.pointee = late ? NSURLErrorTimedOut : Self.urlError(failure)
                return -1
            }
            guard let ends = Self.socketPair(timeout: timeout) else {
                connection.cancel()
                urlError.pointee = NSURLErrorCannotConnectToHost
                return -1
            }
            if case let .hostPort(host, port)? = connection.currentPath?.remoteEndpoint {
                peer.pointee = networkHostName(host) as NSString
                peerPort.pointee = Int32(port.rawValue)
            }
            Tunnel(connection, ends.ours, queue).start()
            return ends.theirs
        }
    }

    /* Foundation's end, which it waits on for so long, and Network's, which never waits. */
    static func socketPair(timeout: Double) -> (theirs: Int32, ours: Int32)? {
        var ends: [Int32] = [-1, -1], one: Int32 = 1, limit = timeval(tv_sec: Int(max(timeout, 1)), tv_usec: 0)
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0 else { return nil }
        for end in ends {
            setsockopt(end, SOL_SOCKET, SO_NOSIGPIPE, &one, 4)
            _ = fcntl(end, F_SETFD, FD_CLOEXEC)
        }
        for option in [SO_RCVTIMEO, SO_SNDTIMEO] { setsockopt(ends[0], SOL_SOCKET, option, &limit, socklen_t(MemoryLayout<timeval>.size)) }
        _ = fcntl(ends[1], F_SETFL, O_NONBLOCK)
        return (ends[0], ends[1])
    }

    static func urlError(_ error: NWError?) -> Int {
        switch error {
        case let .posix(code)?:
            switch code {
            case .ENOTCONN, .ECONNRESET, .EPIPE: return NSURLErrorNetworkConnectionLost
            case .EINVAL: return NSURLErrorBadURL
            case .EAUTH: return NSURLErrorUserAuthenticationRequired
            case .ETIMEDOUT: return NSURLErrorTimedOut
            default: return NSURLErrorCannotConnectToHost
            }
        case let .tls(status)?:
            return [errSSLXCertChainInvalid, errSSLPeerBadCert, errSSLBadCert, errSSLUnknownRootCert, errSSLNoRootCert, errSSLCertExpired, errSSLCertNotYetValid,
                    errSSLHostNameMismatch].contains(status) ? NSURLErrorServerCertificateUntrusted : NSURLErrorSecureConnectionFailed
        case .dns?: return NSURLErrorCannotFindHost
        default: return NSURLErrorCannotConnectToHost
        }
    }
}

/* What passes between a connection and a socket, until both sides have ended or either fails. Each
   way, nothing more is read until the last was written. */
private final class Tunnel: @unchecked Sendable {
    private let connection: NWConnection, socket: Int32, queue: DispatchQueue
    private let readable: DispatchSourceRead, writable: DispatchSourceWrite
    private var isWaitingToWrite = false, isReading = false
    private var pending = Data(), pendingEnds = false
    private var ended = (toServer: false, fromServer: false), isOver = false

    init(_ connection: NWConnection, _ socket: Int32, _ queue: DispatchQueue) {
        self.connection = connection
        self.socket = socket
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
        /* (the sources, and what waits on the connection, keep this alive until it's over) */
        readable.setEventHandler { self.readSocket() }
        writable.setEventHandler { self.writeSocket() }
        connection.stateUpdateHandler = { if case .failed = $0 { self.finish() } }
        isReading = true
        readable.activate()
        receive()
    }

    private func finish() {
        guard !isOver else { return }
        isOver = true
        connection.stateUpdateHandler = nil
        connection.cancel()
        readable.cancel()
        writable.cancel()
        /* (a suspended source isn't cancelled until it runs) */
        if !isReading { readable.resume() }
        if !isWaitingToWrite { writable.resume(); isWaitingToWrite = true }
    }

    private func finishIfEnded() { if ended.toServer && ended.fromServer { finish() } }

    private func readSocket() {
        guard !isOver, !ended.toServer else { return }
        var buffer = [UInt8](repeating: 0, count: 65_536)
        let count = read(socket, &buffer, buffer.count)
        if count < 0 { if errno != EAGAIN && errno != EINTR { finish() }; return }
        if isReading { readable.suspend(); isReading = false }
        if count == 0 {
            ended.toServer = true
            /* closed, rather than only done with writing: nobody waits for the rest */
            var address = sockaddr_un(), length = socklen_t(MemoryLayout<sockaddr_un>.size)
            let isConnected = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(socket, $0, &length) == 0 } }
            if !isConnected { return finish() }
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in self.finishIfEnded() })
            return
        }
        connection.send(content: Data(buffer.prefix(count)), completion: .contentProcessed { error in
            guard !self.isOver else { return }
            if error != nil { return self.finish() }
            self.isReading = true
            self.readable.resume()
        })
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
            guard !self.isOver else { return }
            if error != nil && data == nil { return self.finish() }
            self.pending = data ?? Data()
            self.pendingEnds = isComplete || error != nil
            self.writeSocket()
        }
    }

    private func writeSocket() {
        guard !isOver else { return }
        while !pending.isEmpty {
            let count = pending.withUnsafeBytes { write(socket, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            if count < 0, errno == EAGAIN {
                if !isWaitingToWrite { isWaitingToWrite = true; writable.resume() }
                return
            }
            if count <= 0 { return finish() }
            pending = Data(pending.dropFirst(count))
        }
        if isWaitingToWrite { writable.suspend(); isWaitingToWrite = false }
        if pendingEnds {
            shutdown(socket, SHUT_WR)
            ended.fromServer = true
            finishIfEnded()
        } else {
            receive()
        }
    }
}
