// SPDX-License-Identifier: MIT OR Apache-2.0
// Simple queues of pointers, and queues of timed buffers with triggers.
import Foundation

public protocol _CMSimpleQueueInitTrampoline: _CMInitTrampoline where T == CMSimpleQueue {}

extension _CMSimpleQueueInitTrampoline {
    public init(capacity: Int) throws {
        self.init(referencing: try make { CMSimpleQueueCreate(allocator: nil, capacity: Int32(capacity), queueOut: &$0) })
    }
}

extension CMSimpleQueue: _CMSimpleQueueInitTrampoline {
    public typealias T = CMSimpleQueue
}

extension CMSimpleQueue {
    public static var typeID: CFTypeID { CMSimpleQueueGetTypeID() }
    public func enqueue(_ element: UnsafeRawPointer) throws { try check(CMSimpleQueueEnqueue(self, element: element)) }
    public func dequeue() -> UnsafeRawPointer? { CMSimpleQueueDequeue(self) }
    public var head: UnsafeRawPointer? { CMSimpleQueueGetHead(self) }
    public func reset() throws { try check(CMSimpleQueueReset(self)) }
    public var capacity: Int { Int(CMSimpleQueueGetCapacity(self)) }
    public var count: Int { Int(CMSimpleQueueGetCount(self)) }
    public var fullness: Float { capacity == 0 ? 0 : Float(count) / Float(capacity) }
}

// MARK: - Buffer queues

extension CMBufferQueue {
    /// How a queue reads its buffers.
    public struct Handlers: @unchecked Sendable {
        public let getDecodeTimeStamp: CMBufferGetTimeHandler?
        public let getPresentationTimeStamp: CMBufferGetTimeHandler?
        public let getDuration: CMBufferGetTimeHandler
        public let isDataReady: CMBufferGetBooleanHandler?
        public let compare: CMBufferCompareHandler?
        public let dataBecameReadyNotification: String?
        public let getSize: CMBufferGetSizeHandler?

        public struct Builder: @unchecked Sendable {
            fileprivate var decode: CMBufferGetTimeHandler?
            fileprivate var presentation: CMBufferGetTimeHandler?
            fileprivate var duration: CMBufferGetTimeHandler?
            fileprivate var ready: CMBufferGetBooleanHandler?
            fileprivate var comparison: CMBufferCompareHandler?
            fileprivate var size: CMBufferGetSizeHandler?
            public var dataBecameReadyNotification: String?

            public mutating func getDecodeTimeStamp(_ body: @escaping CMBufferGetTimeHandler) { decode = body }
            public mutating func getPresentationTimeStamp(_ body: @escaping CMBufferGetTimeHandler) { presentation = body }
            public mutating func getDuration(_ body: @escaping CMBufferGetTimeHandler) { duration = body }
            public mutating func isDataReady(_ body: @escaping CMBufferGetBooleanHandler) { ready = body }
            public mutating func compare(_ body: @escaping CMBufferCompareHandler) { comparison = body }
            public mutating func getSize(_ body: @escaping CMBufferGetSizeHandler) { size = body }
        }

        /// The body must give a duration handler.
        public init(withHandlers body: (inout Builder) -> Void) {
            var builder = Builder()
            body(&builder)
            self.init(builder)
        }

        /// These handlers, with the ones the body sets in place of theirs.
        public func withHandlers(_ body: (inout Builder) -> Void) -> Handlers {
            var builder = Builder()
            (builder.decode, builder.presentation, builder.duration) = (getDecodeTimeStamp, getPresentationTimeStamp, getDuration)
            (builder.ready, builder.comparison, builder.size) = (isDataReady, compare, getSize)
            builder.dataBecameReadyNotification = dataBecameReadyNotification
            body(&builder)
            return Handlers(builder)
        }

