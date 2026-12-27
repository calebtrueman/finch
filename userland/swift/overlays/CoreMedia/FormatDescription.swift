// SPDX-License-Identifier: MIT OR Apache-2.0
// Format descriptions: making them for each kind of media, and reading them.
import CoreAudio
import CoreVideo
import Foundation

/// A four-character code, printed as its characters.
public protocol _CMFormatDescriptionFourCCConvertible: _CMObjectiveCBridgeableWithRawValue, CustomStringConvertible
    where RawValue == UInt32, _ObjectiveCType == NSNumber {}

extension _CMFormatDescriptionFourCCConvertible {
    public var description: String {
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: rawValue >> $0) }
        guard bytes.allSatisfy({ (0x20..<0x7f).contains($0) }), rawValue != 0 else { return "0x" + String(format: "%08x", rawValue) }
        return "'" + String(decoding: bytes, as: UTF8.self) + "'"
    }

    /// The string must be four ASCII characters.
    public init(string: String) {
        precondition(string.utf8.count == 4, "a four-character code has four characters")
        self.init(rawValue: string.utf8.reduce(0) { $0 << 8 | UInt32($1) })!
    }
}

extension CMFormatDescription {
    public struct MediaType: _CMFormatDescriptionFourCCConvertible, Sendable {
        public typealias RawValue = CMMediaType
        public typealias _ObjectiveCType = NSNumber
        public var rawValue: CMMediaType
        public init(rawValue: CMMediaType) { self.rawValue = rawValue }

        public static let video = Self(rawValue: kCMMediaType_Video)
        public static let audio = Self(rawValue: kCMMediaType_Audio)
        public static let muxed = Self(rawValue: kCMMediaType_Muxed)
        public static let text = Self(rawValue: kCMMediaType_Text)
        public static let closedCaption = Self(rawValue: kCMMediaType_ClosedCaption)
        public static let subtitle = Self(rawValue: kCMMediaType_Subtitle)
        public static let timeCode = Self(rawValue: kCMMediaType_TimeCode)
        public static let metadata = Self(rawValue: kCMMediaType_Metadata)
        public static let taggedBufferGroup = Self(rawValue: kCMMediaType_TaggedBufferGroup)
    }

    public struct MediaSubType: _CMFormatDescriptionFourCCConvertible, Sendable {
        public typealias RawValue = FourCharCode
        public typealias _ObjectiveCType = NSNumber
        public var rawValue: FourCharCode
        public init(rawValue: FourCharCode) { self.rawValue = rawValue }

