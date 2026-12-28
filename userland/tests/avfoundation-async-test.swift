/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Reading and writing with Swift's concurrency: AVAssetImageGenerator.images(for:), the readers'
 * providers with random access and the writers' receivers. The same lines on macOS and on Finch.
 * (macOS has no pool of pixel buffers when attributes are given, and reading several ranges of
 * stored samples can stop there for good: neither is compared.) */
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

func t(_ x: CMTime) -> String { x.isValid ? "\(x.value)/\(x.timescale)" : "invalid" }
func e(_ x: any Error) -> String { let n = x as NSError; return "\(type(of: x)) \(n.domain) \(n.code) \((n.userInfo[NSUnderlyingErrorKey] as? NSError)?.code ?? 0)" }
func attrs(_ a: CVPixelBufferCreationAttributes?) -> String { a.map { "\($0.size) \($0.pixelFormatType)" } ?? "nil" }
/// (macOS isn't always ready at once.)
func soon(_ taken: () throws -> Bool) async throws -> Bool {
    for _ in 0..<400 {
        if try taken() { return true }
        try await Task.sleep(nanoseconds: 5_000_000)
    }
    return false
}
func library(_ symbol: String) -> String {
    var info = Dl_info()
    guard let at = dlsym(UnsafeMutableRawPointer(bitPattern: -2), symbol), dladdr(at, &info) != 0 else { return "none" }
    return String(cString: info.dli_fname)
}

func tell(_ url: URL) async throws {
    let a = AVURLAsset(url: url)
    print("  made \(t(try await a.load(.duration)))")
    for tr in try await a.load(.tracks) {
        let r = try AVAssetReader(asset: a), p = r.outputProvider(for: AVAssetReaderTrackOutput(track: tr, outputSettings: nil))
        try r.start()
        var s: [String] = []
        while let b = try await p.next() { if b.sampleCount > 0 { s.append("\(t(b.presentationTimeStamp))x\(b.sampleCount)") } }
        print("  \(tr.mediaType.rawValue) \(tr.timeRange.duration.seconds) \(s.count) \(s.first ?? "") \(s.last ?? "")")
    }
}

