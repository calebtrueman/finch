/* SPDX-License-Identifier: MIT OR Apache-2.0 */
// Audio channel layouts in Swift: collections over an AudioChannelLayout's trailing
// descriptions, and ManagedAudioChannelLayout, a layout that owns its memory and copies
// it on write. (AudioBufferList's half is swift-5.2.5's CoreAudio.swift.)
@_exported import CoreAudio
import Darwin
import Foundation

private let layoutHeader = MemoryLayout<AudioChannelLayout>.offset(of: \AudioChannelLayout.mChannelDescriptions)!

extension AudioChannelLayout {
    /// The bytes a layout with room for `maximumDescriptions` descriptions takes.
    public static func sizeInBytes(maximumDescriptions: Int) -> Int {
        precondition(maximumDescriptions >= 1, "an AudioChannelLayout has room for at least one description")
        return layoutHeader + maximumDescriptions * MemoryLayout<AudioChannelDescription>.stride
    }

    /// A zeroed layout with `maximumDescriptions` descriptions, to be released with `free()`.
    public static func allocate(maximumDescriptions: Int) -> AudioChannelLayout.UnsafeMutablePointer {
        guard let memory = calloc(1, sizeInBytes(maximumDescriptions: maximumDescriptions)) else {
            fatalError("no memory for an AudioChannelLayout")
        }
        let layout = AudioChannelLayout.UnsafeMutablePointer(memory.assumingMemoryBound(to: AudioChannelLayout.self))
        layout.count = maximumDescriptions
        return layout
    }
}

private func descriptions(_ layout: Swift.UnsafePointer<AudioChannelLayout>) -> Swift.UnsafePointer<AudioChannelDescription> {
    (UnsafeRawPointer(layout) + layoutHeader).assumingMemoryBound(to: AudioChannelDescription.self)
}

private func descriptions(_ layout: Swift.UnsafeMutablePointer<AudioChannelLayout>) -> Swift.UnsafeMutablePointer<AudioChannelDescription> {
    (UnsafeMutableRawPointer(layout) + layoutHeader).assumingMemoryBound(to: AudioChannelDescription.self)
}

extension AudioChannelLayout {
    /// A mutable layout's channel descriptions, as a collection. It manages no memory.
    public struct UnsafeMutablePointer {
        public init(_ p: Swift.UnsafeMutablePointer<AudioChannelLayout>) { unsafeMutablePointer = p }
        public init?(_ p: Swift.UnsafeMutablePointer<AudioChannelLayout>?) {
            guard let p else { return nil }
            unsafeMutablePointer = p
        }
        public var count: Int {
            get { Int(unsafeMutablePointer.pointee.mNumberChannelDescriptions) }
            nonmutating set(newValue) { unsafeMutablePointer.pointee.mNumberChannelDescriptions = UInt32(newValue) }
        }
        public var unsafePointer: Swift.UnsafePointer<AudioChannelLayout> { Swift.UnsafePointer(unsafeMutablePointer) }
        public var unsafeMutablePointer: Swift.UnsafeMutablePointer<AudioChannelLayout>
    }

    /// A layout's channel descriptions, as a collection. It manages no memory.
    public struct UnsafePointer {
        public init(_ p: Swift.UnsafePointer<AudioChannelLayout>) { unsafePointer = p }
        public init?(_ p: Swift.UnsafePointer<AudioChannelLayout>?) {
            guard let p else { return nil }
            unsafePointer = p
        }
        public var count: Int { Int(unsafePointer.pointee.mNumberChannelDescriptions) }
        public var unsafePointer: Swift.UnsafePointer<AudioChannelLayout>
    }
}

extension AudioChannelLayout.UnsafeMutablePointer: MutableCollection, RandomAccessCollection {
    public typealias Element = AudioChannelDescription
    public typealias Index = Int
    public typealias Indices = Range<Int>
    public var startIndex: Int { 0 }
    public var endIndex: Int { count }
    @_borrowed
    public subscript(index: Index) -> Element {
        _read {
            precondition(index >= 0 && index < count, "channel description index out of range")
            yield descriptions(unsafeMutablePointer)[index]
        }
        nonmutating _modify {
            precondition(index >= 0 && index < count, "channel description index out of range")
            yield &descriptions(unsafeMutablePointer)[index]
        }
    }
}

extension AudioChannelLayout.UnsafePointer: Collection, RandomAccessCollection {
    public typealias Element = AudioChannelDescription
    public typealias Index = Int
    public typealias Indices = Range<Int>
    public var startIndex: Int { 0 }
    public var endIndex: Int { count }
    @_borrowed
    public subscript(index: Index) -> Element {
        _read {
            precondition(index >= 0 && index < count, "channel description index out of range")
            yield descriptions(unsafePointer)[index]
        }
    }
}

