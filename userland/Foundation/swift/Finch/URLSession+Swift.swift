// SPDX-License-Identifier: MIT OR Apache-2.0
// URLSession's Swift additions: WebSocket messages as an enum, a transaction's ports and
// TLS parameters as Swift's types, and two resource values of files in iCloud.

public import Security

@available(macOS 10.15, iOS 13.0, watchOS 6.0, tvOS 13.0, *)
extension URLSessionWebSocketTask {
    public enum Message: Sendable {
        case data(Data)
        case string(String)

        fileprivate init(_ message: __NSURLSessionWebSocketMessage) {
            switch message.type {
            case .data: self = .data(message.data ?? Data())
            default: self = .string(message.string ?? "")
            }
        }

        fileprivate var object: __NSURLSessionWebSocketMessage {
            switch self {
            case .data(let data): return __NSURLSessionWebSocketMessage(data: data)
            case .string(let string): return __NSURLSessionWebSocketMessage(string: string)
            }
        }
    }

    @preconcurrency
    public func send(_ message: Message, completionHandler: @escaping @Sendable (Error?) -> Void) {
        __send(message.object, completionHandler: completionHandler)
    }

    @preconcurrency
    public func receive(completionHandler: @escaping @Sendable (Result<Message, Error>) -> Void) {
        __receiveMessage { message, error in
            if let message {
                completionHandler(.success(Message(message)))
            } else {
                completionHandler(.failure(error ?? URLError(.unknown)))
            }
        }
    }
}

@available(macOS 10.15, iOS 13.0, watchOS 6.0, tvOS 13.0, *)
extension URLSessionTaskTransactionMetrics {
    public var localPort: Int? { __localPort?.intValue }
    public var remotePort: Int? { __remotePort?.intValue }
    public var negotiatedTLSProtocolVersion: tls_protocol_version_t? {
        __negotiatedTLSProtocolVersion.flatMap { tls_protocol_version_t(rawValue: $0.uint16Value) }
    }
    public var negotiatedTLSCipherSuite: tls_ciphersuite_t? {
        __negotiatedTLSCipherSuite.flatMap { tls_ciphersuite_t(rawValue: $0.uint16Value) }
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension URLResourceValues {
    public var ubiquitousItemSupportedSyncControls: NSFileManagerSupportedSyncControls? {
        (allValues[.ubiquitousItemSupportedSyncControlsKey] as? NSNumber).map { .init(rawValue: $0.uintValue) }
    }
    public var ubiquitousItemIsSyncPaused: Bool? {
        allValues[.ubiquitousItemIsSyncPausedKey] as? Bool
    }
}
