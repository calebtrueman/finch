// SPDX-License-Identifier: MIT OR Apache-2.0
// TLS between a Network.framework listener and connection in this process, with an identity made
// for the run and held only in memory: versions, ALPN, refused peers, WebSocket over TLS and the
// structured API. The same output against Apple's Network.framework and Finch's (the first line
// names the image).
import Darwin
import Dispatch
import Foundation
import Network
import Security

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

let queue = DispatchQueue(label: "test")
let local = identity()

func options(server: Bool, accept: Bool? = true, versions: (tls_protocol_version_t, tls_protocol_version_t)? = nil, alpn: [String] = []) -> NWProtocolTLS.Options {
    let options = NWProtocolTLS.Options(), security = options.securityProtocolOptions
    if server { sec_protocol_options_set_local_identity(security, local) }
    else if let accept { sec_protocol_options_set_verify_block(security, { _, _, complete in complete(accept) }, queue) }
    if let versions {
        sec_protocol_options_set_min_tls_protocol_version(security, versions.0)
        sec_protocol_options_set_max_tls_protocol_version(security, versions.1)
    }
    alpn.forEach { sec_protocol_options_add_tls_application_protocol(security, $0) }
    return options
}
func describe(_ connection: NWConnection) -> String {
    guard let tls = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else { return "no TLS metadata" }
    let security = tls.securityProtocolMetadata
    let version = sec_protocol_metadata_get_negotiated_tls_protocol_version(security).rawValue
    return "version \(String(version, radix: 16)) alpn \(sec_protocol_metadata_copy_negotiated_protocol(security).map { name in defer { free(UnsafeMutableRawPointer(mutating: name)) }; return String(cString: name) } ?? "none")"
}

func run(_ title: String, server: NWProtocolTLS.Options, client: NWProtocolTLS.Options, webSocket: Bool = false, showsServer: Bool = true) {
    print("== \(title)")
    func parameters(_ tls: NWProtocolTLS.Options) -> NWParameters {
        let parameters = NWParameters(tls: tls)
        if webSocket { parameters.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0) }
        return parameters
    }
    func context() -> NWConnection.ContentContext {
        webSocket ? .init(identifier: "m", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)]) : .defaultMessage
    }
    let clientLog = Log("client"), serverLog = Log("server"), kept = NSMutableArray()
    let listener = try! NWListener(using: parameters(server))
    listener.stateUpdateHandler = { if case .ready = $0 { serverLog.add("listener ready") } }
    listener.newConnectionHandler = { connection in
        kept.add(connection)
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: serverLog.add("state ready, \(describe(connection))")
            case .failed: serverLog.add("state failed")
            default: break
            }
        }
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 5, maximumLength: 100) { data, _, _, error in
            serverLog.add("received \(text(data)) error \(error != nil)")
            guard let data else { return }
            connection.send(content: data, contentContext: context(), completion: .contentProcessed { serverLog.add("sent \($0 == nil)") })
        }
    }
    listener.start(queue: queue)
    serverLog.wait("listener ready")
    let port = listener.port!
    let endpoint: NWEndpoint = webSocket ? .url(URL(string: "wss://127.0.0.1:\(port.rawValue)/")!) : .hostPort(host: "127.0.0.1", port: port)
    let connection = NWConnection(to: endpoint, using: parameters(client))
    connection.stateUpdateHandler = { state in
        switch state {
        case .ready: clientLog.add("state ready, \(describe(connection))")
        case let .waiting(error): clientLog.add("state waiting \(error.debugDescription)")
        case let .failed(error): clientLog.add("state failed \(error.debugDescription)")
        case .cancelled: clientLog.add("state cancelled")
        default: break
        }
    }
    connection.start(queue: queue)
    clientLog.wait("state ")
    if case .ready = connection.state {
        connection.send(content: Data("hello".utf8), contentContext: context(), completion: .contentProcessed { clientLog.add("sent \($0 == nil)") })
        connection.receive(minimumIncompleteLength: 5, maximumLength: 100) { data, _, _, error in clientLog.add("received \(text(data)) error \(error != nil)") }
        clientLog.wait("received")
        serverLog.wait("sent")
    } else if showsServer { serverLog.wait("state failed") }
    connection.cancel()
    clientLog.wait("state cancelled")
    listener.cancel()
    queue.sync { kept.forEach { ($0 as! NWConnection).cancel() } }
    clientLog.dump()
    if showsServer { serverLog.dump() }
}

printLoadedImage()
run("defaults", server: options(server: true), client: options(server: false))
run("TLS 1.2 and ALPN", server: options(server: true, versions: (.TLSv12, .TLSv12), alpn: ["h2", "test"]), client: options(server: false, alpn: ["test"]))
run("the client refuses the certificate", server: options(server: true), client: options(server: false, accept: false), showsServer: false)
run("a certificate nobody trusts", server: options(server: true), client: options(server: false, accept: nil), showsServer: false)
run("no version in common", server: options(server: true, versions: (.TLSv12, .TLSv12)), client: options(server: false, versions: (.TLSv13, .TLSv13)))
run("WebSocket", server: options(server: true), client: options(server: false), webSocket: true)

section("structured")
let log = Log("client"), done = DispatchSemaphore(value: 0)
Task.detached {
    do {
        let listener = try NetworkListener { TLV { TLS().localIdentity(local) } }
        let serving = Task { try await listener.run { connection in for try await message in connection.messages { try await connection.send(message.content, type: message.metadata.type + 1) } } }
        while listener.port == nil || listener.port == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        try await withNetworkConnection(to: .hostPort(host: "127.0.0.1", port: listener.port!), using: { TLV { TLS().certificateValidator { _, _ in true } } }) { connection in
            try await connection.send(Data("over TLS".utf8), type: 4)
            let answer = try await connection.receive()
            log.add("answer \(text(answer.content)) type \(answer.metadata.type)")
        }
        serving.cancel()
        try? await serving.value
    } catch { log.add("threw \(error)") }
    done.signal()
}
if done.wait(timeout: .now() + 10) == .timedOut { print("timed out") }
log.dump()
