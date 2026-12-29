// SPDX-License-Identifier: MIT OR Apache-2.0
// Video compositions as Swift has them since macOS 26: values that say what a composition, an
// instruction or a layer is to be, filters that are awaited, and what a compositor gives and gets.

import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import QuartzCore

/// (An Objective-C object made elsewhere in place of the one being made.)
private protocol Replaceable {}
private extension Replaceable {
    init(_ other: AnyObject) { self = other as! Self }
}
extension AVVideoComposition: Replaceable {}
extension AVVideoCompositionInstruction: Replaceable {}
extension AVVideoCompositionLayerInstruction: Replaceable {}
extension AVVideoCompositionCoreAnimationTool: Replaceable {}

// MARK: - Spatial video

public struct AVSpatialVideoConfiguration: Sendable {
    public var cameraCalibrationDataLensCollection: CMFormatDescription.Extensions.Value.CameraCalibrationDataLensCollection?
    public var horizontalFieldOfView: UInt32?
    public var cameraSystemBaseline: UInt32?
    public var disparityAdjustment: Int32?

    public init() {}

    public init(formatDescription: CMFormatDescription) {
        self.init(__AVSpatialVideoConfiguration(formatDescription: formatDescription))
    }

    public static var nonSpatial: AVSpatialVideoConfiguration { .init() }

    init(_ other: __AVSpatialVideoConfiguration) {
        cameraCalibrationDataLensCollection = other.cameraCalibrationDataLensCollection.flatMap { .init(rawValue: $0 as CFArray) }
        horizontalFieldOfView = other.horizontalFieldOfView?.uint32Value
        cameraSystemBaseline = other.cameraSystemBaseline?.uint32Value
        disparityAdjustment = other.disparityAdjustment?.int32Value
    }

    var object: __AVSpatialVideoConfiguration {
        let made = __AVSpatialVideoConfiguration()
        made.cameraCalibrationDataLensCollection = cameraCalibrationDataLensCollection.flatMap { ($0.rawValue as NSArray) as? [[String: Any]] }
        made.horizontalFieldOfView = horizontalFieldOfView.map { NSNumber(value: $0) }
        made.cameraSystemBaseline = cameraSystemBaseline.map { NSNumber(value: $0) }
        made.disparityAdjustment = disparityAdjustment.map { NSNumber(value: $0) }
        return made
    }
}

// MARK: - Layers

public extension AVVideoCompositionLayerInstruction {
    struct CropRectangleRamp: Equatable, Sendable {
        public var timeRange: CMTimeRange, start: CGRect, end: CGRect
        public init(timeRange: CMTimeRange, start: CGRect, end: CGRect) { (self.timeRange, self.start, self.end) = (timeRange, start, end) }
    }
    struct OpacityRamp: Equatable, Sendable {
        public var timeRange: CMTimeRange, start: Float, end: Float
        public init(timeRange: CMTimeRange, start: Float, end: Float) { (self.timeRange, self.start, self.end) = (timeRange, start, end) }
    }
    struct TransformRamp: Equatable, Sendable {
        public var timeRange: CMTimeRange, start: CGAffineTransform, end: CGAffineTransform
        public init(timeRange: CMTimeRange, start: CGAffineTransform, end: CGAffineTransform) { (self.timeRange, self.start, self.end) = (timeRange, start, end) }
    }

    func cropRectangleRamp(at time: CMTime) -> CropRectangleRamp? {
        var ramp = CropRectangleRamp(timeRange: .invalid, start: .zero, end: .zero)
        return getCropRectangleRamp(for: time, startCropRectangle: &ramp.start, endCropRectangle: &ramp.end, timeRange: &ramp.timeRange) ? ramp : nil
    }
    func opacityRamp(at time: CMTime) -> OpacityRamp? {
        var ramp = OpacityRamp(timeRange: .invalid, start: 0, end: 0)
        return getOpacityRamp(for: time, startOpacity: &ramp.start, endOpacity: &ramp.end, timeRange: &ramp.timeRange) ? ramp : nil
    }
    func transformRamp(at time: CMTime) -> TransformRamp? {
        var ramp = TransformRamp(timeRange: .invalid, start: .identity, end: .identity)
        return getTransformRamp(for: time, start: &ramp.start, end: &ramp.end, timeRange: &ramp.timeRange) ? ramp : nil
    }

