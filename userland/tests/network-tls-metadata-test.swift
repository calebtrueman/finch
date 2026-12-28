// SPDX-License-Identifier: MIT OR Apache-2.0
// What sec_protocol_metadata tells of a TLS connection beyond its version: secrets derived on both
// sides, the server's request for a certificate, and whether two connections have the same peer.
// Between a listener and connections in this process, with identities made for the run and held in
// memory. The same output against Apple's frameworks and Finch's; Apple's process has been seen to trap at its end.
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

let queue = DispatchQueue(label: "test"), appQueue = DispatchQueue(label: "app")
let serverIdentity = identity(), otherIdentity = identity(), clientIdentity = identity()

func security(_ connection: NWConnection) -> sec_protocol_metadata_t {
    (connection.metadata(definition: NWProtocolTLS.definition) as! NWProtocolTLS.Metadata).securityProtocolMetadata
}
func secret(_ metadata: sec_protocol_metadata_t, _ label: String, _ context: [UInt8]? = nil, _ length: Int = 32) -> Data? {
    let made = context.map { sec_protocol_metadata_create_secret_with_context(metadata, label.utf8.count, label, $0.count, $0, length) }
        ?? sec_protocol_metadata_create_secret(metadata, label.utf8.count, label, length)
    return made.map { Data(($0 as DispatchData)) }
}
func about(_ metadata: sec_protocol_metadata_t) -> String {
    var names = 0, algorithms: [UInt16] = [], responses = 0
    let hasNames = sec_protocol_metadata_access_distinguished_names(metadata) { _ in names += 1 }
    let hasAlgorithms = sec_protocol_metadata_access_supported_signature_algorithms(metadata) { algorithms.append($0) }
    let hasResponses = sec_protocol_metadata_access_ocsp_response(metadata) { _ in responses += 1 }
    return "names \(hasNames) \(names), algorithms \(hasAlgorithms) has PSS \(algorithms.contains(0x0804)), OCSP \(hasResponses) \(responses)"
}

nonisolated(unsafe) var asked = "never asked"   // (macOS asks twice: the last time counts)
struct Pair { let client: NWConnection, server: NWConnection, listener: NWListener }

func connect(_ local: sec_identity_t, _ version: tls_protocol_version_t, asks: Bool) -> Pair {
    let server = NWProtocolTLS.Options(), client = NWProtocolTLS.Options()
    sec_protocol_options_set_local_identity(server.securityProtocolOptions, local)
    if asks {
        sec_protocol_options_set_peer_authentication_required(server.securityProtocolOptions, true)
        sec_protocol_options_set_verify_block(server.securityProtocolOptions, { _, _, complete in complete(true) }, appQueue)
    }
    let options = client.securityProtocolOptions
    sec_protocol_options_set_min_tls_protocol_version(options, version)
    sec_protocol_options_set_max_tls_protocol_version(options, version)
    sec_protocol_options_set_tls_resumption_enabled(options, false)
    sec_protocol_options_set_tls_false_start_enabled(options, false)
    sec_protocol_options_set_tls_ocsp_enabled(options, true)
    sec_protocol_options_set_tls_sct_enabled(options, true)
    sec_protocol_options_set_verify_block(options, { _, _, complete in complete(true) }, appQueue)
    sec_protocol_options_set_challenge_block(options, { metadata, complete in
        // (TLS 1.3 could have a secret by then: macOS has, Finch asks before the server's part is done)
        let early = version == .TLSv12 ? "\(secret(metadata, "EXPORTER-Finch") != nil)" : "not compared"
        asked = "asked: \(about(metadata)), a secret already: \(early)"
        complete(clientIdentity)
    }, appQueue)
    let listener = try! NWListener(using: NWParameters(tls: server, tcp: .init()))
    let ready = DispatchSemaphore(value: 0), accepted = DispatchSemaphore(value: 0)
    var other: NWConnection?
    listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
    listener.newConnectionHandler = { connection in
        other = connection
        connection.stateUpdateHandler = { if case .ready = $0 { accepted.signal() } }
        connection.start(queue: queue)
    }
    listener.start(queue: queue)
    ready.wait()
    let connection = NWConnection(to: .hostPort(host: "127.0.0.1", port: listener.port!), using: NWParameters(tls: client, tcp: .init()))
    connection.stateUpdateHandler = { if case .ready = $0 { accepted.signal() } }
    connection.start(queue: queue)
    for _ in 0..<2 where accepted.wait(timeout: .now() + 10) == .timedOut { print("timed out") }
    return Pair(client: connection, server: other!, listener: listener)
}

setvbuf(stdout, nil, _IOLBF, 0)
for version in [tls_protocol_version_t.TLSv12, .TLSv13] {
    print("== \(String(version.rawValue, radix: 16))")
    let a = connect(serverIdentity, version, asks: false), b = connect(serverIdentity, version, asks: false)
    let c = connect(otherIdentity, version, asks: false)
    print("not asking: \(appQueue.sync { asked })")
    let d = connect(serverIdentity, version, asks: true)
    print("asking: \(appQueue.sync { asked })")
    appQueue.sync { asked = "never asked" }
    let client = security(a.client), server = security(a.server)
    for (name, context) in [("EXPORTER-Finch", nil), ("EXPORTER-Finch", [1, 2, 3]), ("EXPORTER-other", nil)] as [(String, [UInt8]?)] {
        let mine = secret(client, name, context), its = secret(server, name, context)
        print("secret \(name) \(context ?? []): \(mine?.count ?? -1) bytes, the same on both sides \(mine == its)")
    }
    print("the context counts \(secret(client, "EXPORTER-Finch") != secret(client, "EXPORTER-Finch", [1])), the length \(secret(client, "EXPORTER-Finch", nil, 77)?.count ?? -1)")
    print("no context given: \(secret(client, "EXPORTER-Finch", []) == nil), no length: \(secret(client, "EXPORTER-Finch", nil, 0) == nil)")
    print("another connection's differs \(secret(client, "EXPORTER-Finch") != secret(security(b.client), "EXPORTER-Finch"))")
    print("the client afterwards: \(about(client))")
    print("the same peer: itself \(sec_protocol_metadata_peers_are_equal(client, client)), again \(sec_protocol_metadata_peers_are_equal(client, security(b.client))), another \(sec_protocol_metadata_peers_are_equal(client, security(c.client)))")
    print("the same challenge: itself \(sec_protocol_metadata_challenge_parameters_are_equal(client, client)), none and one \(sec_protocol_metadata_challenge_parameters_are_equal(client, security(d.client)))")
    for pair in [a, b, c, d] { pair.client.cancel(); pair.server.cancel(); pair.listener.cancel() }
}
let options = NWProtocolTLS.Options(), same = NWProtocolTLS.Options()
print("options: equal \(sec_protocol_options_are_equal(options.securityProtocolOptions, same.securityProtocolOptions))")
sec_protocol_options_add_tls_ciphersuite_group(options.securityProtocolOptions, .default)
sec_protocol_options_append_tls_ciphersuite_group(same.securityProtocolOptions, .default)
sec_protocol_options_set_tls_diffie_hellman_parameters(options.securityProtocolOptions, DispatchData.empty as __DispatchData)
