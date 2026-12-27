// SPDX-License-Identifier: MIT OR Apache-2.0
// Network's C API for QUIC, WebSocket and custom framers, over the same options, metadata
// and framer instances as the Swift API.
import Darwin
import Dispatch
import Foundation

func nwQUIC(_ o: nw_protocol_options_t) -> NWProtocolQUIC.Options? { nwOptions(o, NWProtocolQUIC.Options.self) }
func nwQUICMeta(_ m: nw_protocol_metadata_t) -> NWProtocolQUIC.Metadata? { nwMetadata(m, NWProtocolQUIC.Metadata.self) }

@_cdecl("nw_protocol_copy_quic_definition")
public func finch_nw_protocol_copy_quic_definition() -> UnsafeMutableRawPointer? { nwRetained(NWConcreteProtocolDefinition(NWProtocolQUIC.definition)) }

@_cdecl("nw_quic_create_options")
public func finch_nw_quic_create_options() -> UnsafeMutableRawPointer? { nwRetained(NWConcreteProtocolOptions(NWProtocolQUIC.Options())) }

@_cdecl("nw_protocol_options_is_quic")
public func finch_nw_protocol_options_is_quic(_ o: nw_protocol_options_t) -> Bool { nwQUIC(o) != nil }

@_cdecl("nw_protocol_metadata_is_quic")
public func finch_nw_protocol_metadata_is_quic(_ m: nw_protocol_metadata_t) -> Bool { nwMetadataIs(m, NWProtocolQUIC.definition) }

@_cdecl("nw_parameters_create_quic")
public func finch_nw_parameters_create_quic(_ configure: @convention(block) (nw_protocol_options_t) -> Void) -> UnsafeMutableRawPointer? {
    let quic = NWProtocolQUIC.Options()
    nwApply(configure, quic)
    return nwRetained(NWConcreteParameters(NWParameters(quic: quic)))
}

@_cdecl("nw_quic_copy_sec_protocol_options")
public func finch_nw_quic_copy_sec_protocol_options(_ o: nw_protocol_options_t) -> UnsafeMutableRawPointer? {
    nwRetained(nwQUIC(o)?.tls.securityProtocolOptions as AnyObject?)
}
@_cdecl("nw_quic_copy_sec_protocol_metadata")
public func finch_nw_quic_copy_sec_protocol_metadata(_ m: nw_protocol_metadata_t) -> UnsafeMutableRawPointer? {
    nwRetained(nwQUICMeta(m)?.securityProtocolMetadata as AnyObject?)
}
@_cdecl("nw_quic_add_tls_application_protocol")
public func finch_nw_quic_add_tls_application_protocol(_ o: nw_protocol_options_t, _ p: UnsafePointer<CChar>) { nwQUIC(o)?.alpn.append(String(cString: p)) }

