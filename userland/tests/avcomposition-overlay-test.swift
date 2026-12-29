/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Video compositions as Swift's values, filters that are awaited, what a compositor gives and gets, an
 * export's states, and Swift's additions to movies, compositions and players' outputs. The same lines on
 * macOS and on Finch. (Not compared: the error an image generator gives for a compositor's failure, which
 * varies on macOS; the progress of an export, which depends on the machine.) */
import AVFoundation
import CoreImage
import QuartzCore

func T(_ s: Double) -> CMTime { CMTime(value: CMTimeValue(s * 600), timescale: 600) }
func R(_ a: Double, _ b: Double) -> CMTimeRange { CMTimeRange(start: T(a), duration: T(b)) }
func t(_ x: CMTime) -> String { x.isNumeric ? "\(x.value)/\(x.timescale)" : x.isIndefinite ? "indef" : x.isValid ? (x == .positiveInfinity ? "+inf" : "-inf") : "inv" }
func r(_ x: CMTimeRange) -> String { "[\(t(x.start)) \(t(x.duration))]" }
func e(_ x: any Error) -> String { let n = x as NSError; return "\(n.domain) \(n.code)" }
func library(_ symbol: String) -> String {
    var info = Dl_info()
    guard let at = dlsym(UnsafeMutableRawPointer(bitPattern: -2), symbol), dladdr(at, &info) != 0 else { return "none" }
    return String(cString: info.dli_fname)
}
/// Its size, format and first pixel (in sixteenths).
func pixel(_ p: CVPixelBuffer?) -> String {
    guard let p else { return "nil" }
    CVPixelBufferLockBaseAddress(p, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(p, .readOnly) }
    let at = CVPixelBufferGetBaseAddress(p)!
    return "\(CVPixelBufferGetWidth(p))x\(CVPixelBufferGetHeight(p)) \(CVPixelBufferGetPixelFormatType(p)) \((0..<4).map { at.load(fromByteOffset: $0, as: UInt8.self) / 16 })"
}
/// Events of one item for a class, for all of them (they've their own order), and of two items together.
@MainActor func metrics(_ url: URL) async throws {
    let item = AVPlayerItem(url: url), other = AVPlayerItem(url: url)
    func name(_ e: AVMetricEvent) -> String { "\(type(of: e))" }
    let ready = Task {
        for try await e in item.metrics(forType: AVMetricPlayerItemLikelyToKeepUpEvent.self) { return "\(name(e)) \(e.loadedTimeRanges.count) \(t(e.mediaTime))" }
        return "none"
    }
    let seeks = Task {
        var all: [String] = []
        for try await e in item.metrics(forType: AVMetricPlayerItemSeekDidCompleteEvent.self) {
            all.append("\(e.didSeekInBuffer) \(CMTimeGetSeconds(e.mediaTime))")
            if all.count == 2 { break }
        }
        return all
    }
    let merged = Task {
        var all: [String] = []
        let both = item.metrics(forType: AVMetricPlayerItemSeekEvent.self).chronologicalMerge(with: other.metrics(forType: AVMetricPlayerItemSeekDidCompleteEvent.self), item.metrics(forType: AVMetricPlayerItemSeekDidCompleteEvent.self))
        for try await (e, publisher) in both {
            all.append("\(name(e)) \(publisher === item ? "first" : publisher === other ? "second" : "?")")
            if all.count == 6 { break }
        }
        return all
    }
    let every = Task {
        for try await e in item.allMetrics() where e is AVMetricPlayerItemSeekEvent { return name(e) }
        return "none"
    }
    let stopped = Task {
        do {
            for try await e in item.metrics(forType: AVMetricPlayerItemStallEvent.self) { return name(e) }
            return "ended"
        } catch { return "\(type(of: error))" }
    }
    try await Task.sleep(for: .milliseconds(200)) /* (they listen before there's anything to hear) */
    let player = AVPlayer(playerItem: item), second = AVPlayer(playerItem: other)
    player.isMuted = true
    second.isMuted = true
    for _ in 0..<500 where item.status == .unknown || other.status == .unknown { try await Task.sleep(for: .milliseconds(20)) }
    try await Task.sleep(for: .milliseconds(200))
    for (p, at) in [(player, 0.5), (second, 0.5), (player, 0.25), (second, 0.25)] {
        _ = await p.seek(to: T(at), toleranceBefore: .zero, toleranceAfter: .zero)
        try await Task.sleep(for: .milliseconds(100))
    }
    print("metrics", try await seeks.value, try await merged.value, try await every.value)
    stopped.cancel()
    print("cancelled", await stopped.value)
    ready.cancel()
    print("ready", (try? await ready.value) ?? "error")
}
/// Interstitial events made in Swift, and a timeline's times, awaited.
@MainActor func timeline(_ url: URL) async throws {
    let item = AVPlayerItem(url: url), ad = AVPlayerItem(url: url)
    let event = AVPlayerInterstitialEvent(primaryItem: item, identifier: "ad", time: T(0.5), templateItems: [ad])
    let whole = AVPlayerInterstitialEvent(primaryItem: item, identifier: nil, date: Date(timeIntervalSince1970: 0), templateItems: [], restrictions: [.constrainsSeekingForwardInPrimaryContent],
                                          resumptionOffset: .zero, playoutLimit: T(1), userDefinedAttributes: ["X-A": 1])
    for e in [event, whole] {
        print("event", e.identifier.count, t(e.time), e.date as Any, e.templateItems.count, e.restrictions.rawValue, t(e.resumptionOffset), t(e.playoutLimit), e.userDefinedAttributes.count, e.cue.rawValue)
    }
    if #available(macOS 26.4, *) {
        typealias Message = AVPlayerInterstitialEventMonitor.ScheduleRequestCompleted
        print("message", Message.name.rawValue)
        let keys = ["Identifier", "Response", "Error"].map { "InterstitialScheduleRequestCompleted\($0)Key" }
        for info: [AnyHashable: Any] in [[keys[0]: "i", keys[1]: Data([1, 2])], [keys[0]: "i", keys[2]: CocoaError(.fileNoSuchFile)], [keys[0]: "i"], [:]] {
            guard let m = Message.makeMessage(Notification(name: Message.name, object: nil, userInfo: info)) else { print(" none"); continue }
            let back = Message.makeNotification(m)
            print("", m.scheduleIdentifier, (try? m.result.get().count) as Any, back.name.rawValue, back.userInfo?.count as Any)
        }
    }
    let player = AVPlayer(playerItem: item), controller = AVPlayerInterstitialEventController(primaryPlayer: player)
    let timeline = item.integratedTimeline /* (macOS lays it out a moment after it's asked for) */
    player.isMuted = true
    event.resumptionOffset = .zero
    event.timelineOccupancy = .fill
    event.plannedDuration = T(1)
    for _ in 0..<500 where item.status == .unknown { try await Task.sleep(for: .milliseconds(20)) }
    controller.events = [event]
    try await Task.sleep(for: .milliseconds(300))
    let snapshot = timeline.currentSnapshot
    print("timeline", t(snapshot.duration), snapshot.segments.count)
    for s in snapshot.segments { print("segment", s.segmentType.rawValue, s.loadedTimeRanges.map(r), r(s.timeMapping.target)) }
    let inside = snapshot.segments[1] /* (segmentAndOffsetIntoSegment(forTimelineTime:) traps on macOS 26.4, whatever the time) */
    let ticks = Task {
        var all: [Double] = []
        for await time in timeline.periodicTimes(forInterval: T(0.2)) where all.last != (time.seconds * 10).rounded() {
            all.append((time.seconds * 10).rounded())
            if all.last! >= 4 { break }
        }
        return all
    }
    let bounds = Task {
        for await time in timeline.boundaryTimes(for: snapshot.segments[0], offsetsIntoSegment: [T(0.3)]) { return (time.seconds * 10).rounded() }
        return -1
    }
    let gone = Task {
        var n = 0
        for await _ in timeline.boundaryTimes(for: inside, offsetsIntoSegment: [T(0.3)]) { n += 1 }
        return n
    }
    try await Task.sleep(for: .milliseconds(200))
    player.play()
    print("ticks", await ticks.value, await bounds.value)
    controller.events = []
    print("gone", await gone.value)
    player.pause()
}
@MainActor func tagged_frames(of output: AVPlayerVideoOutput, _ url: URL) async throws {
    let item = AVPlayerItem(url: url), player = AVPlayer(playerItem: item)
    player.isMuted = true
    player.videoOutput = output
    for _ in 0..<500 where output.sample(forHostTime: CMClock.hostTimeClock.time) == nil { try await Task.sleep(for: .milliseconds(20)) }
    let now = CMClock.hostTimeClock.time
    if let sample = output.sample(forHostTime: now) {
        print("sample", t(sample.presentationTime), sample.activeConfiguration.sourcePlayerItem === item, sample.activeConfiguration.dataChannelDescription.map { $0.map { "\($0)" }.sorted() })
        for buffer in sample.taggedBuffers {
            guard case .pixelBuffer(let picture) = buffer.content else { continue }
            print("", buffer.tags.map { "\($0)" }.sorted(), picture.withUnsafeBuffer { pixel($0) })
        }
    }
    if let old = output.taggedBuffers(forHostTime: now) {
        for buffer in old.taggedBufferGroup {
            guard case .pixelBuffer(let picture) = buffer.buffer else { continue }
            print("buffers", t(old.presentationTime), buffer.tags.count, pixel(picture))
        }
    }
    player.videoOutput = nil
}
func fill(_ p: CVPixelBuffer, _ value: Int32) {
    CVPixelBufferLockBaseAddress(p, [])
    memset(CVPixelBufferGetBaseAddress(p)!, value, CVPixelBufferGetDataSize(p))
    CVPixelBufferUnlockBaseAddress(p, [])
}
typealias Composition = AVVideoComposition
typealias Instruction = AVVideoCompositionInstruction
typealias Layer = AVVideoCompositionLayerInstruction