extension AudioChannelDescription {
    public static func == (lhs: AudioChannelDescription, rhs: AudioChannelDescription) -> Bool {
        lhs.mChannelLabel == rhs.mChannelLabel && lhs.mChannelFlags == rhs.mChannelFlags
            && lhs.mCoordinates.0 == rhs.mCoordinates.0 && lhs.mCoordinates.1 == rhs.mCoordinates.1
            && lhs.mCoordinates.2 == rhs.mCoordinates.2
    }
}

private let unknownDescription = AudioChannelDescription(
    mChannelLabel: kAudioChannelLabel_Unknown, mChannelFlags: [], mCoordinates: (0, 0, 0))

/// A channel layout's memory, released with its owner's deallocator.
private final class LayoutStorage {
    let layout: UnsafeMutablePointer<AudioChannelLayout>
    let release: (UnsafeMutablePointer<AudioChannelLayout>) -> Void

    init(adopting layout: UnsafeMutablePointer<AudioChannelLayout>,
         release: @escaping (UnsafeMutablePointer<AudioChannelLayout>) -> Void) {
        self.layout = layout
        self.release = release
    }
    convenience init(descriptions count: Int) {
        self.init(adopting: AudioChannelLayout.allocate(maximumDescriptions: count).unsafeMutablePointer) { free($0) }
    }
    deinit { release(layout) }

    var count: Int { Int(layout.pointee.mNumberChannelDescriptions) }
    // (a layout always has room for one description, whatever its count says)
    var size: Int { AudioChannelLayout.sizeInBytes(maximumDescriptions: max(count, 1)) }

    func copy() -> LayoutStorage {
        let new = LayoutStorage(descriptions: max(count, 1))
        memcpy(new.layout, layout, size)
        return new
    }
}

public struct ManagedAudioChannelLayout {
    private var storage: LayoutStorage

    private init(storage: LayoutStorage) { self.storage = storage }

    private mutating func makeUnique() {
        if !isKnownUniquelyReferenced(&storage) { storage = storage.copy() }
    }

    /// Takes over `audioChannelLayoutPointer`; `deallocator` releases it with the last copy.
    public init(audioChannelLayoutPointer: AudioChannelLayout.UnsafePointer,
                deallocator: @escaping (AudioChannelLayout.UnsafePointer) -> Void) {
        storage = LayoutStorage(adopting: UnsafeMutablePointer(mutating: audioChannelLayoutPointer.unsafePointer)) {
            deallocator(AudioChannelLayout.UnsafePointer(UnsafePointer($0)))
        }
    }

    public init(tag: AudioChannelLayoutTag) {
        self.init(maximumDescriptions: 1)
        storage.layout.pointee.mChannelLayoutTag = tag
    }

    /// `maximumDescriptions` descriptions of unknown channels.
    public init(maximumDescriptions: Int) {
        storage = LayoutStorage(descriptions: maximumDescriptions)
        storage.layout.pointee.mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions
        for i in 0..<maximumDescriptions { descriptions(storage.layout)[i] = unknownDescription }
    }

    public init(channelDescriptions: [AudioChannelDescription]) {
        self.init(maximumDescriptions: channelDescriptions.count)
        for (i, description) in channelDescriptions.enumerated() { descriptions(storage.layout)[i] = description }
    }

    public var tag: AudioChannelLayoutTag {
        get { storage.layout.pointee.mChannelLayoutTag }
        set(newValue) {
            makeUnique()
            storage.layout.pointee.mChannelLayoutTag = newValue
        }
    }

    public var bitmap: AudioChannelBitmap {
        get { storage.layout.pointee.mChannelBitmap }
        set(newValue) {
            makeUnique()
            storage.layout.pointee.mChannelBitmap = newValue
        }
    }

    /// Describes every channel, each as unknown.
    public mutating func setAllToUnknown() {
        makeUnique()
        storage.layout.pointee.mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions
        for i in 0..<storage.count { descriptions(storage.layout)[i] = unknownDescription }
    }

    public var channelDescriptions: ChannelDescriptions {
        _read { yield ChannelDescriptions(storage: storage) }
        _modify {
            makeUnique()
            var view = ChannelDescriptions(storage: storage)
            defer { storage = view.storage }
            yield &view
        }
    }

    public var sizeInBytes: Int { storage.size }

