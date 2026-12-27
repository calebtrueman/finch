// SPDX-License-Identifier: MIT OR Apache-2.0
// VideoToolbox's Swift overlay, and the newer functions under it: frames encoded and decoded
// with handlers, tagged buffers, passes and frame silos, images of pixel buffers, and frame
// processors' parameters. What needs hardware or models is only checked where it fails alike.
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

let width = 128
let height = 64

func frame(_ shift: Int) -> CVPixelBuffer {
    var made: CVPixelBuffer?
    let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attributes, &made)
    let buffer = made!
    CVPixelBufferLockBaseAddress(buffer, [])
    for plane in 0..<2 {
        let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane)!.assumingMemoryBound(to: UInt8.self)
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
        for y in 0..<height / (plane + 1) {
            for x in 0..<width { base[y * row + x] = plane == 1 ? 128 : UInt8(40 + ((x / 32 + y / 32 + shift) % 4) * 40) }
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    return buffer
}

/// The brightness in the middle of each square, to the nearest ten: encoders differ.
func brightness(_ buffer: CVPixelBuffer) -> [Int] {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
    let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
    return [16, 48].flatMap { y in [16, 48, 80, 112].map { x in (Int(base[y * row + x]) + 5) / 10 * 10 } }
}

func time(_ value: Int) -> CMTime { CMTime(value: CMTimeValue(value), timescale: 30) }

func sessions() -> [CMSampleBuffer] {
    nonisolated(unsafe) var samples: [CMSampleBuffer] = []
    var made: VTCompressionSession?
    print(
        "create",
        VTCompressionSessionCreate(
            allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_H264, encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &made))
    let encoder = made!
    VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
    print(
        "without a handler",
        VTCompressionSessionEncodeFrame(
            encoder, imageBuffer: frame(0), presentationTimeStamp: time(0), duration: time(1), frameProperties: nil, sourceFrameRefcon: nil,
            infoFlagsOut: nil))
    for index in 0..<3 {
        print(
            "encode",
            VTCompressionSessionEncodeFrame(
                encoder, imageBuffer: frame(index), presentationTimeStamp: time(index), duration: time(1), frameProperties: nil, infoFlagsOut: nil
            ) { status, _, sample in if status == noErr, let sample { samples.append(sample) } })
    }
    print(
        "complete", VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: .invalid), samples.map { $0.presentationTimeStamp.value })
    let tagged = CMTaggedBuffer(tags: [.videoLayerID(0)], pixelBuffer: frame(0))
    nonisolated(unsafe) var statuses: [OSStatus] = []
    print(
        "images",
        VTCompressionSessionEncodeMultiImageFrame(
            encoder, taggedBuffers: [tagged], presentationTimeStamp: time(4), duration: time(1), frameProperties: nil, infoFlagsOut: nil
        ) { status, _, sample in statuses.append(status) })
    VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: .invalid)
    print(statuses)
    print("pass without storage", VTCompressionSessionBeginPass(encoder, flags: [], nil))
    return samples
}