        private init(_ builder: Builder) {
            guard let duration = builder.duration else { preconditionFailure("a buffer queue needs a getDuration handler") }
            getDecodeTimeStamp = builder.decode
            getPresentationTimeStamp = builder.presentation
            getDuration = duration
            isDataReady = builder.ready
            compare = builder.comparison
            dataBecameReadyNotification = builder.dataBecameReadyNotification
            getSize = builder.size
        }

        private static func sampleBuffer(_ buffer: CMBuffer) -> CMSampleBuffer { buffer as! CMSampleBuffer }

        public static let unsortedSampleBuffers = Handlers {
            $0.getDecodeTimeStamp { sampleBuffer($0).decodeTimeStamp }
            $0.getPresentationTimeStamp { sampleBuffer($0).presentationTimeStamp }
            $0.getDuration { sampleBuffer($0).duration }
            $0.isDataReady { CMSampleBufferDataIsReady(sampleBuffer($0)) }
            $0.getSize { sampleBuffer($0).totalSampleSize }
            $0.dataBecameReadyNotification = kCMSampleBufferNotification_DataBecameReady as String
        }

        public static let outputPTSSortedSampleBuffers = Handlers {
            $0.getDecodeTimeStamp { sampleBuffer($0).outputDecodeTimeStamp }
            $0.getPresentationTimeStamp { sampleBuffer($0).outputPresentationTimeStamp }
            $0.getDuration { sampleBuffer($0).outputDuration }
            $0.isDataReady { CMSampleBufferDataIsReady(sampleBuffer($0)) }
            $0.compare { CFComparisonResult(rawValue: CFIndex(CMTimeCompare(sampleBuffer($0).outputPresentationTimeStamp, sampleBuffer($1).outputPresentationTimeStamp)))! }
            $0.getSize { sampleBuffer($0).totalSampleSize }
            $0.dataBecameReadyNotification = kCMSampleBufferNotification_DataBecameReady as String
        }
    }
}

private typealias TimeBlock = @convention(block) (CMBuffer) -> CMTime
private typealias BooleanBlock = @convention(block) (CMBuffer) -> Bool
private typealias CompareBlock = @convention(block) (CMBuffer, CMBuffer) -> CFComparisonResult
private typealias SizeBlock = @convention(block) (CMBuffer) -> Int

public protocol _CMBufferQueueInitTrampoline: _CMInitTrampoline where T == CMBufferQueue {}

extension _CMBufferQueueInitTrampoline {
    public init(capacity: CMItemCount, handlers: CMBufferQueue.Handlers) throws {
        // CMBufferHandlers, which isn't imported: blocks in a structure are ARC's to manage.
        func object<Block>(_ block: Block?) -> AnyObject? { block.map { unsafeBitCast($0, to: AnyObject.self) } }
        func pointer(_ object: AnyObject?) -> UnsafeRawPointer? { object.map { UnsafeRawPointer(Unmanaged.passUnretained($0).toOpaque()) } }
        let decode: TimeBlock? = handlers.getDecodeTimeStamp, presentation: TimeBlock? = handlers.getPresentationTimeStamp
        let duration: TimeBlock? = handlers.getDuration
        let ready: BooleanBlock? = handlers.isDataReady
        let compare: CompareBlock? = handlers.compare
        let size: SizeBlock? = handlers.getSize
        let notification = handlers.dataBecameReadyNotification.map { $0 as CFString }
        let blocks: [AnyObject?] = [object(decode), object(presentation), object(duration), object(ready), object(compare), notification, object(size)]
        let version = UnsafeRawPointer(bitPattern: 1)
        self.init(referencing: try withExtendedLifetime(blocks) {
            let fields: [UnsafeRawPointer?] = [version] + blocks.map(pointer)
            return try fields.withUnsafeBufferPointer { fields in
                try make { CMBufferQueueCreateWithHandlers(nil, capacity, OpaquePointer(fields.baseAddress!), &$0) }
            }
        })
    }
}

extension CMBufferQueue: _CMBufferQueueInitTrampoline {
    public typealias T = CMBufferQueue
}

