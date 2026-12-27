// SPDX-License-Identifier: MIT OR Apache-2.0
// Connections through a proxy (ProxyConfiguration): which proxies a connection goes through, and
// what is said to them before the connection is the app's: HTTP CONNECT (RFC 9110, 9.3.6) and
// SOCKS 5 (RFC 1928, with RFC 1929's passwords).

import Darwin
import Foundation

@available(macOS 14.0, *)
extension ProxyConfiguration {
    /* Whether this proxy is for connections to a host. (As Apple's: a domain is itself and what is
       under it, with or without a dot or star before it; an empty one is every name.) */
    func applies(to host: String) -> Bool {
        let host = Self.normalized(host)
        func covers(_ domain: String) -> Bool {
            var domain = Self.normalized(domain)
            if domain.hasPrefix("*") { domain.removeFirst() }
            if domain.hasPrefix(".") { domain.removeFirst() }
            return domain.isEmpty || host == domain || host.hasSuffix("." + domain)
        }
        if excludedDomains.contains(where: covers) { return false }
        return matchDomains.isEmpty || matchDomains.contains(where: covers)
    }
    private static func normalized(_ name: String) -> String {
        let name = name.lowercased()
        return name.hasSuffix(".") ? String(name.dropLast()) : name
    }

    /* The proxy itself; none for the kinds Finch can't speak to. */
    var server: (endpoint: NWEndpoint, tls: NWProtocolTLS.Options?)? {
        switch kind {
        case let .socks(endpoint): return (endpoint, nil)
        case let .httpConnect(endpoint, tls): return (endpoint, tls)
        case .relay, .obliviousHTTP: return nil
        }
    }

    /* The ways to an endpoint, in the order they're tried; nil is without a proxy. As Apple's, this
       computer's own addresses never go through a proxy, and only TCP goes through CONNECT and
       SOCKS. A relay would take the rest too: that must fail, not go directly. */
    static func routes(to endpoint: NWEndpoint, _ parameters: NWParameters) -> [ProxyConfiguration?] {
        guard case let .hostPort(host, _) = endpoint else { return [nil] }
        switch host {
        case let .ipv4(address) where address.isLoopback || address.rawValue.first == 127: return [nil]
        case let .ipv6(address) where address.isLoopback: return [nil]
        case let .name(name, _) where ["localhost"].contains(normalized(name)) || normalized(name).hasSuffix(".localhost"): return [nil]
        default: break
        }
        let proxies = parameters.allProxies.filter { $0.applies(to: networkHostName(host)) && (parameters.transport == .tcp || $0.server == nil) }
        guard !proxies.isEmpty else { return [nil] }
        return proxies + (proxies.contains(where: \.allowFailover) ? [nil] : [])
    }
}

/* The system's proxies (Foundation's NSURLSessionProxy.m, which works them out for URL loads too). */
@_silgen_name("_FinchSystemProxySettings") private func systemProxySettings(_ host: NSString) -> NSDictionary?
@_silgen_name("_FinchProxyRoutes") private func proxyRoutes(_ settings: NSDictionary, _ host: NSString, _ port: Int32) -> NSArray

@available(macOS 14.0, *)
extension ProxyConfiguration {
    /* The ways to an endpoint by the system's settings, given on the queue; at once, and just the
       direct one, if they have no proxy for it. As on macOS only TCP goes through these, and
       `preferNoProxies` tries them last. Nothing goes around a proxy but by the settings' word. */
    static func systemRoutes(to endpoint: NWEndpoint, _ parameters: NWParameters, queue: DispatchQueue, _ found: @escaping ([ProxyConfiguration?]) -> Void) {
        guard case let .hostPort(host, port) = endpoint, parameters.transport == .tcp, parameters.allProxies.isEmpty,
              let settings = systemProxySettings(networkHostName(host) as NSString) else { return found([nil]) }
        nonisolated(unsafe) let (settings_, found_) = (settings, found)
        let name = networkHostName(host), prefersNone = parameters.preferNoProxies
        /* (a script is fetched and run, and this waits for it) */
        Thread.detachNewThread {
            let routes = autoreleasepool { proxyRoutes(settings_, name as NSString, Int32(port.rawValue)).map(configuration) }
            queue.async {
                if !prefersNone || !routes.contains(where: { $0 != nil }) { return found_(routes) }
                found_([nil] + routes.filter { $0 != nil })
            }
        }
    }
    private static func configuration(_ route: Any) -> ProxyConfiguration? {
        let route = route as? NSDictionary, kind = route?["kind"] as? String
        if kind == "direct" { return nil }
        guard kind == "connect" || kind == "socks", let host = route?["host"] as? String, !host.isEmpty,
              let port = (route?["port"] as? Int).flatMap(UInt16.init(exactly:)).flatMap(NWEndpoint.Port.init(rawValue:)) else {
            /* (one that Finch can't use must fail: no relays are no way) */
            return ProxyConfiguration(relayHops: [])
        }
        let server = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: port)
        var proxy = kind == "socks" ? ProxyConfiguration(socksv5Proxy: server) : ProxyConfiguration(httpCONNECTProxy: server)
        if let user = route?["user"] as? String { proxy.applyCredential(username: user, password: route?["password"] as? String ?? "") }
        return proxy
    }
}

