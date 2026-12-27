// SPDX-License-Identifier: MIT OR Apache-2.0
// MIDI 1.0 packets and packet lists: reading them, changing them in place and building them.
// (EventPackets.swift has the same for the word-based event packets.)
@_exported import CoreMIDI
import Darwin

private let bytesOffset = MemoryLayout<MIDIPacket>.offset(of: \.data)!

/// A packet's bytes in place, of which there may be more than the structure declares.
public struct UnsafeMutableMIDIPacketPointer {
    fileprivate let packet: UnsafeMutablePointer<MIDIPacket>
    private var bytes: UnsafeMutablePointer<UInt8> { (UnsafeMutableRawPointer(packet) + bytesOffset).assumingMemoryBound(to: UInt8.self) }

    public init(_ p: UnsafeMutablePointer<MIDIPacket>) { packet = p }
    public init?(_ p: UnsafeMutablePointer<MIDIPacket>?) {
        guard let p else { return nil }
        self.init(p)
    }

    public var count: Int {
        get { Int(packet.pointee.length) }
        nonmutating set { packet.pointee.length = UInt16(newValue) }
    }

    public var timeStamp: Int {
        get { Int(packet.pointee.timeStamp) }
        nonmutating set { packet.pointee.timeStamp = MIDITimeStamp(newValue) }
    }
}

extension UnsafeMutableMIDIPacketPointer: MutableCollection, RandomAccessCollection {
    public typealias Element = UInt8
    public typealias Index = Int
    public typealias Indices = Range<Int>

    public var startIndex: Int { 0 }
    public var endIndex: Int { count }

    public subscript(index: Index) -> Element {
        get {
            precondition(index >= 0 && index < count, "index out of range")
            return bytes[index]
        }
        nonmutating set {
            precondition(index >= 0 && index < count, "index out of range")
            bytes[index] = newValue
        }
    }
}

extension UnsafeMutableMIDIPacketPointer: Sequence {
    public func makeIterator() -> MIDIPacket.ByteSequence.Iterator { UnsafePointer(packet).sequence().makeIterator() }
}

extension MIDIPacket {
    public struct ByteSequence: Sequence {
        fileprivate let bytes: ByteCollection

        public func makeIterator() -> Iterator { Iterator(self) }
        public var count: Int { bytes.count }

        public struct Iterator: IteratorProtocol {
            private let bytes: ByteCollection
            private var index = 0

            public init(_ s: ByteSequence) { bytes = s.bytes }

            public mutating func next() -> UInt8? {
                guard index < bytes.count else { return nil }
                defer { index += 1 }
                return bytes[index]
            }
        }
    }

    public struct ByteCollection: RandomAccessCollection {
        public typealias Element = UInt8
        public typealias Index = Int
        public typealias Indices = Range<Int>

        private let bytes: UnsafePointer<UInt8>
        public let count: Int

        public init(_ p: UnsafePointer<MIDIPacket>) {
            bytes = (UnsafeRawPointer(p) + bytesOffset).assumingMemoryBound(to: UInt8.self)
            count = Int(p.pointee.length)
        }

        public init?(_ p: UnsafePointer<MIDIPacket>?) {
            guard let p else { return nil }
            self.init(p)
        }

        public var startIndex: Int { 0 }
        public var endIndex: Int { count }

        public subscript(index: Index) -> Element {
            precondition(index >= 0 && index < count, "index out of range")
            return bytes[index]
        }
    }
}

extension UnsafePointer where Pointee == MIDIPacket {
    public func sequence() -> MIDIPacket.ByteSequence { MIDIPacket.ByteSequence(bytes: bytes()) }
    public func bytes() -> MIDIPacket.ByteCollection { MIDIPacket.ByteCollection(self) }
}

extension MIDIPacket {
    /// A packet of its own memory, with room for a number of bytes.
    public class Builder {
        private let memory: UnsafeMutableRawPointer
        private let room: Int
        public var capacity: Int { room }
        private var packet: UnsafeMutableMIDIPacketPointer { .init(memory.assumingMemoryBound(to: MIDIPacket.self)) }

        public init(maximumNumberMIDIBytes: Int) {
            precondition(maximumNumberMIDIBytes > 0, "a packet needs room for a byte")
            room = maximumNumberMIDIBytes
            let size = Swift.max(bytesOffset + room * MemoryLayout<UInt8>.stride, MemoryLayout<MIDIPacket>.stride)
            memory = .allocate(byteCount: size, alignment: 8)
            memset(memory, 0, size)
        }

        deinit { memory.deallocate() }

        public var count: Int { packet.count }

        public var timeStamp: Int {
            get { packet.timeStamp }
            set { packet.timeStamp = newValue }
        }

        public func append(_ midiBytes: UInt8...) {
            let start = count
            precondition(start + midiBytes.count <= capacity, "the packet has no room for more")
            let packet = packet
            packet.count = start + midiBytes.count
            for (index, byte) in midiBytes.enumerated() { packet[start + index] = byte }
        }

        public func withUnsafePointer<Result>(_ body: (UnsafePointer<MIDIPacket>) -> Result) -> Result { body(UnsafePointer(packet.packet)) }

        public func withUnsafeMutableMIDIPacketPointer<Result>(_ body: (inout UnsafeMutableMIDIPacketPointer) -> Result) -> Result {
            var packet = packet
            return body(&packet)
        }
    }
}

