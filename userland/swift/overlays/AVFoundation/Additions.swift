// SPDX-License-Identifier: MIT OR Apache-2.0
// What Swift adds to classes that are Objective-C's: an export told as it goes, frames of a player
// that can't be written to, and numbers and formats without NSNumber.

import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

// MARK: - Exports

public extension AVAssetExportSession {
    enum State: Sendable {
        case pending
        case waiting
        case exporting(progress: Progress)
    }

    /// Every change of the export's state until it is over, and its progress at each interval.
    func states(updateInterval: TimeInterval = .infinity) -> some Sendable & AsyncSequence<State, Never> {
        let watch = ExportWatch(self, updateInterval)
        return AsyncStream(State.self) { told in
            told.onTermination = { _ in watch.stop() }
            watch.start(told)
        }
    }
}

private final class ExportWatch: @unchecked Sendable {
    /// (As macOS counts one: it doesn't know the size of what it writes.)
    private static let whole: Int64 = .max - (1 << 41) + 1
    private let session: AVAssetExportSession, interval: TimeInterval
    private let queue = DispatchQueue(label: "org.finch.AVAssetExportSession.states")
    private var observation: NSKeyValueObservation?
    private var timer: (any DispatchSourceTimer)?
    private var last: AVAssetExportSession.Status?
    private let progress: Progress

    init(_ session: AVAssetExportSession, _ interval: TimeInterval) {
        (self.session, self.interval) = (session, interval)
        progress = Progress(totalUnitCount: Self.whole)
        progress.kind = .file
        progress.isCancellable = true
        progress.cancellationHandler = { [weak session] in session?.cancelExport() }
    }

    func start(_ told: AsyncStream<AVAssetExportSession.State>.Continuation) {
        queue.async { [self] in
            guard tell(told) else { return }
            /* (the status it is told of: a short export is over before the queue gets to it) */
            observation = session.observe(\.status) { [weak self] session, _ in
                guard let self else { return }
                let status = session.status
                queue.async { _ = self.tell(told, status) }
            }
            _ = tell(told)
        }
    }

    func stop() {
        queue.async { [self] in
            observation?.invalidate()
            observation = nil
            timer?.cancel()
            timer = nil
        }
    }

    /// False once there is nothing more to tell.
    private func tell(_ told: AsyncStream<AVAssetExportSession.State>.Continuation, _ now: AVAssetExportSession.Status? = nil) -> Bool {
        let status = now ?? session.status
        guard status != last else { return true }
        last = status
        switch status {
        case .unknown: told.yield(.pending)
        case .waiting: told.yield(.waiting)
        case .exporting:
            progress.fileURL = session.outputURL
            told.yield(.exporting(progress: progress))
            if interval.isFinite, interval > 0, timer == nil {
                let made = DispatchSource.makeTimerSource(queue: queue)
                made.schedule(deadline: .now() + interval, repeating: interval)
                made.setEventHandler { [self] in
                    guard session.status == .exporting else { return }
                    progress.completedUnitCount = Int64(Double(Self.whole) * Double(min(max(session.progress, 0), 1)))
                    told.yield(.exporting(progress: progress))
                }
                timer = made
                made.resume()
            }
        default:
            if status == .completed { progress.completedUnitCount = Self.whole }
            told.finish()
            return false
        }
        return true
    }
}

// MARK: - Movies and compositions

public extension AVMutableMovieTrack {
    func append(_ sampleBuffer: CMReadySampleBuffer<CMSampleBuffer.DynamicContent>) throws -> (decodeTime: CMTime, presentationTime: CMTime) {
        var decode = CMTime.invalid, presentation = CMTime.invalid
        try sampleBuffer.withUnsafeSampleBuffer { try append($0, decodeTime: &decode, presentationTime: &presentation) }
        return (decode, presentation)
    }
}

// MARK: - Players' frames

public extension AVPlayerItemVideoOutput {
    convenience init(pixelBufferAttributes: CVPixelBufferAttributes) {
        self.init(pixelBufferAttributes: pixelBufferAttributes.rawAttributes as [String: Any])
    }

    func pixelBufferAndDisplayTime(forItemTime itemTime: CMTime) -> (pixelBuffer: CVReadOnlyPixelBuffer?, itemTimeForDisplay: CMTime) {
        var shown = CMTime.invalid
        nonisolated(unsafe) let buffer = copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: &shown)
        return (buffer.map { CVReadOnlyPixelBuffer(unsafeBuffer: $0) }, shown)
    }
}

public extension AVPlayerLayer {
    func displayedReadOnlyPixelBuffer() -> CVReadOnlyPixelBuffer? {
        nonisolated(unsafe) let buffer = displayedPixelBuffer()
        return buffer.map { CVReadOnlyPixelBuffer(unsafeBuffer: $0) }
    }
}

// MARK: - Tags

public extension Array where Element == CMTag {
    static func monoscopicForVideoOutput() -> [CMTag] { forVideoOutput([]) }
    static func stereoscopicForVideoOutput() -> [CMTag] { forVideoOutput([.leftEye, .rightEye]) }
    private static func forVideoOutput(_ eyes: CMStereoViewComponents) -> [CMTag] {
        [.stereoView(eyes), .mediaType(.video), .packingType(.none), .projectionType(.rectangular)]
    }
}

// MARK: - Variants

public extension AVAssetVariant.VideoAttributes {
    @nonobjc var nominalFrameRate: Double? { __nominalFrameRate > 0 ? __nominalFrameRate : nil }
    @nonobjc var codecTypes: [CMVideoCodecType] { __codecTypes.map(\.uint32Value) }
}
public extension AVAssetVariant.AudioAttributes {
    @nonobjc var formatIDs: [AudioFormatID] { __formatIDs.map(\.uint32Value) }
}
public extension AVAssetVariant.AudioAttributes.RenditionSpecificAttributes {
    @nonobjc var channelCount: Int? { __channelCount > 0 ? __channelCount : nil }
}

// MARK: - Capture

public extension AVCapturePhotoOutput {
    @nonobjc var availablePhotoPixelFormatTypes: [OSType] { __availablePhotoPixelFormatTypes.map(\.uint32Value) }
}
public extension AVCaptureVideoDataOutput {
    @nonobjc var availableVideoPixelFormatTypes: [OSType] { __availableVideoCVPixelFormatTypes.map(\.uint32Value) }
}
