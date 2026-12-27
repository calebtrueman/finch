// SPDX-License-Identifier: MIT OR Apache-2.0
// Universal MIDI packets (of 32-bit words) and event lists: reading them, changing them in
// place and building them. (Packets.swift has the same for MIDI 1.0 packets.)
@_exported import CoreMIDI
import Darwin

private let wordsOffset = MemoryLayout<MIDIEventPacket>.offset(of: \.words)!

/// A packet's words in place, of which there may be more than the structure declares.
public struct UnsafeMutableMIDIEventPacketPointer {
    fileprivate let packet: UnsafeMutablePointer<MIDIEventPacket>
    private var words: UnsafeMutablePointer<UInt32> { (UnsafeMutableRawPointer(packet) + wordsOffset).assumingMemoryBound(to: UInt32.self) }

    public init(_ p: UnsafeMutablePointer<MIDIEventPacket>) { packet = p }
    public init?(_ p: UnsafeMutablePointer<MIDIEventPacket>?) {
        guard let p else { return nil }
        self.init(p)
    }

    public var count: Int {
        get { Int(packet.pointee.wordCount) }
        nonmutating set { packet.pointee.wordCount = UInt32(newValue) }
    }

    public var timeStamp: Int {
        get { Int(packet.pointee.timeStamp) }
        nonmutating set { packet.pointee.timeStamp = MIDITimeStamp(newValue) }
    }
}

extension UnsafeMutableMIDIEventPacketPointer: MutableCollection, RandomAccessCollection {
    public typealias Element = UInt32
    public typealias Index = Int
    public typealias Indices = Range<Int>

    public var startIndex: Int { 0 }
    public var endIndex: Int { count }

    public subscript(index: Index) -> Element {
        get {
            precondition(index >= 0 && index < count, "index out of range")
            return words[index]
        }
        nonmutating set {
            precondition(index >= 0 && index < count, "index out of range")
            words[index] = newValue
        }
    }
}

extension UnsafeMutableMIDIEventPacketPointer: Sequence {
    public func makeIterator() -> MIDIEventPacket.WordSequence.Iterator { UnsafePointer(packet).sequence().makeIterator() }
}

extension MIDIEventPacket {
    public struct WordSequence: Sequence {
        fileprivate let words: WordCollection

        public func makeIterator() -> Iterator { Iterator(self) }
        public var count: Int { words.count }

        public struct Iterator: IteratorProtocol {
            private let words: WordCollection
            private var index = 0

            public init(_ s: WordSequence) { words = s.words }

            public mutating func next() -> UInt32? {
                guard index < words.count else { return nil }
                defer { index += 1 }
                return words[index]
            }
        }
    }

    public struct WordCollection: RandomAccessCollection {
        public typealias Element = UInt32
        public typealias Index = Int
        public typealias Indices = Range<Int>

        private let words: UnsafePointer<UInt32>
        public let count: Int

        public init(_ p: UnsafePointer<MIDIEventPacket>) {
            words = (UnsafeRawPointer(p) + wordsOffset).assumingMemoryBound(to: UInt32.self)
            count = Int(p.pointee.wordCount)
        }

        public init?(_ p: UnsafePointer<MIDIEventPacket>?) {
            guard let p else { return nil }
            self.init(p)
        }

        public var startIndex: Int { 0 }
        public var endIndex: Int { count }

        public subscript(index: Index) -> Element {
            precondition(index >= 0 && index < count, "index out of range")
            return words[index]
        }
    }
}

extension UnsafePointer where Pointee == MIDIEventPacket {
    public func sequence() -> MIDIEventPacket.WordSequence { MIDIEventPacket.WordSequence(words: words()) }
    public func words() -> MIDIEventPacket.WordCollection { MIDIEventPacket.WordCollection(self) }
}

extension MIDIEventPacket {
    /// A packet of its own memory, with room for a number of words.
    public class Builder {
        private let memory: UnsafeMutableRawPointer
        private let room: Int
        public var capacity: Int { room }
        private var packet: UnsafeMutableMIDIEventPacketPointer { .init(memory.assumingMemoryBound(to: MIDIEventPacket.self)) }

        public init(maximumNumberMIDIWords: Int) {
            precondition(maximumNumberMIDIWords > 0, "a packet needs room for a word")
            room = maximumNumberMIDIWords
            let size = Swift.max(wordsOffset + room * MemoryLayout<UInt32>.stride, MemoryLayout<MIDIEventPacket>.stride)
            memory = .allocate(byteCount: size, alignment: 8)
            memset(memory, 0, size)
        }

        deinit { memory.deallocate() }

        public var count: Int { packet.count }

        public var timeStamp: Int {
            get { packet.timeStamp }
            set { packet.timeStamp = newValue }
        }

        public func append(_ midiWords: UInt32...) {
            let start = count
            precondition(start + midiWords.count <= capacity, "the packet has no room for more")
            let packet = packet
            packet.count = start + midiWords.count
            for (index, word) in midiWords.enumerated() { packet[start + index] = word }
        }

        public func withUnsafePointer<Result>(_ body: (UnsafePointer<MIDIEventPacket>) -> Result) -> Result { body(UnsafePointer(packet.packet)) }

        public func withUnsafeMutableMIDIEventPacketPointer<Result>(_ body: (inout UnsafeMutableMIDIEventPacketPointer) -> Result) -> Result {
            var packet = packet
            return body(&packet)
        }
    }
}

// MARK: - Lists

extension UnsafePointer where Pointee == MIDIEventList {
    public func unsafeSequence() -> MIDIEventList.UnsafeSequence { MIDIEventList.UnsafeSequence(list: self) }
}

