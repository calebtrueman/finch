// SPDX-License-Identifier: MIT OR Apache-2.0
// CoreAudio's Swift overlay: buffer lists, channel layouts, process taps, and the audio
// object classes on objects that aren't there (this Mac's own devices would differ).
import CoreAudio
import Foundation

func show(_ name: String, _ body: () throws -> Any) {
    do { print(name, try body()) } catch let error as AudioHardwareError { print(name, "error", error.error) } catch { print(name, error) }
}

func describe(_ name: String, _ layout: ManagedAudioChannelLayout) {
    print(name, "tag", layout.tag, "bitmap", layout.bitmap.rawValue, "channels", layout.numberOfChannels, "size", layout.sizeInBytes,
          "labels", layout.channelDescriptions.map(\.mChannelLabel), layout.withUnsafePointer { $0.pointee.mNumberChannelDescriptions })
}

func bufferLists() {
    let list = AudioBufferList.allocate(maximumBuffers: 3)
    defer { free(list.unsafeMutablePointer) }
    print("list", list.count, AudioBufferList.sizeInBytes(maximumBuffers: 3), list.map(\.mDataByteSize))
    var samples: [Float] = [1, 2, 3, 4]
    samples.withUnsafeMutableBufferPointer { samples in
        list[1] = AudioBuffer(samples, numberOfChannels: 2)
        list[1].mNumberChannels += 1
        print("buffer", list[1].mNumberChannels, list[1].mDataByteSize, Array(UnsafeBufferPointer<Float>(list[1])))
        let mutable = UnsafeMutableBufferPointer<Float>(list[1])
        mutable[0] = 9
    }
    print("samples", samples)
    list.count = 2
    print("shorter", list.count, list.unsafePointer.pointee.mNumberBuffers, list.reversed().map(\.mNumberChannels))
    print("null", UnsafeMutableAudioBufferListPointer(nil as UnsafeMutablePointer<AudioBufferList>?) == nil,
          AudioChannelLayout.UnsafePointer(nil as UnsafePointer<AudioChannelLayout>?) == nil)
}

func layouts() {
    describe("5.1", ManagedAudioChannelLayout(tag: kAudioChannelLayoutTag_MPEG_5_1_A))
    describe("unknown", ManagedAudioChannelLayout(maximumDescriptions: 3))
    var bitmap = ManagedAudioChannelLayout(tag: kAudioChannelLayoutTag_UseChannelBitmap)
    bitmap.bitmap = [.bit_Left, .bit_Right, .bit_Center]
    describe("bitmap", bitmap)
    var stereo = ManagedAudioChannelLayout(tag: kAudioChannelLayoutTag_Stereo)
    stereo.setAllToUnknown()
    describe("all unknown", stereo)
    let labels: [AudioChannelLabel] = [kAudioChannelLabel_Left, kAudioChannelLabel_Right]
    let described = ManagedAudioChannelLayout(channelDescriptions: labels.map {
        AudioChannelDescription(mChannelLabel: $0, mChannelFlags: [], mCoordinates: (0, 0, 0))
    })
    var copy = described
    print("equal", copy == described, copy.channelDescriptions == described.channelDescriptions)
    copy.channelDescriptions[1].mChannelLabel = kAudioChannelLabel_Center
    describe("described", described)
    describe("changed copy", copy)
    print("equal", copy == described, copy.channelDescriptions == described.channelDescriptions)
    copy.withUnsafeMutablePointer { $0.pointee.mChannelLayoutTag = 5 }
    describe("tag 5", copy)

    let raw = AudioChannelLayout.allocate(maximumDescriptions: 2)
    raw[0].mChannelLabel = kAudioChannelLabel_LFEScreen
    print("raw", raw.count, raw.map(\.mChannelLabel), AudioChannelLayout.sizeInBytes(maximumDescriptions: 4),
          AudioChannelLayout.UnsafePointer(raw.unsafePointer).map(\.mChannelLabel))
    do {
        let owned = ManagedAudioChannelLayout(audioChannelLayoutPointer: AudioChannelLayout.UnsafePointer(raw.unsafePointer)) {
            print("freed", $0.count)
            free(UnsafeMutablePointer(mutating: $0.unsafePointer))
        }
        var other = owned
        other.tag = kAudioChannelLayoutTag_Mono
        describe("owned", owned)
        describe("other", other)
    }
    let a = AudioChannelDescription(mChannelLabel: 1, mChannelFlags: .sphericalCoordinates, mCoordinates: (1, 2, 3))
    var b = a
    b.mCoordinates.2 = 4
    print("descriptions", a == a, a == b)
}