@_cdecl("nw_quic_set_idle_timeout") public func finch_nw_quic_set_idle_timeout(_ o: nw_protocol_options_t, _ v: UInt32) { nwQUIC(o)?.idleTimeout = Int(clamping: v) }
@_cdecl("nw_quic_get_idle_timeout") public func finch_nw_quic_get_idle_timeout(_ o: nw_protocol_options_t) -> UInt32 { UInt32(clamping: nwQUIC(o)?.idleTimeout ?? 0) }
@_cdecl("nw_quic_set_max_udp_payload_size") public func finch_nw_quic_set_max_udp_payload_size(_ o: nw_protocol_options_t, _ v: UInt16) { nwQUIC(o)?.maxUDPPayloadSize = Int(clamping: v) }
@_cdecl("nw_quic_get_max_udp_payload_size") public func finch_nw_quic_get_max_udp_payload_size(_ o: nw_protocol_options_t) -> UInt16 { UInt16(clamping: nwQUIC(o)?.maxUDPPayloadSize ?? 0) }
@_cdecl("nw_quic_set_max_datagram_frame_size") public func finch_nw_quic_set_max_datagram_frame_size(_ o: nw_protocol_options_t, _ v: UInt16) { nwQUIC(o)?.maxDatagramFrameSize = Int(clamping: v) }
@_cdecl("nw_quic_get_max_datagram_frame_size") public func finch_nw_quic_get_max_datagram_frame_size(_ o: nw_protocol_options_t) -> UInt16 { UInt16(clamping: nwQUIC(o)?.maxDatagramFrameSize ?? 0) }
@_cdecl("nw_quic_set_initial_max_data") public func finch_nw_quic_set_initial_max_data(_ o: nw_protocol_options_t, _ v: UInt64) { nwQUIC(o)?.limits.initialMaxData = v == .max ? nil : Int(clamping: v) }
@_cdecl("nw_quic_get_initial_max_data") public func finch_nw_quic_get_initial_max_data(_ o: nw_protocol_options_t) -> UInt64 { nwQUIC(o)?.limits.initialMaxData.map { UInt64(clamping: $0) } ?? .max }
@_cdecl("nw_quic_set_initial_max_stream_data_bidirectional_local") public func finch_nw_quic_set_initial_max_stream_data_bidirectional_local(_ o: nw_protocol_options_t, _ v: UInt64) { nwQUIC(o)?.limits.initialMaxStreamDataBidirectionalLocal = v == .max ? nil : Int(clamping: v) }
@_cdecl("nw_quic_get_initial_max_stream_data_bidirectional_local") public func finch_nw_quic_get_initial_max_stream_data_bidirectional_local(_ o: nw_protocol_options_t) -> UInt64 { nwQUIC(o)?.limits.initialMaxStreamDataBidirectionalLocal.map { UInt64(clamping: $0) } ?? .max }
@_cdecl("nw_quic_set_initial_max_stream_data_bidirectional_remote") public func finch_nw_quic_set_initial_max_stream_data_bidirectional_remote(_ o: nw_protocol_options_t, _ v: UInt64) { nwQUIC(o)?.limits.initialMaxStreamDataBidirectionalRemote = v == .max ? nil : Int(clamping: v) }
@_cdecl("nw_quic_get_initial_max_stream_data_bidirectional_remote") public func finch_nw_quic_get_initial_max_stream_data_bidirectional_remote(_ o: nw_protocol_options_t) -> UInt64 { nwQUIC(o)?.limits.initialMaxStreamDataBidirectionalRemote.map { UInt64(clamping: $0) } ?? .max }
@_cdecl("nw_quic_set_initial_max_stream_data_unidirectional") public func finch_nw_quic_set_initial_max_stream_data_unidirectional(_ o: nw_protocol_options_t, _ v: UInt64) { nwQUIC(o)?.limits.initialMaxStreamDataUnidirectional = v == .max ? nil : Int(clamping: v) }
@_cdecl("nw_quic_get_initial_max_stream_data_unidirectional") public func finch_nw_quic_get_initial_max_stream_data_unidirectional(_ o: nw_protocol_options_t) -> UInt64 { nwQUIC(o)?.limits.initialMaxStreamDataUnidirectional.map { UInt64(clamping: $0) } ?? .max }
@_cdecl("nw_quic_set_initial_max_streams_bidirectional") public func finch_nw_quic_set_initial_max_streams_bidirectional(_ o: nw_protocol_options_t, _ v: UInt64) { nwQUIC(o)?.limits.initialMaxStreamsBidirectional = v == .max ? nil : Int(clamping: v) }
@_cdecl("nw_quic_get_initial_max_streams_bidirectional") public func finch_nw_quic_get_initial_max_streams_bidirectional(_ o: nw_protocol_options_t) -> UInt64 { nwQUIC(o)?.limits.initialMaxStreamsBidirectional.map { UInt64(clamping: $0) } ?? .max }
@_cdecl("nw_quic_set_initial_max_streams_unidirectional") public func finch_nw_quic_set_initial_max_streams_unidirectional(_ o: nw_protocol_options_t, _ v: UInt64) { nwQUIC(o)?.limits.initialMaxStreamsUnidirectional = v == .max ? nil : Int(clamping: v) }
@_cdecl("nw_quic_get_initial_max_streams_unidirectional") public func finch_nw_quic_get_initial_max_streams_unidirectional(_ o: nw_protocol_options_t) -> UInt64 { nwQUIC(o)?.limits.initialMaxStreamsUnidirectional.map { UInt64(clamping: $0) } ?? .max }
@_cdecl("nw_quic_set_stream_is_unidirectional") public func finch_nw_quic_set_stream_is_unidirectional(_ o: nw_protocol_options_t, _ v: Bool) { nwQUIC(o)?.direction = v ? .unidirectional : .bidirectional }
@_cdecl("nw_quic_get_stream_is_unidirectional") public func finch_nw_quic_get_stream_is_unidirectional(_ o: nw_protocol_options_t) -> Bool { nwQUIC(o)?.direction == .unidirectional }
@_cdecl("nw_quic_set_stream_is_datagram") public func finch_nw_quic_set_stream_is_datagram(_ o: nw_protocol_options_t, _ v: Bool) { nwQUIC(o)?.isDatagram = v }
@_cdecl("nw_quic_get_stream_is_datagram") public func finch_nw_quic_get_stream_is_datagram(_ o: nw_protocol_options_t) -> Bool { nwQUIC(o)?.isDatagram ?? false }

