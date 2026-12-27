/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Exports, over Finch's asset reader and writer.
 *
 * A passthrough export writes the stored samples of every track with the edits that play them.
 * The other presets write H.264 and AAC: each has a box pictures are made to fit (never made
 * larger), a highest frame rate, and rates for its sound. As on macOS, H.264 that already fits and
 * AAC are kept as they are (unless the preset is one for a device, or for low quality), pictures
 * are drawn where the track has a transform or there's a video composition, several audio tracks
 * stay apart unless there's an audio mix, and an M4A mixes them.
 *
 * HEVC and ProRes presets aren't there: Finch has no encoder for them. A video composition's
 * animation tool isn't drawn: exports with one fail with AVErrorOperationNotSupportedForAsset.
 */
#import "AVFInternal.h"
#import <CoreImage/CoreImage.h>
#import <VideoToolbox/VideoToolbox.h>

typedef struct {
    const char *name;
    int width, height;          /* the box, 0: any size */
    BOOL turns;                 /* tall pictures get a tall box */
    double frameRate;           /* 0: the source's */
    double bitsPerPixel;
    double mostBits;            /* 0: no limit */
    double audioRate;           /* at most */
    int channels;
    double audioBits;           /* a channel */
    char profile;               /* Baseline, Main, High */
    BOOL keeps;                 /* H.264 and AAC that fit stay as they are */
} AVFPreset;

static const AVFPreset presets[] = {
    {"AVAssetExportPreset640x480", 640, 480, YES, 0, 0.36, 0, 48000, 2, 64000, 'M', YES},
    {"AVAssetExportPreset960x540", 960, 720, YES, 0, 0.36, 0, 48000, 2, 64000, 'M', YES},
    {"AVAssetExportPreset1280x720", 1280, 960, YES, 0, 0.32, 0, 48000, 2, 64000, 'M', YES},
    {"AVAssetExportPreset1920x1080", 1920, 1440, YES, 0, 0.34, 0, 48000, 2, 128000, 'H', YES},
    {"AVAssetExportPreset3840x2160", 3840, 2880, YES, 0, 0.34, 0, 48000, 2, 128000, 'H', YES},
    {"AVAssetExportPresetAppleM4A", 0, 0, NO, 0, 0, 0, 48000, 2, 128000, 0, NO},
    {"AVAssetExportPresetAppleM4V480pSD", 640, 480, NO, 30, 0.36, 3e6, 48000, 2, 64000, 'M', NO},
    {"AVAssetExportPresetAppleM4V720pHD", 1280, 720, NO, 30, 0.32, 9e6, 48000, 2, 64000, 'M', NO},
    {"AVAssetExportPresetAppleM4V1080pHD", 1920, 1080, NO, 30, 0.32, 20e6, 48000, 2, 128000, 'M', NO},
    {"AVAssetExportPresetAppleM4VAppleTV", 960, 540, NO, 30, 0.36, 5.5e6, 48000, 2, 128000, 'M', NO},
    {"AVAssetExportPresetAppleM4VCellular", 400, 300, NO, 10, 0.4, 600e3, 16000, 2, 16000, 'B', NO},
    {"AVAssetExportPresetAppleM4VWiFi", 480, 360, NO, 30, 0.18, 900e3, 48000, 2, 64000, 'B', NO},
    {"AVAssetExportPresetAppleM4ViPod", 640, 480, NO, 30, 0.24, 2.5e6, 48000, 2, 64000, 'B', NO},
    {"AVAssetExportPresetHighestQuality", 0, 0, NO, 0, 0.34, 0, 48000, 2, 128000, 'H', YES},
    {"AVAssetExportPresetLowQuality", 224, 144, YES, 15, 0.4, 192e3, 22050, 1, 24000, 'B', NO},
    {"AVAssetExportPresetMediumQuality", 568, 360, YES, 30, 0.18, 1.2e6, 44100, 2, 64000, 'M', YES},
};

static const AVFPreset *
preset_named(NSString *name)
{
    for (size_t i = 0; i < sizeof presets / sizeof *presets; i++)
        if (!strcmp(name.UTF8String, presets[i].name))
            return &presets[i];
    return NULL;
}

/* Presets macOS has and Finch can't write. */
static BOOL
needs_other_encoder(NSString *name)
{
    return [name containsString:@"HEVC"] || [name containsString:@"ProRes"];
}

/* A picture's size in a preset's box: the same shape, to multiples of four when it's made smaller. */
static CGSize
size_in(const AVFPreset *p, CGSize size)
{
    double w = p->width, h = p->height;
    if (p->turns && size.height > size.width) {
        double t = w;
        w = h, h = t;
    }
    double scale = w > 0 ? MIN(w / size.width, h / size.height) : 1;
    if (scale >= 1)
        return CGSizeMake(MAX(floor(size.width / 2) * 2, 2), MAX(floor(size.height / 2) * 2, 2));
    return CGSizeMake(MAX(round(size.width * scale / 4) * 4, 4), MAX(round(size.height * scale / 4) * 4, 4));
}