    struct Configuration: Sendable {
        /// (Never changed once another value could have it too.)
        private var instruction: Handed<AVMutableVideoCompositionLayerInstruction>

        private mutating func change(_ how: (AVMutableVideoCompositionLayerInstruction) -> Void) {
            let own = instruction.value.mutableCopy() as! AVMutableVideoCompositionLayerInstruction
            how(own)
            instruction = Handed(value: own)
        }
        var made: AVMutableVideoCompositionLayerInstruction { instruction.value.mutableCopy() as! AVMutableVideoCompositionLayerInstruction }

        public var trackID: CMPersistentTrackID {
            get { instruction.value.trackID }
            set { change { $0.trackID = newValue } }
        }
        public init(trackID: CMPersistentTrackID = .zero) {
            instruction = Handed(value: AVMutableVideoCompositionLayerInstruction())
            instruction.value.trackID = trackID
        }
        public init(assetTrack: AVAssetTrack) { self.init(trackID: assetTrack.trackID) }

        public func cropRectangleRamp(at time: CMTime) -> CropRectangleRamp? { instruction.value.cropRectangleRamp(at: time) }
        public func opacityRamp(at time: CMTime) -> OpacityRamp? { instruction.value.opacityRamp(at: time) }
        public func transformRamp(at time: CMTime) -> TransformRamp? { instruction.value.transformRamp(at: time) }

        public mutating func setOpacity(_ opacity: Float, at time: CMTime) { change { $0.setOpacity(opacity, at: time) } }
        public mutating func addOpacityRamp(_ ramp: OpacityRamp) {
            change { $0.setOpacityRamp(fromStartOpacity: ramp.start, toEndOpacity: ramp.end, timeRange: ramp.timeRange) }
        }
        public mutating func setTransform(_ transform: CGAffineTransform, at time: CMTime) { change { $0.setTransform(transform, at: time) } }
        public mutating func addTransformRamp(_ ramp: TransformRamp) {
            change { $0.setTransformRamp(fromStart: ramp.start, toEnd: ramp.end, timeRange: ramp.timeRange) }
        }
        public mutating func setCropRectangle(_ rect: CGRect, at time: CMTime) { change { $0.setCropRectangle(rect, at: time) } }
        public mutating func addCropRectangleRamp(_ ramp: CropRectangleRamp) {
            change { $0.setCropRectangleRamp(fromStartCropRectangle: ramp.start, toEndCropRectangle: ramp.end, timeRange: ramp.timeRange) }
        }
    }

    convenience init(configuration: Configuration) { self.init(configuration.made) }
}

// MARK: - Instructions

public extension AVVideoCompositionInstruction {
    struct Configuration: Sendable {
        public var backgroundColor: CGColor?
        public var enablePostProcessing: Bool
        private var layers: Handed<[AVVideoCompositionLayerInstruction]>
        public var layerInstructions: [AVVideoCompositionLayerInstruction] {
            get { layers.value }
            set { layers = Self.own(newValue) }
        }
        public var requiredSourceSampleDataTrackIDs: [CMPersistentTrackID]
        public var timeRange: CMTimeRange

        /// (Copies: those given may be changed later.)
        private static func own(_ given: [AVVideoCompositionLayerInstruction]) -> Handed<[AVVideoCompositionLayerInstruction]> {
            Handed(value: given.map { $0.mutableCopy() as! AVVideoCompositionLayerInstruction })
        }

        public init(backgroundColor: CGColor? = nil, enablePostProcessing: Bool = true, layerInstructions: [AVVideoCompositionLayerInstruction] = [],
                    requiredSourceSampleDataTrackIDs: [CMPersistentTrackID] = [], timeRange: CMTimeRange = .zero) {
            self.backgroundColor = backgroundColor
            self.enablePostProcessing = enablePostProcessing
            layers = Self.own(layerInstructions)
            self.requiredSourceSampleDataTrackIDs = requiredSourceSampleDataTrackIDs
            self.timeRange = timeRange
        }
    }