@_cdecl("nw_quic_get_stream_id") public func finch_nw_quic_get_stream_id(_ m: nw_protocol_metadata_t) -> UInt64 { nwQUICMeta(m)?.streamIdentifier ?? 0 }
@_cdecl("nw_quic_get_stream_type") public func finch_nw_quic_get_stream_type(_ m: nw_protocol_metadata_t) -> UInt8 { nwQUICMeta(m)?.streamType ?? 0 }
@_cdecl("nw_quic_get_stream_application_error") public func finch_nw_quic_get_stream_application_error(_ m: nw_protocol_metadata_t) -> UInt64 { nwQUICMeta(m)?.streamApplicationErrorCode ?? UInt64.max }
@_cdecl("nw_quic_set_stream_application_error") public func finch_nw_quic_set_stream_application_error(_ m: nw_protocol_metadata_t, _ v: UInt64) { nwQUICMeta(m)?.streamApplicationErrorCode = v }
@_cdecl("nw_quic_get_local_max_streams_bidirectional") public func finch_nw_quic_get_local_max_streams_bidirectional(_ m: nw_protocol_metadata_t) -> UInt64 { UInt64(clamping: nwQUICMeta(m)?.localMaxStreamsBidirectional ?? 0) }
@_cdecl("nw_quic_set_local_max_streams_bidirectional") public func finch_nw_quic_set_local_max_streams_bidirectional(_ m: nw_protocol_metadata_t, _ v: UInt64) { nwQUICMeta(m)?.localMaxStreamsBidirectional = Int(clamping: v) }
@_cdecl("nw_quic_get_local_max_streams_unidirectional") public func finch_nw_quic_get_local_max_streams_unidirectional(_ m: nw_protocol_metadata_t) -> UInt64 { UInt64(clamping: nwQUICMeta(m)?.localMaxStreamsUnidirectional ?? 0) }
@_cdecl("nw_quic_set_local_max_streams_unidirectional") public func finch_nw_quic_set_local_max_streams_unidirectional(_ m: nw_protocol_metadata_t, _ v: UInt64) { nwQUICMeta(m)?.localMaxStreamsUnidirectional = Int(clamping: v) }
@_cdecl("nw_quic_get_remote_max_streams_bidirectional") public func finch_nw_quic_get_remote_max_streams_bidirectional(_ m: nw_protocol_metadata_t) -> UInt64 { UInt64(clamping: nwQUICMeta(m)?.remoteMaxStreamsBidirectional ?? 0) }
@_cdecl("nw_quic_get_remote_max_streams_unidirectional") public func finch_nw_quic_get_remote_max_streams_unidirectional(_ m: nw_protocol_metadata_t) -> UInt64 { UInt64(clamping: nwQUICMeta(m)?.remoteMaxStreamsUnidirectional ?? 0) }
@_cdecl("nw_quic_get_remote_idle_timeout") public func finch_nw_quic_get_remote_idle_timeout(_ m: nw_protocol_metadata_t) -> UInt64 { UInt64(clamping: nwQUICMeta(m)?.remoteIdleTimeout ?? 0) }
@_cdecl("nw_quic_get_keepalive_interval") public func finch_nw_quic_get_keepalive_interval(_ m: nw_protocol_metadata_t) -> UInt16 {
    /* (0 is off, UINT16_MAX the default interval) */
    switch nwQUICMeta(m)?.keepAlive {
    case .on?: return UInt16.max
    case let .seconds(seconds)?: return UInt16(clamping: seconds)
    default: return 0
    }
}
@_cdecl("nw_quic_set_keepalive_interval") public func finch_nw_quic_set_keepalive_interval(_ m: nw_protocol_metadata_t, _ v: UInt16) { nwQUICMeta(m)?.keepAlive = v == 0 ? .off : v == UInt16.max ? .on : .seconds(Int(v)) }
@_cdecl("nw_quic_get_stream_usable_datagram_frame_size") public func finch_nw_quic_get_stream_usable_datagram_frame_size(_ m: nw_protocol_metadata_t) -> UInt16 { UInt16(clamping: nwQUICMeta(m)?.usableDatagramFrameSize ?? 0) }
@_cdecl("nw_quic_get_application_error") public func finch_nw_quic_get_application_error(_ m: nw_protocol_metadata_t) -> UInt64 { nwQUICMeta(m)?.applicationError.code ?? UInt64.max }
@_cdecl("nw_quic_get_application_error_reason")
public func finch_nw_quic_get_application_error_reason(_ m: nw_protocol_metadata_t) -> UnsafePointer<CChar>? {
    nwQUICMeta(m).flatMap { $0.strings.pointer("reason", $0.applicationError.reason) }
}
@_cdecl("nw_quic_set_application_error")
public func finch_nw_quic_set_application_error(_ m: nw_protocol_metadata_t, _ error: UInt64, _ reason: UnsafePointer<CChar>?) {
    nwQUICMeta(m)?.applicationError = .init(code: error, reason: nwString(reason))
}