        public static let linearPCM = Self(rawValue: kAudioFormatLinearPCM)
        public static let ac3 = Self(rawValue: kAudioFormatAC3)
        public static let iec60958AC3 = Self(rawValue: kAudioFormat60958AC3)
        public static let appleIMA4 = Self(rawValue: kAudioFormatAppleIMA4)
        public static let mpeg4AAC = Self(rawValue: kAudioFormatMPEG4AAC)
        public static let mpeg4CELP = Self(rawValue: kAudioFormatMPEG4CELP)
        public static let mpeg4HVXC = Self(rawValue: kAudioFormatMPEG4HVXC)
        public static let mpeg4TwinVQ = Self(rawValue: kAudioFormatMPEG4TwinVQ)
        public static let mace3 = Self(rawValue: kAudioFormatMACE3)
        public static let mace6 = Self(rawValue: kAudioFormatMACE6)
        public static let uLaw = Self(rawValue: kAudioFormatULaw)
        public static let aLaw = Self(rawValue: kAudioFormatALaw)
        public static let qDesign = Self(rawValue: kAudioFormatQDesign)
        public static let qDesign2 = Self(rawValue: kAudioFormatQDesign2)
        public static let qualcomm = Self(rawValue: kAudioFormatQUALCOMM)
        public static let mpegLayer1 = Self(rawValue: kAudioFormatMPEGLayer1)
        public static let mpegLayer2 = Self(rawValue: kAudioFormatMPEGLayer2)
        public static let mpegLayer3 = Self(rawValue: kAudioFormatMPEGLayer3)
        public static let timeCode = Self(rawValue: kAudioFormatTimeCode)
        public static let midiStream = Self(rawValue: kAudioFormatMIDIStream)
        public static let parameterValueStream = Self(rawValue: kAudioFormatParameterValueStream)
        public static let appleLossless = Self(rawValue: kAudioFormatAppleLossless)
        public static let mpeg4AAC_HE = Self(rawValue: kAudioFormatMPEG4AAC_HE)
        public static let mpeg4AAC_LD = Self(rawValue: kAudioFormatMPEG4AAC_LD)
        public static let mpeg4AAC_ELD = Self(rawValue: kAudioFormatMPEG4AAC_ELD)
        public static let mpeg4AAC_ELD_SBR = Self(rawValue: kAudioFormatMPEG4AAC_ELD_SBR)
        public static let mpeg4AAC_ELD_V2 = Self(rawValue: kAudioFormatMPEG4AAC_ELD_V2)
        public static let mpeg4AAC_HE_V2 = Self(rawValue: kAudioFormatMPEG4AAC_HE_V2)
        public static let mpeg4AAC_Spatial = Self(rawValue: kAudioFormatMPEG4AAC_Spatial)
        public static let mpegD_USAC = Self(rawValue: kAudioFormatMPEGD_USAC)
        public static let amr = Self(rawValue: kAudioFormatAMR)
        public static let amr_WB = Self(rawValue: kAudioFormatAMR_WB)
        public static let audible = Self(rawValue: kAudioFormatAudible)
        public static let iLBC = Self(rawValue: kAudioFormatiLBC)
        public static let dviIntelIMA = Self(rawValue: kAudioFormatDVIIntelIMA)
        public static let microsoftGSM = Self(rawValue: kAudioFormatMicrosoftGSM)
        public static let aes3 = Self(rawValue: kAudioFormatAES3)
        public static let enhancedAC3 = Self(rawValue: kAudioFormatEnhancedAC3)
        public static let flac = Self(rawValue: kAudioFormatFLAC)
        public static let opus = Self(rawValue: kAudioFormatOpus)
        public static let aacLCProtected = Self(rawValue: kCMAudioCodecType_AAC_LCProtected)
        public static let aacAudibleProtected = Self(rawValue: kCMAudioCodecType_AAC_AudibleProtected)
        public static let pixelFormat_32ARGB = Self(rawValue: kCMPixelFormat_32ARGB)
        public static let pixelFormat_32BGRA = Self(rawValue: kCMPixelFormat_32BGRA)
        public static let pixelFormat_24RGB = Self(rawValue: kCMPixelFormat_24RGB)
        public static let pixelFormat_16BE555 = Self(rawValue: kCMPixelFormat_16BE555)
        public static let pixelFormat_16BE565 = Self(rawValue: kCMPixelFormat_16BE565)
        public static let pixelFormat_16LE555 = Self(rawValue: kCMPixelFormat_16LE555)
        public static let pixelFormat_16LE565 = Self(rawValue: kCMPixelFormat_16LE565)
        public static let pixelFormat_16LE5551 = Self(rawValue: kCMPixelFormat_16LE5551)
        public static let pixelFormat_422YpCbCr8 = Self(rawValue: kCMPixelFormat_422YpCbCr8)
        public static let pixelFormat_422YpCbCr8_yuvs = Self(rawValue: kCMPixelFormat_422YpCbCr8_yuvs)
        public static let pixelFormat_444YpCbCr8 = Self(rawValue: kCMPixelFormat_444YpCbCr8)
        public static let pixelFormat_4444YpCbCrA8 = Self(rawValue: kCMPixelFormat_4444YpCbCrA8)
        public static let pixelFormat_422YpCbCr16 = Self(rawValue: kCMPixelFormat_422YpCbCr16)
        public static let pixelFormat_422YpCbCr10 = Self(rawValue: kCMPixelFormat_422YpCbCr10)
        public static let pixelFormat_444YpCbCr10 = Self(rawValue: kCMPixelFormat_444YpCbCr10)
        public static let pixelFormat_8IndexedGray_WhiteIsZero = Self(rawValue: kCMPixelFormat_8IndexedGray_WhiteIsZero)
        public static let animation = Self(rawValue: kCMVideoCodecType_Animation)
        public static let cinepak = Self(rawValue: kCMVideoCodecType_Cinepak)
        public static let jpeg = Self(rawValue: kCMVideoCodecType_JPEG)
        public static let jpeg_OpenDML = Self(rawValue: kCMVideoCodecType_JPEG_OpenDML)
        public static let sorensonVideo = Self(rawValue: kCMVideoCodecType_SorensonVideo)
        public static let sorensonVideo3 = Self(rawValue: kCMVideoCodecType_SorensonVideo3)
        public static let h263 = Self(rawValue: kCMVideoCodecType_H263)
        public static let h264 = Self(rawValue: kCMVideoCodecType_H264)
        public static let hevc = Self(rawValue: kCMVideoCodecType_HEVC)
        public static let hevcWithAlpha = Self(rawValue: kCMVideoCodecType_HEVCWithAlpha)
        public static let mpeg4Video = Self(rawValue: kCMVideoCodecType_MPEG4Video)
        public static let mpeg2Video = Self(rawValue: kCMVideoCodecType_MPEG2Video)
        public static let mpeg1Video = Self(rawValue: kCMVideoCodecType_MPEG1Video)
        public static let dvcNTSC = Self(rawValue: kCMVideoCodecType_DVCNTSC)
        public static let dvcPAL = Self(rawValue: kCMVideoCodecType_DVCPAL)
        public static let dvcProPAL = Self(rawValue: kCMVideoCodecType_DVCProPAL)
        public static let dvcPro50NTSC = Self(rawValue: kCMVideoCodecType_DVCPro50NTSC)
        public static let dvcPro50PAL = Self(rawValue: kCMVideoCodecType_DVCPro50PAL)
        public static let dvcPROHD720p60 = Self(rawValue: kCMVideoCodecType_DVCPROHD720p60)
        public static let dvcPROHD720p50 = Self(rawValue: kCMVideoCodecType_DVCPROHD720p50)
        public static let dvcPROHD1080i60 = Self(rawValue: kCMVideoCodecType_DVCPROHD1080i60)
        public static let dvcPROHD1080i50 = Self(rawValue: kCMVideoCodecType_DVCPROHD1080i50)
        public static let dvcPROHD1080p30 = Self(rawValue: kCMVideoCodecType_DVCPROHD1080p30)
        public static let dvcPROHD1080p25 = Self(rawValue: kCMVideoCodecType_DVCPROHD1080p25)
        public static let proRes4444XQ = Self(rawValue: kCMVideoCodecType_AppleProRes4444XQ)
        public static let proRes4444 = Self(rawValue: kCMVideoCodecType_AppleProRes4444)
        public static let proRes422HQ = Self(rawValue: kCMVideoCodecType_AppleProRes422HQ)
        public static let proRes422 = Self(rawValue: kCMVideoCodecType_AppleProRes422)
        public static let proRes422LT = Self(rawValue: kCMVideoCodecType_AppleProRes422LT)
        public static let proRes422Proxy = Self(rawValue: kCMVideoCodecType_AppleProRes422Proxy)
        public static let proResRAW = Self(rawValue: kCMVideoCodecType_AppleProResRAW)
        public static let proResRAWHQ = Self(rawValue: kCMVideoCodecType_AppleProResRAWHQ)
        public static let mpeg1System = Self(rawValue: kCMMuxedStreamType_MPEG1System)
        public static let mpeg2Transport = Self(rawValue: kCMMuxedStreamType_MPEG2Transport)
        public static let mpeg2Program = Self(rawValue: kCMMuxedStreamType_MPEG2Program)
        public static let dv = Self(rawValue: kCMMuxedStreamType_DV)
        public static let embeddedDeviceScreenRecording = Self(rawValue: kCMMuxedStreamType_EmbeddedDeviceScreenRecording)
        public static let cea608 = Self(rawValue: kCMClosedCaptionFormatType_CEA608)
        public static let cea708 = Self(rawValue: kCMClosedCaptionFormatType_CEA708)
        public static let atsc = Self(rawValue: kCMClosedCaptionFormatType_ATSC)
        public static let qt = Self(rawValue: kCMMediaType_Text)
        public static let mobile3GPP = Self(rawValue: kCMSubtitleFormatType_3GText)
        public static let webVTT = Self(rawValue: kCMSubtitleFormatType_WebVTT)
        public static let timeCode32 = Self(rawValue: kCMMediaType_TimeCode)
        public static let timeCode64 = Self(rawValue: kCMTimeCodeFormatType_TimeCode64)
        public static let counter32 = Self(rawValue: kCMTimeCodeFormatType_Counter32)
        public static let counter64 = Self(rawValue: kCMTimeCodeFormatType_Counter64)
        public static let icy = Self(rawValue: kCMMetadataFormatType_ICY)
        public static let id3 = Self(rawValue: kCMMetadataFormatType_ID3)
        public static let boxed = Self(rawValue: kCMMetadataFormatType_Boxed)
        public static let emsg = Self(rawValue: kCMMetadataFormatType_EMSG)
        public static let tbgr = Self(rawValue: kCMMediaType_TaggedBufferGroup)
    }
}