    convenience init(configuration: Configuration) {
        let made = AVMutableVideoCompositionInstruction()
        made.backgroundColor = configuration.backgroundColor
        made.enablePostProcessing = configuration.enablePostProcessing
        made.layerInstructions = configuration.layerInstructions
        made.requiredSourceSampleDataTrackIDs = configuration.requiredSourceSampleDataTrackIDs.map { NSNumber(value: $0) }
        made.timeRange = configuration.timeRange
        self.init(made)
    }
}

// MARK: - Layers of Core Animation

public extension AVVideoCompositionCoreAnimationTool {
    struct Configuration {
        public var layers: [CALayer]
        public var containingLayer: CALayer
        public init(postProcessingAsVideoLayers layers: [CALayer], containingLayer: CALayer) {
            self.layers = layers
            self.containingLayer = containingLayer
        }
        public init(postProcessingAsVideoLayer layer: CALayer, containingLayer: CALayer) {
            self.init(postProcessingAsVideoLayers: [layer], containingLayer: containingLayer)
        }
    }

    convenience init(configuration: sending Configuration) {
        self.init(postProcessingAsVideoLayers: configuration.layers, in: configuration.containingLayer)
    }
}

// MARK: - Compositions

public extension AVVideoComposition {
    @objc(_sourceSampleDataTrackIDs) dynamic var sourceSampleDataTrackIDs: [CMPersistentTrackID] {
        @objc get { __sourceSampleDataTrackIDs.map(\.int32Value) }
    }
    var outputBufferDescription: [[CMTag]]? {
        __outputBufferDescription.map { $0.map(tags) }
    }
    var spatialVideoConfigurations: [AVSpatialVideoConfiguration] { __spatialVideoConfigurations.map { AVSpatialVideoConfiguration($0) } }
}

/// Tags as Core Media's collections, which is how Objective-C has them.
private func tags(_ collection: Any) -> [CMTag] {
    let collection = collection as! __CMTagCollection
    let count = __CMTagCollectionGetCount(collection)
    guard count > 0 else { return [] }
    return [__CMTag](unsafeUninitializedCapacity: count) { buffer, written in
        _ = __CMTagCollectionGetTags(collection, buffer.baseAddress!, count, &written)
    }.map { tag in
        let value: CMTag.Value = switch __CMTagGetValueDataType(tag) {
        case .float64: .float64(__CMTagGetFloat64Value(tag))
        case .osType: .osType(__CMTagGetOSTypeValue(tag))
        case .flags: .flags(__CMTagGetFlagsValue(tag))
        default: .int64(__CMTagGetSInt64Value(tag))
        }
        return CMTag(rawCategory: tag.category.rawValue, rawTagValue: value)
    }
}
private func collection(_ tags: [CMTag]) -> Any {
    let tags = tags.map { tag -> __CMTag in
        let category = __CMTagCategory(rawValue: tag.rawCategory)!
        return switch tag.rawTagValue {
        case .int64(let value): __CMTagMakeWithSInt64Value(category, value)
        case .float64(let value): __CMTagMakeWithFloat64Value(category, value)
        case .osType(let value): __CMTagMakeWithOSTypeValue(category, value)
        case .flags(let value): __CMTagMakeWithFlagsValue(category, value)
        @unknown default: fatalError("a tag's value of an unknown kind")
        }
    }
    var made: __CMTagCollection?
    _ = __CMTagCollectionCreate(nil, tags, tags.count, &made)
    return made!
}

public extension AVMutableVideoComposition {
    @objc(_sourceSampleDataTrackIDs) override dynamic var sourceSampleDataTrackIDs: [CMPersistentTrackID] {
        @objc get { __sourceSampleDataTrackIDs.map(\.int32Value) }
        @objc set { __sourceSampleDataTrackIDs = newValue.map { NSNumber(value: $0) } }
    }
}

public struct AVCIImageFilteringParameters {
    public let sourceImage: CIImage
    public let compositionTime: CMTime
    public let renderSize: CGSize
}

public struct AVCIImageFilteringResult {
    public let resultImage: CIImage
    public let ciContext: CIContext?
    public init(resultImage: CIImage, ciContext: CIContext? = nil) {
        self.resultImage = resultImage
        self.ciContext = ciContext
    }
}