@main struct CompositionOverlayTest {
    static func main() async throws {
        setvbuf(stdout, nil, _IONBF, 0)
        FileHandle.standardError.write(Data("\(library("AVMediaTypeVideo")) \(library("$sSo18AVVideoCompositionC12AVFoundationE13configurationA2bCE13ConfigurationV_tcfC"))\n".utf8))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("finch-avcomposition-overlay-\(getpid())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("source.mov"), asset = AVURLAsset(url: source)
        try AVFoundationOverlayTestMovie().write(to: source)
        ramps()
        let made = instructions()
        compositions(made)
        try await ofAssets(asset)
        try await filters(asset)
        try await compositors(dir)
        try await exports(asset, dir)
        try await others(asset, dir)
    }

    static func ramps() {
        var c = Layer.Configuration()
        print("track", c.trackID)
        func show(_ name: String) {
            for at in [-1.0, 0, 0.5, 1, 1.5, 2, 3, 5, 9] {
                let o = c.opacityRamp(at: T(at)), x = c.transformRamp(at: T(at)), k = c.cropRectangleRamp(at: T(at))
                print(name, at, o.map { "\(r($0.timeRange)) \($0.start) \($0.end)" } ?? "-", x.map { "\(r($0.timeRange)) \($0.start.tx) \($0.end.tx)" } ?? "-",
                      k.map { "\(r($0.timeRange)) \($0.start) \($0.end)" } ?? "-")
            }
        }
        show("empty")
        c.trackID = 7
        c.setOpacity(0.5, at: T(1))
        c.addOpacityRamp(.init(timeRange: R(2, 2), start: 1, end: 0))
        c.setOpacity(0.25, at: T(8))
        c.setTransform(CGAffineTransform(translationX: 5, y: 0), at: .zero)
        c.addTransformRamp(.init(timeRange: R(1, 1), start: .init(translationX: 1, y: 0), end: .init(translationX: 2, y: 0)))
        c.setCropRectangle(CGRect(x: 1, y: 2, width: 3, height: 4), at: T(1))
        c.addCropRectangleRamp(.init(timeRange: R(2, 1), start: CGRect(x: 0, y: 0, width: 1, height: 1), end: CGRect(x: 0, y: 0, width: 2, height: 2)))
        show("set")
        var copy = c
        copy.trackID = 9
        print("copy", c.trackID, copy.trackID, copy.opacityRamp(at: T(0.5)) != nil)
        let l = Layer(configuration: c)
        print(type(of: l), l.trackID, l is AVMutableVideoCompositionLayerInstruction, l.opacityRamp(at: T(2.5)).map { "\(r($0.timeRange)) \($0.start) \($0.end)" } ?? "nil",
              l.transformRamp(at: T(1.5)) != nil, l.cropRectangleRamp(at: T(2.5)) != nil)
        typealias Ramp = Layer.OpacityRamp
        print("equal", Ramp(timeRange: R(0, 1), start: 0, end: 1) == Ramp(timeRange: CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1)), start: 0, end: 1),
              Ramp(timeRange: .invalid, start: 0, end: 1) == Ramp(timeRange: .invalid, start: 0, end: 1),
              Ramp(timeRange: R(0, 1), start: .nan, end: 1) == Ramp(timeRange: R(0, 1), start: .nan, end: 1))
        /* the same of an Objective-C one, set again and again */
        let m = AVMutableVideoCompositionLayerInstruction()
        func asked(_ name: String) {
            print(name, stride(from: -1.0, to: 6, by: 0.5).map { at in m.opacityRamp(at: T(at)).map { "\(r($0.timeRange))\($0.start),\($0.end)" } ?? "-" }.joined(separator: " "))
        }
        m.setOpacity(0.5, at: T(1)); asked("one")
        m.setOpacity(0.25, at: T(4)); asked("two")
        m.setOpacityRamp(fromStartOpacity: 0, toEndOpacity: 1, timeRange: R(2, 1)); asked("between")
        m.setOpacity(0.75, at: T(0)); asked("before")
        m.setOpacity(0.125, at: T(1)); asked("again")
    }

    static func instructions() -> Instruction {
        var i = Instruction.Configuration()
        print("instruction", i.backgroundColor as Any, i.enablePostProcessing, i.layerInstructions.count, i.requiredSourceSampleDataTrackIDs, r(i.timeRange))
        func show(_ n: Instruction) {
            print(type(of: n), n.backgroundColor?.components as Any, n.enablePostProcessing, n.layerInstructions.map(\.trackID), r(n.timeRange),
                  n.requiredSourceSampleDataTrackIDs, n.requiredSourceTrackIDs as Any, n.passthroughTrackID, n.containsTweening)
        }
        show(Instruction(configuration: i))
        var c = Layer.Configuration(trackID: 7)
        c.setOpacity(0.5, at: .zero)
        let l = Layer(configuration: c)
        i = .init(backgroundColor: CGColor(red: 1, green: 0, blue: 0, alpha: 1), enablePostProcessing: false, layerInstructions: [l],
                  requiredSourceSampleDataTrackIDs: [3, 4], timeRange: R(0, 4))
        let made = Instruction(configuration: i)
        show(made)
        print("same", made.layerInstructions.first === l, i.layerInstructions.first === l)
        let m = AVMutableVideoCompositionLayerInstruction()
        m.trackID = 5
        i.layerInstructions = [m]
        m.trackID = 6
        let n = Instruction(configuration: i)
        print("changed later", i.layerInstructions[0].trackID, type(of: i.layerInstructions[0]), n.layerInstructions[0].trackID, type(of: n.layerInstructions[0]))
        return made
    }

    static func show(_ v: Composition.Configuration) {
        print("configuration", v.animationTool as Any, v.colorPrimaries ?? "-", v.colorTransferFunction ?? "-", v.colorYCbCrMatrix ?? "-", v.customVideoCompositorClass as Any,
              t(v.frameDuration), v.instructions.count, v.outputBufferDescription as Any, v.spatialVideoConfigurations.count, v.perFrameHDRDisplayMetadataPolicy.rawValue,
              v.renderScale, v.renderSize, v.sourceSampleDataTrackIDs, v.sourceTrackIDForFrameTiming)
    }
    static func show(_ v: Composition) {
        print("composition", type(of: v), v.animationTool != nil, v.colorPrimaries ?? "-", v.colorTransferFunction ?? "-", v.colorYCbCrMatrix ?? "-",
              v.customVideoCompositorClass as Any, t(v.frameDuration), v.instructions.count, v.outputBufferDescription as Any, v.spatialVideoConfigurations.count,
              v.perFrameHDRDisplayMetadataPolicy.rawValue, v.renderScale, v.renderSize, v.sourceSampleDataTrackIDs, v.sourceTrackIDForFrameTiming)
    }

    static func compositions(_ instruction: Instruction) {
        var v = Composition.Configuration()
        show(v)
        show(Composition(configuration: v))
        v.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        v.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        v.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        v.frameDuration = CMTime(value: 1, timescale: 10)
        v.renderSize = CGSize(width: 64, height: 48)
        v.instructions = [instruction]
        v.sourceSampleDataTrackIDs = [2]
        v.sourceTrackIDForFrameTiming = 1
        v.perFrameHDRDisplayMetadataPolicy = .generate
        v.renderScale = 2
        var spatial = AVSpatialVideoConfiguration()
        func say(_ s: AVSpatialVideoConfiguration) -> String {
            "\(s.horizontalFieldOfView as Any) \(s.cameraSystemBaseline as Any) \(s.disparityAdjustment as Any) \(s.cameraCalibrationDataLensCollection == nil)"
        }
        print("spatial", say(spatial))
        spatial.horizontalFieldOfView = 90000
        spatial.cameraSystemBaseline = 65000
        spatial.disparityAdjustment = 200
        v.spatialVideoConfigurations = [spatial, .nonSpatial]
        v.outputBufferDescription = [.monoscopicForVideoOutput(), .stereoscopicForVideoOutput()]
        show(v)
        let made = Composition(configuration: v)
        show(made)
        print("same", (made.instructions.first as AnyObject) === instruction, made.spatialVideoConfigurations.map(say))
        let mutable = made.mutableCopy() as! AVMutableVideoComposition
        show(mutable)
        let kept = mutable.copy() as! Composition
        mutable.renderScale = 3
        mutable.sourceSampleDataTrackIDs = [4, 5]
        print("kept", type(of: kept), kept.renderScale, kept.sourceSampleDataTrackIDs, mutable.sourceSampleDataTrackIDs)
        print("tags", [CMTag].monoscopicForVideoOutput(), [CMTag].stereoscopicForVideoOutput())
        let (parent, child) = (CALayer(), CALayer())
        parent.addSublayer(child)
        let tool = AVVideoCompositionCoreAnimationTool(configuration: .init(postProcessingAsVideoLayer: child, containingLayer: parent))
        print("tool", type(of: tool))
    }

    static func ofAssets(_ asset: AVURLAsset) async throws {
        let of = try await Composition.Configuration(for: asset)
        show(of)
        print((of.instructions.first as? Instruction).map { "\(type(of: $0)) \(r($0.timeRange)) \($0.layerInstructions.map(\.trackID))" } as Any)
        let green = Instruction(configuration: .init(backgroundColor: CGColor(red: 0, green: 1, blue: 0, alpha: 1)))
        let like = try await Composition.Configuration(for: asset, prototypeInstruction: green)
        print("like", (like.instructions.first as? Instruction)?.backgroundColor?.components as Any)
        do { _ = try await Composition.Configuration(for: AVURLAsset(url: URL(fileURLWithPath: "/nonexistent.mov"))) } catch { print("nothing", e(error)) }
    }

    static func filters(_ asset: AVURLAsset) async throws {
        let f = try await Composition(applyingFiltersTo: asset) { asked in
            if asked.compositionTime.seconds > 0.55 { throw AVError(.contentIsNotAuthorized) }
            return .init(resultImage: asked.sourceImage.applyingFilter("CIColorInvert"))
        }
        show(f)
        print(f.instructions.map { r($0.timeRange) })
        for at in [0.0, 0.3, 0.6] {
            let g = AVAssetImageGenerator(asset: asset)
            g.videoComposition = f
            g.requestedTimeToleranceBefore = .zero
            g.requestedTimeToleranceAfter = .zero
            do {
                let image = try await g.image(at: T(at)).image
                var px = [UInt8](repeating: 0, count: 4)
                let c = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                c.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                print("filtered", at, image.width, image.height, px.map { $0 / 16 })
            } catch { print("filtered", at, "no image") }
        }
        let (reader, output) = try reading(asset, try await asset.load(.tracks).filter { $0.mediaType == .video }, f)
        while output.copyNextSampleBuffer() != nil {}
        print("read", reader.status.rawValue, reader.error.map(e) ?? "nil")
    }

    static func reading(_ asset: AVAsset, _ tracks: [AVAssetTrack], _ composition: Composition) throws -> (AVAssetReader, AVAssetReaderVideoCompositionOutput) {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: tracks, videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        output.videoComposition = composition
        reader.add(output)
        reader.startReading()
        return (reader, output)
    }

    static func compositors(_ dir: URL) async throws {
        /* a video with a track of metadata */
        let url = dir.appendingPathComponent("metadata.mov"), writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.jpeg, AVVideoWidthKey: 64, AVVideoHeightKey: 48])
        var format: CMFormatDescription?
        CMMetadataFormatDescriptionCreateWithMetadataSpecifications(allocator: nil, metadataType: kCMMetadataFormatType_Boxed, metadataSpecifications: [
            [kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier: "mdta/org.finch.n",
             kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType: kCMMetadataBaseDataType_UTF8],
        ] as CFArray, formatDescriptionOut: &format)
        let said = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: format)
        let pictures = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        let groups = AVAssetWriterInputMetadataAdaptor(assetWriterInput: said)
        writer.add(video)
        writer.add(said)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for i in 0..<4 {
            var p: CVPixelBuffer?
            CVPixelBufferCreate(nil, 64, 48, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &p)
            fill(p!, Int32(40 + 40 * i)) /* (its alpha too, which JPEG has none of) */
            while !video.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            pictures.append(p!, withPresentationTime: T(Double(i) / 4))
        }
        for i in 0..<2 {
            let item = AVMutableMetadataItem()
            item.identifier = AVMetadataIdentifier("mdta/org.finch.n")
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            item.value = "n\(i)" as NSString
            while !said.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            groups.append(AVTimedMetadataGroup(items: [item], timeRange: R(Double(i) / 2, 0.5)))
        }
        video.markAsFinished()
        said.markAsFinished()
        writer.endSession(atSourceTime: T(1))
        await writer.finishWriting()
        let asset = AVURLAsset(url: url), tracks = try await asset.load(.tracks)
        print("wrote", writer.status.rawValue, tracks.map { "\($0.trackID) \($0.mediaType.rawValue)" })

        for (name, mode, composed, required) in [("plain", Mode.source, [], []), ("data", .all, [2], [2]), ("the composition's data", .all, [2], []),
                                                 ("the instruction's data", .all, [], [2]), ("its own", .made, [], []), ("spatial", .spatial, [], []),
                                                 ("tagged", .tagged, [], [])] as [(String, Mode, [CMPersistentTrackID], [CMPersistentTrackID])] {
            print("==", name)
            Compositor.log = []
            Compositor.mode = mode
            let i = Instruction.Configuration(layerInstructions: [.init(configuration: .init(assetTrack: tracks[0]))], requiredSourceSampleDataTrackIDs: required, timeRange: R(0, 1))
            var c = Composition.Configuration(customVideoCompositorClass: Compositor.self, frameDuration: T(0.25), instructions: [Instruction(configuration: i)],
                                              renderSize: CGSize(width: 64, height: 48), sourceSampleDataTrackIDs: composed)
            if mode == .spatial { c.spatialVideoConfigurations = [Compositor.spatial] }
            if mode == .tagged { c.outputBufferDescription = [.monoscopicForVideoOutput()] }
            let (reader, output) = try reading(asset, [tracks[0]], Composition(configuration: c))
            var n = 0
            while let s = output.copyNextSampleBuffer() {
                n += 1
                print(t(s.presentationTimeStamp), mode == .spatial ? "" : pixel(s.imageBuffer), s.taggedBuffers?.count as Any)
            }
            Compositor.log.forEach { print($0) }
            print(n, reader.status.rawValue, reader.error.map(e) ?? "nil")
        }
    }

    static func exports(_ asset: AVURLAsset, _ dir: URL) async throws {
        let out = dir.appendingPathComponent("exported.mov")
        for (name, preset, url) in [("passed", AVAssetExportPresetPassthrough, out), ("encoded", AVAssetExportPresetHighestQuality, out),
                                    ("nowhere", AVAssetExportPresetPassthrough, URL(fileURLWithPath: "/nonexistent/x.mov")),
                                    ("not allowed", AVAssetExportPresetPassthrough, URL(fileURLWithPath: "/System/x.mov"))] {
            try? FileManager.default.removeItem(at: out)
            nonisolated(unsafe) let session = AVAssetExportSession(asset: asset, presetName: preset)!
            let states = session.states(updateInterval: name == "encoded" ? 0.01 : .infinity)
            let told = Task {
                var said: [String] = []
                for await state in states {
                    let now = switch state {
                    case .pending: "pending"
                    case .waiting: "waiting"
                    case .exporting(let p): "exporting \(p.kind?.rawValue ?? "nil") \(p.isIndeterminate) \((0...1).contains(p.fractionCompleted))"
                    @unknown default: "?"
                    }
                    if now != said.last { said.append(now) }
                }
                return said
            }
            try await Task.sleep(nanoseconds: 200_000_000)
            do {
                try await session.export(to: url, as: .mov)
                print("export", name)
            } catch { print("export", name, e(error)) }
            print(await told.value)
            var late = 0
            for await _ in session.states() { late += 1 }
            print("late", late)
        }
    }

    static func others(_ asset: AVURLAsset, _ dir: URL) async throws {
        let track = try await asset.load(.tracks)[0], url = dir.appendingPathComponent("appended.mov")
        let movie = AVMutableMovie()
        print("movie", t(movie.duration), movie.timescale, movie.tracks.count)
        movie.defaultMediaDataStorage = AVMediaDataStorage(url: url)
        let added = movie.addMutableTrack(withMediaType: track.mediaType, copySettingsFrom: track)!
        for there in [false, true] {
            if there { FileManager.default.createFile(atPath: url.path, contents: nil) }
            let reader = try AVAssetReader(asset: asset), samples = reader.outputProvider(for: AVAssetReaderTrackOutput(track: track, outputSettings: nil))
            try reader.start()
            while let s = try await samples.next() {
                guard s.sampleCount > 0 else { continue }
                do {
                    let at = try added.append(s)
                    print("appended", t(s.presentationTimeStamp), t(at.decodeTime), t(at.presentationTime))
                } catch { print("append", there, e(error)) }
            }
        }

        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: CVPixelBufferAttributes(pixelFormatTypes: [.init(rawValue: kCVPixelFormatType_32BGRA)],
                                                                                          size: .init(width: 20, height: 10)))
        let shown = output.pixelBufferAndDisplayTime(forItemTime: CMTime.zero)
        print("output", shown.pixelBuffer == nil, t(shown.itemTimeForDisplay), await AVPlayerLayer().displayedReadOnlyPixelBuffer() == nil)

        let wanted = AVVideoOutputSpecification(tagCollections: [.stereoscopicForVideoOutput(), .monoscopicForVideoOutput()])
        wanted.setOutputSettings([kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA], for: .monoscopicForVideoOutput())
        print("wanted", wanted.preferredTagCollections.map { $0.map { "\($0)" }.sorted() })
        let tagged = AVPlayerVideoOutput(specification: wanted)
        let now = CMClock.hostTimeClock.time
        print("tagged", tagged.sample(forHostTime: now) == nil, tagged.taggedBuffers(forHostTime: now) == nil)
        try await tagged_frames(of: tagged, asset.url)
        try await metrics(asset.url)
        try await timeline(asset.url)

        let composition = AVMutableComposition()
        try await composition.insertTimeRange(R(0, 0.5), of: asset, at: .zero)
        print("inserted", t(composition.duration), composition.tracks.count)
        do { try await composition.insertTimeRange(R(0, 0.5), of: AVURLAsset(url: URL(fileURLWithPath: "/nonexistent.mov")), at: .zero) } catch { print(e(error)) }
        let fragmented: [AVFragmentedAssetTrack] = try await AVFragmentedAsset(url: asset.url).load(.tracks)
        let growing: [AVFragmentedMovieTrack] = try await AVFragmentedMovie(url: asset.url).load(.tracks)
        print("tracks", fragmented.map { "\(type(of: $0)) \($0.trackID)" }, growing.map { "\(type(of: $0)) \($0.trackID)" })
        print(AVPartialAsyncProperty<AVURLAsset>.sidecarURL, try await asset.load(.sidecarURL) as Any)
    }
}

