// SPDX-License-Identifier: MIT OR Apache-2.0
// Reading and writing media with Swift's concurrency: images from a movie as they
// are made, what an asset reader gives and what an asset writer takes, awaited.

import Foundation
import AVFoundation
import CoreMedia
import CoreVideo

/// What is handed from one task to another, by one at a time.
struct Handed<Value>: @unchecked Sendable { let value: Value }

// MARK: - Images

public extension AVAssetImageGenerator {
    /// The images at some times, each when it is made.
    struct Images: AsyncSequence, AsyncIteratorProtocol {
        @frozen public enum Element: Sendable {
            case success(requestedTime: CMTime, image: CGImage, actualTime: CMTime)
            case failure(requestedTime: CMTime, error: any Error)

            public var requestedTime: CMTime {
                switch self {
                case .success(let time, _, _), .failure(let time, _): return time
                }
            }
            public var image: CGImage {
                get throws {
                    switch self {
                    case .success(_, let image, _): return image
                    case .failure(_, let error): throw error
                    }
                }
            }
            public var actualTime: CMTime {
                get throws {
                    switch self {
                    case .success(_, _, let time): return time
                    case .failure(_, let error): throw error
                    }
                }
            }
        }

        private var made: AsyncStream<Element>.Iterator

        init(_ generator: AVAssetImageGenerator, _ times: [CMTime]) {
            let (stream, output) = AsyncStream.makeStream(of: Element.self)
            made = stream.makeAsyncIterator()
            guard !times.isEmpty else {
                output.finish()
                return
            }
            let left = Handed(value: Countdown(times.count)), from = Handed(value: generator)
            output.onTermination = { if case .cancelled = $0 { from.value.cancelAllCGImageGeneration() } }
            generator.generateCGImagesAsynchronously(forTimes: times.map { NSValue(time: $0) }) { requested, image, actual, _, error in
                if let image { output.yield(.success(requestedTime: requested, image: image, actualTime: actual)) }
                else { output.yield(.failure(requestedTime: requested, error: error ?? AVError(.unknown))) }
                if left.value.isLast() { output.finish() }
            }
        }

        public func makeAsyncIterator() -> Images { self }
        public mutating func next() async -> Element? { await made.next() }
    }

    func images(for times: [CMTime]) -> sending Images { Images(self, times) }
}

private final class Countdown {
    private let lock = NSLock()
    private var left: Int
    init(_ count: Int) { left = count }
    func isLast() -> Bool { lock.withLock { left -= 1; return left == 0 } }
}

// MARK: - Reading

public extension AVAssetReaderOutput {
    protocol SupportedPayload {}

    /// What an output gives, one after the other.
    class Provider<Payload: SupportedPayload> {
        private let queue = DispatchQueue(label: "AVAssetReaderOutput.Provider")
        private let take: Handed<() throws -> Payload?>

        init(_ take: @escaping () throws -> Payload?) { self.take = Handed(value: take) }

        nonisolated(nonsending) public func next() async throws -> Payload? {
            let take = take, queue = queue
            /* (what is next may still have to be decoded) */
            let taken: Handed<Payload?> = try await withCheckedThrowingContinuation { waiting in
                queue.async { waiting.resume(with: Result { Handed(value: try take.value()) }) }
            }
            return taken.value
        }
    }

    /// Has an output read again, in other parts of the asset.
    class RandomAccessController {
        private let output: AVAssetReaderOutput
        init(_ output: AVAssetReaderOutput) { self.output = output }
        public func resetForReading(timeRanges: [CMTimeRange]) { output.reset(forReadingTimeRanges: timeRanges.map { NSValue(timeRange: $0) }) }
        public func markConfigurationAsFinal() { output.markConfigurationAsFinal() }
    }
}

extension CMReadySampleBuffer: AVAssetReaderOutput.SupportedPayload where Content == CMSampleBuffer.DynamicContent {}
extension AVTimedMetadataGroup: AVAssetReaderOutput.SupportedPayload {}
extension AVCaptionGroup: AVAssetReaderOutput.SupportedPayload {}
extension AVCaptionGroup: @unchecked Swift.Sendable {}

public extension AVAssetReaderOutput.Provider where Payload == AVCaptionGroup {
    /// Those that start with the group; the others were in the one before.
    func captionsNotPresentInPreviousGroups(in captionGroup: AVCaptionGroup) -> [AVCaption] {
        captionGroup.captions.filter { $0.timeRange.start == captionGroup.timeRange.start }
    }
}

