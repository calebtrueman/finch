// SPDX-License-Identifier: MIT OR Apache-2.0
// Async AVFoundation properties and convenience calls built on Finch's synchronous APIs.
import Foundation
import AVFoundation
import CoreMedia

public class AVAnyAsyncProperty: CustomStringConvertible, @unchecked Sendable {
    private let label: String

    init(label: String) { self.label = label }

    public var description: String { label }
}

public class AVPartialAsyncProperty<Root>: AVAnyAsyncProperty, @unchecked Sendable {
    @usableFromInline final internal let key: String

    init(key: String, label: String) {
        self.key = key
        super.init(label: label)
    }

    override public var description: String { super.description }

    /* What programs that carry their own copy of load(_:) ask for. */
    @usableFromInline internal var usableFromInlineKey: String { key }
    @usableFromInline final internal var keyFromDescription: String {
        String(description[(description.lastIndex(of: ".").map(description.index(after:)) ?? description.startIndex)...])
    }
    @usableFromInline final internal var backDeployedKey: String { usableFromInlineKey }
}

public class AVAsyncProperty<Root, Value>: AVPartialAsyncProperty<Root>, @unchecked Sendable {
    let read: (Root) -> Value

    init(key: String, label: String, read: @escaping (Root) -> Value) {
        self.read = read
        super.init(key: key, label: label)
    }

    @frozen public enum Status {
        case notYetLoaded
        case loading
        case loaded(Value)
        case failed(NSError)
    }
}

extension AVAsyncProperty.Status: CustomStringConvertible {
    public var description: String {
        switch self {
        case .notYetLoaded: return "Not yet loaded"
        case .loading: return "Loading"
        case .loaded(let value): return "Loaded (\(value))"
        case .failed(let error): return "Failed (\(error))"
        }
    }
}

private func property<Root, Value>(_ key: String, _ read: @escaping (Root) -> Value) -> AVAsyncProperty<Root, Value> {
    AVAsyncProperty(key: key, label: "\(Root.self).\(key)", read: read)
}

extension AVPartialAsyncProperty where Root: AVAsset {
    public static var duration: AVAsyncProperty<Root, CMTime> { property("duration") { $0.duration } }
    public static var minimumTimeOffsetFromLive: AVAsyncProperty<Root, CMTime> { property("minimumTimeOffsetFromLive") { $0.minimumTimeOffsetFromLive } }
    public static var overallDurationHint: AVAsyncProperty<Root, CMTime> { property("overallDurationHint") { $0.overallDurationHint } }
    public static var preferredRate: AVAsyncProperty<Root, Float> { property("preferredRate") { $0.preferredRate } }
    public static var preferredVolume: AVAsyncProperty<Root, Float> { property("preferredVolume") { $0.preferredVolume } }
    public static var preferredTransform: AVAsyncProperty<Root, CGAffineTransform> { property("preferredTransform") { $0.preferredTransform } }
    public static var providesPreciseDurationAndTiming: AVAsyncProperty<Root, Bool> { property("providesPreciseDurationAndTiming") { $0.providesPreciseDurationAndTiming } }
    public static var hasProtectedContent: AVAsyncProperty<Root, Bool> { property("hasProtectedContent") { $0.hasProtectedContent } }
    public static var canContainFragments: AVAsyncProperty<Root, Bool> { property("canContainFragments") { $0.canContainFragments } }
    public static var containsFragments: AVAsyncProperty<Root, Bool> { property("containsFragments") { $0.containsFragments } }
    public static var isPlayable: AVAsyncProperty<Root, Bool> { property("playable") { $0.isPlayable } }
    public static var isExportable: AVAsyncProperty<Root, Bool> { property("exportable") { $0.isExportable } }
    public static var isReadable: AVAsyncProperty<Root, Bool> { property("readable") { $0.isReadable } }
    public static var isComposable: AVAsyncProperty<Root, Bool> { property("composable") { $0.isComposable } }
    public static var isCompatibleWithAirPlayVideo: AVAsyncProperty<Root, Bool> { property("compatibleWithAirPlayVideo") { $0.isCompatibleWithAirPlayVideo } }
    public static var tracks: AVAsyncProperty<Root, [AVAssetTrack]> { property("tracks") { $0.tracks } }
    public static var trackGroups: AVAsyncProperty<Root, [AVAssetTrackGroup]> { property("trackGroups") { $0.trackGroups } }
    public static var creationDate: AVAsyncProperty<Root, AVMetadataItem?> { property("creationDate") { $0.creationDate } }
    public static var lyrics: AVAsyncProperty<Root, String?> { property("lyrics") { $0.lyrics } }
    public static var commonMetadata: AVAsyncProperty<Root, [AVMetadataItem]> { property("commonMetadata") { $0.commonMetadata } }
    public static var metadata: AVAsyncProperty<Root, [AVMetadataItem]> { property("metadata") { $0.metadata } }
    public static var availableMetadataFormats: AVAsyncProperty<Root, [AVMetadataFormat]> { property("availableMetadataFormats") { $0.availableMetadataFormats } }
    public static var availableChapterLocales: AVAsyncProperty<Root, [Locale]> { property("availableChapterLocales") { $0.availableChapterLocales } }
    public static var availableMediaCharacteristicsWithMediaSelectionOptions: AVAsyncProperty<Root, [AVMediaCharacteristic]> { property("availableMediaCharacteristicsWithMediaSelectionOptions") { $0.availableMediaCharacteristicsWithMediaSelectionOptions } }
    public static var preferredMediaSelection: AVAsyncProperty<Root, AVMediaSelection> { property("preferredMediaSelection") { $0.preferredMediaSelection } }
    public static var allMediaSelections: AVAsyncProperty<Root, [AVMediaSelection]> { property("allMediaSelections") { $0.allMediaSelections } }
}