/* The sample rate a preset gives sound: the source's, or (for the lowest) at most half of it. */
static double
audio_rate(const AVFPreset *p, double source)
{
    static const double rates[] = {48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000};
    double most = MIN(p->audioRate, p->audioRate < 44100 ? source / 2 : source);
    for (size_t i = 0; i < sizeof rates / sizeof *rates; i++)
        if (rates[i] <= most)
            return rates[i];
    return 8000;
}

static CMFormatDescriptionRef
format_of(AVAssetTrack *track)
{
    return (__bridge CMFormatDescriptionRef)track.formatDescriptions.firstObject;
}

static BOOL
all_are(AVAssetTrack *track, FourCharCode codec)
{
    for (id format in track.formatDescriptions)
        if (CMFormatDescriptionGetMediaSubType((__bridge CMFormatDescriptionRef)format) != codec)
            return NO;
    /* (all of one size, too) */
    for (id format in codec == kCMVideoCodecType_H264 ? track.formatDescriptions : @[]) {
        CMVideoDimensions a = CMVideoFormatDescriptionGetDimensions((__bridge CMFormatDescriptionRef)format);
        if (a.width != track.naturalSize.width || a.height != track.naturalSize.height)
            return NO;
    }
    return track.formatDescriptions.count > 0;
}

/* A track being written: what's read, and the way it's made into what's appended. */
@interface AVFExportTrack : NSObject {
@public
    AVAssetReaderOutput *output;
    AVAssetWriterInput *input;
    CGSize size;                /* pictures to draw turned by the transform, else empty */
    CGAffineTransform transform;
    CMTime every, next, end;    /* a picture in this long, when the source has more */
    CVPixelBufferRef held;      /* the last picture read, shown until the next */
    CMTime reached;
    AVAssetWriterInputPixelBufferAdaptor *adaptor;
    CIContext *context;
    BOOL done;
}
@end

@implementation AVFExportTrack

/* The picture as it's shown, turned and made to fit. */
- (CVPixelBufferRef)copyDrawn:(CVPixelBufferRef)source CF_RETURNS_RETAINED
{
    CVPixelBufferRef out = NULL;
    NSDictionary *attributes = @{(id)kCVPixelBufferIOSurfacePropertiesKey : @{}};
    if (CVPixelBufferCreate(NULL, (size_t)size.width, (size_t)size.height, kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef)attributes, &out))
        return NULL;
    double height = CVPixelBufferGetHeight(source);
    CGRect shown = CGRectApplyAffineTransform(CGRectMake(0, 0, CVPixelBufferGetWidth(source), height), transform);
    /* (the transform is for y down; Core Image's is up) */
    CGAffineTransform t = CGAffineTransformMake(1, 0, 0, -1, 0, height);
    t = CGAffineTransformConcat(t, transform);
    t = CGAffineTransformConcat(t, CGAffineTransformMakeTranslation(-shown.origin.x, -shown.origin.y));
    t = CGAffineTransformConcat(t, CGAffineTransformMakeScale(size.width / shown.size.width, size.height / shown.size.height));
    t = CGAffineTransformConcat(t, CGAffineTransformMake(1, 0, 0, -1, 0, size.height));
    CIImage *image = [[CIImage imageWithCVPixelBuffer:source options:@{kCIImageColorSpace : NSNull.null}] imageByApplyingTransform:t];
    if (!context)
        context = [CIContext contextWithOptions:@{kCIContextWorkingColorSpace : NSNull.null}];
    [context render:image toCVPixelBuffer:out bounds:CGRectMake(0, 0, size.width, size.height) colorSpace:NULL];
    CVBufferPropagateAttachments(source, out);
    return out;
}

- (BOOL)append:(CMSampleBufferRef)sample
{
    CVPixelBufferRef picture = CMSampleBufferGetImageBuffer(sample);
    if (!picture)
        return [input appendSampleBuffer:sample];
    CMTime time = CMSampleBufferGetOutputPresentationTimeStamp(sample);
    if (!CMTIME_IS_VALID(every))
        return [self appendPicture:picture at:time];
    if (!CMTIME_IS_VALID(next))
        next = time;
    BOOL ok = [self appendHeldBefore:time];
    CVPixelBufferRetain(picture);
    CVPixelBufferRelease(held);
    held = picture;
    return ok;
}