extension AVVideoComposition: @unchecked Swift.Sendable {}

/// What an asset says of itself once its tracks are read.
private func readTracks(_ asset: AVAsset) async throws {
    let asset = Handed(value: asset)
    try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
        asset.value.loadValuesAsynchronously(forKeys: ["tracks", "duration"]) {
            var error: NSError?
            for key in ["tracks", "duration"] where asset.value.statusOfValue(forKey: key, error: &error) != .loaded {
                done.resume(throwing: error ?? AVError(.unknown) as any Error)
                return
            }
            done.resume()
        }
    }
}

private func insert(_ asset: AVAsset, _ range: CMTimeRange, _ time: CMTime, into composition: AVMutableComposition) throws {
    try composition.insertTimeRange(range, of: asset, at: time)
}

public extension AVMutableComposition {
    /// (Programs for older systems carry this themselves.)
    final func insertTimeRange(_ timeRange: CMTimeRange, of asset: AVAsset, at time: CMTime, isolation: isolated (any Actor)? = #isolation) async throws {
        try await readTracks(asset)
        try insert(asset, timeRange, time, into: self)
    }
}

public extension AVVideoComposition {
    nonisolated(nonsending) convenience init(applyingFiltersTo asset: AVAsset,
                                             applier: @escaping @Sendable (AVCIImageFilteringParameters) async throws -> AVCIImageFilteringResult) async throws {
        try await readTracks(asset)
        let made = AVVideoComposition(asset: asset) { request in
            let request = Handed(value: request)
            Task {
                do {
                    let result = try await applier(.init(sourceImage: request.value.sourceImage, compositionTime: request.value.compositionTime,
                                                         renderSize: request.value.renderSize))
                    request.value.finish(with: result.resultImage, context: result.ciContext)
                } catch {
                    request.value.finish(with: error)
                }
            }
        }
        self.init(made)
    }

    struct Configuration: Sendable {
        private struct Unsent: @unchecked Sendable {
            var tool: AVVideoCompositionCoreAnimationTool?
            var compositor: (any AVVideoCompositing.Type)?
            var instructions: [any AVVideoCompositionInstructionProtocol]
            var policy: AVVideoComposition.PerFrameHDRDisplayMetadataPolicy
        }
        private var unsent: Unsent
        public var animationTool: AVVideoCompositionCoreAnimationTool? { get { unsent.tool } set { unsent.tool = newValue } }
        public var colorPrimaries: String?
        public var colorTransferFunction: String?
        public var colorYCbCrMatrix: String?
        public var customVideoCompositorClass: (any AVVideoCompositing.Type)? { get { unsent.compositor } set { unsent.compositor = newValue } }
        public var frameDuration: CMTime
        public var instructions: [any AVVideoCompositionInstructionProtocol] { get { unsent.instructions } set { unsent.instructions = newValue } }
        public var outputBufferDescription: [[CMTag]]?
        public var spatialVideoConfigurations: [AVSpatialVideoConfiguration]
        public var perFrameHDRDisplayMetadataPolicy: AVVideoComposition.PerFrameHDRDisplayMetadataPolicy { get { unsent.policy } set { unsent.policy = newValue } }
        public var renderScale: Float
        public var renderSize: CGSize
        public var sourceSampleDataTrackIDs: [CMPersistentTrackID]
        public var sourceTrackIDForFrameTiming: CMPersistentTrackID