// MARK: - Making them

public protocol _CMFormatDescriptionInitTrampoline: _CMInitTrampoline where T == CMFormatDescription {}

extension CMFormatDescription: _CMFormatDescriptionInitTrampoline {
    public typealias T = CMFormatDescription
}

extension _CMFormatDescriptionInitTrampoline {
    public init(mediaType: CMFormatDescription.MediaType, mediaSubType: CMFormatDescription.MediaSubType,
                extensions: CMFormatDescription.Extensions? = nil) throws {
        self.init(referencing: try make {
            CMFormatDescriptionCreate(allocator: nil, mediaType: mediaType.rawValue, mediaSubType: mediaSubType.rawValue,
                                      extensions: extensions?.dictionary, formatDescriptionOut: &$0)
        })
    }
}

extension _CMFormatDescriptionInitTrampoline {
    public init(audioStreamBasicDescription: AudioStreamBasicDescription, layoutSize: Int, layout: UnsafePointer<AudioChannelLayout>?,
                magicCookie: Data?, extensions: CMFormatDescription.Extensions? = nil) throws {
        var format = audioStreamBasicDescription
        let cookie = magicCookie.map(Array.init) ?? []
        self.init(referencing: try make {
            CMAudioFormatDescriptionCreate(allocator: nil, asbd: &format, layoutSize: layoutSize, layout: layout, magicCookieSize: cookie.count,
                                           magicCookie: cookie.isEmpty ? nil : cookie, extensions: extensions?.dictionary, formatDescriptionOut: &$0)
        })
    }