extension AVPartialAsyncProperty where Root: AVComposition {
    public static var tracks: AVAsyncProperty<Root, [AVCompositionTrack]> { property("tracks") { $0.tracks } }
}

extension AVPartialAsyncProperty where Root: AVMutableComposition {
    public static var tracks: AVAsyncProperty<Root, [AVMutableCompositionTrack]> { property("tracks") { $0.tracks } }
}

extension AVPartialAsyncProperty where Root: AVMovie {
    public static var tracks: AVAsyncProperty<Root, [AVMovieTrack]> { property("tracks") { $0.tracks } }
}

extension AVPartialAsyncProperty where Root: AVMutableMovie {
    public static var tracks: AVAsyncProperty<Root, [AVMutableMovieTrack]> { property("tracks") { $0.tracks } }
}

extension AVPartialAsyncProperty where Root: AVURLAsset {
    public static var tracks: AVAsyncProperty<Root, [AVAssetTrack]> { property("tracks") { $0.tracks } }
    public static var variants: AVAsyncProperty<Root, [AVAssetVariant]> { property("variants") { $0.variants } }
    public static var sidecarURL: AVAsyncProperty<Root, URL?> { property("sidecarURL") { $0.value(forKey: "sidecarURL") as? URL } }
}

extension AVPartialAsyncProperty where Root: AVFragmentedAsset {
    public static var tracks: AVAsyncProperty<Root, [AVFragmentedAssetTrack]> { property("tracks") { $0.tracks } }
}

extension AVPartialAsyncProperty where Root: AVFragmentedMovie {
    public static var tracks: AVAsyncProperty<Root, [AVFragmentedMovieTrack]> { property("tracks") { $0.tracks } }
}

public extension AVAssetVariant {
    var averageBitRate: Double? {
        guard let value = value(forKey: "averageBitRate") as? NSNumber, value.doubleValue >= 0 else { return nil }
        return value.doubleValue
    }

    var peakBitRate: Double? {
        guard let value = value(forKey: "peakBitRate") as? NSNumber, value.doubleValue >= 0 else { return nil }
        return value.doubleValue
    }
}

extension AVCapturePhotoOutput {
    @_silgen_name("$sSo20AVCapturePhotoOutputC12AVFoundationE19supportedFlashModesSaySo0aF4ModeVGvg")
    public func finchSupportedFlashModes() -> [AVCaptureDevice.FlashMode] {
        let numbers = value(forKey: "supportedFlashModes") as? [NSNumber] ?? []
        return numbers.compactMap { AVCaptureDevice.FlashMode(rawValue: $0.intValue) }
    }
}

/* (those a track of a file can have) */
private func characteristics(_ track: AVAssetTrack) -> [AVMediaCharacteristic] {
    [.visual, .audible, .legible, .frameBased, .isMainProgramContent].filter(track.hasMediaCharacteristic)
}