        public init(animationTool: AVVideoCompositionCoreAnimationTool? = nil, colorPrimaries: String? = nil, colorTransferFunction: String? = nil,
                    colorYCbCrMatrix: String? = nil, customVideoCompositorClass: (any AVVideoCompositing.Type)? = nil, frameDuration: CMTime = CMTime.zero,
                    instructions: [any AVVideoCompositionInstructionProtocol] = [any AVVideoCompositionInstructionProtocol](),
                    outputBufferDescription: [[CMTag]]? = nil,
                    perFrameHDRDisplayMetadataPolicy: AVVideoComposition.PerFrameHDRDisplayMetadataPolicy = .propagate, renderScale: Float = 1.0,
                    renderSize: CGSize = .zero, sourceSampleDataTrackIDs: [CMPersistentTrackID] = [CMPersistentTrackID](),
                    sourceTrackIDForFrameTiming: Int32 = CMPersistentTrackID.zero, spatialVideoConfigurations: [AVSpatialVideoConfiguration] = []) {
            unsent = Unsent(tool: animationTool, compositor: customVideoCompositorClass, instructions: instructions, policy: perFrameHDRDisplayMetadataPolicy)
            self.colorPrimaries = colorPrimaries
            self.colorTransferFunction = colorTransferFunction
            self.colorYCbCrMatrix = colorYCbCrMatrix
            self.frameDuration = frameDuration
            self.outputBufferDescription = outputBufferDescription
            self.renderScale = renderScale
            self.renderSize = renderSize
            self.sourceSampleDataTrackIDs = sourceSampleDataTrackIDs
            self.sourceTrackIDForFrameTiming = sourceTrackIDForFrameTiming
            self.spatialVideoConfigurations = spatialVideoConfigurations
        }

        nonisolated(nonsending) public init(for asset: AVAsset, prototypeInstruction: AVVideoCompositionInstruction? = nil) async throws {
            try await readTracks(asset)
            let made = prototypeInstruction.map { AVMutableVideoComposition(propertiesOf: asset, prototypeInstruction: $0) } ?? AVMutableVideoComposition(propertiesOf: asset)
            self.init(colorPrimaries: made.colorPrimaries, colorTransferFunction: made.colorTransferFunction, colorYCbCrMatrix: made.colorYCbCrMatrix,
                      frameDuration: made.frameDuration, instructions: made.instructions, perFrameHDRDisplayMetadataPolicy: made.perFrameHDRDisplayMetadataPolicy,
                      renderScale: made.renderScale, renderSize: made.renderSize, sourceTrackIDForFrameTiming: made.sourceTrackIDForFrameTiming,
                      spatialVideoConfigurations: made.spatialVideoConfigurations)
        }
    }

    convenience init(configuration: Configuration) {
        let made = AVMutableVideoComposition()
        made.animationTool = configuration.animationTool
        made.colorPrimaries = configuration.colorPrimaries
        made.colorTransferFunction = configuration.colorTransferFunction
        made.colorYCbCrMatrix = configuration.colorYCbCrMatrix
        made.customVideoCompositorClass = configuration.customVideoCompositorClass
        made.frameDuration = configuration.frameDuration
        made.instructions = configuration.instructions
        made.__outputBufferDescription = configuration.outputBufferDescription.map { $0.map(collection) }
        made.setValue(configuration.spatialVideoConfigurations.map(\.object), forKey: "spatialVideoConfigurations")
        made.perFrameHDRDisplayMetadataPolicy = configuration.perFrameHDRDisplayMetadataPolicy
        made.renderScale = configuration.renderScale
        made.renderSize = configuration.renderSize
        made.sourceSampleDataTrackIDs = configuration.sourceSampleDataTrackIDs
        made.sourceTrackIDForFrameTiming = configuration.sourceTrackIDForFrameTiming
        self.init(made)
    }
}

// MARK: - Compositors

public extension AVAsynchronousVideoCompositionRequest {
    @nonobjc var sourceSampleDataTrackIDs: [CMPersistentTrackID] { __sourceSampleDataTrackIDs.map(\.int32Value) }

    func sourceTaggedDynamicBuffers(byTrackID trackID: CMPersistentTrackID) -> [CMTaggedDynamicBuffer]? { nil }