/// The first packet of a list, whether or not there is one.
private func firstPacket(_ list: UnsafePointer<MIDIEventList>) -> UnsafePointer<MIDIEventPacket> {
    (UnsafeRawPointer(list) + MemoryLayout<MIDIEventList>.offset(of: \.packet)!).assumingMemoryBound(to: MIDIEventPacket.self)
}

extension MIDIEventList {
    /// Up to where another packet would start.
    public static func sizeInBytes(pktList: UnsafePointer<MIDIEventList>) -> Int {
        var end = UnsafeRawPointer(firstPacket(pktList))
        for packet in pktList.unsafeSequence() { end = UnsafeRawPointer(MIDIEventPacketNext(packet)) }
        return end - UnsafeRawPointer(pktList)
    }

    /// The packets in place: pointers good for as long as the list's is.
    public struct UnsafeSequence: Sequence {
        public typealias Element = UnsafePointer<MIDIEventPacket>
        fileprivate let list: UnsafePointer<MIDIEventList>

        public func makeIterator() -> Iterator { Iterator(self) }
        public var count: Int { Int(list.pointee.numPackets) }

        public struct Iterator: IteratorProtocol {
            private var remaining: Int
            private var packet: UnsafePointer<MIDIEventPacket>

            public init(_ s: UnsafeSequence) {
                remaining = s.count
                packet = firstPacket(s.list)
            }

            public mutating func next() -> UnsafePointer<MIDIEventPacket>? {
                guard remaining > 0 else { return nil }
                defer {
                    remaining -= 1
                    if remaining > 0 { packet = UnsafePointer(MIDIEventPacketNext(packet)) }
                }
                return packet
            }
        }
    }
}

/// An event list in memory of a known size, which it starts as empty.
/// (Without a protocol given, it keeps the one the list has.)
public struct UnsafeMutableMIDIEventListPointer: Sequence {
    public typealias Element = UnsafePointer<MIDIEventPacket>

    private let list: UnsafeMutablePointer<MIDIEventList>
    public let listSizeInBytes: Int
    /// The packet appended last; in an empty list, where the first will be.
    public private(set) var lastPacket: UnsafeMutablePointer<MIDIEventPacket>?

    public init(_ p: UnsafeMutablePointer<MIDIEventList>, wordSize: Int, inProtocol: MIDIProtocolID) {
        list = p
        listSizeInBytes = wordSize * MemoryLayout<UInt32>.stride
        lastPacket = MIDIEventListInit(p, inProtocol)
    }

    public init?(_ p: UnsafeMutablePointer<MIDIEventList>?, wordSize: Int) {
        guard let p else { return nil }
        self.init(p, wordSize: wordSize, inProtocol: p.pointee.protocol)
    }

    public var midiProtocol: MIDIProtocolID { list.pointee.protocol }
    public var count: Int { Int(list.pointee.numPackets) }
    public mutating func clear() { lastPacket = MIDIEventListInit(list, midiProtocol) }

    /// Nil if there is no room for it; then nothing more goes in until the list is cleared.
    @discardableResult
    public mutating func append(timestamp: MIDITimeStamp, words: [UInt32]) -> UnsafePointer<MIDIEventPacket>? {
        guard let last = lastPacket else { return nil }
        lastPacket = eventListAdd(list, listSizeInBytes, last, timestamp, words.count, words)
        return UnsafePointer(lastPacket)
    }

    public func makeIterator() -> MIDIEventList.UnsafeSequence.Iterator { UnsafePointer(list).unsafeSequence().makeIterator() }

    fileprivate var pointer: UnsafePointer<MIDIEventList> { UnsafePointer(list) }
}

/// (MIDIEventListAdd is imported as never returning NULL.)
@_silgen_name("MIDIEventListAdd")
private func eventListAdd(
    _ list: UnsafeMutablePointer<MIDIEventList>, _ listSize: Int, _ last: UnsafeMutablePointer<MIDIEventPacket>, _ time: MIDITimeStamp,
    _ count: Int, _ words: UnsafePointer<UInt32>
) -> UnsafeMutablePointer<MIDIEventPacket>?

extension MIDIEventList {
    /// A list with its own memory.
    public class Builder {
        private let memory: UnsafeMutableRawPointer
        private var list: UnsafeMutableMIDIEventListPointer

        public init(inProtocol: MIDIProtocolID, wordSize: Int) {
            let byteSize = wordSize * MemoryLayout<UInt32>.stride
            precondition(byteSize >= MemoryLayout<MIDIEventList>.size, "a packet list needs room for a packet")
            memory = .allocate(byteCount: byteSize, alignment: 8)
            memset(memory, 0, byteSize)
            list = .init(memory.assumingMemoryBound(to: MIDIEventList.self), wordSize: wordSize, inProtocol: inProtocol)
        }

        deinit { memory.deallocate() }

        /// Nil if there is no room for it.
        @discardableResult
        public func append(timestamp: MIDITimeStamp, words: [UInt32]) -> UnsafePointer<MIDIEventPacket>? {
            list.append(timestamp: timestamp, words: words)
        }

        public func clear() { list.clear() }
        public var count: Int { list.count }
        public func withUnsafePointer<Result>(_ body: (UnsafePointer<MIDIEventList>) -> Result) -> Result { body(list.pointer) }
        public func withUnsafeMutableMIDIEventListPointer<Result>(_ body: (inout UnsafeMutableMIDIEventListPointer) -> Result) -> Result {
            body(&list)
        }
    }
}
