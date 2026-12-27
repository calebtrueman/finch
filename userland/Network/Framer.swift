// SPDX-License-Identifier: MIT OR Apache-2.0
// Framers: protocols that apps write themselves, between the transport and the app.
import Darwin
import Dispatch
import Foundation

public protocol NWProtocolFramerImplementation: AnyObject {
    static var label: String { get }
    init(framer: NWProtocolFramer.Instance)
    func start(framer: NWProtocolFramer.Instance) -> NWProtocolFramer.StartResult
    func handleInput(framer: NWProtocolFramer.Instance) -> Int
    func handleOutput(framer: NWProtocolFramer.Instance, message: NWProtocolFramer.Message, messageLength: Int, isComplete: Bool)
    func wakeup(framer: NWProtocolFramer.Instance)
    func stop(framer: NWProtocolFramer.Instance) -> Bool
    func cleanup(framer: NWProtocolFramer.Instance)
}

public class NWProtocolFramer: NWProtocol, @unchecked Sendable {
    public class Definition: NWProtocolDefinition, @unchecked Sendable {
        let startHandler: (Instance) -> StartResult

        public init(implementation: any NWProtocolFramerImplementation.Type) {
            startHandler = { instance in
                let framer = implementation.init(framer: instance)
                instance.inputHandler = { framer.handleInput(framer: $0) }
                instance.outputHandler = { framer.handleOutput(framer: $0, message: $1, messageLength: $2, isComplete: $3) }
                instance.wakeupHandler = { framer.wakeup(framer: $0) }
                instance.stopHandler = { framer.stop(framer: $0) }
                instance.cleanupHandler = { framer.cleanup(framer: $0) }
                return framer.start(framer: instance)
            }
            super.init(name: implementation.label)
        }

        init(identifier: String, start: @escaping (Instance) -> StartResult) {
            startHandler = start
            super.init(name: identifier)
        }
    }

    public class Options: NWProtocolOptions, @unchecked Sendable {
        let definition: Definition
        private let lock = NSLock()
        private var values: [String: Any] = [:]
        public init(definition: Definition) {
            self.definition = definition
            super.init()
        }
        public subscript(key: String) -> Any? {
            get { lock.withLock { values[key] } }
            set(value) { lock.withLock { values[key] = value } }
        }
        override var protocolDefinition: NWProtocolDefinition? { definition }
    }

