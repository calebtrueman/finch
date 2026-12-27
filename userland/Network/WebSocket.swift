// SPDX-License-Identifier: MIT OR Apache-2.0
// WebSocket (RFC 6455), client and server: the options, metadata and handshake apps see,
// and the layer that frames a connection's messages.
import CommonCrypto
import Darwin
import Dispatch
import Foundation
import Security

public class NWProtocolWebSocket: NWProtocol, @unchecked Sendable {
    public static let definition = NWProtocolDefinition(name: "WebSocket")

    public enum Version: Sendable { case version13 }
    public enum Opcode: UInt8, Sendable {
        case cont = 0
        case text = 1
        case binary = 2
        case close = 8
        case ping = 9
        case pong = 10
    }

    public enum CloseCode: Equatable, Sendable {
        public enum Defined: UInt16, Sendable {
            case normalClosure = 1000
            case goingAway = 1001
            case protocolError = 1002
            case unsupportedData = 1003
            case noStatusReceived = 1005
            case abnormalClosure = 1006
            case invalidFramePayloadData = 1007
            case policyViolation = 1008
            case messageTooBig = 1009
            case mandatoryExtension = 1010
            case internalServerError = 1011
            case tlsHandshake = 1015
        }
        case protocolCode(Defined)
        case applicationCode(UInt16)
        case privateCode(UInt16)

        public init(rawValue: UInt16) throws {
            switch rawValue {
            case 3000...3999: self = .applicationCode(rawValue)
            case 4000...4999: self = .privateCode(rawValue)
            default:
                guard let code = Defined(rawValue: rawValue) else { throw networkError(EINVAL) }
                self = .protocolCode(code)
            }
        }
        var rawCode: UInt16 {
            switch self {
            case let .protocolCode(code): return code.rawValue
            case let .applicationCode(code), let .privateCode(code): return code
            }
        }
    }

    public class Options: NWProtocolOptions, @unchecked Sendable {
        public var autoReplyPing = false
        public var maximumMessageSize = 0
        public var skipHandshake = false
        var headers: [(name: String, value: String)] = []
        var subprotocols: [String] = []
        var requestHandler: (queue: DispatchQueue, handler: ([String], [(name: String, value: String)]) -> Response)?

        public init(_ version: Version = .version13) { super.init() }
        public func setAdditionalHeaders(_ headers: [(name: String, value: String)]) { self.headers = headers }
        public func setSubprotocols(_ subprotocols: [String]) { self.subprotocols = subprotocols }
        @preconcurrency
        public func setClientRequestHandler(_ queue: DispatchQueue,
                                            handler: @escaping @Sendable (_ subprotocols: [String], _ additionalHeaders: [(name: String, value: String)]) -> Response) {
            requestHandler = (queue, handler)
        }
        override var protocolDefinition: NWProtocolDefinition? { NWProtocolWebSocket.definition }
    }

    public class Metadata: NWProtocolMetadata, @unchecked Sendable {
        public final let opcode: Opcode
        var rawCloseCode: UInt16 = 1005
        var pongHandler: (queue: DispatchQueue, handler: (NWError?) -> Void)?
        var serverResponse: Response?

        public init(opcode: Opcode) {
            self.opcode = opcode
            super.init(definition: NWProtocolWebSocket.definition)
        }
        /* (as Apple's: a ping that was never sent is answered so when it goes) */
        deinit {
            if let pongHandler { pongHandler.queue.async { pongHandler.handler(networkError(ECANCELED)) } }
        }
        public var closeCode: CloseCode {
            get { (try? CloseCode(rawValue: rawCloseCode)) ?? .protocolCode(.noStatusReceived) }
            set { rawCloseCode = newValue.rawCode }
        }
        @preconcurrency
        public func setPongHandler(_ queue: DispatchQueue, handler: @escaping @Sendable (NWError?) -> Void) { pongHandler = (queue, handler) }
        public var selectedSubprotocol: String? { serverResponse?.subprotocol }
        public var additionalServerHeaders: [(String, String)]? { serverResponse?.additionalHeaders?.map { ($0.name, $0.value) } }
    }

    public struct Response: Sendable {
        public enum Status: Sendable { case accept, reject }
        public let status: Status
        public let subprotocol: String?
        public let additionalHeaders: [(name: String, value: String)]?
        public init(status: Status, subprotocol: String?, additionalHeaders: [(name: String, value: String)]? = nil) {
            self.status = status
            self.subprotocol = subprotocol
            self.additionalHeaders = additionalHeaders
        }
    }
}

// MARK: - The layer

final class WebSocketLayer: ProtocolLayer {
    private typealias Metadata = NWProtocolWebSocket.Metadata

