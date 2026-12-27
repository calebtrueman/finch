// SPDX-License-Identifier: MIT OR Apache-2.0
// Shared by the URL session proxy tests: servers and proxies on loopback that follow a script and
// show what they're told, and a task with what becomes of it.
import Darwin
import Foundation
import Network

@_silgen_name("finch_test_make_identity")
func makeIdentity(_ key: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>, _ keyLength: UnsafeMutablePointer<Int32>,
                  _ certificate: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>, _ certificateLength: UnsafeMutablePointer<Int32>) -> Int32
@_silgen_name("SecIdentityCreate")
func identityCreate(_ allocator: CFAllocator?, _ certificate: SecCertificate, _ key: SecKey) -> Unmanaged<SecIdentity>?
func identity() -> sec_identity_t {
    var key: UnsafeMutablePointer<UInt8>?, certificate: UnsafeMutablePointer<UInt8>?
    var keyLength: Int32 = 0, certificateLength: Int32 = 0
    precondition(makeIdentity(&key, &keyLength, &certificate, &certificateLength) == 0, "no identity")
    let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary
    let secKey = SecKeyCreateWithData(Data(bytes: key!, count: Int(keyLength)) as CFData, attributes, nil)!
    let secCertificate = SecCertificateCreateWithData(nil, Data(bytes: certificate!, count: Int(certificateLength)) as CFData)!
    return sec_identity_create(identityCreate(nil, secCertificate, secKey)!.takeRetainedValue())!
}
let own = identity()
let queue = DispatchQueue(label: "test")

func bytes(_ string: String) -> [UInt8] { Array(string.utf8) }
func answer(_ status: String, _ fields: [String] = [], _ body: String = "") -> [UInt8] {
    bytes((["HTTP/1.1 \(status)"] + fields + ["Content-Length: \(body.utf8.count)", "", body]).joined(separator: "\r\n"))
}

/// What a request says that a proxy cares for, in a fixed order; anything else as it is.
func shown(_ data: Data) -> String {
    if data.isEmpty { return "the end" }
    guard data.first! >= 65, data.first! <= 90, data.contains(10) else {
        return data.count > 100 ? "bytes" : data.map { String(format: "%02x", $0) }.joined(separator: " ")
    }
    let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n")
    let kept = ["host", "proxy-authorization", "authorization", "proxy-connection", "connection", "upgrade", "x-test"]
    return ([lines[0]] + lines.dropFirst().prefix { !$0.isEmpty }.filter { kept.contains($0.prefix { $0 != ":" }.lowercased()) }.sorted()).joined(separator: "|")
        .replacingOccurrences(of: ":[0-9]{5}", with: ":PORT", options: .regularExpression)
}

/// For each connection a list of answers, one for each thing read (an empty one closes), and then
/// whatever `then` is: a port of this computer that the rest goes to, or silence.
final class Scripted: @unchecked Sendable {
    let log: Log, port: Int
    init(_ name: String, _ scripts: [[[UInt8]]], to target: Int? = nil) {
        log = Log(name)
        let (listener, port) = PlainSocket.listening()
        self.port = Int(port)
        Thread.detachNewThread { [log] in
            for index in 0... {
                let connection = listener.accept()
                if connection.fd < 0 { continue }
                log.add("connection \(index + 1)")
                Thread.detachNewThread { Self.serve(connection, scripts[min(index, scripts.count - 1)], target, log) }
            }
        }
    }
    private static func some(_ socket: PlainSocket) -> Data {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        let count = recv(socket.fd, &buffer, buffer.count, 0)
        return count > 0 ? Data(buffer.prefix(count)) : Data()
    }
    private static func serve(_ connection: PlainSocket, _ script: [[UInt8]], _ target: Int?, _ log: Log) {
        for answer in script {
            let data = some(connection)
            if data.isEmpty { return connection.close() }
            log.add("read \(shown(data))")
            if answer.isEmpty { return connection.close() }
            connection.write(answer)
        }
        guard let target else {
            let data = some(connection)
            if !data.isEmpty { log.add("also read \(shown(data))") }
            return connection.close()
        }
        let further = PlainSocket.connected(to: UInt16(target))
        Thread.detachNewThread {
            while case let data = some(further), !data.isEmpty { connection.write(data) }
            shutdown(connection.fd, SHUT_WR)
        }
        while case let data = some(connection), !data.isEmpty { further.write(data) }
        shutdown(further.fd, SHUT_WR)
    }
}