    public class Message: NWProtocolMetadata, @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: Any] = [:]
        /* (the C API's raw values, each with what disposes of it) */
        var pointers: [String: (value: UnsafeMutableRawPointer?, dispose: ((UnsafeMutableRawPointer?) -> Void)?)] = [:]
        public init(definition: Definition) { super.init(definition: definition) }
        public init(instance: Instance) { super.init(definition: instance.definition) }
        public subscript(key: String) -> Any? {
            get { lock.withLock { values[key] } }
            set(value) { lock.withLock { values[key] = value } }
        }
        deinit { pointers.values.forEach { $0.dispose?($0.value) } }
    }

    public enum StartResult {
        case ready
        case willMarkReady
    }

    /* A framer at work in a connection. Its calls belong on the connection's queue, where
       its handlers and `async` blocks run. */
    public final class Instance: CustomDebugStringConvertible, @unchecked Sendable {
        let definition: Definition
        weak var layer: FramerLayer?
        private let core: ConnectionCore?
        private let framerOptions: Options

        var inputHandler: ((Instance) -> Int)?
        var outputHandler: ((Instance, Message, Int, Bool) -> Void)?
        var wakeupHandler: ((Instance) -> Void)?
        var stopHandler: ((Instance) -> Bool)?
        var cleanupHandler: ((Instance) -> Void)?

        init(options: Options, core: ConnectionCore) {
            definition = options.definition
            framerOptions = options
            self.core = core
        }

        public var debugDescription: String { definition.name }
        public func markReady() { layer?.markReady() }
        public func markFailed(error: NWError?) { layer?.failed(error ?? networkError(ENETDOWN)) }
        public func parseInput(minimumIncompleteLength: Int, maximumLength: Int,
                               parse: (_ buffer: UnsafeMutableRawBufferPointer?, _ isComplete: Bool) -> Int) -> Bool {
            layer?.parseInput(minimumIncompleteLength, maximumLength, parse) ?? false
        }
        public func deliverInput(data: Data, message: Message, isComplete: Bool) { layer?.deliverInput(data, message, isComplete) }
        public func deliverInputNoCopy(length: Int, message: Message, isComplete: Bool) -> Bool {
            layer?.deliverInputNoCopy(length, message, isComplete) ?? false
        }
        public func passThroughInput() { layer?.passThroughInput() }
        public func parseOutput(minimumIncompleteLength: Int, maximumLength: Int,
                                parse: (_ buffer: UnsafeMutableRawBufferPointer?, _ isComplete: Bool) -> Int) -> Bool {
            layer?.parseOutput(minimumIncompleteLength, maximumLength, parse) ?? false
        }
        public func writeOutput(data: Data) { layer?.writeOutput(data) }
        @usableFromInline
        func writeOutput(discontiguousData: DispatchData) { layer?.writeOutput(Data(discontiguousData)) }
        @inlinable
        public func writeOutput<Output>(data: Output) where Output: DataProtocol {
            if let chunks = data as? DispatchData { writeOutput(discontiguousData: chunks) }
            else if let data = data as? Data { writeOutput(data: data) }
            else { writeOutput(data: Data(data)) }
        }
        public func writeOutputNoCopy(length: Int) throws {
            guard let layer, layer.writeOutputNoCopy(length) else { throw networkError(EINVAL) }
        }
        public func passThroughOutput() { layer?.passesOutput = true }

        public enum WakeupTime {
            case milliseconds(UInt64)
            case forever
        }
        public func scheduleWakeup(wakeupTime: WakeupTime) { layer?.scheduleWakeup(wakeupTime) }
        public func async(execute: @escaping () -> Void) { layer?.async(execute) }
        public var remote: NWEndpoint? { core?.remoteEndpoint }
        public var local: NWEndpoint? { core?.localEndpoint }
        public var parameters: NWParameters? { core?.parameters }
        public var options: Options { framerOptions }
        public func prependApplicationProtocol(options: NWProtocolOptions) throws {
            guard let layer, let core else { throw networkError(EINVAL) }
            try core.insert(options, above: layer)
        }
    }
}

// MARK: - The layer

final class FramerLayer: ProtocolLayer {
    let framerOptions: NWProtocolFramer.Options
    private let instance: NWProtocolFramer.Instance
    private var input = Data()
    private var inputComplete = false
    private var skipInput = 0
    private var pending: (length: Int, message: NWProtocolFramer.Message, isComplete: Bool)?
    private var passesInput = false
    var passesOutput = false
    private var openContext: (message: NWProtocolFramer.Message, context: NWConnection.ContentContext)?
    private var output: Data?
    private var written: Data?
    private var timer: DispatchSourceTimer?
    private var isStarted = false
    private var isFinished = false
    private var stopped: (() -> Void)?

    init(core: ConnectionCore, options: NWProtocolFramer.Options) {
        framerOptions = options
        instance = NWProtocolFramer.Instance(options: options, core: core)
        super.init(core: core, name: options.definition.name)
        instance.layer = self
    }

    override var deliversMessages: Bool { !passesInput }
    private lazy var passedContext = NWConnection.ContentContext(identifier: name, priority: 0, isFinal: true, metadata: core.transportMetadata)

    /* Writes made during a handler go down together, so over a protocol with messages they
       make one. */
    private func collecting<T>(_ body: () -> T) -> T {
        guard written == nil else { return body() }
        written = Data()
        let result = body()
        writeCollected()
        written = nil
        return result
    }
    private func writeCollected() {
        guard let data = written, !data.isEmpty else { return }
        written = Data()
        core.write(data, complete: true, from: self)
    }