    private let options: NWProtocolWebSocket.Options
    private let handshake = NWProtocolWebSocket.Metadata(opcode: .cont)
    private var input = Data()
    private var key = ""
    private var isAnswering = false
    private var isRejected = false
    private var isFinished = false
    private var inputEnded = false

    private var messageContext: NWConnection.ContentContext?    // the data message being received
    private var messageLength = 0
    private var text: TextValidator?
    private var sendingFragments = false
    private var closeSent = false, closeReceived = false
    private var pings: [(payload: Data, queue: DispatchQueue, handler: (NWError?) -> Void)] = []

    private static let headLimit = 64 * 1024

    init(core: ConnectionCore, options: NWProtocolWebSocket.Options) {
        self.options = options
        super.init(core: core, name: "WebSocket")
    }

    override var deliversMessages: Bool { true }
    override var metadata: NWProtocolMetadata? { handshake }

    // MARK: Handshake

    override func start() {
        if options.skipHandshake { return markReady() }
        if core.isServer { return }
        /* (as Apple's: the request's host and path come from a URL endpoint) */
        guard case let .url(url) = core.endpoint, let host = url.host else { return core.fail(networkError(ECONNABORTED)) }
        var random = [UInt8](repeating: 0, count: 16)
        arc4random_buf(&random, random.count)
        key = Data(random).base64EncodedString()
        var target = url.path(percentEncoded: true)
        if !target.hasPrefix("/") { target = "/" + target }
        if let query = url.query(percentEncoded: true) { target += "?" + query }
        var head = "GET \(target) HTTP/1.1\r\nHost: \(host.contains(":") ? "[\(host)]" : host)\r\nUpgrade: WebSocket\r\nConnection: Upgrade\r\n" +
            "Sec-WebSocket-Key: \(key)\r\nSec-WebSocket-Version: 13\r\n"
        if !options.subprotocols.isEmpty { head += "Sec-WebSocket-Protocol: \(options.subprotocols.joined(separator: ","))\r\n" }
        for (name, value) in options.headers { head += "\(name): \(value)\r\n" }
        core.write(Data((head + "\r\n").utf8), complete: true, from: self)
    }