extension AVPartialAsyncProperty where Root: AVAssetTrack {
    public static var formatDescriptions: AVAsyncProperty<Root, [CMFormatDescription]> { property("formatDescriptions") { $0.formatDescriptions.map { $0 as! CMFormatDescription } } }
    public static var mediaCharacteristics: AVAsyncProperty<Root, [AVMediaCharacteristic]> { property("mediaCharacteristics") { characteristics($0) } }
    public static var isPlayable: AVAsyncProperty<Root, Bool> { property("playable") { $0.isPlayable } }
    public static var isDecodable: AVAsyncProperty<Root, Bool> { property("decodable") { $0.isDecodable } }
    public static var isEnabled: AVAsyncProperty<Root, Bool> { property("enabled") { $0.isEnabled } }
    public static var isSelfContained: AVAsyncProperty<Root, Bool> { property("selfContained") { $0.isSelfContained } }
    public static var hasAudioSampleDependencies: AVAsyncProperty<Root, Bool> { property("hasAudioSampleDependencies") { $0.hasAudioSampleDependencies } }
    public static var requiresFrameReordering: AVAsyncProperty<Root, Bool> { property("requiresFrameReordering") { $0.requiresFrameReordering } }
    public static var canProvideSampleCursors: AVAsyncProperty<Root, Bool> { property("canProvideSampleCursors") { $0.canProvideSampleCursors } }
    public static var totalSampleDataLength: AVAsyncProperty<Root, Int64> { property("totalSampleDataLength") { $0.totalSampleDataLength } }
    public static var timeRange: AVAsyncProperty<Root, CMTimeRange> { property("timeRange") { $0.timeRange } }
    public static var naturalTimeScale: AVAsyncProperty<Root, CMTimeScale> { property("naturalTimeScale") { $0.naturalTimeScale } }
    public static var estimatedDataRate: AVAsyncProperty<Root, Float> { property("estimatedDataRate") { $0.estimatedDataRate } }
    public static var preferredVolume: AVAsyncProperty<Root, Float> { property("preferredVolume") { $0.preferredVolume } }
    public static var nominalFrameRate: AVAsyncProperty<Root, Float> { property("nominalFrameRate") { $0.nominalFrameRate } }
    public static var languageCode: AVAsyncProperty<Root, String?> { property("languageCode") { $0.languageCode } }
    public static var extendedLanguageTag: AVAsyncProperty<Root, String?> { property("extendedLanguageTag") { $0.extendedLanguageTag } }
    public static var naturalSize: AVAsyncProperty<Root, CGSize> { property("naturalSize") { $0.naturalSize } }
    public static var preferredTransform: AVAsyncProperty<Root, CGAffineTransform> { property("preferredTransform") { $0.preferredTransform } }
    public static var minFrameDuration: AVAsyncProperty<Root, CMTime> { property("minFrameDuration") { $0.minFrameDuration } }
    public static var segments: AVAsyncProperty<Root, [AVAssetTrackSegment]> { property("segments") { $0.segments } }
    public static var commonMetadata: AVAsyncProperty<Root, [AVMetadataItem]> { property("commonMetadata") { $0.commonMetadata } }
    public static var metadata: AVAsyncProperty<Root, [AVMetadataItem]> { property("metadata") { $0.metadata } }
    public static var availableMetadataFormats: AVAsyncProperty<Root, [AVMetadataFormat]> { property("availableMetadataFormats") { $0.availableMetadataFormats } }
    public static var availableTrackAssociationTypes: AVAsyncProperty<Root, [AVAssetTrack.AssociationType]> { property("availableTrackAssociationTypes") { $0.availableTrackAssociationTypes } }
}

extension AVPartialAsyncProperty where Root: AVMetadataItem {
    public static var extraAttributes: AVAsyncProperty<Root, [AVMetadataExtraAttributeKey: Any]?> { property("extraAttributes") { $0.extraAttributes } }
    public static var value: AVAsyncProperty<Root, (any NSCopying & NSObjectProtocol)?> { property("value") { $0.value } }
    public static var stringValue: AVAsyncProperty<Root, String?> { property("stringValue") { $0.stringValue } }
    public static var numberValue: AVAsyncProperty<Root, NSNumber?> { property("numberValue") { $0.numberValue } }
    public static var dateValue: AVAsyncProperty<Root, Date?> { property("dateValue") { $0.dateValue } }
    public static var dataValue: AVAsyncProperty<Root, Data?> { property("dataValue") { $0.dataValue } }
}