    public init(audioStreamBasicDescription: AudioStreamBasicDescription, layout: ManagedAudioChannelLayout? = nil, magicCookie: Data? = nil,
                extensions: CMFormatDescription.Extensions? = nil) throws {
        guard let layout else {
            try self.init(audioStreamBasicDescription: audioStreamBasicDescription, layoutSize: 0, layout: nil, magicCookie: magicCookie, extensions: extensions)
            return
        }
        self = try layout.withUnsafePointer {
            try Self(audioStreamBasicDescription: audioStreamBasicDescription, layoutSize: layout.sizeInBytes, layout: $0, magicCookie: magicCookie,
                     extensions: extensions)
        }
    }

    public init(audioFormatDescriptionArray: [CMAudioFormatDescription]) throws {
        self.init(referencing: try make {
            CMAudioFormatDescriptionCreateSummary(allocator: nil, formatDescriptionArray: audioFormatDescriptionArray as CFArray, flags: 0,
                                                  formatDescriptionOut: &$0)
        })
    }
}

/// Calls the body with pointers to every block of data and their sizes.
private func withPointers<R>(_ blocks: [Data], _ body: ([UnsafePointer<UInt8>], [Int]) throws -> R) rethrows -> R {
    let sizes = blocks.map(\.count)
    let all: [UInt8] = blocks.flatMap { Array($0) } + [0]
    return try all.withUnsafeBufferPointer { bytes in
        var offset = 0
        let pointers = sizes.map { size -> UnsafePointer<UInt8> in
            defer { offset += size }
            return bytes.baseAddress! + offset
        }
        return try body(pointers, sizes)
    }
}

extension _CMFormatDescriptionInitTrampoline {
    public init(videoCodecType: CMFormatDescription.MediaSubType, width: Int, height: Int, extensions: CMFormatDescription.Extensions? = nil) throws {
        self.init(referencing: try make {
            CMVideoFormatDescriptionCreate(allocator: nil, codecType: videoCodecType.rawValue, width: Int32(width), height: Int32(height),
                                           extensions: extensions?.dictionary, formatDescriptionOut: &$0)
        })
    }

