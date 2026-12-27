// SPDX-License-Identifier: MIT OR Apache-2.0
// NetworkBrowser and Bonjour for structured concurrency, over NWBrowser.
import Darwin
import Dispatch
import Foundation

public protocol BrowserProvider: Sendable {
    associatedtype Endpoint: Connectable
}

public struct Bonjour: BrowserProvider {
    public struct Endpoint: Equatable, Identifiable, Sendable, Connectable, EndpointProvider, CustomStringConvertible {
        public typealias ID = String
        public let result: NWBrowser.Result
        public let txtRecord: NWTXTRecord
        public let name: String
        public let type: String
        public let domain: String

        public var id: String { nwEndpoint.debugDescription }
        public var nwEndpoint: NWEndpoint { result.endpoint }
        public var description: String { nwEndpoint.debugDescription }

        init?(_ result: NWBrowser.Result) {
            guard case let .service(name, type, domain, _) = result.endpoint else { return nil }
            self.result = result
            self.name = name
            self.type = type
            self.domain = domain
            if case let .bonjour(record) = result.metadata { txtRecord = record } else { txtRecord = NWTXTRecord() }
        }
    }
    let descriptor: NWBrowser.Descriptor
}
extension BrowserProvider where Self == Bonjour {
    public static func bonjour(_ type: String, domain: String? = nil, includeTxtRecord: Bool = false) -> Bonjour {
        Bonjour(descriptor: includeTxtRecord ? .bonjourWithTXTRecord(type: type, domain: domain) : .bonjour(type: type, domain: domain))
    }
}

final public class NetworkBrowser<Provider>: @unchecked Sendable, CustomDebugStringConvertible where Provider: BrowserProvider {
    public enum State: Equatable, Sendable {
        case setup
        case ready
        case failed(NWError)
        case cancelled
        case waiting(NWError)

        init(_ state: NWBrowser.State) {
            switch state {
            case .setup: self = .setup
            case .ready: self = .ready
            case let .failed(error): self = .failed(error)
            case .cancelled: self = .cancelled
            case let .waiting(error): self = .waiting(error)
            }
        }
    }
    public typealias StateUpdateHandler = @isolated(any) @Sendable (NetworkBrowser<Provider>, NetworkBrowser<Provider>.State) -> Void
    public enum RunResult<T> {
        case finish(T)
        case `continue`
    }

    /* (nil for a provider an app made up, which nothing says how to browse) */
    private let browser: NWBrowser?
    private let handlers = HandlerQueue()
    private let lock = NSLock()
    private var stateHandler: StateUpdateHandler?
    private var hasRun = false

    public init(for provider: Provider, using parameters: NWParameters? = nil) {
        browser = (provider as? Bonjour).map { NWBrowser(for: $0.descriptor, using: parameters ?? NWParameters()) }
    }
    deinit { browser?.cancel() }
    public var debugDescription: String { browser?.debugDescription ?? "\(Provider.self)" }

    @discardableResult
    public func onStateUpdate(@_inheritActorContext _ handler: @escaping @isolated(any) @Sendable (NetworkBrowser<Provider>, NetworkBrowser<Provider>.State) -> Void) -> Self {
        lock.withLock { stateHandler = handler }
        return self
    }

    public func run(@_inheritActorContext _ handler: @escaping @isolated(any) @Sendable ([Provider.Endpoint]) async throws -> Void) async throws {
        _ = try await browse { endpoints -> RunResult<Void> in
            try await handler(endpoints)
            return .continue
        }
    }
    public func run<Return>(@_inheritActorContext _ handler: @escaping @isolated(any) @Sendable ([Provider.Endpoint]) async throws -> NetworkBrowser<Provider>.RunResult<Return>) async throws -> Return {
        guard let result = try await browse(handler) else { throw networkError(ECANCELED) }
        return result
    }

    /* Hands over everything found each time that changes; nil if the task was cancelled. */
    private func browse<Return>(_ handler: @escaping @isolated(any) @Sendable ([Provider.Endpoint]) async throws -> RunResult<Return>) async throws -> Return? {
        guard let browser else { throw networkError(EOPNOTSUPP) }
        let isFirst = lock.withLock { () -> Bool in
            defer { hasRun = true }
            return !hasRun
        }
        guard isFirst else { throw networkError(ECANCELED) }
        let (changes, arrivals) = AsyncThrowingStream<Set<NWBrowser.Result>, any Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        browser.browseResultsChangedHandler = { results, _ in arrivals.yield(results) }
        browser.stateUpdateHandler = { [weak self] state in
            if let self, let update = self.lock.withLock({ self.stateHandler }) {
                self.handlers.add { [weak self] in if let self { await update(self, State(state)) } }
            }
            if case let .failed(error) = state { arrivals.finish(throwing: error) }
            if case .cancelled = state { arrivals.finish() }
        }
        browser.start(queue: DispatchQueue(label: "com.finch.network.browser"))
        defer {
            browser.stateUpdateHandler = nil
            browser.browseResultsChangedHandler = nil
            browser.cancel()
        }
        for try await results in changes {
            let endpoints = results.compactMap { Bonjour.Endpoint($0) }.sorted { $0.id < $1.id }.compactMap { $0 as? Provider.Endpoint }
            if case let .finish(value) = try await handler(endpoints) { return value }
        }
        return nil
    }
}