func taps() {
    let mix = CATapDescription(stereoMixdownOfProcesses: [1, 2])
    print("mixdown", mix.processes, mix.stream as Any, mix.isExclusive, mix.isMixdown, mix.isMono)
    mix.stream = 3
    mix.processes = [7]
    print("set", mix.processes, mix.stream as Any)
    mix.stream = nil
    print("unset", mix.stream as Any)
    let mono = CATapDescription(monoGlobalTapButExcludeProcesses: [5])
    print("mono", mono.processes, mono.isExclusive, mono.isMixdown, mono.isMono)
    let device = CATapDescription(processes: [4], deviceUID: "device", stream: 2)
    print("device", device.processes, device.stream as Any, device.isExclusive, device.deviceUID as Any)
    let excluding = CATapDescription(excludingProcesses: [4], deviceUID: "device", stream: 0)
    print("excluding", excluding.processes, excluding.stream as Any, excluding.isExclusive)
}

func objects() {
    let nobody = AudioHardwareDevice(id: 987_654)
    print("id", nobody.id, nobody.hasProperty(address: PropertyAddress(kAudioObjectPropertyName)), nobody.delegates.count)
    show("name") { try nobody.name }
    show("class") { try nobody.classID }
    show("owned") { try nobody.ownedObjects }
    show("settable") { try nobody.isPropertySettable(address: PropertyAddress(kAudioObjectPropertyName)) }
    show("size") { try nobody.propertyDataSize(address: PropertyAddress(kAudioObjectPropertyName)) }
    show("data") { try nobody.propertyData(address: PropertyAddress(kAudioObjectPropertyName)) }
    show("uid") { try nobody.uid }
    show("icon") { try nobody.icon as Any }
    show("configuration") { try nobody.outputStreamConfiguration }
    show("clock") { try nobody.clock }
    show("time") { try nobody.currentTime.mSampleTime }
    show("translated") { try nobody.translateTime(AudioTimeStamp()).mSampleTime }
    show("nearest") { try nobody.nearestStartTime(atTime: AudioTimeStamp()).mSampleTime }
    show("start") { try nobody.start() }
    show("start at") { try nobody.start(at: AudioTimeStamp()) as Any }
    show("stop") { try nobody.stop() }
    show("set size") { try nobody.setBufferFrameSize(512) }
    show("stream") { try AudioHardwareStream(id: 987_654).virtualFormat }
    show("decibels") { try AudioHardwareControl(id: 987_654).convertToDecibels(fromScalar: 0.5) }

    let system = AudioHardwareSystem.shared
    print("system", system.id)
    show("system name") { try system.name }
    show("system base class") { try system.baseClassID }
    show("system class") { try system.classID }
    show("system owner") { try system.owner as Any }
    show("system creator") { try system.creatorBundleID }
    show("system model") { try system.modelName }
    show("no device") { try system.device(forUID: "finch.no-such-device") as Any }
    show("no clock") { try system.clock(forUID: "finch.no-such-clock") as Any }
    show("no box") { try system.box(forUID: "finch.no-such-box") as Any }
    show("no tap") { try system.tap(forUID: "finch.no-such-tap") as Any }
    show("no plug-in") { try system.plugin(forBundleID: "finch.no-such-plug-in") as Any }
    show("no process") { try system.process(for: 1) as Any }
    show("hint") { try system.powerHint == .none }
    show("devices settable") { try system.isPropertySettable(address: PropertyAddress(kAudioHardwarePropertyDevices)) }
    show("output settable") { try system.isPropertySettable(address: PropertyAddress(kAudioHardwarePropertyDefaultOutputDevice)) }
}

@main
struct CoreAudioOverlayTest {
    static func main() {
        var image = Dl_info()
        dladdr(unsafeBitCast(AudioHardwareError.self as Any.Type, to: UnsafeRawPointer.self), &image)
        print("CoreAudio Swift overlay:", String(cString: image.dli_fname))
        bufferLists()
        layouts()
        taps()
        objects()
        let known = AudioHardwareError(kAudioHardwareBadObjectError), unknown = AudioHardwareError(12345)
        print("errors", known.error, known.errorDescription?.isEmpty as Any, unknown.errorDescription as Any)
        print("directions", AudioHardwareDirection.output.rawValue, AudioHardwareDirection.input.rawValue)
        let addresses: Set = [PropertyAddress(1), PropertyAddress(1), PropertyAddress(1, scope: 2, element: 3)]
        print("addresses", addresses.count, PropertyAddress(1).mScope, PropertyAddress(1).mElement)
    }
}