    public init(imageBuffer: CVImageBuffer) throws {
        self.init(referencing: try make {
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: imageBuffer, formatDescriptionOut: &$0)
        })
    }

    public init(pixelBuffer: CVReadOnlyPixelBuffer) { try! self.init(imageBuffer: pixelBuffer.unsafe) }

    public init(pixelBuffer: borrowing CVMutablePixelBuffer) {
        let buffer = pixelBuffer.withUnsafeBuffer { buffer in
            nonisolated(unsafe) let buffer = buffer
            return buffer
        }
        try! self.init(imageBuffer: buffer)
    }

    public init(h264ParameterSets: [Data], nalUnitHeaderLength: Int = 4) throws {
        self.init(referencing: try withPointers(h264ParameterSets) { pointers, sizes in
            try make {
                CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: nil, parameterSetCount: pointers.count, parameterSetPointers: pointers, parameterSetSizes: sizes,
                    nalUnitHeaderLength: Int32(nalUnitHeaderLength), formatDescriptionOut: &$0)
            }
        })
    }

    public init(hevcParameterSets: [Data], nalUnitHeaderLength: Int = 4, extensions: CMFormatDescription.Extensions? = nil) throws {
        self.init(referencing: try withPointers(hevcParameterSets) { pointers, sizes in
            try make {
                CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                    allocator: nil, parameterSetCount: pointers.count, parameterSetPointers: pointers, parameterSetSizes: sizes,
                    nalUnitHeaderLength: Int32(nalUnitHeaderLength), extensions: extensions?.dictionary, formatDescriptionOut: &$0)
            }
        })
    }
}

extension _CMFormatDescriptionInitTrampoline {
    public init(taggedBuffers: [CMTaggedBuffer]) { self.init(taggedBuffers: taggedBuffers, extensions: nil) }

    public init(taggedBuffers: [CMTaggedBuffer], extensions: CMFormatDescription.Extensions?) {
        self.init(referencing: try! make {
            __CMTaggedBufferGroupFormatDescriptionCreateForTaggedBufferGroupWithExtensions(nil, CMTaggedBuffer.group(taggedBuffers), extensions?.dictionary, &$0)
        })
    }

    public init(taggedBuffers: [CMTaggedDynamicBuffer], extensions: CMFormatDescription.Extensions? = nil) {
        self.init(taggedBuffers: CMTaggedDynamicBuffer.tagged(taggedBuffers), extensions: extensions)
    }
}

extension _CMFormatDescriptionInitTrampoline {
    public init(muxedStreamType: CMFormatDescription.MediaSubType, extensions: CMFormatDescription.Extensions? = nil) throws {
        self.init(referencing: try make {
            CMMuxedFormatDescriptionCreate(allocator: nil, muxType: muxedStreamType.rawValue, extensions: extensions?.dictionary, formatDescriptionOut: &$0)
        })
    }
}

extension _CMFormatDescriptionInitTrampoline {
    public init(timeCodeFormatType: CMFormatDescription.MediaSubType, frameDuration: CMTime, frameQuanta: Int,
                flags: CMTimeCodeFormatDescription.TimeCode.Flag, extensions: CMFormatDescription.Extensions? = nil) throws {
        self.init(referencing: try make {
            CMTimeCodeFormatDescriptionCreate(allocator: nil, timeCodeFormatType: timeCodeFormatType.rawValue, frameDuration: frameDuration,
                                              frameQuanta: UInt32(frameQuanta), flags: flags.rawValue, extensions: extensions?.dictionary,
                                              formatDescriptionOut: &$0)
        })
    }
}

extension _CMFormatDescriptionInitTrampoline {
    public init(metadataFormatType: CMFormatDescription.MediaSubType) throws {
        self.init(referencing: try make {
            CMMetadataFormatDescriptionCreateWithKeys(allocator: nil, metadataType: metadataFormatType.rawValue, keys: nil, formatDescriptionOut: &$0)
        })
    }