@available(macOS 14.0, *)
extension NWParameters {
    var allProxies: [ProxyConfiguration] { proxyConfigurations + (privacyContext?.proxyConfigurations ?? []) }
}

/* The parts of a proxy's handshake, apart from the connection it happens on. */
struct ProxyHandshake {
    enum Step: Equatable {
        case more                       /* the answer isn't whole yet */
        case send([UInt8])
        case open                       /* what's left in `input` is the connection's */
        case again                      /* on a new connection, with the credential */
        case failed(Int32)
    }

    enum Kind { case connect, socks }
    private enum Stage { case greeting, password, request, skipping(Int), over }

    static let largestAnswer = 65_536
    private(set) var input: [UInt8] = []
    private let kind: Kind
    private let host: NWEndpoint.Host, port: UInt16
    private let credential: (username: String, password: String)?
    private var authorizes: Bool
    private var stage = Stage.greeting

    init(kind: Kind, host: NWEndpoint.Host, port: UInt16, credential: (username: String, password: String)?, authorizes: Bool) {
        self.kind = kind
        self.host = host
        self.port = port
        self.credential = credential
        self.authorizes = authorizes
    }

    mutating func start() -> Step {
        guard kind == .socks else { return connectRequest() }
        /* no password, or a password if there's one to give */
        return .send(credential == nil ? [5, 1, 0] : [5, 2, 0, 2])
    }

    mutating func receive(_ data: Data) -> Step {
        input.append(contentsOf: data)
        guard input.count <= Self.largestAnswer else { return .failed(EINVAL) }
        return kind == .socks ? socksAnswer() : connectAnswer()
    }

    // MARK: HTTP CONNECT

    private func connectRequest() -> Step {
        var target = networkHostName(host)
        if case .ipv6 = host { target = "[\(target)]" }
        /* (a name is the app's, or a server's: it mustn't be able to add lines) */
        guard !target.isEmpty, target.utf8.allSatisfy({ $0 > 32 && $0 != 127 }) else { return .failed(EINVAL) }
        target += ":\(port)"
        var head = "CONNECT \(target) HTTP/1.1\r\nHost: \(target)\r\n"
        if authorizes, let credential {
            head += "Connection: keep-alive\r\nProxy-Authorization: Basic \(Data("\(credential.username):\(credential.password)".utf8).base64EncodedString())\r\nProxy-Connection: keep-alive\r\n"
        } else {
            head += "Proxy-Connection: keep-alive\r\nConnection: keep-alive\r\n"
        }
        return .send(Array((head + "\r\n").utf8))
    }