    override func start() {
        isStarted = true
        let result = collecting { framerOptions.definition.startHandler(instance) }
        if result == .ready && !isFinished { markReady() }
        if !isFinished && !input.isEmpty { handleInput() }
    }

    func failed(_ error: NWError) {
        if let stopped {
            self.stopped = nil
            writeCollected()
            return stopped()
        }
        core.fail(error)
    }

    // MARK: Input

    override func receive(_ data: Data, complete: Bool) {
        if passesInput { return core.deliver(data, context: passedContext, complete: complete, from: self) }
        input.append(data)
        inputComplete = complete
        handleInput()
        /* (a datagram's leftovers aren't the next one's beginning) */
        if complete && !passesInput { input = Data() }
    }

    override func receiveEnd() {
        inputComplete = true
        if let pending {
            self.pending = nil
            deliver(input, pending.message, true)
            input = Data()
        } else if !input.isEmpty, !passesInput {
            handleInput()
        }
        if !isFinished { core.deliverEnd(from: self) }
    }

    private func handleInput() {
        guard isStarted else { return }
        while !isFinished, !passesInput {
            if skipInput > 0 {
                let count = min(skipInput, input.count)
                input = input.dropFirst(count)
                skipInput -= count
            }
            if let next = pending {
                let count = min(next.length, input.count)
                let done = count == next.length
                if count > 0 || done { deliver(input.prefix(count), next.message, done && next.isComplete, isWhole: done && next.isComplete && count > 0 && count == input.count) }
                input = input.dropFirst(count)
                pending = done ? nil : (next.length - count, next.message, next.isComplete)
                guard done else { return }
            }
            guard !input.isEmpty, let handler = instance.inputHandler else { return }
            let before = input.count
            _ = collecting { handler(instance) }
            /* (again only if it took something and left something) */
            guard input.count < before, !input.isEmpty || pending != nil else { return }
            if pending != nil && input.isEmpty { return }
        }
    }

    func parseInput(_ minimum: Int, _ maximum: Int, _ parse: (UnsafeMutableRawBufferPointer?, Bool) -> Int) -> Bool {
        guard pending == nil, skipInput == 0 else {
            _ = parse(UnsafeMutableRawBufferPointer(start: nil, count: 0), false)
            return false
        }
        let (taken, enough) = Self.parse(input, minimum, maximum, isComplete: inputComplete, parse)
        let count = min(taken, input.count)
        input = input.dropFirst(count)
        skipInput = taken - count
        return enough
    }

    private static func parse(_ data: Data, _ minimum: Int, _ maximum: Int, isComplete: Bool,
                              _ parse: (UnsafeMutableRawBufferPointer?, Bool) -> Int) -> (Int, Bool) {
        guard data.count >= max(1, minimum), maximum > 0 else {
            var none: UInt8 = 0
            _ = withUnsafeMutablePointer(to: &none) { parse(UnsafeMutableRawBufferPointer(start: $0, count: 0), isComplete) }
            return (0, false)
        }
        var part = Data(data.prefix(maximum))
        let isLast = isComplete && part.count == data.count
        return (max(0, part.withUnsafeMutableBytes { parse($0, isLast) }), true)
    }

    /* (as Apple's: a message handed up in one go, without a copy, has the transport's metadata too) */
    private func deliver(_ data: Data, _ message: NWProtocolFramer.Message, _ isComplete: Bool, isWhole: Bool = false) {
        let context: NWConnection.ContentContext
        if let openContext, openContext.message === message { context = openContext.context }
        else { context = .init(identifier: name, priority: 0, isFinal: false, metadata: [message] + (isWhole ? core.transportMetadata : [])) }
        openContext = isComplete ? nil : (message, context)
        core.deliver(Data(data), context: context, complete: isComplete, from: self)
    }