/* The held picture, at every even step before a time. */
- (BOOL)appendHeldBefore:(CMTime)time
{
    while (held && CMTimeCompare(next, time) < 0 && CMTimeCompare(CMTimeAdd(next, every), end) <= 0) {
        if (![self appendPicture:held at:next])
            return NO;
        next = CMTimeAdd(next, every);
    }
    return YES;
}

- (void)dealloc
{
    CVPixelBufferRelease(held);
}

- (BOOL)appendPicture:(CVPixelBufferRef)picture at:(CMTime)time
{
    if (CGSizeEqualToSize(size, CGSizeZero))
        return [adaptor appendPixelBuffer:picture withPresentationTime:time];
    CVPixelBufferRef drawn = [self copyDrawn:picture];
    BOOL ok = drawn && [adaptor appendPixelBuffer:drawn withPresentationTime:time];
    CVPixelBufferRelease(drawn);
    return ok;
}

@end

@implementation AVAssetExportSession {
    AVAsset *_fasset;
    NSString *_fpreset;
    const AVFPreset *_fsettings;    /* NULL: passthrough, or one Finch can't write */
    NSURL *_foutputURL;
    AVFileType _foutputType;
    AVAssetExportSessionStatus _fstatus;
    NSError *_ferror;
    CMTimeRange _frange;
    NSArray *_fmetadata;
    NSString *_faudioTimePitchAlgorithm;
    AVAudioMix *_faudioMix;
    AVVideoComposition *_fvideoComposition;
    NSURL *_ftemporaryDirectory;
    BOOL _foptimize;
    BOOL _fmultipass;
    BOOL _fparallel;
    BOOL _fcancelled;
    BOOL _fstarted;
    long long _ffileLengthLimit;
    AVAssetTrackGroupOutputHandling _faudioTrackGroupHandling;
    float _fprogress;
    AVAssetReader *_freader;
    AVAssetWriter *_fwriter;
    AVAssetReaderVideoCompositionOutput *_fcomposed;
}

+ (instancetype)exportSessionWithAsset:(AVAsset *)asset presetName:(NSString *)presetName
{
    return [[self alloc] initWithAsset:asset presetName:presetName];
}

- (instancetype)initWithAsset:(AVAsset *)asset presetName:(NSString *)presetName
{
    const AVFPreset *settings = presetName ? preset_named(presetName) : NULL;
    if (!asset || !presetName || (!settings && ![presetName isEqualToString:AVAssetExportPresetPassthrough] && !needs_other_encoder(presetName)))
        return nil;
    if ((self = [super init])) {
        _fasset = asset;
        _fpreset = [presetName copy];
        _fsettings = settings;
        _frange = CMTimeRangeMake(kCMTimeZero, kCMTimePositiveInfinity);
        _faudioTimePitchAlgorithm = [AVAudioTimePitchAlgorithmSpectral copy];
        _fparallel = YES;
    }
    return self;
}

+ (NSArray<NSString *> *)allExportPresets
{
    /* (passthrough isn't among them) */
    NSMutableArray *out = [NSMutableArray array];
    for (size_t i = 0; i < sizeof presets / sizeof *presets; i++)
        [out addObject:@(presets[i].name)];
    return out;
}

+ (NSArray<NSString *> *)exportPresetsCompatibleWithAsset:(AVAsset *)asset
{
    NSMutableArray *out = [[self allExportPresets] mutableCopy];
    if (![asset tracksWithMediaType:AVMediaTypeAudio].count)
        [out removeObject:AVAssetExportPresetAppleM4A];
    return out;
}

static NSArray<AVFileType> *
types_of(NSString *preset)
{
    if ([preset isEqualToString:AVAssetExportPresetPassthrough])
        return @[ AVFileTypeQuickTimeMovie, AVFileTypeAppleM4A, AVFileTypeMPEG4, AVFileTypeAppleM4V, AVFileType3GPP ];
    if ([preset isEqualToString:AVAssetExportPresetAppleM4A])
        return @[ AVFileTypeAppleM4A ];
    if ([preset hasPrefix:@"AVAssetExportPresetAppleM4V"])
        return @[ AVFileTypeAppleM4V ];
    return preset_named(preset) ? @[ AVFileTypeQuickTimeMovie, AVFileTypeMPEG4, AVFileTypeAppleM4V ] : @[];
}

+ (void)determineCompatibilityOfExportPreset:(NSString *)presetName
                                    withAsset:(AVAsset *)asset
                               outputFileType:(AVFileType)outputFileType
                            completionHandler:(void (^)(BOOL))handler
{
    BOOL supported = [presetName isEqualToString:AVAssetExportPresetPassthrough] || [[self exportPresetsCompatibleWithAsset:asset] containsObject:presetName];
    if (handler)
        handler(supported && (!outputFileType || [types_of(presetName) containsObject:outputFileType]));
}