    func sourceReadOnlyPixelBuffer(byTrackID trackID: CMPersistentTrackID) -> CVReadOnlyPixelBuffer? {
        nonisolated(unsafe) let frame = sourceFrame(byTrackID: trackID)
        return frame.map { CVReadOnlyPixelBuffer(unsafeBuffer: $0) }
    }
    func sourceReadySampleBuffer(byTrackID trackID: CMPersistentTrackID) -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent>? {
        nonisolated(unsafe) let sample = sourceSampleBuffer(byTrackID: trackID)
        return sample.map { CMReadySampleBuffer(unsafeBuffer: $0) }
    }
    func finish(withComposedPixelBuffer readOnlyPixelBuffer: CVReadOnlyPixelBuffer) {
        readOnlyPixelBuffer.withUnsafeBuffer { finish(withComposedVideoFrame: $0) }
    }
    func finish(withComposedTaggedBuffers taggedBuffers: [CMTaggedDynamicBuffer]) {
        taggedBuffers.withUnsafeTaggedBuffers { buffers in
            let contents = buffers.map { tagged -> AnyObject in
                switch tagged.buffer {
                case .pixelBuffer(let buffer): buffer
                case .sampleBuffer(let buffer): buffer
                @unknown default: fatalError("a tagged buffer of an unknown kind")
                }
            }
            var group: __CMTaggedBufferGroup?
            _ = __CMTaggedBufferGroupCreate(nil, buffers.map { collection($0.tags) } as CFArray, contents as CFArray, &group)
            __finish(withComposedTaggedBufferGroup: group!)
        }
    }
    func attach(_ spatialVideoConfiguration: AVSpatialVideoConfiguration, to pixelBuffer: inout CVMutablePixelBuffer) throws {
        pixelBuffer.withUnsafeBuffer { __attach(spatialVideoConfiguration.object, to: $0) }
    }
}

public extension AVVideoCompositionRenderContext {
    func makeMutablePixelBuffer() throws -> CVMutablePixelBuffer {
        nonisolated(unsafe) let made = newPixelBuffer()
        guard let made else { throw AVError(.unknown) }
        return CVMutablePixelBuffer(unsafeBuffer: made)
    }
}

// MARK: - Players' tagged frames

public extension AVVideoOutputSpecification {
    convenience init(tagCollections: [[CMTag]]) { self.init(__tagCollections: tagCollections.map(collection)) }
    func setOutputPixelBufferAttributes(_ pixelBufferAttributes: [String: Any]?, for tagCollection: [CMTag]) {
        __setOutputPixelBufferAttributes(pixelBufferAttributes, for: collection(tagCollection) as! __CMTagCollection)
    }
    func setOutputSettings(_ outputSettings: [String: any Sendable]?, for tagCollection: [CMTag]) {
        __setOutputSettings(outputSettings, for: collection(tagCollection) as! __CMTagCollection)
    }
    var preferredTagCollections: [[CMTag]] { __preferredTagCollections.map(tags) }
}

public extension AVPlayerVideoOutput.Configuration {
    var dataChannelDescription: [[CMTag]] { __dataChannelDescriptions.map(tags) }
}

public extension AVPlayerVideoOutput {
    private func pictures(_ hostTime: CMTime) -> (buffers: [([CMTag], CVPixelBuffer)], time: CMTime, configuration: Configuration)? {
        var shown = CMTime.invalid
        var configuration: Configuration?
        guard let group = __copyTaggedBufferGroup(forHostTime: hostTime, presentationTimeStamp: &shown, activeConfiguration: &configuration),
              let configuration else { return nil }
        return ((0..<__CMTaggedBufferGroupGetCount(group)).compactMap { index in
            __CMTaggedBufferGroupGetCVPixelBufferAtIndex(group, index).map { (tags(__CMTaggedBufferGroupGetTagCollectionAtIndex(group, index) as Any), $0) }
        }, shown, configuration)
    }

    func taggedBuffers(forHostTime hostTime: CMTime) -> (taggedBufferGroup: [CMTaggedBuffer], presentationTime: CMTime, activeConfiguration: Configuration)? {
        pictures(hostTime).map { ($0.buffers.map { CMTaggedBuffer(tags: $0.0, pixelBuffer: $0.1) }, $0.time, $0.configuration) }
    }

    struct Sample: Sendable {
        public let taggedBuffers: [CMTaggedDynamicBuffer]
        public let presentationTime: CMTime
        public let activeConfiguration: AVPlayerVideoOutput.Configuration
    }

    func sample(forHostTime hostTime: CMTime) -> Sample? {
        pictures(hostTime).map { found in
            Sample(taggedBuffers: found.buffers.map { tags, buffer in
                nonisolated(unsafe) let buffer = buffer
                return CMTaggedDynamicBuffer(tags: tags, content: CVReadOnlyPixelBuffer(unsafeBuffer: buffer))
            }, presentationTime: found.time, activeConfiguration: found.configuration)
        }
    }
}
