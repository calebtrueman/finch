// SPDX-License-Identifier: MIT OR Apache-2.0
// Ethernet channels: frames of one EtherType on one interface. Finch has no kernel channel
// for them, so a channel that's started fails with EOPNOTSUPP.
import Darwin
import Dispatch
import Foundation

final public class NWEthernetChannel: CustomDebugStringConvertible, @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case setup
        case waiting(NWError)
        case preparing
        case ready
        case failed(NWError)
        case cancelled
    }

    public struct EthernetAddress: Hashable, CustomDebugStringConvertible, Sendable {
        public let rawValue: Data
        public init?(_ rawValue: Data) {
            guard rawValue.count == 6 else { return nil }
            self.rawValue = rawValue
        }
        /* Six hexadecimal bytes with colons between them. */
        public init?(_ string: String) {
            let parts = string.split(separator: ":", omittingEmptySubsequences: false)
            let bytes = parts.compactMap { $0.count <= 2 && !$0.hasPrefix("+") ? UInt8($0, radix: 16) : nil }
            guard parts.count == 6, bytes.count == 6 else { return nil }
            rawValue = Data(bytes)
        }
        public var debugDescription: String { rawValue.map { String(format: "%02X", $0) }.joined(separator: ":") }
    }

    public let etherType: UInt16
    public let interface: NWInterface
    let parameters: NWParameters?
    private let lock = NSLock()
    private var _state: State = .setup
    private var _queue: DispatchQueue?
    private var _stateHandler: (@Sendable (State) -> Void)?
    private var _receiveHandler: (@Sendable (Data, UInt16, EthernetAddress, EthernetAddress) -> Void)?

    public init(on interface: NWInterface, etherType: UInt16) {
        self.interface = interface
        self.etherType = etherType
        parameters = nil
    }
    public init(on interface: NWInterface, etherType: UInt16, parameters: NWParameters) {
        self.interface = interface
        self.etherType = etherType
        self.parameters = parameters
    }

    public var debugDescription: String { "NWEthernetChannel(\(interface.name), \(String(format: "0x%04x", etherType)), \(state))" }
    public var state: State { lock.withLock { _state } }
    public var queue: DispatchQueue? { lock.withLock { _queue } }
    public var maximumPayloadSize: Int { 1500 }

    @preconcurrency
    public var stateUpdateHandler: (@Sendable (_ state: State) -> Void)? {
        get { lock.withLock { _stateHandler } }
        set { lock.withLock { _stateHandler = newValue } }
    }
    @preconcurrency
    public var receiveHandler: (@Sendable (_ content: Data, _ vlanTag: UInt16, _ localAddress: EthernetAddress, _ remoteAddress: EthernetAddress) -> Void)? {
        get { lock.withLock { _receiveHandler } }
        set { lock.withLock { _receiveHandler = newValue } }
    }

    private func set(_ state: State) {
        let (handler, queue) = lock.withLock { () -> ((@Sendable (State) -> Void)?, DispatchQueue?) in
            guard _state != .cancelled else { return (nil, nil) }
            _state = state
            return (_stateHandler, _queue)
        }
        if let handler { queue?.async { handler(state) } }
    }

    public func start(queue: DispatchQueue) {
        let starts = lock.withLock { () -> Bool in
            guard _queue == nil else { return false }
            _queue = queue
            return true
        }
        if starts { set(.failed(networkError(EOPNOTSUPP))) }
    }
    public func cancel() { set(.cancelled) }

    @preconcurrency
    public func send(content: Data, to remoteAddress: EthernetAddress, vlanTag: UInt16, completion: @escaping @Sendable (_ error: NWError?) -> Void) {
        (queue ?? .global()).async { completion(networkError(ENOTCONN)) }
    }
}