- (NSString *)presetName { return _fpreset; }
- (AVAsset *)asset { return _fasset; }
- (AVFileType)outputFileType { return _foutputType; }
- (void)setOutputFileType:(AVFileType)type
{
    if (_fstatus != AVAssetExportSessionStatusUnknown)
        [NSException raise:NSInternalInconsistencyException format:@"outputFileType cannot change after export starts"];
    if (type && ![self.supportedFileTypes containsObject:type])
        [NSException raise:NSInvalidArgumentException format:@"*** -[AVAssetExportSession setOutputFileType:] Invalid output file type"];
    _foutputType = [type copy];
}
- (NSURL *)outputURL { return _foutputURL; }
- (void)setOutputURL:(NSURL *)url { if (_fstatus == AVAssetExportSessionStatusUnknown) _foutputURL = [url copy]; }
- (BOOL)shouldOptimizeForNetworkUse { return _foptimize; }
- (void)setShouldOptimizeForNetworkUse:(BOOL)flag { if (_fstatus == AVAssetExportSessionStatusUnknown) _foptimize = flag; }
- (AVAssetExportSessionStatus)status { return _fstatus; }
- (NSError *)error { return _ferror; }
- (float)progress { return _fprogress; }
- (CMTimeRange)timeRange { return _frange; }
- (void)setTimeRange:(CMTimeRange)range { if (_fstatus == AVAssetExportSessionStatusUnknown) _frange = range; }
- (long long)fileLengthLimit { return _ffileLengthLimit; }
- (void)setFileLengthLimit:(long long)limit { if (_fstatus == AVAssetExportSessionStatusUnknown) _ffileLengthLimit = MAX(0, limit); }
- (NSArray<AVFileType> *)supportedFileTypes { return types_of(_fpreset); }
- (void)determineCompatibleFileTypesWithCompletionHandler:(void (^)(NSArray<AVFileType> *))handler
{
    if (handler)
        handler(self.supportedFileTypes);
}
- (CMTime)maxDuration { return kCMTimePositiveInfinity; }
- (long long)estimatedOutputFileLength { return 0; }
- (long long)estimatedOutputFileLengthInBytes { return 0; }
- (NSArray<AVMetadataItem *> *)metadata { return _fmetadata; }
- (void)setMetadata:(NSArray<AVMetadataItem *> *)metadata { if (_fstatus == AVAssetExportSessionStatusUnknown) _fmetadata = [metadata copy]; }
- (NSString *)audioTimePitchAlgorithm { return _faudioTimePitchAlgorithm; }
- (void)setAudioTimePitchAlgorithm:(NSString *)algorithm { if (_fstatus == AVAssetExportSessionStatusUnknown && algorithm) _faudioTimePitchAlgorithm = [algorithm copy]; }
- (AVAudioMix *)audioMix { return _faudioMix; }
- (void)setAudioMix:(AVAudioMix *)audioMix { if (_fstatus == AVAssetExportSessionStatusUnknown) _faudioMix = [audioMix copy]; }
- (AVVideoComposition *)videoComposition { return _fvideoComposition; }
- (void)setVideoComposition:(AVVideoComposition *)composition
{
    if (composition && !(composition.renderSize.width > 0 && composition.renderSize.height > 0))
        [NSException raise:NSInvalidArgumentException
                    format:@"*** -[AVAssetExportSession setVideoComposition:] video composition must have a positive renderSize"];
    if (composition && !(CMTIME_IS_NUMERIC(composition.frameDuration) && composition.frameDuration.value > 0))
        [NSException raise:NSInvalidArgumentException
                    format:@"*** -[AVAssetExportSession setVideoComposition:] video composition must have a positive frameDuration"];
    if (_fstatus == AVAssetExportSessionStatusUnknown)
        _fvideoComposition = [composition copy];
}
- (id<AVVideoCompositing>)customVideoCompositor { return _fcomposed.customVideoCompositor; }
- (BOOL)canPerformMultiplePassesOverSourceMediaData { return _fmultipass; }
- (void)setCanPerformMultiplePassesOverSourceMediaData:(BOOL)flag { if (_fstatus == AVAssetExportSessionStatusUnknown) _fmultipass = flag; }
- (BOOL)allowsParallelizedExport { return _fparallel; }
- (void)setAllowsParallelizedExport:(BOOL)flag { if (_fstatus == AVAssetExportSessionStatusUnknown) _fparallel = flag; }
- (AVAssetTrackGroupOutputHandling)audioTrackGroupHandling { return _faudioTrackGroupHandling; }
- (void)setAudioTrackGroupHandling:(AVAssetTrackGroupOutputHandling)handling
{
    if (_fstatus == AVAssetExportSessionStatusUnknown)
        _faudioTrackGroupHandling = handling;
}
- (NSURL *)directoryForTemporaryFiles { return _ftemporaryDirectory; }
- (void)setDirectoryForTemporaryFiles:(NSURL *)url { if (_fstatus == AVAssetExportSessionStatusUnknown) _ftemporaryDirectory = [url copy]; }