    public var numberOfChannels: Int {
        switch tag {
        case kAudioChannelLayoutTag_UseChannelDescriptions: return storage.count
        case kAudioChannelLayoutTag_UseChannelBitmap: return bitmap.rawValue.nonzeroBitCount
        default: return Int(tag & 0xFFFF)   // the tag's low half
        }
    }

    public func withUnsafePointer<Result>(_ body: (UnsafePointer<AudioChannelLayout>) throws -> Result) rethrows -> Result {
        defer { withExtendedLifetime(storage) {} }
        return try body(UnsafePointer(storage.layout))
    }

    public mutating func withUnsafeMutablePointer<Result>(
        _ body: (UnsafeMutablePointer<AudioChannelLayout>) throws -> Result
    ) rethrows -> Result {
        makeUnique()
        defer { withExtendedLifetime(storage) {} }
        return try body(storage.layout)
    }

    public struct ChannelDescriptions: MutableCollection, RandomAccessCollection {
        fileprivate var storage: LayoutStorage

        public typealias Element = AudioChannelDescription
        public typealias Index = Int
        public typealias Indices = Range<Int>
        public var startIndex: Int { 0 }
        public var endIndex: Int { count }
        public var count: Int { storage.count }
        public subscript(index: Index) -> Element {
            _read {
                precondition(index >= 0 && index < count, "channel description index out of range")
                yield descriptions(storage.layout)[index]
            }
            _modify {
                precondition(index >= 0 && index < count, "channel description index out of range")
                // Its layout holds the storage too while channelDescriptions is modified in
                // place, so a view copies unless that is the only other owner: it can't tell,
                // and copies whenever it's shared.
                if !isKnownUniquelyReferenced(&storage) { storage = storage.copy() }
                yield &descriptions(storage.layout)[index]
            }
        }
    }
}

extension ManagedAudioChannelLayout.ChannelDescriptions: Equatable {
    public static func == (lhs: ManagedAudioChannelLayout.ChannelDescriptions, rhs: ManagedAudioChannelLayout.ChannelDescriptions) -> Bool {
        lhs.elementsEqual(rhs) { $0 == $1 }
    }
}

extension ManagedAudioChannelLayout: Equatable {
    public static func == (lhs: ManagedAudioChannelLayout, rhs: ManagedAudioChannelLayout) -> Bool {
        lhs.tag == rhs.tag && lhs.bitmap == rhs.bitmap && lhs.channelDescriptions == rhs.channelDescriptions
    }
}

// MARK: Process taps, with numbers for the Objective-C class's NSNumbers

extension CATapDescription {
    public convenience init(stereoMixdownOfProcesses processesIDsToIncludeInTap: [AudioObjectID]) {
        self.init(__stereoMixdownOfProcesses: processesIDsToIncludeInTap.map { NSNumber(value: $0) })
    }
    public convenience init(monoMixdownOfProcesses processesIDsToIncludeInTap: [AudioObjectID]) {
        self.init(__monoMixdownOfProcesses: processesIDsToIncludeInTap.map { NSNumber(value: $0) })
    }
    public convenience init(stereoGlobalTapButExcludeProcesses processesIDsToExcludeFromTap: [AudioObjectID]) {
        self.init(__stereoGlobalTapButExcludeProcesses: processesIDsToExcludeFromTap.map { NSNumber(value: $0) })
    }
    public convenience init(monoGlobalTapButExcludeProcesses processesIDsToExcludeFromTap: [AudioObjectID]) {
        self.init(__monoGlobalTapButExcludeProcesses: processesIDsToExcludeFromTap.map { NSNumber(value: $0) })
    }
    public convenience init(processes processesIDsToIncludeInTap: [AudioObjectID], deviceUID: String, stream: UInt) {
        self.init(__processes: processesIDsToIncludeInTap.map { NSNumber(value: $0) }, andDeviceUID: deviceUID,
                  withStream: Int(bitPattern: stream))
    }
    public convenience init(excludingProcesses processesIDsToExcludeFromTap: [AudioObjectID], deviceUID: String, stream: UInt) {
        self.init(__excludingProcesses: processesIDsToExcludeFromTap.map { NSNumber(value: $0) }, andDeviceUID: deviceUID,
                  withStream: Int(bitPattern: stream))
    }
    public var processes: [AudioObjectID] {
        get { __processes.map(\.uint32Value) }
        set(processObjectIDs) { __processes = processObjectIDs.map { NSNumber(value: $0) } }
    }
    public var stream: UInt? {
        get { __stream?.uintValue }
        set(streamObject) { __stream = streamObject.map { NSNumber(value: $0) } }
    }
}