extension AVAsyncProperty.Status: Equatable where Value: Equatable {
    public static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.notYetLoaded, .notYetLoaded), (.loading, .loading): return true
        case let (.loaded(a), .loaded(b)): return a == b
        case let (.failed(a), .failed(b)): return a == b
        default: return false
        }
    }
}

extension AVAsyncProperty.Status: Sendable where Value: Sendable {}

private func loadAsyncKeys<Root: AVAsynchronousKeyValueLoading>(_ root: Root, keys: [String]) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        root.loadValuesAsynchronously(forKeys: keys) {
            for key in keys {
                var error: NSError?
                switch root.statusOfValue(forKey: key, error: &error) {
                case .loaded:
                    continue
                case .failed:
                    continuation.resume(throwing: error ?? NSError(domain: AVFoundationErrorDomain, code: -11800))
                    return
                case .cancelled:
                    continuation.resume(throwing: CancellationError())
                    return
                default:
                    continuation.resume(throwing: error ?? NSError(domain: AVFoundationErrorDomain, code: -11800))
                    return
                }
            }
            continuation.resume()
        }
    }
}

private func loadedValue<Root: AVAsynchronousKeyValueLoading, Value>(
    _ root: Root, of property: AVAsyncProperty<Root, Value>
) throws -> Value {
    var error: NSError?
    switch root.statusOfValue(forKey: property.key, error: &error) {
    case .loaded:
        return property.read(root)
    case .failed:
        throw error ?? NSError(domain: AVFoundationErrorDomain, code: -11800)
    case .cancelled:
        throw CancellationError()
    default:
        throw error ?? NSError(domain: AVFoundationErrorDomain, code: -11800)
    }
}

public extension AVAsynchronousKeyValueLoading {
    func load<Value>(_ property: AVAsyncProperty<Self, Value>, isolation actor: isolated (any Actor)? = #isolation) async throws -> Value {
        try await loadAsyncKeys(self, keys: [property.key])
        return try loadedValue(self, of: property)
    }

    func load<A, B, each C>(_ first: AVAsyncProperty<Self, A>, _ second: AVAsyncProperty<Self, B>,
                            _ rest: repeat AVAsyncProperty<Self, each C>,
                            isolation actor: isolated (any Actor)? = #isolation) async throws -> (A, B, repeat each C) {
        var keys = [first.key, second.key]
        for property in repeat each rest { keys.append(property.key) }
        try await loadAsyncKeys(self, keys: keys)
        return (try loadedValue(self, of: first), try loadedValue(self, of: second),
                repeat try loadedValue(self, of: each rest))
    }

    @usableFromInline internal func value<Value>(of property: AVAsyncProperty<Self, Value>) throws -> Value {
        try loadedValue(self, of: property)
    }

    func status<Value>(of property: AVAsyncProperty<Self, Value>) -> AVAsyncProperty<Self, Value>.Status {
        var error: NSError?
        switch statusOfValue(forKey: property.key, error: &error) {
        case .loaded: return .loaded(property.read(self))
        case .loading: return .loading
        case .failed: return .failed(error ?? NSError(domain: AVFoundationErrorDomain, code: -11800))
        default: return .notYetLoaded
        }
    }
}

public extension AVAssetExportSession {
    func export(to url: URL, as fileType: AVFileType, isolation actor: isolated (any Actor)? = #isolation) async throws {
        nonisolated(unsafe) let session = self
        session.outputURL = url
        session.outputFileType = fileType
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                session.exportAsynchronously {
                    if let error = session.error {
                        continuation.resume(throwing: error)
                    } else if session.status == .completed {
                        continuation.resume()
                    } else if session.status == .cancelled {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        continuation.resume(throwing: NSError(domain: AVFoundationErrorDomain, code: -11800))
                    }
                }
            }
        } onCancel: {
            session.cancelExport()
        }
    }
}