- (void)_finchSetStatus:(AVAssetExportSessionStatus)status
{
    [self willChangeValueForKey:@"status"];
    _fstatus = status;
    [self didChangeValueForKey:@"status"];
}

- (void)_finchSetProgress:(float)progress
{
    if (progress <= _fprogress)
        return;
    [self willChangeValueForKey:@"progress"];
    _fprogress = progress;
    [self didChangeValueForKey:@"progress"];
}

- (BOOL)_finchPasses { return [_fpreset isEqualToString:AVAssetExportPresetPassthrough]; }

/* The part of the asset that's exported. */
- (CMTimeRange)_finchRange
{
    CMTimeRange whole = CMTimeRangeMake(kCMTimeZero, _fasset.duration);
    if (!CMTIME_IS_NUMERIC(_frange.start))
        return whole;
    CMTime end = CMTIME_IS_NUMERIC(_frange.duration) ? CMTimeMinimum(CMTimeRangeGetEnd(_frange), CMTimeRangeGetEnd(whole)) : CMTimeRangeGetEnd(whole);
    return CMTimeRangeFromTimeToTime(_frange.start, CMTimeMaximum(end, _frange.start));
}

- (double)_finchVideoBitsOf:(CGSize)size frameRate:(double)rate
{
    if (_fsettings->frameRate > 0)
        rate = MIN(rate, _fsettings->frameRate);
    double bits = size.width * size.height * (rate > 0 ? rate : 30) * _fsettings->bitsPerPixel;
    /* (small pictures need more for their size) */
    bits = MAX(bits, 500e3);
    return _fsettings->mostBits > 0 ? MIN(bits, _fsettings->mostBits) : bits;
}

- (AVFExportTrack *)_finchAdd:(AVAssetReaderOutput *)output writing:(NSDictionary *)settings mediaType:(AVMediaType)type hint:(CMFormatDescriptionRef)hint
                           to:(NSMutableArray<AVFExportTrack *> *)list
{
    AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:type outputSettings:settings sourceFormatHint:hint];
    if (![_freader canAddOutput:output] || ![_fwriter canAddInput:input])
        return nil;
    output.alwaysCopiesSampleData = NO;
    [_freader addOutput:output];
    AVFExportTrack *track = [AVFExportTrack new];
    track->output = output;
    track->input = input;
    track->every = track->next = kCMTimeInvalid;
    track->reached = kCMTimeNegativeInfinity;
    if (settings && [type isEqualToString:AVMediaTypeVideo])
        track->adaptor = [AVAssetWriterInputPixelBufferAdaptor assetWriterInputPixelBufferAdaptorWithAssetWriterInput:input
                                                                                          sourcePixelBufferAttributes:nil];
    [_fwriter addInput:input];
    [list addObject:track];
    return track;
}

- (BOOL)_finchAddStored:(AVAssetTrack *)track to:(NSMutableArray<AVFExportTrack *> *)list
{
    AVFExportTrack *added = [self _finchAdd:[AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track outputSettings:nil] writing:nil
                                  mediaType:track.mediaType hint:format_of(track) to:list];
    if (!added)
        return NO;
    added->input.transform = track.preferredTransform;
    if ([track.mediaType isEqualToString:AVMediaTypeAudio])
        added->input.preferredVolume = track.preferredVolume;
    if (track.languageCode)
        added->input.languageCode = track.languageCode;
    added->input.extendedLanguageTag = track.extendedLanguageTag;
    added->input.marksOutputTrackAsEnabled = track.enabled;
    return YES;
}