// MARK: - WebSocket

func nwWS(_ o: nw_protocol_options_t) -> NWProtocolWebSocket.Options? { nwOptions(o, NWProtocolWebSocket.Options.self) }
func nwWSMeta(_ m: nw_protocol_metadata_t) -> NWProtocolWebSocket.Metadata? { nwMetadata(m, NWProtocolWebSocket.Metadata.self) }

@_cdecl("nw_protocol_copy_ws_definition")
public func finch_nw_protocol_copy_ws_definition() -> UnsafeMutableRawPointer? { nwRetained(NWConcreteProtocolDefinition(NWProtocolWebSocket.definition)) }
@_cdecl("nw_protocol_metadata_is_ws")
public func finch_nw_protocol_metadata_is_ws(_ m: nw_protocol_metadata_t) -> Bool { nwMetadataIs(m, NWProtocolWebSocket.definition) }
@_cdecl("nw_ws_create_options")
public func finch_nw_ws_create_options(_ version: nw_ws_version_t) -> UnsafeMutableRawPointer? { nwRetained(NWConcreteProtocolOptions(NWProtocolWebSocket.Options())) }
@_cdecl("nw_ws_options_add_additional_header")
public func finch_nw_ws_options_add_additional_header(_ o: nw_protocol_options_t, _ name: UnsafePointer<CChar>, _ value: UnsafePointer<CChar>) {
    nwWS(o)?.headers.append((name: String(cString: name), value: String(cString: value)))
}
@_cdecl("nw_ws_options_add_subprotocol")
public func finch_nw_ws_options_add_subprotocol(_ o: nw_protocol_options_t, _ p: UnsafePointer<CChar>) { nwWS(o)?.subprotocols.append(String(cString: p)) }
@_cdecl("nw_ws_options_set_auto_reply_ping")
public func finch_nw_ws_options_set_auto_reply_ping(_ o: nw_protocol_options_t, _ v: Bool) { nwWS(o)?.autoReplyPing = v }
@_cdecl("nw_ws_options_set_maximum_message_size")
public func finch_nw_ws_options_set_maximum_message_size(_ o: nw_protocol_options_t, _ v: Int) { nwWS(o)?.maximumMessageSize = v }
@_cdecl("nw_ws_options_set_skip_handshake")
public func finch_nw_ws_options_set_skip_handshake(_ o: nw_protocol_options_t, _ v: Bool) { nwWS(o)?.skipHandshake = v }
@_cdecl("nw_ws_options_set_client_request_handler")
public func finch_nw_ws_options_set_client_request_handler(_ o: nw_protocol_options_t, _ q: DispatchQueue,
                                                          _ h: @escaping @convention(block) (nw_ws_request_t) -> nw_ws_response_t) {
    nwWS(o)?.requestHandler = (q, { subprotocols, headers in
        let response = h(NWConcreteWebSocketRequest(subprotocols: subprotocols, headers: headers)) as AnyObject as? NWConcreteWebSocketResponse
        return response?.response ?? .init(status: .reject, subprotocol: nil)
    })
}

