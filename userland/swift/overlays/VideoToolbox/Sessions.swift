// SPDX-License-Identifier: MIT OR Apache-2.0
// VideoToolbox's Swift half: frames of several images, and sessions for motion estimation and
// for the metadata of HDR frames.
@_exported import CoreMedia
import CoreVideo
import Foundation
@_exported import VideoToolbox

func check(_ status: OSStatus) throws {
    if status != noErr { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
}

/// What a Core Foundation creation function hands back, or its error.
func make<T>(_ create: (inout T?) -> OSStatus) throws -> T {
    var made: T?
    try check(create(&made))
    guard let made else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(kVTAllocationFailedErr)) }
    return made
}

// MARK: - Tagged buffers

/// (A sample buffer is the public way between tagged buffers and Core Media's groups of them.)
private func group(_ buffers: [CMTaggedBuffer]) -> __CMTaggedBufferGroup? {
    let format = CMTaggedBufferGroupFormatDescription(taggedBuffers: buffers)
    let sample = CMSampleBuffer(taggedBuffers: buffers, presentationTimeStamp: .zero, duration: .invalid, formatDescription: format)
    return __CMSampleBufferGetTaggedBufferGroup(sample)
}

private func buffers(_ group: __CMTaggedBufferGroup) -> [CMTaggedBuffer]? {
    var format: CMTaggedBufferGroupFormatDescription?
    var sample: CMSampleBuffer?
    guard __CMTaggedBufferGroupFormatDescriptionCreateForTaggedBufferGroup(nil, group, &format) == noErr, let format,
        __CMSampleBufferCreateForTaggedBufferGroup(nil, group, .zero, .invalid, format, &sample) == noErr
    else { return nil }
    return sample?.taggedBuffers
}

public func VTDecompressionSessionCreate(
    allocator: CFAllocator?, formatDescription videoFormatDescription: CMVideoFormatDescription,
    decoderSpecification videoDecoderSpecification: CFDictionary?,
    imageBufferAttributes destinationImageBufferAttributes: CFDictionary?, decompressionSessionOut: UnsafeMutablePointer<VTDecompressionSession?>
) -> OSStatus {
    VTDecompressionSessionCreate(
        allocator: allocator, formatDescription: videoFormatDescription, decoderSpecification: videoDecoderSpecification,
        imageBufferAttributes: destinationImageBufferAttributes, outputCallback: nil, decompressionSessionOut: decompressionSessionOut)
}

public func VTDecompressionSessionDecodeFrame(
    _ session: VTDecompressionSession, sampleBuffer: CMSampleBuffer, flags decodeFlags: VTDecodeFrameFlags,
    infoFlagsOut: UnsafeMutablePointer<VTDecodeInfoFlags>?,
    completionHandler:
        @escaping @Sendable (
            _ status: OSStatus, _ infoFlags: VTDecodeInfoFlags, _ imageBuffer: CVImageBuffer?, _ taggedBuffers: [CMTaggedBuffer]?,
            _ presentationTimeStamp: CMTime,
            _ presentationDuration: CMTime
        ) -> Void
) -> OSStatus {
    __VTDecompressionSessionDecodeFrameWithMultiImageCapableOutputHandler(session, sampleBuffer, decodeFlags, infoFlagsOut) {
        status, flags, image, group, time, duration in
        completionHandler(status, flags, image, group.flatMap(buffers), time, duration)
    }
}

/// (The handler's type is VTCompressionOutputHandler, spelled out as this language mode drops its @Sendable.)
public func VTCompressionSessionEncodeMultiImageFrame(
    _ session: VTCompressionSession, taggedBuffers: [CMTaggedBuffer], presentationTimeStamp: CMTime, duration: CMTime, frameProperties: CFDictionary?,
    infoFlagsOut: UnsafeMutablePointer<VTEncodeInfoFlags>?, outputHandler: @escaping @Sendable (OSStatus, VTEncodeInfoFlags, CMSampleBuffer?) -> Void
) -> OSStatus {
    guard let group = group(taggedBuffers) else { return kVTParameterErr }
    return __VTCompressionSessionEncodeMultiImageFrameWithOutputHandler(
        session, group, presentationTimeStamp, duration, frameProperties, infoFlagsOut, outputHandler)
}

// MARK: - Extensions

@available(macOS 15.0, *)
private func properties(_ copy: (inout CFDictionary?) -> OSStatus) throws -> [VTExtensionPropertiesKey: Any] {
    let copied = try make(copy) as? [String: Any] ?? [:]
    return Dictionary(uniqueKeysWithValues: copied.map { (VTExtensionPropertiesKey(rawValue: $0 as CFString), $1) })
}