    private mutating func connectAnswer() -> Step {
        if case let .skipping(count) = stage {
            guard input.count >= count else { return .more }
            input.removeFirst(count)
            stage = .greeting
            return connectRequest()
        }
        guard let end = Self.endOfHead(input) else { return .more }
        let lines = String(decoding: input[..<end], as: UTF8.self).split(whereSeparator: \.isNewline)
        input.removeFirst(end)
        let status = (lines.first ?? "").split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard status.count >= 2, status[0].hasPrefix("HTTP/1."), status[1].utf8.count == 3, let code = Int(status[1]), code >= 100 else { return .failed(EINVAL) }
        if 200..<300 ~= code { return .open }
        guard code == 407 else { return .failed(ENOTCONN) }
        guard credential != nil, !authorizes else { return .failed(EAUTH) }

        var length: Int?, closes = status[0] == "HTTP/1.0", offersBasic = false
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].lowercased(), value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch name {
            case "content-length": length = Int(value).flatMap { $0 >= 0 ? $0 : nil }
            case "transfer-encoding": closes = true
            case "connection", "proxy-connection": if value.lowercased() == "close" { closes = true }
            case "proxy-authenticate":
                if Self.offersBasic(value) { offersBasic = true }
            default: break
            }
        }
        /* (the password goes only to a proxy that asks for one as it is) */
        guard offersBasic else { return .failed(EAUTH) }
        authorizes = true
        guard let length, !closes, length <= Self.largestAnswer else { return .again }
        if input.count >= length {
            input.removeFirst(length)
            return connectRequest()
        }
        stage = .skipping(length)
        return .more
    }

    /* Whether a Proxy-Authenticate field has a way that takes the password as it is. */
    static func offersBasic(_ field: String) -> Bool {
        field.lowercased().split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("basic") }
    }

    /* Past the empty line that ends an HTTP head. */
    private static func endOfHead(_ bytes: [UInt8]) -> Int? {
        var start = 0
        while let newline = bytes[start...].firstIndex(of: 10) {
            let next = newline + 1
            if next < bytes.count, bytes[next] == 10 { return next + 1 }
            if next + 1 < bytes.count, bytes[next] == 13, bytes[next + 1] == 10 { return next + 2 }
            start = next
        }
        return nil
    }

    // MARK: SOCKS 5

    private mutating func socksAnswer() -> Step {
        switch stage {
        case .greeting:
            guard input.count >= 2 else { return .more }
            let version = input[0], method = input[1]
            input.removeFirst(2)
            guard version == 5 else { return .failed(EINVAL) }
            if method == 0 { return socksRequest() }
            guard method == 2, let credential else { return .failed(EINVAL) }
            let name = Array(credential.username.utf8), password = Array(credential.password.utf8)
            guard 1...255 ~= name.count, password.count <= 255 else { return .failed(EINVAL) }
            stage = .password
            return .send([1, UInt8(name.count)] + name + [UInt8(password.count)] + password)
        case .password:
            guard input.count >= 2 else { return .more }
            let accepted = input[1] == 0
            input.removeFirst(2)
            return accepted ? socksRequest() : .failed(EAUTH)
        case .request:
            guard input.count >= 5 else { return input.count >= 2 && (input[0] != 5 || input[1] != 0) ? .failed(EINVAL) : .more }
            guard input[0] == 5, input[1] == 0 else { return .failed(EINVAL) }
            /* the address the proxy uses, which nobody needs */
            let length: Int
            switch input[3] {
            case 1: length = 4 + 4 + 2
            case 3: length = 5 + Int(input[4]) + 2
            case 4: length = 4 + 16 + 2
            default: return .failed(EINVAL)
            }
            guard input.count >= length else { return .more }
            input.removeFirst(length)
            stage = .over
            return .open
        case .skipping, .over: return .failed(EINVAL)
        }
    }

    private mutating func socksRequest() -> Step {
        stage = .request
        var request: [UInt8] = [5, 1, 0]
        switch host {
        case let .ipv4(address): request += [1] + Array(address.rawValue)
        case let .ipv6(address): request += [4] + Array(address.rawValue)
        case let .name(name, _):
            /* (the proxy looks the name up; nothing here does) */
            let bytes = Array(name.utf8)
            guard 1...255 ~= bytes.count else { return .failed(EINVAL) }
            request += [3, UInt8(bytes.count)] + bytes
        }
        return .send(request + [UInt8(port >> 8), UInt8(port & 255)])
    }
}

/* Talks to the proxy; once that is done, everything passes. */
@available(macOS 14.0, *)
final class ProxyLayer: ProtocolLayer {
    private static let httpConnect = NWProtocolDefinition(name: "http_connect")
    private var handshake: ProxyHandshake
    let handshakeDefinition: NWProtocolDefinition?

    init(core: ConnectionCore, proxy: ProxyConfiguration, host: NWEndpoint.Host, port: UInt16, authorizes: Bool) {
        let isSOCKS: Bool
        if case .socks = proxy.kind { isSOCKS = true } else { isSOCKS = false }
        handshake = ProxyHandshake(kind: isSOCKS ? .socks : .connect, host: host, port: port, credential: proxy.credential.value, authorizes: authorizes)
        handshakeDefinition = isSOCKS ? nil : Self.httpConnect
        super.init(core: core, name: "proxy")
    }

    override func start() { take(handshake.start()) }

    override func receive(_ data: Data, complete: Bool) {
        guard !isReady else { return core.deliver(data, context: streamContext, complete: false, from: self) }
        take(handshake.receive(data))
    }

    override func receiveEnd() {
        if isReady { super.receiveEnd() } else { core.fail(networkError(EINVAL)) }
    }

    private func take(_ step: ProxyHandshake.Step) {
        switch step {
        case .more: break
        case let .send(bytes): core.write(Data(bytes), complete: false, from: self)
        case .open:
            markReady()
            /* (the other side may have spoken already) */
            if !handshake.input.isEmpty { core.deliver(Data(handshake.input), context: streamContext, complete: false, from: self) }
        case .again: core.askProxyAgain()
        case let .failed(code): core.fail(networkError(code))
        }
    }
}