@_cdecl("nw_ws_create_metadata")
public func finch_nw_ws_create_metadata(_ opcode: nw_ws_opcode_t) -> UnsafeMutableRawPointer? {
    nwRetained(NWConcreteProtocolMetadata(NWProtocolWebSocket.Metadata(opcode: .init(rawValue: UInt8(truncatingIfNeeded: opcode.rawValue)) ?? .cont)))
}
@_cdecl("nw_ws_metadata_get_opcode")
public func finch_nw_ws_metadata_get_opcode(_ m: nw_protocol_metadata_t) -> nw_ws_opcode_t {
    nwWSMeta(m).map { nw_ws_opcode_t(rawValue: .init($0.opcode.rawValue)) } ?? nw_ws_opcode_invalid
}
@_cdecl("nw_ws_metadata_set_close_code")
public func finch_nw_ws_metadata_set_close_code(_ m: nw_protocol_metadata_t, _ v: nw_ws_close_code_t) { nwWSMeta(m)?.rawCloseCode = UInt16(truncatingIfNeeded: v.rawValue) }
@_cdecl("nw_ws_metadata_get_close_code")
public func finch_nw_ws_metadata_get_close_code(_ m: nw_protocol_metadata_t) -> nw_ws_close_code_t {
    nw_ws_close_code_t(rawValue: .init(nwWSMeta(m)?.rawCloseCode ?? 1005))
}
@_cdecl("nw_ws_metadata_set_pong_handler")
public func finch_nw_ws_metadata_set_pong_handler(_ m: nw_protocol_metadata_t, _ q: DispatchQueue, _ h: @escaping @convention(block) (nw_error_t?) -> Void) {
    nwWSMeta(m)?.pongHandler = (q, { h(nwErrorObject($0)) })
}
@_cdecl("nw_ws_metadata_copy_server_response")
public func finch_nw_ws_metadata_copy_server_response(_ m: nw_protocol_metadata_t) -> UnsafeMutableRawPointer? { nwRetained(nwWSMeta(m)?.serverResponse.map { NWConcreteWebSocketResponse($0) }) }

@objc(NWConcrete_nw_ws_request)
final class NWConcreteWebSocketRequest: NSObject, OS_nw_ws_request {
    let subprotocols: [String]
    let headers: [(name: String, value: String)]
    init(subprotocols: [String], headers: [(name: String, value: String)]) {
        self.subprotocols = subprotocols
        self.headers = headers
        super.init()
    }
}

@objc(NWConcrete_nw_ws_response)
final class NWConcreteWebSocketResponse: NSObject, OS_nw_ws_response {
    var response: NWProtocolWebSocket.Response
    let strings = NWCStrings()
    init(_ response: NWProtocolWebSocket.Response) {
        self.response = response
        super.init()
    }
}

@_cdecl("nw_ws_request_enumerate_subprotocols")
public func finch_nw_ws_request_enumerate_subprotocols(_ r: nw_ws_request_t, _ block: @convention(block) (UnsafePointer<CChar>) -> Bool) -> Bool {
    let list = (r as AnyObject as? NWConcreteWebSocketRequest)?.subprotocols ?? []
    for p in list where !p.withCString({ block($0) }) { return false }
    return !list.isEmpty
}
@_cdecl("nw_ws_request_enumerate_additional_headers")
public func finch_nw_ws_request_enumerate_additional_headers(_ r: nw_ws_request_t,
                                                            _ block: @convention(block) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Bool) -> Bool {
    let list = (r as AnyObject as? NWConcreteWebSocketRequest)?.headers ?? []
    for (n, v) in list where !n.withCString({ np in v.withCString { block(np, $0) } }) { return false }
    return !list.isEmpty
}
@_cdecl("nw_ws_response_create")
public func finch_nw_ws_response_create(_ status: nw_ws_response_status_t, _ subprotocol: UnsafePointer<CChar>?) -> UnsafeMutableRawPointer? {
    nwRetained(NWConcreteWebSocketResponse(.init(status: status == nw_ws_response_status_accept ? .accept : .reject, subprotocol: nwString(subprotocol))))
}
@_cdecl("nw_ws_response_get_status")
public func finch_nw_ws_response_get_status(_ r: nw_ws_response_t) -> nw_ws_response_status_t {
    (r as AnyObject as? NWConcreteWebSocketResponse).map { $0.response.status == .accept ? nw_ws_response_status_accept : nw_ws_response_status_reject } ??
        nw_ws_response_status_invalid
}
@_cdecl("nw_ws_response_get_selected_subprotocol")
public func finch_nw_ws_response_get_selected_subprotocol(_ r: nw_ws_response_t) -> UnsafePointer<CChar>? {
    (r as AnyObject as? NWConcreteWebSocketResponse).flatMap { $0.strings.pointer("subprotocol", $0.response.subprotocol) }
}
@_cdecl("nw_ws_response_add_additional_header")
public func finch_nw_ws_response_add_additional_header(_ r: nw_ws_response_t, _ name: UnsafePointer<CChar>, _ value: UnsafePointer<CChar>) {
    guard let object = r as AnyObject as? NWConcreteWebSocketResponse else { return }
    let headers = (object.response.additionalHeaders ?? []) + [(name: String(cString: name), value: String(cString: value))]
    object.response = .init(status: object.response.status, subprotocol: object.response.subprotocol, additionalHeaders: headers)
}
@_cdecl("nw_ws_response_enumerate_additional_headers")
public func finch_nw_ws_response_enumerate_additional_headers(_ r: nw_ws_response_t,
                                                             _ block: @convention(block) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Bool) -> Bool {
    let list = (r as AnyObject as? NWConcreteWebSocketResponse)?.response.additionalHeaders ?? []
    for (n, v) in list where !n.withCString({ np in v.withCString { block(np, $0) } }) { return false }
    return !list.isEmpty
}