func decoding(_ samples: [CMSampleBuffer]) {
    var made: VTDecompressionSession?
    let attributes = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange] as CFDictionary
    print(
        "create",
        VTDecompressionSessionCreate(
            allocator: nil, formatDescription: samples[0].formatDescription!, decoderSpecification: nil, imageBufferAttributes: attributes,
            decompressionSessionOut: &made))
    let decoder = made!
    for sample in samples {
        print(
            "decode",
            VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
                status, flags, image, tagged, time, duration in
                print(status, image.map(brightness) as Any, tagged as Any, time.value, duration.value)
            })
    }
    print(
        "handler",
        VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: samples[0], flags: [], infoFlagsOut: nil) { status, _, image, time, _ in
            print(status, image.map(brightness) as Any, time.value)
        })
    print(
        "not output",
        VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: samples[0], flags: ._DoNotOutputFrame, infoFlagsOut: nil) { status, _, image, _, _ in
            print(status, image == nil)
        })
    print("without a handler", VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: samples[0], flags: [], frameRefcon: nil, infoFlagsOut: nil))
    var black: CVPixelBuffer?
    print("black", VTDecompressionSessionCopyBlackPixelBuffer(decoder, pixelBufferOut: &black), black.map(brightness) as Any)

    // The same with a callback for every frame.
    var callback = VTDecompressionOutputCallbackRecord(
        decompressionOutputCallback: { _, _, status, _, image, _, _ in print("callback", status, image != nil) }, decompressionOutputRefCon: nil)
    print(
        "create",
        VTDecompressionSessionCreate(
            allocator: nil, formatDescription: samples[0].formatDescription!, decoderSpecification: nil, imageBufferAttributes: nil,
            outputCallback: &callback,
            decompressionSessionOut: &made))
    print(
        "options",
        VTDecompressionSessionDecodeFrame(made!, sampleBuffer: samples[0], flags: [], frameOptions: nil, frameRefcon: nil, infoFlagsOut: nil))
    print(
        "handler",
        VTDecompressionSessionDecodeFrame(made!, sampleBuffer: samples[0], flags: [], infoFlagsOut: nil) { _, _, _, _, _ in print("unexpected") })
}

func silos(_ samples: [CMSampleBuffer]) {
    var made: VTFrameSilo?
    print("silo", VTFrameSiloCreate(allocator: nil, fileURL: nil, timeRange: .invalid, options: nil, frameSiloOut: &made))
    let silo = made!
    var progress: Float32 = -1
    func held(_ range: CMTimeRange = .invalid) -> [CMTimeValue] {
        var times: [CMTimeValue] = []
        let status = VTFrameSiloCallBlockForEachSampleBuffer(silo, in: range) {
            times.append($0.presentationTimeStamp.value)
            return noErr
        }
        return status == noErr ? times : [CMTimeValue(status)]
    }
    print("progress", VTFrameSiloGetProgressOfCurrentPass(silo, progressOut: &progress))
    print(
        "add", samples.map { VTFrameSiloAddSampleBuffer(silo, sampleBuffer: $0) }, VTFrameSiloAddSampleBuffer(silo, sampleBuffer: samples[0]), held())
    print("some", held(CMTimeRange(start: time(1), duration: time(1))))
    print("stopped", VTFrameSiloCallBlockForEachSampleBuffer(silo, in: .invalid) { _ in 5 })
    let late = CMTimeRange(start: time(5), duration: time(1))
    let early = CMTimeRange(start: time(1), duration: time(1))
    print(
        "ranges", VTFrameSiloSetTimeRangesForNextPass(silo, timeRangeCount: 2, timeRangeArray: [late, early]),
        VTFrameSiloSetTimeRangesForNextPass(silo, timeRangeCount: 0, timeRangeArray: [early]),
        VTFrameSiloSetTimeRangesForNextPass(silo, timeRangeCount: 2, timeRangeArray: [early, late]))
    print("left", held())
    print("outside", VTFrameSiloAddSampleBuffer(silo, sampleBuffer: samples[2]))
    print("again", VTFrameSiloAddSampleBuffer(silo, sampleBuffer: samples[1]), held())
    var storage: VTMultiPassStorage?
    print(
        "storage", VTMultiPassStorageCreate(allocator: nil, fileURL: nil, timeRange: .invalid, options: nil, multiPassStorageOut: &storage),
        VTMultiPassStorageClose(storage!), VTMultiPassStorageClose(storage!))
}

func images() {
    for format in [kCVPixelFormatType_32BGRA, kCVPixelFormatType_32ARGB, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange] {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, 18, 6, format, nil, &made)
        let buffer = made!
        CVPixelBufferLockBaseAddress(buffer, [])
        for plane in 0..<max(1, CVPixelBufferGetPlaneCount(buffer)) {
            let planar = CVPixelBufferGetPlaneCount(buffer) > 0
            let base = planar ? CVPixelBufferGetBaseAddressOfPlane(buffer, plane)! : CVPixelBufferGetBaseAddress(buffer)!
            let size =
                planar
                ? CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane)
                : CVPixelBufferGetBytesPerRow(buffer) * 6
            for index in 0..<size {
                base.storeBytes(of: plane == 1 ? 128 : UInt8(planar ? 235 : 100 + index % 4 * 20), toByteOffset: index, as: UInt8.self)
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        var image: CGImage?
        let status = VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image)
        let bytes = image?.dataProvider?.data.map { [UInt8](($0 as Data).prefix(4)) }
        print(
            "image", status, image!.width, image!.height, image!.bitsPerPixel, image!.bitmapInfo.rawValue, image!.colorSpace?.name as Any,
            bytes as Any)
    }
}