    public init(boxedMetadataKeys: [[String: CFPropertyList]]) throws {
        self.init(referencing: try make {
            CMMetadataFormatDescriptionCreateWithKeys(allocator: nil, metadataType: kCMMetadataFormatType_Boxed, keys: boxedMetadataKeys as CFArray,
                                                      formatDescriptionOut: &$0)
        })
    }

    public init(boxedMetadataSpecifications: [[String: CFPropertyList]]) throws {
        self.init(referencing: try make {
            CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
                allocator: nil, metadataType: kCMMetadataFormatType_Boxed, metadataSpecifications: boxedMetadataSpecifications as CFArray,
                formatDescriptionOut: &$0)
        })
    }

    public init(sourceMetadata: CMMetadataFormatDescription, specifications: [[String: CFPropertyList]]) throws {
        self.init(referencing: try make {
            CMMetadataFormatDescriptionCreateWithMetadataFormatDescriptionAndMetadataSpecifications(
                allocator: nil, sourceDescription: sourceMetadata, metadataSpecifications: specifications as CFArray, formatDescriptionOut: &$0)
        })
    }

    public init(sourceMetadata: CMMetadataFormatDescription, otherSourceDescription: CMMetadataFormatDescription) throws {
        self.init(referencing: try make {
            CMMetadataFormatDescriptionCreateByMergingMetadataFormatDescriptions(
                allocator: nil, sourceDescription: sourceMetadata, otherSourceDescription: otherSourceDescription, formatDescriptionOut: &$0)
        })
    }
}

// MARK: - Any format

extension CMFormatDescription {
    public static var typeID: CFTypeID { CMFormatDescriptionGetTypeID() }
    public static func == (lhs: CMFormatDescription, rhs: CMFormatDescription) -> Bool { CMFormatDescriptionEqual(lhs, otherFormatDescription: rhs) }

    public func equalTo(_ otherFormatDescription: CMFormatDescription, extensionKeysToIgnore: [Extensions.Key] = [],
                        sampleDescriptionExtensionAtomKeysToIgnore: [String] = []) -> Bool {
        CMFormatDescriptionEqualIgnoringExtensionKeys(
            self, otherFormatDescription: otherFormatDescription, extensionKeysToIgnore: extensionKeysToIgnore.map(\.rawValue) as CFArray,
            sampleDescriptionExtensionAtomKeysToIgnore: sampleDescriptionExtensionAtomKeysToIgnore as CFArray)
    }

    public var mediaType: MediaType { MediaType(rawValue: CMFormatDescriptionGetMediaType(self)) }
    public var mediaSubType: MediaSubType { MediaSubType(rawValue: CMFormatDescriptionGetMediaSubType(self)) }
    public var extensions: Extensions { Extensions(dictionary: CMFormatDescriptionGetExtensions(self)) }
}

// MARK: - Audio

extension CMFormatDescription {
    public var audioStreamBasicDescription: AudioStreamBasicDescription? { CMAudioFormatDescriptionGetStreamBasicDescription(self)?.pointee }

    public func withMagicCookie<R>(_ body: (UnsafeRawBufferPointer?) throws -> R) rethrows -> R {
        var size = 0
        let cookie = CMAudioFormatDescriptionGetMagicCookie(self, sizeOut: &size)
        return try body(cookie.map { UnsafeRawBufferPointer(start: $0, count: size) })
    }

    public var magicCookie: Data? { withMagicCookie { $0.map { Data($0) } } }