    private static func accept(for key: String) -> String {
        let bytes = Array((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        _ = CC_SHA1(bytes, CC_LONG(bytes.count), &digest)
        return Data(digest).base64EncodedString()
    }

    /* The start line and headers, once the blank line has come. */
    private func takeHead() -> (line: String, headers: [(name: String, value: String)])? {
        guard let end = input.range(of: Data("\r\n\r\n".utf8)) else {
            if input.count > Self.headLimit { failHandshake(ECONNABORTED) }
            return nil
        }
        let head = String(decoding: input[..<end.lowerBound], as: UTF8.self)
        input = Data(input[end.upperBound...])
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst()
        return (first, lines.compactMap { line in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            return (String(line[..<colon]), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        })
    }

    private func failHandshake(_ code: Int32) { core.fail(networkError(code)) }

    private static let handshakeHeaders: Set<String> = ["upgrade", "connection"]
    private static func additional(_ headers: [(name: String, value: String)]) -> [(name: String, value: String)] {
        headers.filter { !handshakeHeaders.contains($0.name.lowercased()) && !$0.name.lowercased().hasPrefix("sec-websocket-") }
    }

    private func continueHandshake() {
        guard !isAnswering, let (line, headers) = takeHead() else { return }
        func value(_ name: String) -> String? { headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value }
        let upgrades = value("Upgrade")?.lowercased() == "websocket" && value("Connection")?.lowercased().contains("upgrade") == true
        if core.isServer {
            guard line.contains(" HTTP/1."), upgrades else { return failHandshake(ECONNABORTED) }
            guard let clientKey = value("Sec-WebSocket-Key") else { return failHandshake(EFAULT) }
            let offered = headers.filter { $0.name.caseInsensitiveCompare("Sec-WebSocket-Protocol") == .orderedSame }
                .flatMap { $0.value.components(separatedBy: ",") }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard let request = options.requestHandler else {
                return answer(.init(status: .accept, subprotocol: nil), key: clientKey)
            }
            isAnswering = true
            let additional = Self.additional(headers), queue = core.queue
            request.queue.async { [weak self] in
                let response = request.handler(offered, additional)
                queue.async {
                    guard let self, !self.isFinished else { return }
                    self.isAnswering = false
                    self.answer(response, key: clientKey)
                    self.core.settle()
                }
            }
            return
        }
        let status = line.split(separator: " ", maxSplits: 2)
        guard status.count >= 2, status[0].hasPrefix("HTTP/1.1"), status[1] == "101", upgrades,
              value("Sec-WebSocket-Accept") == Self.accept(for: key) else { return failHandshake(ECONNABORTED) }
        let subprotocol = value("Sec-WebSocket-Protocol")
        if let subprotocol, !options.subprotocols.contains(subprotocol) { return failHandshake(ECONNABORTED) }
        handshake.serverResponse = .init(status: .accept, subprotocol: subprotocol, additionalHeaders: Self.additional(headers))
        markReady()
        parse()
    }

    private func answer(_ response: NWProtocolWebSocket.Response, key clientKey: String) {
        var head: String
        if response.status == .accept {
            head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: WebSocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(Self.accept(for: clientKey))\r\n"
            if let subprotocol = response.subprotocol { head += "Sec-WebSocket-Protocol: \(subprotocol)\r\n" }
        } else {
            head = "HTTP/1.1 400 Bad Request\r\n"
            isRejected = true
        }
        for (name, value) in response.additionalHeaders ?? [] where !isRejected { head += "\(name): \(value)\r\n" }
        core.write(Data((head + "\r\n").utf8), complete: true, from: self)
        handshake.serverResponse = response
        markReady()
        parse()
    }

    // MARK: Receiving

    override func receive(_ data: Data, complete: Bool) {
        input.append(data)
        if isReady { parse() } else { continueHandshake() }
    }

    override func receiveEnd() {
        inputEnded = true
        if !isReady {
            /* (as Apple's: a client goes on preparing, until the app gives up) */
            if core.isServer { failHandshake(ECONNABORTED) }
            return
        }
        core.deliverEnd(from: self)
    }

    /* An error of the peer's: tell it why, then fail. */
    private func reject(_ code: UInt16, _ error: Int32) {
        if !closeSent {
            closeSent = true
            writeFrame(.close, Data([UInt8(code >> 8), UInt8(code & 255)]), isFinal: true)
        }
        core.fail(networkError(error))
    }

    private func parse() {
        while !isFinished, !isRejected, input.count >= 2 {
            let start = input.startIndex
            let first = input[start], second = input[start + 1]
            var headerLength = 2
            var length = Int(second & 0x7f)
            if length == 126 {
                guard input.count >= 4 else { return }
                length = Int(input[start + 2]) << 8 | Int(input[start + 3])
                headerLength = 4
            } else if length == 127 {
                guard input.count >= 10 else { return }
                let long = input[(start + 2)..<(start + 10)].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                guard let value = Int(exactly: long), value < Int.max / 2 else { return reject(1002, EPROTO) }
                length = value
                headerLength = 10
            }
            let isMasked = second & 0x80 != 0, isFinal = first & 0x80 != 0
            guard first & 0x70 == 0, isMasked == core.isServer, let opcode = NWProtocolWebSocket.Opcode(rawValue: first & 0x0f) else {
                return reject(1002, EPROTO)
            }
            let isControl = opcode.rawValue >= 8
            if isControl ? (!isFinal || length > 125) : (opcode == .cont) != (messageContext != nil) { return reject(1002, EPROTO) }
            if !isControl, options.maximumMessageSize > 0, messageLength + length > options.maximumMessageSize { return reject(1009, EMSGSIZE) }
            if isMasked { headerLength += 4 }
            guard input.count - headerLength >= length else { return }
            var payload = Data(input[(start + headerLength)..<(start + headerLength + length)])
            if isMasked { Self.mask(&payload, with: Array(input[(start + headerLength - 4)..<(start + headerLength)])) }
            input = input.count == headerLength + length ? Data() : input.dropFirst(headerLength + length)
            if isControl { control(opcode, payload) } else { content(opcode, payload, isFinal: isFinal) }
        }
    }

    private static func mask(_ data: inout Data, with key: [UInt8]) {
        data.withUnsafeMutableBytes { bytes in for index in 0..<bytes.count { bytes[index] ^= key[index & 3] } }
    }

    private func context(_ metadata: NWProtocolWebSocket.Metadata) -> NWConnection.ContentContext {
        .init(identifier: "WebSocket", priority: 0, isFinal: false, metadata: [metadata])
    }

    private func content(_ opcode: NWProtocolWebSocket.Opcode, _ payload: Data, isFinal: Bool) {
        if opcode == .text { text = TextValidator() }
        if text?.accept(payload, isLast: isFinal) == false { return reject(1002, EPROTO) }
        let context = messageContext ?? self.context(Metadata(opcode: opcode))
        messageLength += payload.count
        core.deliver(payload, context: context, complete: isFinal, from: self)
        messageContext = isFinal ? nil : context
        if isFinal {
            messageLength = 0
            text = nil
        }
    }

    private func control(_ opcode: NWProtocolWebSocket.Opcode, _ payload: Data) {
        let metadata = Metadata(opcode: opcode)
        switch opcode {
        case .ping:
            if options.autoReplyPing && !closeSent { writeFrame(.pong, payload, isFinal: true) }
            /* (as Apple's: one inside a fragmented message is answered but not shown) */
            if messageContext == nil { core.deliver(payload, context: context(metadata), complete: true, from: self) }
        case .pong:
            if let index = pings.firstIndex(where: { $0.payload == payload }) {
                let ping = pings.remove(at: index)
                ping.queue.async { ping.handler(nil) }
            }
            if messageContext == nil { core.deliver(payload, context: context(metadata), complete: true, from: self) }
        default:
            if payload.count == 1 { return reject(1002, EPROTO) }
            let code = payload.count >= 2 ? UInt16(payload[0]) << 8 | UInt16(payload[1]) : 1005
            let isValid = payload.isEmpty || (code != 1005 && code != 1006 && code != 1015 && (try? NWProtocolWebSocket.CloseCode(rawValue: code)) != nil)
            if isValid {
                metadata.rawCloseCode = code
                closeReceived = true
                if !closeSent { writeFrame(.close, payload, isFinal: true) }
                closeSent = true
            }
            core.deliver(isValid ? Data(payload.dropFirst(2)) : payload, context: context(metadata), complete: true, from: self)
            core.settle()
            core.fail(networkError(isValid ? ENOTCONN : EINVAL))
        }
    }

    // MARK: Sending

    private func writeFrame(_ opcode: NWProtocolWebSocket.Opcode, _ payload: Data, isFinal: Bool) {
        var frame = Data(capacity: payload.count + 14)
        frame.append(opcode.rawValue | (isFinal ? 0x80 : 0))
        let maskBit: UInt8 = core.isServer ? 0 : 0x80
        switch payload.count {
        case ..<126: frame.append(maskBit | UInt8(payload.count))
        case ..<65_536:
            frame.append(maskBit | 126)
            frame.append(contentsOf: [UInt8(payload.count >> 8), UInt8(payload.count & 255)])
        default:
            frame.append(maskBit | 127)
            withUnsafeBytes(of: UInt64(payload.count).bigEndian) { frame.append(contentsOf: $0) }
        }
        if core.isServer {
            frame.append(payload)
        } else {
            var key = [UInt8](repeating: 0, count: 4)
            arc4random_buf(&key, 4)
            frame.append(contentsOf: key)
            var masked = payload
            Self.mask(&masked, with: key)
            frame.append(masked)
        }
        core.write(frame, complete: true, from: self)
    }

    override func send(_ data: Data, context: NWConnection.ContentContext, complete: Bool) throws {
        /* (as Apple's: what a message is comes from its metadata) */
        guard let metadata = context.protocolMetadata.lazy.compactMap({ $0 as? NWProtocolWebSocket.Metadata }).first else { throw networkError(EIO) }
        switch metadata.opcode {
        case .ping, .pong:
            guard data.count <= 125 else { throw networkError(EPROTO) }
            if metadata.opcode == .ping, let handler = metadata.pongHandler {
                metadata.pongHandler = nil
                pings.append((data, handler.queue, handler.handler))
            }
            writeFrame(metadata.opcode, data, isFinal: true)
        case .close:
            guard data.count != 1, data.count <= 123 else { throw networkError(EPROTO) }
            let code = metadata.rawCloseCode
            closeSent = true
            writeFrame(.close, code == 1005 ? Data() : Data([UInt8(code >> 8), UInt8(code & 255)]) + data, isFinal: true)
        case .cont, .text, .binary:
            guard metadata.opcode != .cont || sendingFragments else { throw networkError(EPROTO) }
            if data.isEmpty && !complete { return }
            writeFrame(sendingFragments ? .cont : metadata.opcode, data, isFinal: complete)
            sendingFragments = !complete
        }
    }

    override func finish(_ error: NWError?) {
        isFinished = true
        /* (as Apple's: after a close from the peer they hear nothing) */
        if !closeReceived { abandonPings() }
    }
    private func abandonPings() {
        let unanswered = pings
        pings = []
        unanswered.forEach { ping in ping.queue.async { ping.handler(networkError(ECONNABORTED)) } }
    }
}

/* UTF-8 checked a piece at a time: a character may be split between two frames. */
struct TextValidator {
    private var carried = Data()

    mutating func accept(_ data: Data, isLast: Bool) -> Bool {
        let whole = carried.isEmpty ? data : carried + data
        var end = whole.endIndex
        if !isLast {
            /* (keep back a character whose first byte promises more than has come) */
            for back in 1...3 where whole.count >= back {
                let byte = whole[whole.endIndex - back]
                if byte & 0xc0 == 0x80 { continue }
                if (byte >= 0xc0 ? (byte >= 0xf0 ? 4 : byte >= 0xe0 ? 3 : 2) : 1) > back { end = whole.endIndex - back }
                break
            }
        }
        carried = Data(whole[end...])
        return String(validating: whole[..<end], as: UTF8.self) != nil
    }
}