public extension AVAssetReader {
    /// Starts reading, or says why it can't.
    func start() throws {
        if !startReading() { throw error ?? AVError(.unknown) }
    }

    /// Adds an output; `take` gives its next, and nil there is an error only when reading failed.
    private func provider<Payload>(_ output: AVAssetReaderOutput, _ take: @escaping () -> Payload?) -> AVAssetReaderOutput.Provider<Payload> {
        add(output)
        return .init { [self] in
            if let next = take() { return next }
            if status == .failed { throw error ?? AVError(.unknown) }
            return nil
        }
    }

    private func samples(_ output: AVAssetReaderOutput) -> AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>> {
        provider(output) {
            nonisolated(unsafe) let next = output.copyNextSampleBuffer()
            return next.map { CMReadySampleBuffer(unsafeBuffer: $0) }
        }
    }

    private func metadata(_ output: AVAssetReaderTrackOutput) -> AVAssetReaderOutput.Provider<AVTimedMetadataGroup> {
        let adaptor = AVAssetReaderOutputMetadataAdaptor(assetReaderTrackOutput: output)
        return provider(output) { adaptor.nextTimedMetadataGroup() }
    }

    private func captions(_ output: AVAssetReaderTrackOutput, _ delegate: (any AVAssetReaderCaptionValidationHandling)?) -> AVAssetReaderOutput.Provider<AVCaptionGroup> {
        let adaptor = AVAssetReaderOutputCaptionAdaptor(assetReaderTrackOutput: output)
        adaptor.validationDelegate = delegate
        return provider(output) { adaptor.nextCaptionGroup() }
    }

    func outputProvider(for output: AVAssetReaderOutput) -> sending AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>> {
        nonisolated(unsafe) let made = samples(output)
        return made
    }

    func outputProviderWithRandomAccess(for output: AVAssetReaderOutput)
        -> sending (AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>, AVAssetReaderOutput.RandomAccessController) {
        output.supportsRandomAccess = true
        nonisolated(unsafe) let made = (samples(output), AVAssetReaderOutput.RandomAccessController(output))
        return made
    }

    func outputMetadataProvider(for output: AVAssetReaderTrackOutput) -> sending AVAssetReaderOutput.Provider<AVTimedMetadataGroup> {
        nonisolated(unsafe) let made = metadata(output)
        return made
    }

    func outputMetadataProviderWithRandomAccess(for output: AVAssetReaderTrackOutput)
        -> sending (AVAssetReaderOutput.Provider<AVTimedMetadataGroup>, AVAssetReaderOutput.RandomAccessController) {
        output.supportsRandomAccess = true
        nonisolated(unsafe) let made = (metadata(output), AVAssetReaderOutput.RandomAccessController(output))
        return made
    }

    func outputCaptionProvider(for output: AVAssetReaderTrackOutput, validationDelegate: (any AVAssetReaderCaptionValidationHandling)? = nil)
        -> sending AVAssetReaderOutput.Provider<AVCaptionGroup> {
        nonisolated(unsafe) let made = captions(output, validationDelegate)
        return made
    }

    func outputCaptionProviderWithRandomAccess(for output: AVAssetReaderTrackOutput, validationDelegate: (any AVAssetReaderCaptionValidationHandling)? = nil)
        -> sending (AVAssetReaderOutput.Provider<AVCaptionGroup>, AVAssetReaderOutput.RandomAccessController) {
        output.supportsRandomAccess = true
        nonisolated(unsafe) let made = (captions(output, validationDelegate), AVAssetReaderOutput.RandomAccessController(output))
        return made
    }
}

// MARK: - Writing

/// An input and the writer it was added to.
final class Fed {
    let input: AVAssetWriterInput
    private unowned(safe) let writer: AVAssetWriter

    init(_ input: AVAssetWriterInput, _ writer: AVAssetWriter) {
        self.input = input
        self.writer = writer
        writer.add(input)
    }

    /// Whether it was taken: not when the input isn't ready, and what went wrong when writing failed.
    func immediately(_ append: () -> Bool) throws -> Bool {
        if writer.status == .writing, input.isReadyForMoreMediaData, append() { return true }
        if writer.status == .failed { throw writer.error ?? AVError(.unknown) }
        return false
    }