public extension AVAssetImageGenerator {
    func image(at time: CMTime) async throws -> (image: CGImage, actualTime: CMTime) {
        nonisolated(unsafe) let generator = self
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(CGImage, CMTime), Error>) in
                generator.generateCGImageAsynchronously(for: time) { image, actualTime, error in
                    if let image {
                        continuation.resume(returning: (image, actualTime))
                    } else {
                        continuation.resume(throwing: error ?? NSError(domain: AVFoundationErrorDomain, code: -11800))
                    }
                }
            }
        } onCancel: {
            generator.cancelAllCGImageGeneration()
        }
    }
}

/* load(_:) as programs built for older systems call it: with one to eight properties. */
extension AVAsynchronousKeyValueLoading {
    @usableFromInline @_silgen_name("$sSo29AVAsynchronousKeyValueLoadingP12AVFoundationE4loadyqd__AC15AVAsyncPropertyCyxqd__GYaKlF")
    internal func finchLoad<T>(_ t: AVAsyncProperty<Self, T>) async throws -> T {
        try await loadAsyncKeys(self, keys: [t.key])
        return try value(of: t)
    }

    @usableFromInline @_silgen_name("$sSo29AVAsynchronousKeyValueLoadingP12AVFoundationE4loadyqd___qd_0_tAC15AVAsyncPropertyCyxqd__G_AFyxqd_0_GtYaKr0_lF")
    internal func finchLoad<A, B>(_ a: AVAsyncProperty<Self, A>, _ b: AVAsyncProperty<Self, B>) async throws -> (A, B) {
        try await loadAsyncKeys(self, keys: [a.key, b.key])
        return (try value(of: a), try value(of: b))
    }

    @usableFromInline @_silgen_name("$sSo29AVAsynchronousKeyValueLoadingP12AVFoundationE4loadyqd___qd_0_qd_1_tAC15AVAsyncPropertyCyxqd__G_AFyxqd_0_GAFyxqd_1_GtYaKr1_lF")
    internal func finchLoad<A, B, C>(_ a: AVAsyncProperty<Self, A>, _ b: AVAsyncProperty<Self, B>, _ c: AVAsyncProperty<Self, C>) async throws -> (A, B, C) {
        try await loadAsyncKeys(self, keys: [a.key, b.key, c.key])
        return (try value(of: a), try value(of: b), try value(of: c))
    }

    @usableFromInline @_silgen_name("$sSo29AVAsynchronousKeyValueLoadingP12AVFoundationE4loadyqd___qd_0_qd_1_qd_2_tAC15AVAsyncPropertyCyxqd__G_AFyxqd_0_GAFyxqd_1_GAFyxqd_2_GtYaKr2_lF")
    internal func finchLoad<A, B, C, D>(_ a: AVAsyncProperty<Self, A>, _ b: AVAsyncProperty<Self, B>, _ c: AVAsyncProperty<Self, C>, _ d: AVAsyncProperty<Self, D>) async throws -> (A, B, C, D) {
        try await loadAsyncKeys(self, keys: [a.key, b.key, c.key, d.key])
        return (try value(of: a), try value(of: b), try value(of: c), try value(of: d))
    }

    @usableFromInline @_silgen_name("$sSo29AVAsynchronousKeyValueLoadingP12AVFoundationE4loadyqd___qd_0_qd_1_qd_2_qd_3_tAC15AVAsyncPropertyCyxqd__G_AFyxqd_0_GAFyxqd_1_GAFyxqd_2_GAFyxqd_3_GtYaKr3_lF")
    internal func finchLoad<A, B, C, D, E>(_ a: AVAsyncProperty<Self, A>, _ b: AVAsyncProperty<Self, B>, _ c: AVAsyncProperty<Self, C>, _ d: AVAsyncProperty<Self, D>, _ e: AVAsyncProperty<Self, E>) async throws -> (A, B, C, D, E) {
        try await loadAsyncKeys(self, keys: [a.key, b.key, c.key, d.key, e.key])
        return (try value(of: a), try value(of: b), try value(of: c), try value(of: d), try value(of: e))
    }