- (BOOL)_finchAddAudio:(NSArray<AVAssetTrack *> *)tracks to:(NSMutableArray<AVFExportTrack *> *)list
{
    CMFormatDescriptionRef format = format_of(tracks.firstObject);
    const AudioStreamBasicDescription *a = format ? CMAudioFormatDescriptionGetStreamBasicDescription(format) : NULL;
    if (!a || !a->mSampleRate)
        return NO;
    double rate = audio_rate(_fsettings, a->mSampleRate);
    UInt32 most = 1;
    for (AVAssetTrack *track in tracks) {
        const AudioStreamBasicDescription *b = CMAudioFormatDescriptionGetStreamBasicDescription(format_of(track));
        most = MAX(most, b ? b->mChannelsPerFrame : 1);
    }
    int channels = MIN((int)most, _fsettings->channels);
    AVAssetReaderAudioMixOutput *output = [AVAssetReaderAudioMixOutput assetReaderAudioMixOutputWithAudioTracks:tracks audioSettings:@{
        AVFormatIDKey : @(kAudioFormatLinearPCM), AVSampleRateKey : @(rate), AVNumberOfChannelsKey : @(channels), AVLinearPCMBitDepthKey : @32,
        AVLinearPCMIsFloatKey : @YES, AVLinearPCMIsBigEndianKey : @NO, AVLinearPCMIsNonInterleaved : @NO
    }];
    output.audioMix = _faudioMix;
    output.audioTimePitchAlgorithm = _faudioTimePitchAlgorithm;
    /* (what a rate can hold: less for less of a sample rate) */
    double bits = MIN(_fsettings->audioBits, rate * 3) * channels;
    AVFExportTrack *added = [self _finchAdd:output writing:@{
        AVFormatIDKey : @(kAudioFormatMPEG4AAC), AVSampleRateKey : @(rate), AVNumberOfChannelsKey : @(channels), AVEncoderBitRateKey : @(bits)
    } mediaType:AVMediaTypeAudio hint:NULL to:list];
    return added != nil;
}

- (BOOL)_finchKeepsVideo:(AVAssetTrack *)track
{
    if (!_fsettings->keeps || _fvideoComposition || !all_are(track, kCMVideoCodecType_H264) ||
        !CGAffineTransformIsIdentity(track.preferredTransform))
        return NO;
    CGSize size = track.naturalSize;
    if (!CGSizeEqualToSize(size_in(_fsettings, size), size))
        return NO;
    return !_fsettings->mostBits || track.estimatedDataRate <= _fsettings->mostBits;
}

- (BOOL)_finchAddVideo:(NSArray<AVAssetTrack *> *)tracks to:(NSMutableArray<AVFExportTrack *> *)list
{
    AVAssetTrack *track = tracks.firstObject;
    for (AVAssetTrack *each in tracks)
        if (each.enabled) {
            track = each;
            break;
        }
    if ([self _finchKeepsVideo:track])
        return [self _finchAddStored:track to:list];
    CGSize natural = track.naturalSize, shown = natural;
    double rate = track.nominalFrameRate;
    AVAssetReaderOutput *output;
    BOOL turned = NO;
    NSDictionary *pixels = @{(id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA)};
    if (_fvideoComposition) {
        AVAssetReaderVideoCompositionOutput *composed =
            [AVAssetReaderVideoCompositionOutput assetReaderVideoCompositionOutputWithVideoTracks:tracks videoSettings:pixels];
        composed.videoComposition = _fvideoComposition;
        _fcomposed = composed;
        output = composed;
        shown = _fvideoComposition.renderSize;
        rate = 1 / CMTimeGetSeconds(_fvideoComposition.frameDuration);
    } else {
        output = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track outputSettings:pixels];
        turned = !CGAffineTransformIsIdentity(track.preferredTransform);
        if (turned)
            shown = CGRectApplyAffineTransform((CGRect){CGPointZero, natural}, track.preferredTransform).size;
    }
    if (shown.width < 2 || shown.height < 2)
        return NO;
    CGSize size = size_in(_fsettings, shown);
    BOOL fewer = _fsettings->frameRate > 0 && rate > _fsettings->frameRate * 1.001;
    if (fewer)
        rate = _fsettings->frameRate;
    NSString *profile = _fsettings->profile == 'B' ? AVVideoProfileLevelH264BaselineAutoLevel
                        : _fsettings->profile == 'M' ? AVVideoProfileLevelH264MainAutoLevel
                                                     : AVVideoProfileLevelH264HighAutoLevel;
    AVFExportTrack *added = [self _finchAdd:output writing:@{
        AVVideoCodecKey : AVVideoCodecTypeH264, AVVideoWidthKey : @(size.width), AVVideoHeightKey : @(size.height),
        AVVideoCompressionPropertiesKey : @{
            AVVideoAverageBitRateKey : @((long)[self _finchVideoBitsOf:size frameRate:rate]), AVVideoProfileLevelKey : profile,
            AVVideoExpectedSourceFrameRateKey : @(rate > 0 ? ceil(rate) : 30)
        }
    } mediaType:AVMediaTypeVideo hint:NULL to:list];
    if (!added)
        return NO;
    if (turned)
        added->size = size, added->transform = track.preferredTransform;
    if (fewer)
        added->every = CMTimeMake(600 / (int64_t)_fsettings->frameRate, 600);
    return YES;
}