// MARK: - Framers

@objc(NWConcrete_nw_framer)
final class NWConcreteFramer: NSObject, OS_nw_framer {
    let instance: NWProtocolFramer.Instance
    init(_ instance: NWProtocolFramer.Instance) {
        self.instance = instance
        super.init()
    }
}

func nwFramer(_ f: nw_framer_t) -> NWProtocolFramer.Instance? { (f as AnyObject as? NWConcreteFramer)?.instance }
func nwFramerMessage(_ m: nw_framer_message_t) -> NWProtocolFramer.Message? { nwMetadata(m, NWProtocolFramer.Message.self) }
func nwFramerDefinition(_ d: nw_protocol_definition_t) -> NWProtocolFramer.Definition? {
    (d as AnyObject as? NWConcreteProtocolDefinition)?.definition as? NWProtocolFramer.Definition
}

@_cdecl("nw_framer_create_definition")
public func finch_nw_framer_create_definition(_ identifier: UnsafePointer<CChar>, _ flags: UInt32,
                                              _ start: @escaping @convention(block) (nw_framer_t) -> nw_framer_start_result_t) -> UnsafeMutableRawPointer? {
    nwRetained(NWConcreteProtocolDefinition(NWProtocolFramer.Definition(identifier: String(cString: identifier)) {
        start(NWConcreteFramer($0)) == nw_framer_start_result_ready ? .ready : .willMarkReady
    }))
}

@_cdecl("nw_framer_create_options")
public func finch_nw_framer_create_options(_ d: nw_protocol_definition_t) -> UnsafeMutableRawPointer? {
    nwRetained(nwFramerDefinition(d).map { NWConcreteProtocolOptions(NWProtocolFramer.Options(definition: $0)) })
}

@_cdecl("nw_framer_options_set_object_value")
public func finch_nw_framer_options_set_object_value(_ o: nw_protocol_options_t, _ key: UnsafePointer<CChar>, _ value: AnyObject?) {
    nwOptions(o, NWProtocolFramer.Options.self)?[String(cString: key)] = value
}
@_cdecl("nw_framer_options_copy_object_value")
public func finch_nw_framer_options_copy_object_value(_ o: nw_protocol_options_t, _ key: UnsafePointer<CChar>) -> UnsafeMutableRawPointer? {
    nwRetained(nwOptions(o, NWProtocolFramer.Options.self)?[String(cString: key)].map { $0 as AnyObject })
}

@_cdecl("nw_framer_protocol_create_message")
public func finch_nw_framer_protocol_create_message(_ d: nw_protocol_definition_t) -> UnsafeMutableRawPointer? {
    nwRetained(nwFramerDefinition(d).map { NWConcreteProtocolMetadata(NWProtocolFramer.Message(definition: $0)) })
}
@_cdecl("nw_framer_message_create")
public func finch_nw_framer_message_create(_ f: nw_framer_t) -> UnsafeMutableRawPointer? {
    nwRetained(nwFramer(f).map { NWConcreteProtocolMetadata(NWProtocolFramer.Message(instance: $0)) })
}
@_cdecl("nw_protocol_metadata_is_framer_message")
public func finch_nw_protocol_metadata_is_framer_message(_ m: nw_protocol_metadata_t) -> Bool { nwFramerMessage(m) != nil }
@_cdecl("nw_framer_message_set_value")
public func finch_nw_framer_message_set_value(_ m: nw_framer_message_t, _ key: UnsafePointer<CChar>, _ value: UnsafeMutableRawPointer?,
                                              _ dispose: (@convention(block) (UnsafeMutableRawPointer?) -> Void)?) {
    guard let message = nwFramerMessage(m) else { return }
    let k = String(cString: key)
    if let old = message.pointers[k] { old.dispose?(old.value) }
    message.pointers[k] = (value, dispose.map { d in { d($0) } })
}
@_cdecl("nw_framer_message_access_value")
public func finch_nw_framer_message_access_value(_ m: nw_framer_message_t, _ key: UnsafePointer<CChar>,
                                                 _ access: @convention(block) (UnsafeRawPointer?) -> Bool) -> Bool {
    access(nwFramerMessage(m)?.pointers[String(cString: key)]?.value)
}
@_cdecl("nw_framer_message_set_object_value")
public func finch_nw_framer_message_set_object_value(_ m: nw_framer_message_t, _ key: UnsafePointer<CChar>, _ value: AnyObject?) {
    nwFramerMessage(m)?[String(cString: key)] = value
}
@_cdecl("nw_framer_message_copy_object_value")
public func finch_nw_framer_message_copy_object_value(_ m: nw_framer_message_t, _ key: UnsafePointer<CChar>) -> UnsafeMutableRawPointer? {
    nwRetained(nwFramerMessage(m)?[String(cString: key)].map { $0 as AnyObject })
}