extension CMBufferQueue {
    public typealias TriggerToken = CMBufferQueueTriggerToken

    public enum TriggerCondition: Sendable {
        case whenDurationBecomesLessThan(CMTime)
        case whenDurationBecomesLessThanOrEqualTo(CMTime)
        case whenDurationBecomesGreaterThan(CMTime)
        case whenDurationBecomesGreaterThanOrEqualTo(CMTime)
        case whenMinPresentationTimeStampChanges
        case whenMaxPresentationTimeStampChanges
        case whenDataBecomesReady
        case whenEndOfDataReached
        case whenReset
        case whenBufferCountBecomesLessThan(CMItemCount)
        case whenBufferCountBecomesGreaterThan(CMItemCount)
    }

    public class var typeID: CFTypeID { CMBufferQueueGetTypeID() }

    public func enqueue(_ buffer: CMBuffer) throws { try check(CMBufferQueueEnqueue(self, buffer: buffer)) }
    public func dequeue() -> CMBuffer? { CMBufferQueueDequeue(self) }
    public func dequeueIfDataReady() -> CMBuffer? { CMBufferQueueDequeueIfDataReady(self) }
    public var head: CMBuffer? { CMBufferQueueGetHead(self) }
    public var isEmpty: Bool { CMBufferQueueIsEmpty(self) }
    public func markEndOfData() throws { try check(CMBufferQueueMarkEndOfData(self)) }
    public var containsEndOfData: Bool { CMBufferQueueContainsEndOfData(self) }
    public var isAtEndOfData: Bool { CMBufferQueueIsAtEndOfData(self) }
    public func reset() throws { try check(CMBufferQueueReset(self)) }

    /// Empties the queue, giving the body each buffer in it first.
    public func reset(_ body: (CMBuffer) throws -> ()) throws {
        try withoutActuallyEscaping(body) { body in
            var visitor = Visitor(body: body)
            let status = withUnsafeMutablePointer(to: &visitor) {
                CMBufferQueueResetWithCallback(self, callback: { _ = Visitor.visit($0, $1) }, refcon: $0)
            }
            if let error = visitor.error { throw error }
            try check(status)
        }
    }

    public var bufferCount: CMItemCount { CMBufferQueueGetBufferCount(self) }
    public var duration: CMTime { CMBufferQueueGetDuration(self) }
    public var minDecodeTimeStamp: CMTime { CMBufferQueueGetMinDecodeTimeStamp(self) }
    public var firstDecodeTimeStamp: CMTime { CMBufferQueueGetFirstDecodeTimeStamp(self) }
    public var minPresentationTimeStamp: CMTime { CMBufferQueueGetMinPresentationTimeStamp(self) }
    public var firstPresentationTimeStamp: CMTime { CMBufferQueueGetFirstPresentationTimeStamp(self) }
    public var maxPresentationTimeStamp: CMTime { CMBufferQueueGetMaxPresentationTimeStamp(self) }
    public var endPresentationTimeStamp: CMTime { CMBufferQueueGetEndPresentationTimeStamp(self) }
    public var totalSize: Int { CMBufferQueueGetTotalSize(self) }