    func deliverInput(_ data: Data, _ message: NWProtocolFramer.Message, _ isComplete: Bool) { deliver(data, message, isComplete) }

    func deliverInputNoCopy(_ length: Int, _ message: NWProtocolFramer.Message, _ isComplete: Bool) -> Bool {
        guard pending == nil, length >= 0 else { return false }
        guard input.count >= length else {
            /* (what has come goes up now; the rest as it arrives) */
            if !input.isEmpty { deliver(input, message, false) }
            pending = (length - input.count, message, isComplete)
            input = Data()
            return false
        }
        deliver(input.prefix(length), message, isComplete, isWhole: isComplete && length > 0 && length == input.count)
        input = input.dropFirst(length)
        return true
    }

    func passThroughInput() {
        passesInput = true
        guard !input.isEmpty else { return }
        core.deliver(Data(input), context: passedContext, complete: false, from: self)
        input = Data()
    }

    // MARK: Output

    override func send(_ data: Data, context: NWConnection.ContentContext, complete: Bool) throws {
        if passesOutput { return core.write(data, complete: complete, from: self) }
        let definition = framerOptions.definition
        let message = context.protocolMetadata.lazy.compactMap { $0 as? NWProtocolFramer.Message }.first { $0.definition == definition }
            ?? NWProtocolFramer.Message(definition: definition)
        output = data
        collecting { instance.outputHandler?(instance, message, data.count, complete) }
        output = nil
    }

    func parseOutput(_ minimum: Int, _ maximum: Int, _ parse: (UnsafeMutableRawBufferPointer?, Bool) -> Int) -> Bool {
        let data = output ?? Data()
        let (taken, enough) = Self.parse(data, minimum, maximum, isComplete: false, parse)
        output = data.dropFirst(min(taken, data.count))
        return enough
    }

    func writeOutput(_ data: Data) {
        guard !isFinished else { return }
        if written != nil { written!.append(data) } else { core.write(data, complete: true, from: self) }
    }

    func writeOutputNoCopy(_ length: Int) -> Bool {
        guard let data = output, length >= 0, length <= data.count else { return false }
        writeOutput(Data(data.prefix(length)))
        output = data.dropFirst(length)
        return true
    }

    // MARK: Time

    func scheduleWakeup(_ time: NWProtocolFramer.Instance.WakeupTime) {
        timer?.cancel()
        timer = nil
        guard case let .milliseconds(delay) = time, !isFinished else { return }
        let timer = DispatchSource.makeTimerSource(queue: core.queue)
        timer.schedule(deadline: .now() + .milliseconds(Int(min(delay, UInt64(Int32.max)))))
        timer.setEventHandler { [weak self] in
            guard let self, !self.isFinished else { return }
            self.timer = nil
            self.collecting { self.instance.wakeupHandler?(self.instance) }
            self.settle()
        }
        self.timer = timer
        timer.resume()
    }

    func async(_ block: @escaping () -> Void) {
        core.queue.async { [weak self] in
            guard let self, !self.isFinished else { return }
            self.collecting(block)
            self.settle()
        }
    }

    private func settle() { if !isFinished { core.settle() } }

    // MARK: Ending

    override func stop(_ done: @escaping () -> Void) {
        guard let handler = instance.stopHandler else { return done() }
        stopped = done
        guard collecting({ handler(instance) }), let stopped else { return }
        self.stopped = nil
        stopped()
    }

    override func finish(_ error: NWError?) {
        guard !isFinished else { return }
        isFinished = true
        timer?.cancel()
        timer = nil
        if isStarted { instance.cleanupHandler?(instance) }
        instance.layer = nil
        instance.inputHandler = nil
        instance.outputHandler = nil
        instance.wakeupHandler = nil
        instance.stopHandler = nil
        instance.cleanupHandler = nil
    }
}