@_cdecl("nw_framer_set_input_handler")
public func finch_nw_framer_set_input_handler(_ f: nw_framer_t, _ h: @escaping @convention(block) (nw_framer_t) -> Int) {
    nwFramer(f)?.inputHandler = { h(NWConcreteFramer($0)) }
}
@_cdecl("nw_framer_set_output_handler")
public func finch_nw_framer_set_output_handler(_ f: nw_framer_t, _ h: @escaping @convention(block) (nw_framer_t, nw_framer_message_t, Int, Bool) -> Void) {
    nwFramer(f)?.outputHandler = { h(NWConcreteFramer($0), NWConcreteProtocolMetadata($1), $2, $3) }
}
@_cdecl("nw_framer_set_wakeup_handler")
public func finch_nw_framer_set_wakeup_handler(_ f: nw_framer_t, _ h: @escaping @convention(block) (nw_framer_t) -> Void) {
    nwFramer(f)?.wakeupHandler = { h(NWConcreteFramer($0)) }
}
@_cdecl("nw_framer_set_stop_handler")
public func finch_nw_framer_set_stop_handler(_ f: nw_framer_t, _ h: @escaping @convention(block) (nw_framer_t) -> Bool) {
    nwFramer(f)?.stopHandler = { h(NWConcreteFramer($0)) }
}
@_cdecl("nw_framer_set_cleanup_handler")
public func finch_nw_framer_set_cleanup_handler(_ f: nw_framer_t, _ h: @escaping @convention(block) (nw_framer_t) -> Void) {
    nwFramer(f)?.cleanupHandler = { h(NWConcreteFramer($0)) }
}
@_cdecl("nw_framer_mark_ready")
public func finch_nw_framer_mark_ready(_ f: nw_framer_t) { nwFramer(f)?.markReady() }
@_cdecl("nw_framer_mark_failed_with_error")
public func finch_nw_framer_mark_failed_with_error(_ f: nw_framer_t, _ error: Int32) { nwFramer(f)?.markFailed(error: error == 0 ? nil : networkError(error)) }
@_cdecl("nw_framer_prepend_application_protocol")
public func finch_nw_framer_prepend_application_protocol(_ f: nw_framer_t, _ o: nw_protocol_options_t) -> Bool {
    guard let options = (o as AnyObject as? NWConcreteProtocolOptions)?.options else { return false }
    return (try? nwFramer(f)?.prependApplicationProtocol(options: options)) != nil
}

typealias NWParse = @convention(block) (UnsafeMutablePointer<UInt8>?, Int, Bool) -> Int