    nonisolated(nonsending) func whenReady(_ append: () -> Bool) async throws {
        while !(try immediately(append)) {
            if writer.status == .cancelled { throw writer.error ?? AVError(.operationCancelled) }
            if writer.status == .completed { throw AVError(.operationNotAllowed) }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    /// The end of a pass, when there may be more of them, or of the input.
    func finish() {
        if input.canPerformMultiplePasses { input.markCurrentPassAsFinished() } else { input.markAsFinished() }
    }
}

public extension AVAssetWriterInput {
    class SampleBufferReceiver {
        private let fed: Fed
        init(_ fed: Fed) { self.fed = fed }

        nonisolated(nonsending) public func append(_ sampleBuffer: CMReadySampleBuffer<CMSampleBuffer.DynamicContent>) async throws {
            try await fed.whenReady { sampleBuffer.withUnsafeSampleBuffer { fed.input.append($0) } }
        }
        public func appendImmediately(_ sampleBuffer: CMReadySampleBuffer<CMSampleBuffer.DynamicContent>) throws -> Bool {
            try fed.immediately { sampleBuffer.withUnsafeSampleBuffer { fed.input.append($0) } }
        }
        public func finish() { fed.finish() }
    }

    class MetadataReceiver {
        private let fed: Fed, adaptor: AVAssetWriterInputMetadataAdaptor
        init(_ fed: Fed, _ adaptor: AVAssetWriterInputMetadataAdaptor) { (self.fed, self.adaptor) = (fed, adaptor) }

        nonisolated(nonsending) public func append(_ timedMetadataGroup: AVTimedMetadataGroup) async throws {
            try await fed.whenReady { adaptor.append(timedMetadataGroup) }
        }
        public func appendImmediately(_ timedMetadataGroup: AVTimedMetadataGroup) throws -> Bool {
            try fed.immediately { adaptor.append(timedMetadataGroup) }
        }
        public func finish() { fed.finish() }
    }

    class CaptionReceiver {
        private let fed: Fed, adaptor: AVAssetWriterInputCaptionAdaptor
        init(_ fed: Fed, _ adaptor: AVAssetWriterInputCaptionAdaptor) { (self.fed, self.adaptor) = (fed, adaptor) }

        nonisolated(nonsending) public func append(_ caption: AVCaption) async throws {
            try await fed.whenReady { adaptor.append(caption) }
        }
        nonisolated(nonsending) public func append(_ captionGroup: AVCaptionGroup) async throws {
            try await fed.whenReady { adaptor.append(captionGroup) }
        }
        public func appendImmediately(_ caption: AVCaption) throws -> Bool {
            try fed.immediately { adaptor.append(caption) }
        }
        public func appendImmediately(_ captionGroup: AVCaptionGroup) throws -> Bool {
            try fed.immediately { adaptor.append(captionGroup) }
        }
        public func finish() { fed.finish() }
    }

    class PixelBufferReceiver {
        private let fed: Fed, adaptor: AVAssetWriterInputPixelBufferAdaptor
        private let attributes: CVPixelBufferCreationAttributes?

        init(_ fed: Fed, _ adaptor: AVAssetWriterInputPixelBufferAdaptor, _ attributes: CVPixelBufferCreationAttributes?) {
            (self.fed, self.adaptor, self.attributes) = (fed, adaptor, attributes)
        }

        public var sourcePixelBufferAttributes: CVPixelBufferCreationAttributes? { attributes }

        /// (There once writing has started.)
        public var pixelBufferPool: CVMutablePixelBuffer.Pool? {
            nonisolated(unsafe) let pool = adaptor.pixelBufferPool
            return pool.map { CVMutablePixelBuffer.Pool(unsafePool: $0) }
        }

        nonisolated(nonsending) public func append(_ pixelBuffer: CVReadOnlyPixelBuffer, with presentationTime: CMTime) async throws {
            try await fed.whenReady { pixelBuffer.withUnsafeBuffer { adaptor.append($0, withPresentationTime: presentationTime) } }
        }
        public func appendImmediately(_ pixelBuffer: CVReadOnlyPixelBuffer, with presentationTime: CMTime) throws -> Bool {
            try fed.immediately { pixelBuffer.withUnsafeBuffer { adaptor.append($0, withPresentationTime: presentationTime) } }
        }
        public func finish() { fed.finish() }
    }

    /// Says what each pass over the media is to give again.
    class MultiPassController {
        private let input: AVAssetWriterInput
        init(_ input: AVAssetWriterInput) { self.input = input }

        /// (nil when there is to be one pass only, which is known once writing has started)
        public var passDescriptions: (some AsyncSequence<AVAssetWriterInputPassDescription, Never>)? {
            input.canPerformMultiplePasses ? PassDescriptions(input) : nil
        }
    }
}

struct PassDescriptions: AsyncSequence {
    private let stream: AsyncStream<AVAssetWriterInputPassDescription>

    init(_ input: AVAssetWriterInput) {
        let (stream, output) = AsyncStream.makeStream(of: AVAssetWriterInputPassDescription.self)
        self.stream = stream
        let from = Handed(value: input)
        input.respondToEachPassDescription(on: DispatchQueue(label: "AVAssetWriterInput.MultiPassController")) {
            if let pass = from.value.currentPassDescription {
                output.yield(pass)
            } else {
                from.value.markAsFinished()
                output.finish()
            }
        }
    }

    func makeAsyncIterator() -> AsyncStream<AVAssetWriterInputPassDescription>.Iterator { stream.makeAsyncIterator() }
}

public extension AVAssetWriter {
    /// Starts writing, or says why it can't.
    func start() throws {
        if !startWriting() { throw error ?? AVError(.unknown) }
    }

    private func passes(_ input: AVAssetWriterInput) -> AVAssetWriterInput.MultiPassController {
        input.performsMultiPassEncodingIfSupported = true
        return .init(input)
    }

    private func metadata(_ input: AVAssetWriterInput) -> AVAssetWriterInput.MetadataReceiver {
        let adaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: input)
        return .init(Fed(input, self), adaptor)
    }

    private func captions(_ input: AVAssetWriterInput) -> AVAssetWriterInput.CaptionReceiver {
        let adaptor = AVAssetWriterInputCaptionAdaptor(assetWriterInput: input)
        return .init(Fed(input, self), adaptor)
    }

    private func pixels(_ input: AVAssetWriterInput, _ attributes: CVPixelBufferCreationAttributes?) -> AVAssetWriterInput.PixelBufferReceiver {
        let given = attributes.map { CVPixelBufferAttributes($0).rawAttributes as [String: Any] }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: given)
        return .init(Fed(input, self), adaptor, attributes)
    }

