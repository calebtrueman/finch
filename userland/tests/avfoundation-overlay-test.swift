// SPDX-License-Identifier: MIT OR Apache-2.0
// Swift async AVFoundation properties, image generation and export, compared with Apple.
import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation

@main
struct AVFoundationOverlayTest {
    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("avfoundation-overlay-\(ProcessInfo.processInfo.processIdentifier)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = directory.appendingPathComponent("source.mov")
        let destination = directory.appendingPathComponent("export.mov")
        try AVFoundationOverlayTestMovie().write(to: source, options: .atomic)
        let asset = AVURLAsset(url: source)
        let durationProperty: AVAsyncProperty<AVURLAsset, CMTime> = .duration
        print("property: \(durationProperty.description)")

        let variants = try await asset.load(.variants)
        let preferredSelection = try await asset.load(.preferredMediaSelection)
        print("media: variants=\(variants.count) preferred=\(type(of: preferredSelection))")
        let photoOutput = AVCapturePhotoOutput()
        print("flash-modes: \(photoOutput.supportedFlashModes.map(\.rawValue))")

        let (duration, tracks, metadata) = try await asset.load(.duration, .tracks, .metadata)
        print("loaded: duration=\(duration.value)/\(duration.timescale) tracks=\(tracks.count) metadata=\(metadata.count)")
        print("status: \(asset.status(of: durationProperty))")

        let assetNames: [AVPartialAsyncProperty<AVAsset>] = [.duration, .minimumTimeOffsetFromLive, .overallDurationHint, .preferredRate, .preferredVolume,
            .preferredTransform, .providesPreciseDurationAndTiming, .hasProtectedContent, .canContainFragments, .containsFragments, .isPlayable,
            .isExportable, .isReadable, .isComposable, .isCompatibleWithAirPlayVideo, .tracks, .trackGroups, .creationDate, .lyrics, .commonMetadata,
            .metadata, .availableMetadataFormats, .availableChapterLocales, .availableMediaCharacteristicsWithMediaSelectionOptions,
            .preferredMediaSelection, .allMediaSelections]
        for name in assetNames { print("  \(name)") }
        let trackNames: [AVPartialAsyncProperty<AVAssetTrack>] = [.formatDescriptions, .mediaCharacteristics, .isPlayable, .isDecodable, .isEnabled,
            .isSelfContained, .hasAudioSampleDependencies, .requiresFrameReordering, .canProvideSampleCursors, .totalSampleDataLength, .timeRange,
            .naturalTimeScale, .estimatedDataRate, .preferredVolume, .nominalFrameRate, .languageCode, .extendedLanguageTag, .naturalSize,
            .preferredTransform, .minFrameDuration, .segments, .commonMetadata, .metadata, .availableMetadataFormats, .availableTrackAssociationTypes]
        for name in trackNames { print("  \(name)") }
        let itemNames: [AVPartialAsyncProperty<AVMetadataItem>] = [.extraAttributes, .value, .stringValue, .numberValue, .dateValue, .dataValue]
        for name in itemNames { print("  \(name)") }

        let (playable, readable, exportable, composable) = try await asset.load(.isPlayable, .isReadable, .isExportable, .isComposable)
        let (formats, locales, groups, created) = try await asset.load(.availableMetadataFormats, .availableChapterLocales, .trackGroups, .creationDate)
        print("asset: \(playable) \(readable) \(exportable) \(composable) \(formats.map(\.rawValue)) \(locales.count) \(groups.count) \(created == nil) \(created?.stringValue ?? "none") \(created?.dateValue?.timeIntervalSince1970 ?? -1)")
        for track in tracks {
            let (enabled, own, decodable, bytes, scale) = try await track.load(.isEnabled, .isSelfContained, .isDecodable, .totalSampleDataLength, .naturalTimeScale)
            let (rate, least, reorders, language, tag) = try await track.load(.nominalFrameRate, .minFrameDuration, .requiresFrameReordering, .languageCode, .extendedLanguageTag)
            let (segments, characteristics) = try await track.load(.segments, .mediaCharacteristics)
            print("track: \(enabled) \(own) \(decodable) \(bytes) \(scale) \(rate) \(least.seconds) \(reorders) \(language ?? "nil") \(tag ?? "nil") \(segments.count) \(characteristics.map(\.rawValue).sorted())")
            print("status: \(track.status(of: .isPlayable)) \(String(describing: track.status(of: .totalSampleDataLength)))")
        }
        let (text, number, date) = try await metadata[0].load(.stringValue, .numberValue, .dateValue)
        print("item: \(text ?? "nil") \(number?.description ?? "nil") \(date?.description ?? "nil")")
        let editable = try AVMutableMovie(url: source)
        let editableTracks: [AVMutableMovieTrack] = try await editable.load(.tracks)
        let composition = AVMutableComposition()
        composition.addMutableTrack(withMediaType: .video, preferredTrackID: 7)
        let composed: [AVMutableCompositionTrack] = try await composition.load(.tracks)
        print("their own tracks: \(editableTracks.count) \(type(of: editableTracks[0])), \(composed.map(\.trackID))")
        let chapters = try await asset.loadChapterMetadataGroups(withTitleLocale: Locale(identifier: "en"))
        print("chapters: \(chapters.count)")
        let failure = AVError(_nsError: NSError(domain: AVFoundationErrorDomain, code: -11800, userInfo: [AVErrorPIDKey: 12, AVErrorFileSizeKey: 5_000_000_000,
            AVErrorMediaTypeKey: AVMediaType.audio.rawValue, AVErrorRecordingSuccessfullyFinishedKey: true, AVErrorPersistentTrackIDKey: 3,
            AVErrorMediaSubTypeKey: [1, 2], AVErrorTimeKey: NSValue(time: CMTime(value: 3, timescale: 2)), AVErrorFileTypeKey: AVFileType.mov.rawValue]))
        print("error: \(failure.processID ?? -1) \(failure.fileSize ?? -1) \(failure.mediaType?.rawValue ?? "nil") \(failure.recordingSuccessfullyFinished ?? false) \(failure.persistentTrackID ?? -1) \(failure.mediaSubtypes ?? []) \(failure.time?.seconds ?? -1) \(failure.fileType?.rawValue ?? "nil") \(failure.device == nil) \(failure.presentationTimeStamp == nil)")

        let values: [Any] = [NSValue(time: CMTime(value: 3, timescale: 2)), NSValue(timeRange: CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 4))),
            NSValue(timeMapping: CMTimeMapping()), NSNumber(value: 3), NSValue(range: NSRange(location: 1, length: 2))]
        for value in values {
            print("value: \((value as? CMTime)?.seconds ?? -1) \((value as? CMTimeRange)?.duration.seconds ?? -1) \(value as? CMTimeMapping != nil)")
        }
        let bridged = CMTime(value: 5, timescale: 2) as NSValue
        print("bridged: \(String(cString: bridged.objCType)) \(bridged.timeValue.seconds)")
        let told = AVError(_nsError: NSError(domain: AVFoundationErrorDomain, code: -11800, userInfo: [AVErrorFileSizeKey: NSNumber(value: 5_000_000_000 as Int64),
            AVErrorMediaTypeKey: AVMediaType.audio.rawValue as NSString, AVErrorPersistentTrackIDKey: NSNumber(value: 3 as Int32), AVErrorFileTypeKey: AVFileType.mov.rawValue as NSString]))
        print("error: \(told.fileSize ?? -1) \(told.mediaType?.rawValue ?? "nil") \(told.persistentTrackID ?? -1) \(told.fileType?.rawValue ?? "nil")")

        let generator = AVAssetImageGenerator(asset: asset)
        let result = try await generator.image(at: CMTime(value: 0, timescale: 6))
        print("image: \(result.image.width)x\(result.image.height) actual=\(result.actualTime.value)/\(result.actualTime.timescale)")

        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw NSError(domain: "AVFoundationOverlayTest", code: 1)
        }
        try await exporter.export(to: destination, as: .mov)
        let exported = AVURLAsset(url: destination)
        let exportedDuration = try await exported.load(.duration)
        let exportedTracks = try await exported.load(.tracks)
        print("export: status=\(exporter.status.rawValue) duration=\(exportedDuration.value)/\(exportedDuration.timescale) tracks=\(exportedTracks.count)")
    }
}
