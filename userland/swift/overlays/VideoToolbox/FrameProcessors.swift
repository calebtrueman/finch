import CoreVideo
import Foundation
// SPDX-License-Identifier: MIT OR Apache-2.0
// Frame processors' configurations and parameters with Swift's types, and their output as an
// asynchronous sequence.
@_exported import VideoToolbox

private func formats(_ numbers: [NSNumber]) -> [OSType] { numbers.map(\.uint32Value) }

extension VTFrameProcessorConfiguration {
    // (All four are optional in the protocol.)
    public var nextFrameCount: Int? { self.__nextFrameCount }
    public var previousFrameCount: Int? { self.__previousFrameCount }
    public static var maximumDimensions: CMVideoDimensions? { self.__maximumDimensions }
    public static var minimumDimensions: CMVideoDimensions? { self.__minimumDimensions }
}

extension VTFrameProcessorParameters {
    public var destinationFrame: VTFrameProcessorFrame? { self.__destinationFrame }
    public var destinationFrames: [VTFrameProcessorFrame]? { self.__destinationFrames }
}

extension VTTemporalNoiseFilterConfiguration {
    public var supportedPixelFormats: [OSType] { formats(__frameSupportedPixelFormats) }
    public class var supportedSourcePixelFormats: [OSType] { formats(__supportedSourcePixelFormats) }
}

extension VTLowLatencyFrameInterpolationConfiguration {
    public var supportedPixelFormats: [OSType] { formats(__frameSupportedPixelFormats) }
}

extension VTLowLatencyFrameInterpolationParameters {
    public convenience init?(
        sourceFrame: VTFrameProcessorFrame, previousFrame: VTFrameProcessorFrame, interpolationPhase: [Float],
        destinationFrames: [VTFrameProcessorFrame]
    ) {
        self.init(
            __sourceFrame: sourceFrame, previousFrame: previousFrame, interpolationPhase: interpolationPhase.map { NSNumber(value: $0) },
            destinationFrames: destinationFrames)
    }

    public var interpolationPhase: [Float] { __interpolationPhase.map(\.floatValue) }
}

extension VTFrameRateConversionConfiguration {
    @available(macOS, introduced: 15.4, deprecated: 15.4, message: "use supportedPixelFormats: [OSType] instead")
    public var frameSupportedPixelFormats: [NSNumber] { __frameSupportedPixelFormats }
    public var supportedPixelFormats: [OSType] { formats(__frameSupportedPixelFormats) }
}

extension VTFrameRateConversionParameters {
    public convenience init?(
        sourceFrame: VTFrameProcessorFrame, nextFrame: VTFrameProcessorFrame, opticalFlow: VTFrameProcessorOpticalFlow?, interpolationPhase: [Float],
        submissionMode: SubmissionMode, destinationFrames: [VTFrameProcessorFrame]
    ) {
        self.init(
            __sourceFrame: sourceFrame, nextFrame: nextFrame, opticalFlow: opticalFlow,
            interpolationPhase: interpolationPhase.map { NSNumber(value: $0) },
            submissionMode: submissionMode, destinationFrames: destinationFrames)
    }

    public var interpolationPhase: [Float] { __interpolationPhase.map(\.floatValue) }
}

extension VTLowLatencySuperResolutionScalerConfiguration {
    public class func supportedScaleFactors(frameWidth: Int, frameHeight: Int) -> [Float] {
        __supportedScaleFactors(forFrameWidth: frameWidth, frameHeight: frameHeight).map(\.floatValue)
    }
    public var supportedPixelFormats: [OSType] { formats(__frameSupportedPixelFormats) }
}

extension VTSuperResolutionScalerConfiguration {
    public class var supportedScaleFactors: [Int] { __supportedScaleFactors.map(\.intValue) }
    public var supportedPixelFormats: [OSType] { formats(__frameSupportedPixelFormats) }
}

extension VTOpticalFlowConfiguration {
    @available(macOS, introduced: 15.4, deprecated: 15.4, message: "use supportedPixelFormats: [OSType] instead")
    public var frameSupportedPixelFormats: [NSNumber] { __frameSupportedPixelFormats }
    public var supportedPixelFormats: [OSType] { formats(__frameSupportedPixelFormats) }
}

extension VTMotionBlurConfiguration {
    @available(macOS, introduced: 15.4, deprecated: 15.4, message: "use supportedPixelFormats: [OSType] instead")
    public var frameSupportedPixelFormats: [NSNumber] { __frameSupportedPixelFormats }
    public var supportedPixelFormats: [OSType] { formats(__frameSupportedPixelFormats) }
}

extension VTFrameProcessorFrame {
    public struct ReadOnlyFrame: Sendable {
        public var frame: CVReadOnlyPixelBuffer
        public var timeStamp: CMTime

        public init(frame: CVReadOnlyPixelBuffer, timeStamp: CMTime) {
            self.frame = frame
            self.timeStamp = timeStamp
        }
    }
}

extension VTFrameProcessor {
    /// The destination frames as each is done.
    public func process(parameters: any VTFrameProcessorParameters) -> some AsyncSequence<VTFrameProcessorFrame.ReadOnlyFrame, any Error> {
        AsyncThrowingStream(VTFrameProcessorFrame.ReadOnlyFrame.self) { continuation in
            __process(with: parameters) { parameters, time, isFinal, error in
                if let error { return continuation.finish(throwing: error) }
                let frames = parameters.destinationFrames ?? parameters.destinationFrame.map { [$0] } ?? []
                if let done = frames.first(where: { $0.presentationTimeStamp == time }) {
                    nonisolated(unsafe) let buffer = done.buffer
                    continuation.yield(.init(frame: CVReadOnlyPixelBuffer(unsafeBuffer: buffer), timeStamp: time))
                }
                if isFinal { continuation.finish() }
            }
        }
    }
}