/* A framer's parse call: the bytes are its own buffer's if it gave one. */
func nwParse(_ buffer: UnsafeMutablePointer<UInt8>?, _ parse: @escaping NWParse) -> (UnsafeMutableRawBufferPointer?, Bool) -> Int {
    { bytes, complete in
        guard let bytes else { return parse(nil, 0, complete) }
        guard let buffer else { return parse(bytes.baseAddress?.assumingMemoryBound(to: UInt8.self), bytes.count, complete) }
        if !bytes.isEmpty { memcpy(buffer, bytes.baseAddress!, bytes.count) }
        return parse(buffer, bytes.count, complete)
    }
}
@_cdecl("nw_framer_parse_input")
public func finch_nw_framer_parse_input(_ f: nw_framer_t, _ minimum: Int, _ maximum: Int, _ buffer: UnsafeMutablePointer<UInt8>?,
                                        _ parse: @convention(block) (UnsafeMutablePointer<UInt8>?, Int, Bool) -> Int) -> Bool {
    withoutActuallyEscaping(parse) { parse in
        nwFramer(f)?.parseInput(minimumIncompleteLength: minimum, maximumLength: maximum, parse: nwParse(buffer, parse)) ?? false
    }
}
@_cdecl("nw_framer_parse_output")
public func finch_nw_framer_parse_output(_ f: nw_framer_t, _ minimum: Int, _ maximum: Int, _ buffer: UnsafeMutablePointer<UInt8>?,
                                         _ parse: @convention(block) (UnsafeMutablePointer<UInt8>?, Int, Bool) -> Int) -> Bool {
    withoutActuallyEscaping(parse) { parse in
        nwFramer(f)?.parseOutput(minimumIncompleteLength: minimum, maximumLength: maximum, parse: nwParse(buffer, parse)) ?? false
    }
}
@_cdecl("nw_framer_deliver_input")
public func finch_nw_framer_deliver_input(_ f: nw_framer_t, _ buffer: UnsafePointer<UInt8>, _ length: Int, _ m: nw_framer_message_t, _ complete: Bool) {
    guard let message = nwFramerMessage(m) else { return }
    nwFramer(f)?.deliverInput(data: Data(bytes: buffer, count: length), message: message, isComplete: complete)
}
@_cdecl("nw_framer_deliver_input_no_copy")
public func finch_nw_framer_deliver_input_no_copy(_ f: nw_framer_t, _ length: Int, _ m: nw_framer_message_t, _ complete: Bool) -> Bool {
    guard let message = nwFramerMessage(m) else { return false }
    return nwFramer(f)?.deliverInputNoCopy(length: length, message: message, isComplete: complete) ?? false
}
@_cdecl("nw_framer_pass_through_input")
public func finch_nw_framer_pass_through_input(_ f: nw_framer_t) { nwFramer(f)?.passThroughInput() }
@_cdecl("nw_framer_pass_through_output")
public func finch_nw_framer_pass_through_output(_ f: nw_framer_t) { nwFramer(f)?.passThroughOutput() }
@_cdecl("nw_framer_write_output")
public func finch_nw_framer_write_output(_ f: nw_framer_t, _ buffer: UnsafePointer<UInt8>, _ length: Int) {
    nwFramer(f)?.writeOutput(data: Data(bytes: buffer, count: length))
}
@_cdecl("nw_framer_write_output_data")
public func finch_nw_framer_write_output_data(_ f: nw_framer_t, _ data: __DispatchData) { nwFramer(f)?.writeOutput(discontiguousData: data as DispatchData) }
@_cdecl("nw_framer_write_output_no_copy")
public func finch_nw_framer_write_output_no_copy(_ f: nw_framer_t, _ length: Int) -> Bool {
    (try? nwFramer(f)?.writeOutputNoCopy(length: length)) != nil
}
@_cdecl("nw_framer_schedule_wakeup")
public func finch_nw_framer_schedule_wakeup(_ f: nw_framer_t, _ milliseconds: UInt64) {
    nwFramer(f)?.scheduleWakeup(wakeupTime: milliseconds == UInt64.max ? .forever : .milliseconds(milliseconds))
}
@_cdecl("nw_framer_async")
public func finch_nw_framer_async(_ f: nw_framer_t, _ block: @escaping @convention(block) () -> Void) { nwFramer(f)?.async { block() } }
@_cdecl("nw_framer_copy_remote_endpoint")
public func finch_nw_framer_copy_remote_endpoint(_ f: nw_framer_t) -> UnsafeMutableRawPointer? { nwRetained(nwFramer(f)?.remote.map { NWConcreteEndpoint($0) }) }
@_cdecl("nw_framer_copy_local_endpoint")
public func finch_nw_framer_copy_local_endpoint(_ f: nw_framer_t) -> UnsafeMutableRawPointer? { nwRetained(nwFramer(f)?.local.map { NWConcreteEndpoint($0) }) }
@_cdecl("nw_framer_copy_parameters")
public func finch_nw_framer_copy_parameters(_ f: nw_framer_t) -> UnsafeMutableRawPointer? { nwRetained(nwFramer(f)?.parameters.map { NWConcreteParameters($0) }) }
@_cdecl("nw_framer_copy_options")
public func finch_nw_framer_copy_options(_ f: nw_framer_t) -> UnsafeMutableRawPointer? {
    nwRetained(nwFramer(f).map { NWConcreteProtocolOptions($0.options) })
}