    public var audioChannelLayout: ManagedAudioChannelLayout? {
        var size = 0
        guard let layout = CMAudioFormatDescriptionGetChannelLayout(self, sizeOut: &size), size > 0 else { return nil }
        let copy = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<AudioChannelLayout>.alignment)
        copy.copyMemory(from: layout, byteCount: size)
        let pointer = AudioChannelLayout.UnsafePointer(UnsafePointer(copy.assumingMemoryBound(to: AudioChannelLayout.self)))
        return ManagedAudioChannelLayout(audioChannelLayoutPointer: pointer) { $0.unsafePointer.deallocate() }
    }

    public var audioFormatList: [AudioFormatListItem] {
        var size = 0
        guard let list = CMAudioFormatDescriptionGetFormatList(self, sizeOut: &size) else { return [] }
        return Array(UnsafeBufferPointer(start: list, count: size / MemoryLayout<AudioFormatListItem>.stride))
    }

    public var richestDecodableFormat: AudioFormatListItem? { CMAudioFormatDescriptionGetRichestDecodableFormat(self)?.pointee }
    public var mostCompatibleFormat: AudioFormatListItem? { CMAudioFormatDescriptionGetMostCompatibleFormat(self)?.pointee }

    /// Parts of an audio format description to compare.
    public struct EqualityMask: OptionSet, Sendable {
        public let rawValue: CMAudioFormatDescriptionMask
        public init(rawValue: CMAudioFormatDescriptionMask) { self.rawValue = rawValue }

        public static let streamBasicDescription = Self(rawValue: kCMAudioFormatDescriptionMask_StreamBasicDescription)
        public static let magicCookie = Self(rawValue: kCMAudioFormatDescriptionMask_MagicCookie)
        public static let channelLayout = Self(rawValue: kCMAudioFormatDescriptionMask_ChannelLayout)
        public static let extensions = Self(rawValue: kCMAudioFormatDescriptionMask_Extensions)
        public static let all = Self(rawValue: kCMAudioFormatDescriptionMask_All)
    }

    /// Whether the parts named are equal, and which of them are.
    public func equalTo(_ otherFormatDescription: CMAudioFormatDescription, equalityMask: EqualityMask = .all) -> (Bool, equalityMask: EqualityMask) {
        var equal: CMAudioFormatDescriptionMask = 0
        let all = CMAudioFormatDescriptionEqual(self, otherFormatDescription: otherFormatDescription, equalityMask: equalityMask.rawValue,
                                                equalityMaskOut: &equal)
        return (all, EqualityMask(rawValue: equal))
    }
}

// MARK: - Video

extension CMFormatDescription {
    public struct ParameterSetCollection: RandomAccessCollection, Sendable {
        public typealias Element = Data
        public typealias Index = Int
        fileprivate let sets: [Data]
        public var startIndex: Int { 0 }
        public var endIndex: Int { sets.count }
        public subscript(position: Int) -> Data { sets[position] }
    }

    private typealias ParameterSet = (pointer: UnsafePointer<UInt8>?, size: Int, count: Int, headerLength: Int32)

    private func parameterSet(_ index: Int) -> ParameterSet? {
        var set: ParameterSet = (nil, 0, 0, 0)
        var status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            self, parameterSetIndex: index, parameterSetPointerOut: &set.pointer, parameterSetSizeOut: &set.size, parameterSetCountOut: &set.count,
            nalUnitHeaderLengthOut: &set.headerLength)
        if status != noErr {
            status = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                self, parameterSetIndex: index, parameterSetPointerOut: &set.pointer, parameterSetSizeOut: &set.size, parameterSetCountOut: &set.count,
                nalUnitHeaderLengthOut: &set.headerLength)
        }
        return status == noErr ? set : nil
    }

    /// Of H.264 and HEVC formats; nil for others.
    public var nalUnitHeaderLength: Int? { parameterSet(0).map { Int($0.headerLength) } }

    public var parameterSets: ParameterSetCollection {
        let count = parameterSet(0)?.count ?? 0
        return ParameterSetCollection(sets: (0..<count).compactMap { index in
            parameterSet(index).flatMap { set in set.pointer.map { Data(bytes: $0, count: set.size) } }
        })
    }

    public var dimensions: CMVideoDimensions { CMVideoFormatDescriptionGetDimensions(self) }

    public func presentationDimensions(usePixelAspectRatio: Bool = true, useCleanAperture: Bool = true) -> CGSize {
        CMVideoFormatDescriptionGetPresentationDimensions(self, usePixelAspectRatio: usePixelAspectRatio, useCleanAperture: useCleanAperture)
    }

    public func cleanAperture(originIsAtTopLeft: Bool) -> CGRect { CMVideoFormatDescriptionGetCleanAperture(self, originIsAtTopLeft: originIsAtTopLeft) }

    public static var extensionKeysCommonWithImageBuffers: [Extensions.Key] {
        (CMVideoFormatDescriptionGetExtensionKeysCommonWithImageBuffers() as? [CFString] ?? []).map(Extensions.Key.init)
    }

    public func matchesImageBuffer(_ imageBuffer: CVImageBuffer) -> Bool { CMVideoFormatDescriptionMatchesImageBuffer(self, imageBuffer: imageBuffer) }

    /// The layers of multi-image (MV-HEVC) video, by their tags.
    public var tagCollections: [[CMTag]]? {
        var collections: CFArray?
        guard __CMVideoFormatDescriptionCopyTagCollectionArray(self, &collections) == noErr, let collections else { return nil }
        return (collections as [AnyObject]).map { CMTag.tags($0 as! __CMTagCollection) }
    }

    public func matchesTaggedBufferGroup(_ taggedBuffers: [CMTaggedBuffer]) -> Bool {
        __CMTaggedBufferGroupFormatDescriptionMatchesTaggedBufferGroup(self, CMTaggedBuffer.group(taggedBuffers))
    }
}