// MARK: - Lists

extension UnsafePointer where Pointee == MIDIPacketList {
    public func unsafeSequence() -> MIDIPacketList.UnsafeSequence { MIDIPacketList.UnsafeSequence(list: self) }
}

/// The first packet of a list, whether or not there is one.
private func firstPacket(_ list: UnsafePointer<MIDIPacketList>) -> UnsafePointer<MIDIPacket> {
    (UnsafeRawPointer(list) + MemoryLayout<MIDIPacketList>.offset(of: \.packet)!).assumingMemoryBound(to: MIDIPacket.self)
}

extension MIDIPacketList {
    /// Up to where another packet would start.
    public static func sizeInBytes(pktList: UnsafePointer<MIDIPacketList>) -> Int {
        var end = UnsafeRawPointer(firstPacket(pktList))
        for packet in pktList.unsafeSequence() { end = UnsafeRawPointer(MIDIPacketNext(packet)) }
        return end - UnsafeRawPointer(pktList)
    }

    /// The packets in place: pointers good for as long as the list's is.
    public struct UnsafeSequence: Sequence {
        public typealias Element = UnsafePointer<MIDIPacket>
        fileprivate let list: UnsafePointer<MIDIPacketList>

        public func makeIterator() -> Iterator { Iterator(self) }
        public var count: Int { Int(list.pointee.numPackets) }

        public struct Iterator: IteratorProtocol {
            private var remaining: Int
            private var packet: UnsafePointer<MIDIPacket>

            public init(_ s: UnsafeSequence) {
                remaining = s.count
                packet = firstPacket(s.list)
            }

            public mutating func next() -> UnsafePointer<MIDIPacket>? {
                guard remaining > 0 else { return nil }
                defer {
                    remaining -= 1
                    if remaining > 0 { packet = UnsafePointer(MIDIPacketNext(packet)) }
                }
                return packet
            }
        }
    }
}

/// A packet list in memory of a known size, which it starts as empty.
public struct UnsafeMutableMIDIPacketListPointer: Sequence {
    public typealias Element = UnsafePointer<MIDIPacket>

    private let list: UnsafeMutablePointer<MIDIPacketList>
    public let listSizeInBytes: Int
    /// The packet appended last; in an empty list, where the first will be.
    public private(set) var lastPacket: UnsafeMutablePointer<MIDIPacket>?

    public init(_ p: UnsafeMutablePointer<MIDIPacketList>, byteSize: Int) {
        list = p
        listSizeInBytes = byteSize
        lastPacket = MIDIPacketListInit(p)
    }

    public init?(_ p: UnsafeMutablePointer<MIDIPacketList>?, byteSize: Int) {
        guard let p else { return nil }
        self.init(p, byteSize: byteSize)
    }

    public var count: Int { Int(list.pointee.numPackets) }
    public mutating func clear() { lastPacket = MIDIPacketListInit(list) }

    /// Nil if there is no room for it; then nothing more goes in until the list is cleared.
    @discardableResult
    public mutating func append(timestamp: MIDITimeStamp, data: [UInt8]) -> UnsafePointer<MIDIPacket>? {
        guard let last = lastPacket else { return nil }
        lastPacket = packetListAdd(list, listSizeInBytes, last, timestamp, data.count, data)
        return UnsafePointer(lastPacket)
    }

    public func makeIterator() -> MIDIPacketList.UnsafeSequence.Iterator { UnsafePointer(list).unsafeSequence().makeIterator() }

    fileprivate var pointer: UnsafePointer<MIDIPacketList> { UnsafePointer(list) }
}

/// (MIDIPacketListAdd is imported as never returning NULL.)
@_silgen_name("MIDIPacketListAdd")
private func packetListAdd(
    _ list: UnsafeMutablePointer<MIDIPacketList>, _ listSize: Int, _ last: UnsafeMutablePointer<MIDIPacket>, _ time: MIDITimeStamp,
    _ count: Int, _ data: UnsafePointer<UInt8>
) -> UnsafeMutablePointer<MIDIPacket>?

extension MIDIPacketList {
    /// A list with its own memory.
    public class Builder {
        private let memory: UnsafeMutableRawPointer
        private var list: UnsafeMutableMIDIPacketListPointer

        public init(byteSize: Int) {
            precondition(byteSize >= MemoryLayout<MIDIPacketList>.size, "a packet list needs room for a packet")
            memory = .allocate(byteCount: byteSize, alignment: 8)
            memset(memory, 0, byteSize)
            list = .init(memory.assumingMemoryBound(to: MIDIPacketList.self), byteSize: byteSize)
        }

        deinit { memory.deallocate() }

        /// Nil if there is no room for it.
        @discardableResult
        public func append(timestamp: MIDITimeStamp, data: [UInt8]) -> UnsafePointer<MIDIPacket>? { list.append(timestamp: timestamp, data: data) }

        public func clear() { list.clear() }
        public var count: Int { list.count }
        public func withUnsafePointer<Result>(_ body: (UnsafePointer<MIDIPacketList>) -> Result) -> Result { body(list.pointer) }
        public func withUnsafeMutableMIDIPacketListPointer<Result>(_ body: (inout UnsafeMutableMIDIPacketListPointer) -> Result) -> Result {
            body(&list)
        }
    }
}