// MARK: - TXT records as Swift values

/* Reads a flat Decodable from a TXT record: each property from the entry with its name. */
public struct TXTRecordDecoder: Sendable {
    public init() {}
    public func decode<T>(_ type: T.Type, from txtRecord: NWTXTRecord) throws -> T where T: Decodable {
        try T(from: RecordDecoder(record: txtRecord))
    }
}

struct MissingRequiredKey: Error { let key: String }
struct FailedConvertion: Error { let key: String }

private struct RecordDecoder: Decoder {
    let record: NWTXTRecord
    var codingPath: [any CodingKey] { [] }
    var userInfo: [CodingUserInfoKey: Any] { [:] }
    func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> { .init(Entries<Key>(decoder: self)) }
    private var notFlat: DecodingError {
        .typeMismatch(NWTXTRecord.self, .init(codingPath: [], debugDescription: "A TXT record holds only keys with values"))
    }
    func unkeyedContainer() throws -> any UnkeyedDecodingContainer { throw notFlat }
    func singleValueContainer() throws -> any SingleValueDecodingContainer { throw notFlat }

    struct Entries<Key: CodingKey>: KeyedDecodingContainerProtocol {
        let decoder: RecordDecoder
        var record: NWTXTRecord { decoder.record }
        var codingPath: [any CodingKey] { [] }
        var allKeys: [Key] { record.entries.keys.sorted().compactMap { Key(stringValue: $0) } }
        func contains(_ key: Key) -> Bool { record.getEntry(for: key.stringValue) != nil }
        func decodeNil(forKey key: Key) throws -> Bool { record.getEntry(for: key.stringValue)?.data == nil }

        private func text(_ key: Key) throws -> String {
            guard contains(key) else { throw MissingRequiredKey(key: key.stringValue) }
            guard let value = record[key.stringValue] else { throw FailedConvertion(key: key.stringValue) }
            return value
        }
        private func value<T: LosslessStringConvertible>(_ key: Key) throws -> T {
            guard let value = T(try text(key)) else { throw FailedConvertion(key: key.stringValue) }
            return value
        }
        func decode(_ type: Bool.Type, forKey key: Key) throws -> Bool {
            switch try text(key).lowercased() {
            case "1", "true": return true
            case "0", "false": return false
            default: throw FailedConvertion(key: key.stringValue)
            }
        }
        func decode(_ type: String.Type, forKey key: Key) throws -> String { try text(key) }
        func decode(_ type: Double.Type, forKey key: Key) throws -> Double { try value(key) }
        func decode(_ type: Float.Type, forKey key: Key) throws -> Float { try value(key) }
        func decode(_ type: Int.Type, forKey key: Key) throws -> Int { try value(key) }
        func decode(_ type: Int8.Type, forKey key: Key) throws -> Int8 { try value(key) }
        func decode(_ type: Int16.Type, forKey key: Key) throws -> Int16 { try value(key) }
        func decode(_ type: Int32.Type, forKey key: Key) throws -> Int32 { try value(key) }
        func decode(_ type: Int64.Type, forKey key: Key) throws -> Int64 { try value(key) }
        func decode(_ type: UInt.Type, forKey key: Key) throws -> UInt { try value(key) }
        func decode(_ type: UInt8.Type, forKey key: Key) throws -> UInt8 { try value(key) }
        func decode(_ type: UInt16.Type, forKey key: Key) throws -> UInt16 { try value(key) }
        func decode(_ type: UInt32.Type, forKey key: Key) throws -> UInt32 { try value(key) }
        func decode(_ type: UInt64.Type, forKey key: Key) throws -> UInt64 { try value(key) }
        func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T {
            if type == Data.self {
                guard contains(key) else { throw MissingRequiredKey(key: key.stringValue) }
                guard let data = record.getEntry(for: key.stringValue)?.data as? T else { throw FailedConvertion(key: key.stringValue) }
                return data
            }
            throw FailedConvertion(key: key.stringValue)
        }
        func nestedContainer<Nested: CodingKey>(keyedBy type: Nested.Type, forKey key: Key) throws -> KeyedDecodingContainer<Nested> { throw decoder.notFlat }
        func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer { throw decoder.notFlat }
        func superDecoder() throws -> any Decoder { throw decoder.notFlat }
        func superDecoder(forKey key: Key) throws -> any Decoder { throw decoder.notFlat }
    }
}