@available(macOS 15.0, *)
public func VTVideoDecoderExtensionProperties(_ formatDesc: CMFormatDescription) throws -> [VTExtensionPropertiesKey: Any] {
    try properties { __VTCopyVideoDecoderExtensionProperties(formatDesc, &$0) }
}

@available(macOS 15.0, *)
public func VTRAWProcessorExtensionProperties(_ formatDesc: CMFormatDescription) throws -> [VTExtensionPropertiesKey: Any] {
    try properties { __VTCopyRAWProcessorExtensionProperties(formatDesc, &$0) }
}

// MARK: - HDR metadata

public class VTHDRPerFrameMetadataGenerationSession {
    public enum HDRFormat: Int, Sendable {
        case dolbyVision
    }

    private let session: __VTHDRPerFrameMetadataGenerationSession

    /// Every format, unless some are asked for.
    public init(framesPerSecond: Float, hdrFormats: [HDRFormat]? = nil) throws {
        let options = hdrFormats.map { formats in
            [
                kVTHDRPerFrameMetadataGenerationOptionsKey_HDRFormats: formats.map { _ in
                    VTHDRPerFrameMetadataGenerationHDRFormatType._DolbyVision.rawValue
                }
            ] as CFDictionary
        }
        session = try make { __VTHDRPerFrameMetadataGenerationSessionCreate(nil, framesPerSecond, options, &$0) }
    }

    public func attachMetadata(to: CVPixelBuffer, sceneChange: Bool = false) throws {
        try check(__VTHDRPerFrameMetadataGenerationSessionAttachMetadata(session, to, sceneChange))
    }
}

@available(*, unavailable)
extension VTHDRPerFrameMetadataGenerationSession: Sendable {}

// MARK: - Motion estimation

public final class VTMotionEstimationSession: Sendable {
    public enum BlockSize: Int, Sendable {
        case blockSize16x16 = 16
        case blockSize4x4 = 4
    }

    public struct FrameFlags: OptionSet, Sendable {
        public var rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }
        public static let currentBufferWillBeNextReferenceBuffer = FrameFlags(rawValue: 1)
    }

    public struct Motion: Sendable {
        public var _motionVector: CVReadOnlyPixelBuffer
        public var motionVector: CVReadOnlyPixelBuffer { _motionVector }
    }

    nonisolated(unsafe) private let session: __VTMotionEstimationSession
    private let blockSize: BlockSize
    public let label: String?
    public let useMultiPassSearch: Bool

    public init(width: UInt32, height: UInt32, motionVectorSize: BlockSize = .blockSize16x16, useMultiPassSearch: Bool = false, label: String? = nil)
        throws
    {
        var options: [CFString: Any] = [
            kVTMotionEstimationSessionCreationOption_MotionVectorSize: motionVectorSize.rawValue,
            kVTMotionEstimationSessionCreationOption_UseMultiPassSearch: useMultiPassSearch,
        ]
        options[kVTMotionEstimationSessionCreationOption_Label] = label
        session = try make { __VTMotionEstimationSessionCreate(nil, options as CFDictionary, width, height, &$0) }
        blockSize = motionVectorSize
        self.useMultiPassSearch = useMultiPassSearch
        self.label = label
    }

    deinit { __VTMotionEstimationSessionInvalidate(session) }

    public var motionVectorSize: BlockSize { get throws { blockSize } }

    public var sourcePixelBufferAttributes: [String: any Sendable] {
        let attributes = try? make { __VTMotionEstimationSessionCopySourcePixelBufferAttributes(session, &$0) }
        return attributes as? [String: any Sendable] ?? [:]
    }

    public func motion(
        of currentImage: CVReadOnlyPixelBuffer, comparedTo referenceImage: CVReadOnlyPixelBuffer, flags: FrameFlags = .init(rawValue: 0)
    )
        async throws -> Motion
    {
        try await withCheckedThrowingContinuation { continuation in
            let status = currentImage.withUnsafeBuffer { current in
                referenceImage.withUnsafeBuffer { reference in
                    __VTMotionEstimationSessionEstimateMotionVectors(session, reference, current, .init(rawValue: flags.rawValue), nil) {
                        status, _, _, vectors in
                        guard status == noErr, let vectors else {
                            return continuation.resume(
                                throwing: NSError(domain: NSOSStatusErrorDomain, code: Int(status == noErr ? kVTAllocationFailedErr : status)))
                        }
                        nonisolated(unsafe) let made = vectors
                        continuation.resume(returning: Motion(_motionVector: CVReadOnlyPixelBuffer(unsafeBuffer: made)))
                    }
                }
            }
            if status != noErr { continuation.resume(throwing: NSError(domain: NSOSStatusErrorDomain, code: Int(status))) }
        }
    }
}