enum Mode { case source, all, made, spatial, tagged }

final class Compositor: NSObject, AVVideoCompositing {
    nonisolated(unsafe) static var log: [String] = []
    nonisolated(unsafe) static var mode = Mode.source
    static var spatial: AVSpatialVideoConfiguration {
        var s = AVSpatialVideoConfiguration()
        s.horizontalFieldOfView = 90000
        return s
    }
    var sourcePixelBufferAttributes: [String: any Sendable]? { [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA] }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] { [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA] }
    func renderContextChanged(_ context: AVVideoCompositionRenderContext) {}

    func startRequest(_ q: AVAsynchronousVideoCompositionRequest) {
        if q.compositionTime == .zero || Self.mode == .all {
            Self.log.append("\(t(q.compositionTime)) tracks \(q.sourceTrackIDs) data \(q.sourceSampleDataTrackIDs)")
            for id: CMPersistentTrackID in [1, 2, 3] {
                let sample = q.sourceReadySampleBuffer(byTrackID: id).map { s in
                    s.withUnsafeSampleBuffer { "\(t($0.presentationTimeStamp)) \(t($0.duration)) \($0.formatDescription.map { "\($0.mediaType)" } ?? "-") \($0.numSamples)" }
                }
                let group = q.sourceTimedMetadata(byTrackID: id).map { "\(r($0.timeRange)) \($0.items.map { $0.value as Any })" }
                Self.log.append(" \(id) \(q.sourceReadOnlyPixelBuffer(byTrackID: id).map { $0.withUnsafeBuffer { pixel($0) } } ?? "nil") sample \(sample ?? "nil") "
                    + "tagged \(q.sourceTaggedDynamicBuffers(byTrackID: id)?.count as Any) metadata \(group ?? "nil")")
            }
        }
        do {
            switch Self.mode {
            case .source, .all: q.finish(withComposedPixelBuffer: q.sourceReadOnlyPixelBuffer(byTrackID: 1)!)
            case .made:
                let made = try q.renderContext.makeMutablePixelBuffer()
                made.withUnsafeBuffer { fill($0, 0x80) }
                q.finish(withComposedPixelBuffer: CVReadOnlyPixelBuffer(made))
            case .spatial:
                var made = try q.renderContext.makeMutablePixelBuffer()
                try q.attach(Self.spatial, to: &made)
                q.finish(withComposedPixelBuffer: CVReadOnlyPixelBuffer(made))
            case .tagged: /* (a reader's output takes pixel buffers) */
                let made = try q.renderContext.makeMutablePixelBuffer()
                q.finish(withComposedTaggedBuffers: [CMTaggedDynamicBuffer(tags: .monoscopicForVideoOutput(), content: CVReadOnlyPixelBuffer(made))])
            }
        } catch { q.finish(with: error) }
    }
}