- (BOOL)_finchAddTracksTo:(NSMutableArray<AVFExportTrack *> *)list
{
    BOOL soundOnly = [_foutputType isEqualToString:AVFileTypeAppleM4A];
    NSArray<AVAssetTrack *> *audio = [_fasset tracksWithMediaType:AVMediaTypeAudio], *video = [_fasset tracksWithMediaType:AVMediaTypeVideo];
    if (self._finchPasses) {
        for (AVAssetTrack *track in _fasset.tracks) {
            BOOL sound = [track.mediaType isEqualToString:AVMediaTypeAudio], picture = [track.mediaType isEqualToString:AVMediaTypeVideo];
            if (((picture && !soundOnly) || sound) && ![self _finchAddStored:track to:list])
                return NO;
        }
        return YES;
    }
    if (audio.count) {
        if (soundOnly || _faudioMix) {
            if (![self _finchAddAudio:audio to:list])
                return NO;
        } else {
            for (AVAssetTrack *track in audio) {
                BOOL plain = audio.count == 1 && _fsettings->keeps && all_are(track, kAudioFormatMPEG4AAC);
                for (AVAssetTrackSegment *segment in track.segments)
                    plain = plain && (segment.empty || CMTimeCompare(segment.timeMapping.source.duration, segment.timeMapping.target.duration) == 0);
                if (!(plain ? [self _finchAddStored:track to:list] : [self _finchAddAudio:@[ track ] to:list]))
                    return NO;
            }
        }
    }
    return soundOnly || !video.count || [self _finchAddVideo:video to:list];
}

/* The export itself; the error, or nil. */
- (NSError *)_finchExport
{
    NSError *error = nil;
    if (needs_other_encoder(_fpreset))
        return AVFError(AVErrorEncoderNotFound, nil);
    if (_fvideoComposition.animationTool && !self._finchPasses)
        return AVFError(AVErrorOperationNotSupportedForAsset, nil);
    AVAssetReader *reader = [[AVAssetReader alloc] initWithAsset:_fasset error:&error];
    if (!reader)
        return error ?: AVFError(AVErrorExportFailed, nil);
    AVAssetWriter *writer = [[AVAssetWriter alloc] initWithURL:_foutputURL fileType:_foutputType error:&error];
    if (!writer)
        return error ?: AVFError(AVErrorExportFailed, nil);
    @synchronized (self) {
        _freader = reader;
        _fwriter = writer;
    }
    CMTimeRange range = self._finchRange;
    NSMutableArray<AVFExportTrack *> *tracks = [NSMutableArray array];
    if (![self _finchAddTracksTo:tracks] || !tracks.count)
        return AVFError(AVErrorOperationNotSupportedForAsset, nil);
    /* (a limit holds back what's encoded; samples that are kept all go, as on macOS) */
    BOOL encodes = NO;
    for (AVFExportTrack *track in tracks)
        encodes = encodes || track->input.outputSettings;
    if (_ffileLengthLimit > 0 && encodes)
        range.duration = CMTimeMinimum(range.duration, [self _finchDurationWithin:_ffileLengthLimit]);
    if (CMTIME_IS_NUMERIC(range.duration) && range.duration.value > 0)
        reader.timeRange = range;
    writer.shouldOptimizeForNetworkUse = _foptimize;
    /* (the timescale of the movie it was, or 600; sound alone has its own) */
    CMTime whole = _fasset.duration;
    if (!self._finchPasses)
        writer.movieTimeScale = [_foutputType isEqualToString:AVFileTypeAppleM4A] ? 0 : 600;
    else
        writer.movieTimeScale = [_fasset isKindOfClass:AVURLAsset.class] && CMTIME_IS_NUMERIC(whole) ? whole.timescale : 600;
    writer.metadata = _fmetadata ?: _fasset.metadata;
    if (!writer.startWriting || !reader.startReading) {
        error = writer.error ?: reader.error;
        [writer cancelWriting];
        [reader cancelReading];
        return error ?: AVFError(AVErrorExportFailed, nil);
    }
    [writer startSessionAtSourceTime:range.start];
    for (AVFExportTrack *track in tracks)
        track->end = CMTimeRangeGetEnd(range);
    /* the track that's furthest behind is next, so that they lie side by side in the file */
    double length = CMTimeGetSeconds(range.duration);
    while (!_fcancelled && !error) {
        @autoreleasepool {
            AVFExportTrack *track = nil;
            for (AVFExportTrack *each in tracks)
                if (!each->done && (!track || CMTimeCompare(each->reached, track->reached) < 0))
                    track = each;
            if (!track)
                break;
            CMSampleBufferRef sample = [track->output copyNextSampleBuffer];
            if (!sample) {
                if (CMTIME_IS_VALID(track->every) && ![track appendHeldBefore:track->end])
                    error = writer.error ?: AVFError(AVErrorExportFailed, nil);
                track->done = YES;
                [track->input markAsFinished];
                continue;
            }
            if (![track append:sample])
                error = writer.error ?: AVFError(AVErrorExportFailed, nil);
            CMTime time = CMSampleBufferGetOutputPresentationTimeStamp(sample);
            if (CMTIME_IS_NUMERIC(time) && CMTimeCompare(time, track->reached) > 0)
                track->reached = time;
            CFRelease(sample);
            CMTime least = kCMTimePositiveInfinity;
            for (AVFExportTrack *each in tracks)
                if (!each->done)
                    least = CMTimeMinimum(least, each->reached);
            if (CMTIME_IS_NUMERIC(least) && length > 0)
                [self _finchSetProgress:(float)MIN(CMTimeGetSeconds(CMTimeSubtract(least, range.start)) / length, 0.99)];
        }
    }
    if (!error && reader.status == AVAssetReaderStatusFailed)
        error = reader.error ?: AVFError(AVErrorExportFailed, nil);
    if (_fcancelled || error) {
        [reader cancelReading];
        [writer cancelWriting];
        return error ?: AVFError(AVErrorOperationCancelled, nil);
    }
    if (CMTIME_IS_NUMERIC(range.duration))
        [writer endSessionAtSourceTime:CMTimeRangeGetEnd(range)];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [writer finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    return writer.status == AVAssetWriterStatusCompleted ? nil : writer.error ?: AVFError(AVErrorExportFailed, nil);
}

- (void)exportAsynchronouslyWithCompletionHandler:(void (^)(void))handler
{
    static NSString *const method = @"*** -[AVAssetExportSession exportAsynchronouslyWithCompletionHandler:]";
    if (!_foutputURL)
        [NSException raise:NSInternalInconsistencyException format:@"%@ outputURL cannot be nil", method];
    if (_fstarted)
        [NSException raise:NSInternalInconsistencyException format:@"%@ Cannot call exportAsynchronouslyWithCompletionHandler: more than once.", method];
    if (!_foutputType && !needs_other_encoder(_fpreset))
        [NSException raise:NSInternalInconsistencyException format:@"%@ outputFileType cannot be nil", method];
    _fstarted = YES;
    [self _finchSetStatus:AVAssetExportSessionStatusExporting];
    void (^done)(void) = [handler copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error;
        @autoreleasepool {
            error = [self _finchExport];
        }
        if (self->_fcancelled || error) {
            self->_ferror = error;
            [self _finchSetStatus:self->_fcancelled ? AVAssetExportSessionStatusCancelled : AVAssetExportSessionStatusFailed];
        } else {
            [self _finchSetProgress:1];
            [self _finchSetStatus:AVAssetExportSessionStatusCompleted];
        }
        if (done)
            done();
    });
}