// MARK: - Text

extension CMFormatDescription {
    public func displayFlags() throws -> Extensions.Value.TextDisplayFlags {
        var flags: CMTextDisplayFlags = 0
        try check(CMTextFormatDescriptionGetDisplayFlags(self, displayFlagsOut: &flags))
        return .init(rawValue: flags)
    }

    public func justification() throws -> (horizontal: Extensions.Value.TextJustification, vertical: Extensions.Value.TextJustification) {
        var horizontal: CMTextJustificationValue = 0, vertical: CMTextJustificationValue = 0
        try check(CMTextFormatDescriptionGetJustification(self, horizontalOut: &horizontal, verticalOut: &vertical))
        return (.init(rawValue: horizontal), .init(rawValue: vertical))
    }

    public func defaultTextBox(originIsAtTopLeft: Bool, heightOfTextTrack: CGFloat) throws -> CGRect {
        var box = CGRect.zero
        try check(CMTextFormatDescriptionGetDefaultTextBox(self, originIsAtTopLeft: originIsAtTopLeft, heightOfTextTrack: heightOfTextTrack,
                                                           defaultTextBoxOut: &box))
        return box
    }

    public func defaultStyle() throws -> (localFontID: Int, bold: Bool, italic: Bool, underline: Bool, fontSize: CGFloat, colorComponents: [CGFloat]) {
        var font: UInt16 = 0
        var bold: DarwinBoolean = false, italic: DarwinBoolean = false, underline: DarwinBoolean = false
        var size: CGFloat = 0
        var color = [CGFloat](repeating: 0, count: 4)
        try check(CMTextFormatDescriptionGetDefaultStyle(self, localFontIDOut: &font, boldOut: &bold, italicOut: &italic, underlineOut: &underline,
                                                         fontSizeOut: &size, colorComponentsOut: &color))
        return (Int(font), bold.boolValue, italic.boolValue, underline.boolValue, size, color)
    }

    public func fontName(localFontID: Int) throws -> String {
        var name: CFString?
        try check(CMTextFormatDescriptionGetFontName(self, localFontID: UInt16(localFontID), fontNameOut: &name))
        return name as String? ?? ""
    }
}

// MARK: - Time codes and metadata

extension CMFormatDescription {
    public struct TimeCode: Sendable {
        public struct Flag: OptionSet, Sendable {
            public let rawValue: UInt32
            public init(rawValue: UInt32) { self.rawValue = rawValue }

            public static let dropFrame = Self(rawValue: kCMTimeCodeFlag_DropFrame)
            public static let twentyFourHourMax = Self(rawValue: kCMTimeCodeFlag_24HourMax)
            public static let negTimesOK = Self(rawValue: kCMTimeCodeFlag_NegTimesOK)
        }
    }

    public var frameDuration: CMTime { CMTimeCodeFormatDescriptionGetFrameDuration(self) }
    public var frameQuanta: UInt32 { CMTimeCodeFormatDescriptionGetFrameQuanta(self) }
    public var timeCodeFlags: TimeCode.Flag { TimeCode.Flag(rawValue: CMTimeCodeFormatDescriptionGetTimeCodeFlags(self)) }

    public func keyWithLocalID(_ localKeyID: OSType) -> [String: CFPropertyList]? {
        CMMetadataFormatDescriptionGetKeyWithLocalID(self, localKeyID: localKeyID) as? [String: AnyObject]
    }

    public var identifiers: [String] { CMMetadataFormatDescriptionGetIdentifiers(self) as? [String] ?? [] }
}