/// TLS taken off, by the framework under test, in front of a port of this computer.
final class Unwrapping: @unchecked Sendable {
    private var listener: NWListener, held: [NWConnection] = []
    let port: Int
    init(to target: Int) {
        let options = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(options.securityProtocolOptions, own)
        listener = try! NWListener(using: NWParameters(tls: options))
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if $0 == .ready { ready.signal() } }
        var hold: ((NWConnection) -> Void)?
        listener.newConnectionHandler = { outer in
            let inner = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(target))!, using: .tcp)
            hold?(outer); hold?(inner)
            func copy(_ from: NWConnection, _ to: NWConnection) {
                from.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                    if let data { to.send(content: data, completion: .idempotent) }
                    if isComplete || error != nil { to.cancel() } else { copy(from, to) }
                }
            }
            copy(outer, inner)
            copy(inner, outer)
            outer.start(queue: queue)
            inner.start(queue: queue)
        }
        listener.start(queue: queue)
        ready.wait()
        port = Int(listener.port!.rawValue)
        hold = { [unowned self] in held.append($0) }
    }
}

final class Watcher: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let log: Log, trusts: Bool, credentials: [URLCredential]
    private var asked = 0
    init(_ log: Log, trusts: Bool, credentials: [URLCredential]) {
        self.log = log
        self.trusts = trusts
        self.credentials = credentials
    }
    private func judge(_ who: String, _ challenge: URLAuthenticationChallenge, _ complete: (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        log.add("\(who) asked: \(space.authenticationMethod) for \(space.isProxy() ? "the proxy" : space.host), protocol \(space.protocol ?? "none"), " +
            "proxy type \(space.proxyType ?? "none"), realm \(space.realm ?? "none"), failures \(challenge.previousFailureCount), " +
            "proposed \(challenge.proposedCredential?.user ?? "nobody")")
        if let trust = space.serverTrust { return complete(trusts ? .useCredential : .performDefaultHandling, trusts ? URLCredential(trust: trust) : nil) }
        defer { asked += 1 }
        if asked < credentials.count { complete(.useCredential, credentials[asked]) } else { complete(.performDefaultHandling, nil) }
    }
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) { judge("session", challenge, completionHandler) }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) { judge("task", challenge, completionHandler) }
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        /* (macOS has one more, with nothing in it, for looking in the cache and for a proxy that wasn't there) */
        let all = metrics.transactionMetrics, some = all.filter { $0.fetchStartDate != nil && ($0.connectStartDate != nil || $0.isReusedConnection) }
        for m in some.isEmpty ? Array(all.suffix(1)) : some {
            log.add("metrics: proxy \(m.isProxyConnection), reused \(m.isReusedConnection), protocol \(m.networkProtocolName ?? "none"), " +
                "looked up \(m.domainLookupStartDate != nil), connected \(m.connectStartDate != nil), secured \(m.secureConnectionStartDate != nil), " +
                "to \(m.remoteAddress ?? "nowhere")")
        }
    }
}

func printLoadedImages() {
    setvbuf(stdout, nil, _IOLBF, 0)
    var info = Dl_info()
    _ = dladdr(unsafeBitCast(NWConnection.self, to: UnsafeRawPointer.self), &info)
    print("Images loaded: \(String(cString: info.dli_fname)), \(String(cString: class_getImageName(URLSession.self)!))")
}

/// Tasks, one after another, of one session, and what becomes of them.
func load(_ title: String, _ urls: [String], _ watched: [Scripted], trusts: Bool = true, credentials: [URLCredential] = [], waits: Bool = false,
          _ set: (URLSessionConfiguration) -> Void) {
    print("== \(title)")
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 5
    configuration.waitsForConnectivity = waits
    set(configuration)
    let log = Log("client"), session = URLSession(configuration: configuration, delegate: Watcher(log, trusts: trusts, credentials: credentials), delegateQueue: nil)
    for url in urls {
        let done = DispatchSemaphore(value: 0)
        let task = session.dataTask(with: URL(string: url)!) { data, response, error in
            if let error = error as NSError? {
                log.add("failed: \(error.domain) \(error.code)")
            } else {
                log.add("got \((response as? HTTPURLResponse)?.statusCode ?? 0) \(String(decoding: data ?? Data(), as: UTF8.self))")
            }
            done.signal()
        }
        task.resume()
        if done.wait(timeout: .now() + 12) == .timedOut { log.add("nothing for 12 seconds"); task.cancel(); done.wait() }
    }
    session.invalidateAndCancel()
    usleep(50_000)
    log.dump()
    watched.forEach { $0.log.dump() }
}
func at(_ port: Int) -> NWEndpoint { .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(port))!) }
func at(_ server: Scripted) -> NWEndpoint { at(server.port) }