    @usableFromInline @_silgen_name("$sSo29AVAsynchronousKeyValueLoadingP12AVFoundationE4loadyqd___qd_0_qd_1_qd_2_qd_3_qd_4_tAC15AVAsyncPropertyCyxqd__G_AFyxqd_0_GAFyxqd_1_GAFyxqd_2_GAFyxqd_3_GAFyxqd_4_GtYaKr4_lF")
    internal func finchLoad<A, B, C, D, E, F>(_ a: AVAsyncProperty<Self, A>, _ b: AVAsyncProperty<Self, B>, _ c: AVAsyncProperty<Self, C>, _ d: AVAsyncProperty<Self, D>, _ e: AVAsyncProperty<Self, E>, _ f: AVAsyncProperty<Self, F>) async throws -> (A, B, C, D, E, F) {
        try await loadAsyncKeys(self, keys: [a.key, b.key, c.key, d.key, e.key, f.key])
        return (try value(of: a), try value(of: b), try value(of: c), try value(of: d), try value(of: e), try value(of: f))
    }

    @usableFromInline @_silgen_name("$sSo29AVAsynchronousKeyValueLoadingP12AVFoundationE4loadyqd___qd_0_qd_1_qd_2_qd_3_qd_4_qd_5_tAC15AVAsyncPropertyCyxqd__G_AFyxqd_0_GAFyxqd_1_GAFyxqd_2_GAFyxqd_3_GAFyxqd_4_GAFyxqd_5_GtYaKr5_lF")
    internal func finchLoad<A, B, C, D, E, F, G>(_ a: AVAsyncProperty<Self, A>, _ b: AVAsyncProperty<Self, B>, _ c: AVAsyncProperty<Self, C>, _ d: AVAsyncProperty<Self, D>, _ e: AVAsyncProperty<Self, E>, _ f: AVAsyncProperty<Self, F>, _ g: AVAsyncProperty<Self, G>) async throws -> (A, B, C, D, E, F, G) {
        try await loadAsyncKeys(self, keys: [a.key, b.key, c.key, d.key, e.key, f.key, g.key])
        return (try value(of: a), try value(of: b), try value(of: c), try value(of: d), try value(of: e), try value(of: f), try value(of: g))
    }

    @usableFromInline @_silgen_name("$sSo29AVAsynchronousKeyValueLoadingP12AVFoundationE4loadyqd___qd_0_qd_1_qd_2_qd_3_qd_4_qd_5_qd_6_tAC15AVAsyncPropertyCyxqd__G_AFyxqd_0_GAFyxqd_1_GAFyxqd_2_GAFyxqd_3_GAFyxqd_4_GAFyxqd_5_GAFyxqd_6_GtYaKr6_lF")
    internal func finchLoad<A, B, C, D, E, F, G, H>(_ a: AVAsyncProperty<Self, A>, _ b: AVAsyncProperty<Self, B>, _ c: AVAsyncProperty<Self, C>, _ d: AVAsyncProperty<Self, D>, _ e: AVAsyncProperty<Self, E>, _ f: AVAsyncProperty<Self, F>, _ g: AVAsyncProperty<Self, G>, _ h: AVAsyncProperty<Self, H>) async throws -> (A, B, C, D, E, F, G, H) {
        try await loadAsyncKeys(self, keys: [a.key, b.key, c.key, d.key, e.key, f.key, g.key, h.key])
        return (try value(of: a), try value(of: b), try value(of: c), try value(of: d), try value(of: e), try value(of: f), try value(of: g), try value(of: h))
    }
}

public extension AVAsset {
    func loadChapterMetadataGroups(withTitleLocale locale: Locale, containingItemsWithCommonKeys commonKeys: [AVMetadataKey] = []) async throws -> [AVTimedMetadataGroup] {
        try await loadAsyncKeys(self, keys: ["availableChapterLocales"])
        return chapterMetadataGroups(withTitleLocale: locale, containingItemsWithCommonKeys: commonKeys)
    }
}

public extension AVPlayerItem {
    @MainActor @preconcurrency convenience init(asset: AVAsset, automaticallyLoadedAssetKeys: [AVPartialAsyncProperty<AVAsset>] = []) {
        self.init(asset: asset, automaticallyLoadedAssetKeys: automaticallyLoadedAssetKeys.map(\.key))
    }

    nonisolated func seek(to date: Date) async -> Bool {
        nonisolated(unsafe) let item = self
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            if !item.seek(to: date, completionHandler: { continuation.resume(returning: $0) }) {
                continuation.resume(returning: false)
            }
        }
    }
}