@main struct AsyncTest {
    static func main() async throws {
        setvbuf(stdout, nil, _IONBF, 0)
        FileHandle.standardError.write(Data("\(library("AVMediaTypeVideo")) \(library("$sSo13AVAssetReaderC12AVFoundationE5startyyKF"))\n".utf8))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("finch-avfoundation-async-\(getpid())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("source.mov")
        try AVFoundationOverlayTestMovie().write(to: source)
        let asset = AVURLAsset(url: source), tracks = try await asset.load(.tracks)
        try await read(asset, tracks, dir)
        try await write(asset, tracks, dir)
        try await metadata(asset, tracks, dir)
        try await captions(dir)
    }

    static func read(_ asset: AVURLAsset, _ tracks: [AVAssetTrack], _ dir: URL) async throws {
        let gen = AVAssetImageGenerator(asset: asset)
        var n = 0
        for await r in gen.images(for: [CMTime(value: 1, timescale: 6), .zero, CMTime(value: 900, timescale: 1), .invalid]) {
            n += 1
            print("image \(t(r.requestedTime))")
            do { print("  \(try r.image.width) \(t(try r.actualTime))") } catch { print("  \(e(error))") }
            do { print("  \(t(try r.actualTime))") } catch { print("  \(e(error))") }
        }
        for tr in tracks {
            print("track", tr.mediaType.rawValue)
            let reader = try AVAssetReader(asset: asset)
            let out = AVAssetReaderTrackOutput(track: tr, outputSettings: nil)
            let p = reader.outputProvider(for: out)
            print("outputs", reader.outputs.count, reader.status.rawValue)
            try reader.start()
            print("status", reader.status.rawValue)
            var c = 0
            while let b = try await p.next() { c += 1; print("  ", t(b.presentationTimeStamp), t(b.duration), b.sampleCount) }
            print("count", c, reader.status.rawValue, try await p.next() == nil)
        }
        do {
            let reader = try AVAssetReader(asset: asset)
            let p = reader.outputProvider(for: AVAssetReaderTrackOutput(track: tracks[0], outputSettings: nil))
            try reader.start()
            _ = try await p.next()
            reader.cancelReading()
            do { print("after cancel", try await p.next() == nil) } catch { print("after cancel", e(error)) }
            print(reader.status.rawValue)
        }
        do {
            let reader = try AVAssetReader(asset: asset)
            let (p, r) = reader.outputProviderWithRandomAccess(for: AVAssetReaderTrackOutput(track: tracks[0], outputSettings: nil))
            print("random", reader.outputs[0].supportsRandomAccess)
            try reader.start()
            var c = 0
            while let _ = try await p.next() { c += 1 }
            print("count", c, reader.status.rawValue)
            r.resetForReading(timeRanges: [CMTimeRange(start: CMTime(value: 1, timescale: 6), duration: CMTime(value: 1, timescale: 6))])
            c = 0
            while let b = try await p.next() { c += 1; print("  ", t(b.presentationTimeStamp), b.sampleCount) }
            print("count", c, reader.status.rawValue)
            r.markConfigurationAsFinal()
            print(try await p.next() == nil, reader.status.rawValue)
        }
        do {
            let reader = try AVAssetReader(asset: asset)
            let p = reader.outputProvider(for: AVAssetReaderTrackOutput(track: tracks[0], outputSettings: nil))
            try reader.start()
            let task = Task { () -> String in
                try? await Task.sleep(nanoseconds: 1)
                do { return "cancelled task: \(try await p.next() == nil)" } catch { return "cancelled task: \(e(error))" }
            }
            task.cancel()
            print(await task.value, reader.status.rawValue)
        }
    }

    static func write(_ asset: AVURLAsset, _ tracks: [AVAssetTrack], _ dir: URL) async throws {
        print("== copy")
        do {
            let url = dir.appendingPathComponent("copy.mov")
            let w = try AVAssetWriter(outputURL: url, fileType: .mov)
            let reader = try AVAssetReader(asset: asset)
            var pairs: [(AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>, AVAssetWriterInput.SampleBufferReceiver, AVAssetWriterInput)] = []
            for tr in tracks {
                let input = AVAssetWriterInput(mediaType: tr.mediaType, outputSettings: nil, sourceFormatHint: (try await tr.load(.formatDescriptions))[0])
                input.expectsMediaDataInRealTime = false
                let r = w.inputReceiver(for: input)
                print("inputs", w.inputs.count, input.isReadyForMoreMediaData)
                pairs.append((reader.outputProvider(for: AVAssetReaderTrackOutput(track: tr, outputSettings: nil)), r, input))
            }
            try reader.start()
            try w.start()
            print("status", w.status.rawValue)
            w.startSession(atSourceTime: .zero)
            for (p, r, i) in pairs {
                var c = 0
                while let b = try await p.next() {
                    if b.sampleCount == 0 { continue }
                    if c == 1 { print("immediately", try await soon { try r.appendImmediately(b) }) } else { try await r.append(b) }
                    c += 1
                }
                r.finish()
                print("appended", c, i.isReadyForMoreMediaData)
            }
            await w.finishWriting()
            print("status", w.status.rawValue)
            try await tell(url)
        }
        print("== after the end")
        do {
            let url = dir.appendingPathComponent("late.mov")
            let w = try AVAssetWriter(outputURL: url, fileType: .mov)
            let reader = try AVAssetReader(asset: asset)
            let tr = tracks[1]
            let r = w.inputReceiver(for: AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: (try await tr.load(.formatDescriptions))[0]))
            let p = reader.outputProvider(for: AVAssetReaderTrackOutput(track: tr, outputSettings: nil))
            try reader.start()
            let b = try await p.next()!
            try w.start(); w.startSession(atSourceTime: .zero)
            w.cancelWriting()
            do { print("immediately", try r.appendImmediately(b)) } catch { print(e(error)) }
        }
        print("== pixels")
        do {
            let url = dir.appendingPathComponent("px.mov")
            let w = try AVAssetWriter(outputURL: url, fileType: .mov)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.jpeg, AVVideoWidthKey: 64, AVVideoHeightKey: 48])
            let at = CVPixelBufferCreationAttributes(pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA), size: .init(width: 64, height: 48))
            let r = w.inputPixelBufferReceiver(for: input, pixelBufferAttributes: at)
            print("attributes", attrs(r.sourcePixelBufferAttributes), "pool", r.pixelBufferPool == nil)
            try w.start(); w.startSession(atSourceTime: .zero)
            for i in 0..<5 {
                let pool = r.pixelBufferPool
                let m = pool == nil ? try CVMutablePixelBuffer(at) : try pool!.makeMutablePixelBuffer()
                let b = CVReadOnlyPixelBuffer(m)
                if i == 2 { print("immediately", try await soon { try r.appendImmediately(b, with: CMTime(value: Int64(i), timescale: 10)) }) }
                else { try await r.append(b, with: CMTime(value: Int64(i), timescale: 10)) }
            }
            r.finish()
            await w.finishWriting()
            print("status", w.status.rawValue)
            try await tell(url)
        }
        print("== pixels without attributes")
        do {
            let w = try AVAssetWriter(outputURL: dir.appendingPathComponent("px2.mov"), fileType: .mov)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.jpeg, AVVideoWidthKey: 64, AVVideoHeightKey: 48])
            let r = w.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
            try w.start(); w.startSession(atSourceTime: .zero)
            print("attributes", attrs(r.sourcePixelBufferAttributes), "pool", r.pixelBufferPool == nil, attrs(r.pixelBufferPool?.pixelBufferAttributes))
            w.cancelWriting()
        }
        print("== multi pass")
        do {
            let w = try AVAssetWriter(outputURL: dir.appendingPathComponent("mp.mov"), fileType: .mov)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.jpeg, AVVideoWidthKey: 64, AVVideoHeightKey: 48])
            let (r, c) = w.inputPixelBufferReceiverRequestingMultiPass(for: input, pixelBufferAttributes: nil)
            print(input.performsMultiPassEncodingIfSupported, input.canPerformMultiplePasses)
            try w.start(); w.startSession(atSourceTime: .zero)
            print(input.canPerformMultiplePasses, c.passDescriptions == nil)
            if let d = c.passDescriptions {
                var k = 0
                for await x in d {
                    k += 1
                    print("pass", x.sourceTimeRanges.map { "\($0.timeRangeValue.start.seconds)+\($0.timeRangeValue.duration.seconds)" })
                    let m = try CVMutablePixelBuffer(.init(pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA), size: .init(width: 64, height: 48)))
                    try await r.append(CVReadOnlyPixelBuffer(m), with: .zero)
                    r.finish()
                }
                print("passes", k)
            }
            await w.finishWriting()
            print("status", w.status.rawValue)
        }
    }

    static func metadata(_ asset: AVURLAsset, _ tracks: [AVAssetTrack], _ dir: URL) async throws {
        print("== metadata")
        do {
            let url = dir.appendingPathComponent("md.mov")
            let w = try AVAssetWriter(outputURL: url, fileType: .mov)
            let item = AVMutableMetadataItem()
            item.identifier = .commonIdentifierTitle
            item.identifier = AVMetadataItem.identifier(forKey: "org.finch.note", keySpace: .quickTimeMetadata)
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            item.value = "one" as NSString
            let g = AVTimedMetadataGroup(items: [item], timeRange: CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 2)))
            let input = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: g.copyFormatDescription())
            let r = w.inputMetadataReceiver(for: input)
            try w.start(); w.startSession(atSourceTime: .zero)
            try await r.append(g)
            print("immediately", try await soon { try r.appendImmediately(AVTimedMetadataGroup(items: [item], timeRange: CMTimeRange(start: CMTime(value: 1, timescale: 2), duration: CMTime(value: 1, timescale: 2)))) })
            r.finish()
            await w.finishWriting()
            print("status", w.status.rawValue, w.error.map(e) ?? "")
            let a = AVURLAsset(url: url), reader = try AVAssetReader(asset: a)
            let p = reader.outputMetadataProvider(for: AVAssetReaderTrackOutput(track: try await a.load(.tracks)[0], outputSettings: nil))
            try reader.start()
            while let g = try await p.next() { print("  group", t(g.timeRange.start), t(g.timeRange.duration), g.items.map { "\($0.identifier?.rawValue ?? "") \($0.stringValue ?? "")" }) }
            print("  status", reader.status.rawValue)
        }
    }

    static func captions(_ dir: URL) async throws {
        print("== captions")
        func show(_ g: AVCaptionGroup, _ fresh: [AVCaption]) {
            print("  group", t(g.timeRange.start), t(g.timeRange.duration), g.captions.map(\.text), fresh.map(\.text))
        }
        func at(_ s: Int64, _ d: Int64) -> CMTimeRange { CMTimeRange(start: CMTime(value: s, timescale: 1), duration: CMTime(value: d, timescale: 1)) }
        for (name, type, groups) in [("c.mov", AVFileType.mov, false), ("c.scc", .SCC, true)] {
            let url = dir.appendingPathComponent(name)
            let w = try AVAssetWriter(outputURL: url, fileType: type)
            let input = AVAssetWriterInput(mediaType: .closedCaption, outputSettings: nil,
                                           sourceFormatHint: try CMFormatDescription(mediaType: .closedCaption, mediaSubType: .closedCaption608Shim))
            let r = w.inputCaptionReceiver(for: input)
            try w.start(); w.startSession(atSourceTime: .zero)
            if groups {
                try await r.append(AVCaptionGroup(captions: [AVCaption("one", timeRange: at(1, 1))], timeRange: at(1, 1)))
                print("immediately", try await soon { try r.appendImmediately(AVCaptionGroup(captions: [AVCaption("two", timeRange: at(2, 1))], timeRange: at(2, 1))) })
            } else {
                try await r.append(AVCaption("one", timeRange: at(1, 1)))
                print("immediately", try await soon { try r.appendImmediately(AVCaption("two", timeRange: at(2, 1))) })
            }
            r.finish()
            await w.finishWriting()
            print("status", w.status.rawValue, w.error.map(e) ?? "")
            let a = AVURLAsset(url: url), reader = try AVAssetReader(asset: a)
            let p = reader.outputCaptionProvider(for: AVAssetReaderTrackOutput(track: try await a.load(.tracks)[0], outputSettings: nil))
            try reader.start()
            while let g = try await p.next() { show(g, p.captionsNotPresentInPreviousGroups(in: g)) }
            print("  status", reader.status.rawValue)
        }
    }
}

private extension CMFormatDescription.MediaSubType {
    static let closedCaption608Shim = CMFormatDescription.MediaSubType(rawValue: kCMClosedCaptionFormatType_CEA608)
}