- (void)cancelExport
{
    if (_fstatus != AVAssetExportSessionStatusExporting)
        return;
    _fcancelled = YES;
}

#pragma mark Estimates

/* Bits a second of what's written. */
- (double)_finchBits
{
    double bits = 0;
    BOOL soundOnly = [_foutputType isEqualToString:AVFileTypeAppleM4A] || [_fpreset isEqualToString:AVAssetExportPresetAppleM4A];
    for (AVAssetTrack *track in _fasset.tracks) {
        BOOL sound = [track.mediaType isEqualToString:AVMediaTypeAudio];
        if (!sound && (soundOnly || ![track.mediaType isEqualToString:AVMediaTypeVideo]))
            continue;
        if (!_fsettings)
            bits += track.estimatedDataRate;
        else if (sound)
            bits += _fsettings->audioBits * _fsettings->channels;
        else
            bits += [self _finchVideoBitsOf:size_in(_fsettings, _fvideoComposition ? _fvideoComposition.renderSize : track.naturalSize)
                                  frameRate:track.nominalFrameRate];
    }
    return bits;
}

- (CMTime)_finchDurationWithin:(long long)bytes
{
    double bits = self._finchBits;
    return bits > 0 ? CMTimeMakeWithSeconds(MAX(bytes - 4096, 0) * 8 / bits, 600) : kCMTimePositiveInfinity;
}

- (void)estimateMaximumDurationWithCompletionHandler:(void (^)(CMTime, NSError *))handler
{
    CMTime whole = self._finchRange.duration;
    if (handler)
        handler(_ffileLengthLimit > 0 ? CMTimeMinimum(whole, [self _finchDurationWithin:_ffileLengthLimit]) : whole, nil);
}

- (void)estimateOutputFileLengthWithCompletionHandler:(void (^)(int64_t, NSError *))handler
{
    if (handler)
        handler((int64_t)(self._finchBits / 8 * CMTimeGetSeconds(self._finchRange.duration)) + 4096, nil);
}

@end