    public func installTrigger(condition: TriggerCondition, _ body: CMBufferQueueTriggerHandler? = nil) throws -> TriggerToken {
        var token: TriggerToken?
        func install(_ condition: CMBufferQueueTriggerCondition, _ time: CMTime = .invalid) throws {
            try check(CMBufferQueueInstallTriggerHandler(self, condition, time, &token, body))
        }
        func install(_ condition: CMBufferQueueTriggerCondition, count: CMItemCount) throws {
            try check(CMBufferQueueInstallTriggerHandlerWithIntegerThreshold(self, condition, count, &token, body))
        }
        switch condition {
        case .whenDurationBecomesLessThan(let time): try install(kCMBufferQueueTrigger_WhenDurationBecomesLessThan, time)
        case .whenDurationBecomesLessThanOrEqualTo(let time): try install(kCMBufferQueueTrigger_WhenDurationBecomesLessThanOrEqualTo, time)
        case .whenDurationBecomesGreaterThan(let time): try install(kCMBufferQueueTrigger_WhenDurationBecomesGreaterThan, time)
        case .whenDurationBecomesGreaterThanOrEqualTo(let time): try install(kCMBufferQueueTrigger_WhenDurationBecomesGreaterThanOrEqualTo, time)
        case .whenMinPresentationTimeStampChanges: try install(kCMBufferQueueTrigger_WhenMinPresentationTimeStampChanges)
        case .whenMaxPresentationTimeStampChanges: try install(kCMBufferQueueTrigger_WhenMaxPresentationTimeStampChanges)
        case .whenDataBecomesReady: try install(kCMBufferQueueTrigger_WhenDataBecomesReady)
        case .whenEndOfDataReached: try install(kCMBufferQueueTrigger_WhenEndOfDataReached)
        case .whenReset: try install(kCMBufferQueueTrigger_WhenReset)
        case .whenBufferCountBecomesLessThan(let count): try install(kCMBufferQueueTrigger_WhenBufferCountBecomesLessThan, count: count)
        case .whenBufferCountBecomesGreaterThan(let count): try install(kCMBufferQueueTrigger_WhenBufferCountBecomesGreaterThan, count: count)
        }
        return token!
    }

    public func removeTrigger(_ triggerToken: TriggerToken) throws { try check(CMBufferQueueRemoveTrigger(self, triggerToken: triggerToken)) }
    public func testTrigger(_ triggerToken: TriggerToken) -> Bool { CMBufferQueueTestTrigger(self, triggerToken: triggerToken) }

    /// The buffers queued when iteration starts.
    public struct Buffers: Sequence {
        public typealias Element = AnyObject
        fileprivate let queue: CMBufferQueue

        public struct Iterator: IteratorProtocol {
            fileprivate var remaining: IndexingIterator<[CMBuffer]>
            public mutating func next() -> CMBuffer? { remaining.next() }
        }

        public func makeIterator() -> Iterator {
            var visitor = Visitor(body: nil)
            _ = withUnsafeMutablePointer(to: &visitor) { CMBufferQueueCallForEachBuffer(queue, callback: Visitor.visit, refcon: $0) }
            return Iterator(remaining: visitor.buffers.makeIterator())
        }
    }

    public var buffers: Buffers { Buffers(queue: self) }

    public func setValidationHandler(_ body: @escaping (CMBufferQueue, CMBuffer) throws -> Void) {
        CMBufferQueueSetValidationHandler(self) { queue, buffer in
            do { try body(queue, buffer) } catch let error as NSError {
                return error.domain == NSOSStatusErrorDomain ? OSStatus(truncatingIfNeeded: error.code) : kCMBufferQueueError_InvalidBuffer
            }
            return noErr
        }
    }
}

@available(*, unavailable)
extension CMBufferQueue.Buffers: Sendable {}
@available(*, unavailable)
extension CMBufferQueue.Buffers.Iterator: Sendable {}

/// What the C callbacks over a queue's buffers gather, or pass on to a body.
private struct Visitor {
    var body: ((CMBuffer) throws -> ())?
    var buffers: [CMBuffer] = []
    var error: Error?

    init(body: ((CMBuffer) throws -> ())?) { self.body = body }

    static let visit: @convention(c) (CMBuffer, UnsafeMutableRawPointer?) -> OSStatus = { buffer, context in
        let visitor = context!.assumingMemoryBound(to: Visitor.self)
        guard let body = visitor.pointee.body else {
            visitor.pointee.buffers.append(buffer)
            return noErr
        }
        do { try body(buffer) } catch {
            visitor.pointee.error = error
            return kCMBufferQueueError_InvalidBuffer
        }
        return noErr
    }
}