    func inputReceiver(for input: AVAssetWriterInput) -> sending AVAssetWriterInput.SampleBufferReceiver {
        nonisolated(unsafe) let made = AVAssetWriterInput.SampleBufferReceiver(Fed(input, self))
        return made
    }

    func inputReceiverRequestingMultiPass(for input: AVAssetWriterInput)
        -> sending (AVAssetWriterInput.SampleBufferReceiver, AVAssetWriterInput.MultiPassController) {
        nonisolated(unsafe) let made = (AVAssetWriterInput.SampleBufferReceiver(Fed(input, self)), passes(input))
        return made
    }

    func inputMetadataReceiver(for input: AVAssetWriterInput) -> sending AVAssetWriterInput.MetadataReceiver {
        nonisolated(unsafe) let made = metadata(input)
        return made
    }

    func inputMetadataReceiverRequestingMultiPass(for input: AVAssetWriterInput)
        -> sending (AVAssetWriterInput.MetadataReceiver, AVAssetWriterInput.MultiPassController) {
        nonisolated(unsafe) let made = (metadata(input), passes(input))
        return made
    }

    func inputCaptionReceiver(for input: AVAssetWriterInput) -> sending AVAssetWriterInput.CaptionReceiver {
        nonisolated(unsafe) let made = captions(input)
        return made
    }

    func inputCaptionReceiverRequestingMultiPass(for input: AVAssetWriterInput)
        -> sending (AVAssetWriterInput.CaptionReceiver, AVAssetWriterInput.MultiPassController) {
        nonisolated(unsafe) let made = (captions(input), passes(input))
        return made
    }

    func inputPixelBufferReceiver(for input: AVAssetWriterInput, pixelBufferAttributes attributes: CVPixelBufferCreationAttributes?)
        -> sending AVAssetWriterInput.PixelBufferReceiver {
        nonisolated(unsafe) let made = pixels(input, attributes)
        return made
    }

    func inputPixelBufferReceiverRequestingMultiPass(for input: AVAssetWriterInput, pixelBufferAttributes attributes: CVPixelBufferCreationAttributes?)
        -> sending (AVAssetWriterInput.PixelBufferReceiver, AVAssetWriterInput.MultiPassController) {
        nonisolated(unsafe) let made = (pixels(input, attributes), passes(input))
        return made
    }
}

// MARK: - Sample buffers elsewhere

public extension AVTimedMetadataGroup {
    convenience init?(sampleBuffer: CMReadySampleBuffer<CMSampleBuffer.DynamicContent>) {
        self.init(sampleBuffer: sampleBuffer.withUnsafeSampleBuffer { Handed(value: $0) }.value)
    }
}