func processors() {
    let buffer = frame(0)
    let frames = (0..<3).map { VTFrameProcessorFrame(buffer: buffer, presentationTimeStamp: time($0))! }
    let conversion = VTFrameRateConversionParameters(
        sourceFrame: frames[0], nextFrame: frames[2], opticalFlow: nil, interpolationPhase: [0.5], submissionMode: .sequential,
        destinationFrames: [frames[1]])!
    print(
        conversion.interpolationPhase, conversion.submissionMode.rawValue, conversion.destinationFrames?.count as Any,
        conversion.sourceFrame === frames[0],
        conversion.opticalFlow as Any)
    let short = VTFrameRateConversionParameters(
        sourceFrame: frames[0], nextFrame: frames[2], opticalFlow: nil, interpolationPhase: [0.25, 0.5], submissionMode: .random,
        destinationFrames: [frames[1]])
    print("too few", short == nil)
    let interpolation = VTLowLatencyFrameInterpolationParameters(
        sourceFrame: frames[2], previousFrame: frames[0], interpolationPhase: [0.25, 0.75], destinationFrames: [frames[1], frames[1]])!
    print(interpolation.interpolationPhase, interpolation.previousFrame.presentationTimeStamp.value)
    let parameters: [any VTFrameProcessorParameters] = [
        conversion, interpolation, VTLowLatencySuperResolutionScalerParameters(sourceFrame: frames[0], destinationFrame: frames[1]),
    ]
    for parameter in parameters { print(parameter.destinationFrame?.presentationTimeStamp.value as Any, parameter.destinationFrames?.count as Any) }
    let blur = VTMotionBlurParameters(
        sourceFrame: frames[1], nextFrame: frames[2], previousFrame: frames[0], nextOpticalFlow: nil, previousOpticalFlow: nil,
        motionBlurStrength: 40,
        submissionMode: .random, destinationFrame: frames[1])!
    print(blur.motionBlurStrength, blur.nextFrame === frames[2], blur.previousOpticalFlow as Any)
    let flow = VTFrameProcessorOpticalFlow(forwardFlow: buffer, backwardFlow: buffer)!
    print(flow.forwardFlow === buffer)
    print(
        VTMotionEstimationSession.BlockSize.blockSize4x4.rawValue,
        VTMotionEstimationSession.FrameFlags.currentBufferWillBeNextReferenceBuffer.rawValue)
    let still = VTFrameProcessorFrame.ReadOnlyFrame(frame: CVReadOnlyPixelBuffer(unsafeBuffer: frame(1)), timeStamp: time(3))
    print(still.timeStamp.value)
}

func fails(_ name: String, _ body: () throws -> Void) {
    do {
        try body()
        print(name, "worked")
    } catch let error as NSError { print(name, error.domain, error.code) }
}

@main struct VideoToolboxOverlayTest {
    static func main() {
        var image = Dl_info()
        dladdr(unsafeBitCast(VTMotionEstimationSession.self as Any.Type, to: UnsafeRawPointer.self), &image)
        print("image", String(cString: image.dli_fname))
        let samples = sessions()
        if samples.count == 3 {
            decoding(samples)
            silos(samples)
            fails("extension") { print(try VTVideoDecoderExtensionProperties(samples[0].formatDescription!)) }
            fails("RAW extension") { print(try VTRAWProcessorExtensionProperties(samples[0].formatDescription!)) }
            fails("RAW session") {
                _ = try VTRAWProcessingSession(formatDescription: samples[0].formatDescription!, outputPixelBufferAttributes: [:])
            }
        }
        images()
        processors()
    }
}
