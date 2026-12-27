// SPDX-License-Identifier: MIT OR Apache-2.0
// CoreMIDI's Swift overlay: packets and packet lists of both kinds (MIDI 1.0 bytes, Universal
// MIDI words), built, changed in place and read back. No port is opened.
import CoreMIDI
import Foundation

func bytePackets() {
    let builder = MIDIPacket.Builder(maximumNumberMIDIBytes: 5)
    print("packet", builder.capacity, builder.count, builder.timeStamp)
    builder.timeStamp = 7
    builder.append(0x90, 60)
    builder.append(100)
    builder.withUnsafePointer { p in
        print(
            "built", p.pointee.length, p.pointee.timeStamp, Array(p.sequence()), Array(p.bytes()), p.bytes().count, p.sequence().count, p.bytes()[1],
            p.bytes().endIndex)
    }
    builder.withUnsafeMutableMIDIPacketPointer { p in
        p[0] = 0x80
        p.count = 4
        p.timeStamp = 3
        print("changed", Array(p), p.count, p.timeStamp, p.startIndex, p.endIndex, p.sorted(), p.reversed().first as Any)
        p.count = 50
        print("longer", p.count)
    }
    print("large", MIDIPacket.Builder(maximumNumberMIDIBytes: 1000).capacity)
    print(
        "null", UnsafeMutableMIDIPacketPointer(nil as UnsafeMutablePointer<MIDIPacket>?) == nil,
        MIDIPacket.ByteCollection(nil as UnsafePointer<MIDIPacket>?) == nil,
        UnsafeMutableMIDIPacketListPointer(nil as UnsafeMutablePointer<MIDIPacketList>?, byteSize: 300) == nil)
}

func describe(_ name: String, _ list: MIDIPacketList.Builder) {
    list.withUnsafePointer { p in
        print(
            name, list.count, p.pointee.numPackets, p.unsafeSequence().count, MIDIPacketList.sizeInBytes(pktList: p),
            p.unsafeSequence().map { ($0.pointee.timeStamp, Array($0.bytes())) })
    }
}

func byteLists() {
    let list = MIDIPacketList.Builder(byteSize: 300)
    describe("empty", list)
    let first = list.append(timestamp: 5, data: [0x90, 60, 100])
    print("first", first?.pointee.timeStamp as Any)
    let second = list.append(timestamp: 6, data: [0x80, 60, 0])
    print("joins", list.append(timestamp: 6, data: [0x80, 64, 0]) == second)
    list.append(timestamp: 6, data: [0xf0, 1, 2])
    list.append(timestamp: 6, data: [3, 0xf7])
    list.append(timestamp: 6, data: [0x90, 60, 1])
    describe("list", list)
    print(
        "full", list.append(timestamp: 7, data: [UInt8](repeating: 1, count: 300)) == nil, list.append(timestamp: 8, data: [0xf8]) == nil, list.count)
    list.clear()
    list.append(timestamp: 9, data: [0xfe])
    describe("cleared", list)
    list.withUnsafeMutableMIDIPacketListPointer { p in
        p.clear()
        print("pointer", p.count, p.listSizeInBytes, p.lastPacket != nil)
        p.append(timestamp: 1, data: [1, 2])
        p.append(timestamp: 2, data: [3])
        print("pointer", p.count, p.lastPacket?.pointee.timeStamp as Any, p.map(\.pointee.timeStamp))
    }
    describe("after", list)
}

func wordPackets() {
    let builder = MIDIEventPacket.Builder(maximumNumberMIDIWords: 5)
    print("event packet", builder.capacity, builder.count, builder.timeStamp)
    builder.timeStamp = 7
    builder.append(0x2090_3c64, 0x2080_3c00)
    builder.append(3)
    builder.withUnsafePointer { p in
        print(
            "built", p.pointee.wordCount, p.pointee.timeStamp, Array(p.sequence()), Array(p.words()), p.words().count, p.sequence().count,
            p.words()[1], p.words().endIndex)
    }
    builder.withUnsafeMutableMIDIEventPacketPointer { p in
        p[0] = 9
        p.count = 4
        p.timeStamp = 3
        print("changed", Array(p), p.count, p.timeStamp, p.startIndex, p.endIndex, p.sorted(), p.reversed().first as Any)
    }
    print("large", MIDIEventPacket.Builder(maximumNumberMIDIWords: 1000).capacity)
    print(
        "null", UnsafeMutableMIDIEventPacketPointer(nil as UnsafeMutablePointer<MIDIEventPacket>?) == nil,
        MIDIEventPacket.WordCollection(nil as UnsafePointer<MIDIEventPacket>?) == nil,
        UnsafeMutableMIDIEventListPointer(nil as UnsafeMutablePointer<MIDIEventList>?, wordSize: 100) == nil)
}

func describe(_ name: String, _ list: MIDIEventList.Builder) {
    list.withUnsafePointer { p in
        print(
            name, p.pointee.protocol.rawValue, list.count, p.pointee.numPackets, p.unsafeSequence().count, MIDIEventList.sizeInBytes(pktList: p),
            p.unsafeSequence().map { ($0.pointee.timeStamp, Array($0.words())) })
    }
}

func wordLists() {
    let list = MIDIEventList.Builder(inProtocol: ._2_0, wordSize: 80)
    describe("empty", list)
    let first = list.append(timestamp: 5, words: [0x4090_3c00, 0x8000_0000])
    print("first", first?.pointee.timeStamp as Any)
    let second = list.append(timestamp: 6, words: [0x2090_3c64])
    print("joins", list.append(timestamp: 6, words: [0x2080_3c00]) == second)
    list.append(timestamp: 6, words: [0x3016_0102, 0x0304_0506])
    list.append(timestamp: 6, words: [0x3031_0700, 0])
    list.append(timestamp: 6, words: [0x2090_3c01])
    list.append(timestamp: 7, words: [1, 2, 3, 4, 5, 6, 7])
    describe("list", list)
    print(
        "full", list.append(timestamp: 8, words: [UInt32](repeating: 1, count: 80)) == nil, list.append(timestamp: 9, words: [1]) == nil, list.count)
    list.clear()
    list.append(timestamp: 9, words: [2])
    describe("cleared", list)
    list.withUnsafeMutableMIDIEventListPointer { p in
        p.clear()
        print("pointer", p.count, p.listSizeInBytes, p.lastPacket != nil, p.midiProtocol.rawValue)
        p.append(timestamp: 1, words: [1, 2])
        p.append(timestamp: 2, words: [3])
        print("pointer", p.count, p.lastPacket?.pointee.timeStamp as Any, p.map(\.pointee.timeStamp))
    }
    describe("after", list)
}

@main struct Main {
    static func main() {
        var info = Dl_info()
        dladdr(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "$s8CoreMIDI34UnsafeMutableMIDIPacketListPointerVMn"), &info)
        print("image", info.dli_fname.map { String(cString: $0) } ?? "none")
        bytePackets()
        byteLists()
        wordPackets()
        wordLists()
    }
}