/* What an AVError says besides its code. */
extension AVError {
    public var device: AVCaptureDevice? { userInfo[AVErrorDeviceKey] as? AVCaptureDevice }
    public var time: CMTime? { userInfo[AVErrorTimeKey] as? CMTime }
    public var fileSize: Int64? { userInfo[AVErrorFileSizeKey] as? Int64 }
    public var processID: Int? { userInfo[AVErrorPIDKey] as? Int }
    public var recordingSuccessfullyFinished: Bool? { userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool }
    public var mediaType: AVMediaType? { userInfo[AVErrorMediaTypeKey] as? AVMediaType }
    public var mediaSubtypes: [Int]? { userInfo[AVErrorMediaSubTypeKey] as? [Int] }
    public var presentationTimeStamp: CMTime? { userInfo[AVErrorPresentationTimeStampKey] as? CMTime }
    public var persistentTrackID: CMPersistentTrackID? { userInfo[AVErrorPersistentTrackIDKey] as? CMPersistentTrackID }
    public var fileType: AVFileType? { userInfo[AVErrorFileTypeKey] as? AVFileType }
}

// MARK: - Captions

public extension AVCaption {
    /// How the text is at a place, and how far around it.
    private func at<Value>(_ index: String.Index, _ look: (Int, NSRangePointer) -> Value) -> (Value, Range<String.Index>) {
        var range = NSRange()
        let value = look(index.utf16Offset(in: text), &range)
        return (value, Range(range, in: text) ?? text.startIndex..<text.endIndex)
    }

    @nonobjc func textColor(at index: String.Index) -> (CGColor?, Range<String.Index>) { at(index) { __textColor(at: $0, range: $1) } }
    @nonobjc func backgroundColor(at index: String.Index) -> (CGColor?, Range<String.Index>) { at(index) { __backgroundColor(at: $0, range: $1) } }
    @nonobjc func fontWeight(at index: String.Index) -> (FontWeight, Range<String.Index>) { at(index) { __fontWeight(at: $0, range: $1) } }
    @nonobjc func fontStyle(at index: String.Index) -> (FontStyle, Range<String.Index>) { at(index) { __fontStyle(at: $0, range: $1) } }
    @nonobjc func decoration(at index: String.Index) -> (Decoration, Range<String.Index>) { at(index) { __decoration(at: $0, range: $1) } }
    @nonobjc func textCombine(at index: String.Index) -> (TextCombine, Range<String.Index>) { at(index) { __textCombine(at: $0, range: $1) } }
    @nonobjc func ruby(at index: String.Index) -> (Ruby?, Range<String.Index>) { at(index) { __ruby(at: $0, range: $1) } }
}

public extension AVMutableCaption {
    @nonobjc func setTextColor(_ textColor: CGColor, in range: NSRange) { __setTextColor(textColor, in: range) }
    @nonobjc func setBackgroundColor(_ backgroundColor: CGColor, in range: NSRange) { __setBackgroundColor(backgroundColor, in: range) }
    @nonobjc func setFontWeight(_ fontWeight: AVCaption.FontWeight, in range: NSRange) { __setFontWeight(fontWeight, in: range) }
    @nonobjc func setFontStyle(_ fontStyle: AVCaption.FontStyle, in range: NSRange) { __setFontStyle(fontStyle, in: range) }
    @nonobjc func setDecoration(_ decoration: AVCaption.Decoration, in range: NSRange) { __setDecoration(decoration, in: range) }
    @nonobjc func setTextCombine(_ textCombine: AVCaption.TextCombine, in range: NSRange) { __setTextCombine(textCombine, in: range) }
    @nonobjc func setRuby(_ rubyText: AVCaption.Ruby, in range: NSRange) { __setRuby(rubyText, in: range) }
    @nonobjc func removeTextColor(in range: NSRange) { __removeTextColor(in: range) }
    @nonobjc func removeBackgroundColor(in range: NSRange) { __removeBackgroundColor(in: range) }
    @nonobjc func removeFontWeight(in range: NSRange) { __removeFontWeight(in: range) }
    @nonobjc func removeFontStyle(in range: NSRange) { __removeFontStyle(in: range) }
    @nonobjc func removeDecoration(in range: NSRange) { __removeDecoration(in: range) }
    @nonobjc func removeTextCombine(in range: NSRange) { __removeTextCombine(in: range) }
    @nonobjc func removeRuby(in range: NSRange) { __removeRuby(in: range) }
}
