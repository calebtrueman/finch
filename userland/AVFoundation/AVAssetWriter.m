/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * AVAssetWriter, AVAssetWriterInput and AVAssetWriterInputPixelBufferAdaptor, writing
 * QuickTime and MPEG-4 files with Finch's own muxer: 'ftyp' ('qt  ', or 'mp42' with
 * 'mp41', 'mp42' and 'isom'), 'wide', 'mdat' as samples arrive, then 'moov' with a
 * track per input (edit list, sample table, the sample description CoreMedia writes)
 * and the metadata (AVFMetadataWriting.m). As Apple's (macOS 26.4, avwriter-test.m):
 *   - Inputs are ready for data once writing has started; the adaptor's pool exists from
 *     then on. Inputs can't be added after starting (NSInternalInconsistencyException).
 *   - A file already at the URL fails startWriting with AVErrorFileAlreadyExists.
 *   - Video is encoded as H.264 (VideoToolbox) or JPEG (ImageIO; AVVideoQualityKey, 0.75
 *     otherwise), at the size the settings ask for; audio as linear PCM, AAC, Apple Lossless or
 *     FLAC by AudioToolbox; inputs without settings write the samples they're given as they are,
 *     and follow the edits and trims an asset reader's stored samples come with.
 *   - The movie's timescale is 600, or the largest of the sound it encodes (or movieTimeScale);
 *     video media has 600, audio its sample rate. Media starts at its first sample; when that
 *     plays, after an encoder's priming and in the session's time, is the edit list's. A video
 *     sample lasts until the next; the last until the session's end (or as long as the one
 *     before). About a second of a track goes into the file at a time.
 *     (half a second where there are several).
 *   - With a movie fragment interval, the movie so far is in the file after the first, and what comes
 *     after that is added a fragment at a time (AVFFragments.m); in the end it's one movie again.
 *     A writer made for a content type gives its delegate segments instead, for HTTP Live Streaming.
 *   - WAVE, AIFF, AIFC and CAF files are AudioToolbox's (AVFSoundOutput.m).
 * HEVC and ProRes have no encoder: settings that ask for them can't be applied. AMR isn't written.
 */
#import "AVFBoxes.h"
#import "AVFInternal.h"
#import "AVFMovie.h"
#import "AVFWriting.h"
#import "AVFClosedCaptions.h"
#import "AVFTimeline.h"
#import <AudioToolbox/AudioToolbox.h>
#import <CoreVideo/CoreVideo.h>
#import <ImageIO/ImageIO.h>
#import <VideoToolbox/VideoToolbox.h>

#pragma mark - Inputs

/* A piece of a track: media from source on, played from target on, for a duration (invalid: as long as the media). */
@interface AVFWrittenEdit : NSObject {
@public
    CMTime target, duration;
    int64_t source;          /* media timescale */
    double rate;
    BOOL empty;
}
@end
@implementation AVFWrittenEdit
@end

@interface AVAssetWriterInput ()
- (void)_finchStartWithWriter:(AVAssetWriter *)writer;
- (void)_finchAttachWriter:(AVAssetWriter *)writer;
- (BOOL)_finchFinished;
- (BOOL)_finchOutOfOrder;
- (AVAssetWriter *)_finchWriter;
- (BOOL)_finchHasSamples;
+ (BOOL)_finchCanWriteSettings:(NSDictionary *)settings mediaType:(AVMediaType)mediaType fileType:(AVFileType)fileType;
- (BOOL)_finchFlush;
- (OSStatus)_finchCloseSound:(AVFSoundOutput *)sound;
- (CMTimeScale)_finchTimescale;
- (BOOL)_finchAppendPixelBuffer:(CVPixelBufferRef)pb time:(CMTime)pts;
- (NSDictionary<NSString *, NSArray<AVAssetWriterInput *> *> *)_finchTrackAssociations;
- (NSData *)_finchTrackWithID:(uint32_t)trackID alternateGroup:(int16_t)alternateGroup movieTimescale:(uint32_t)movieTimescale sessionStart:(CMTime)start
                    sessionEnd:(CMTime)end quickTime:(BOOL)quickTime trackReferences:(NSDictionary<NSString *, NSArray<NSNumber *> *> *)trackReferences
                     duration:(int64_t *)durationOut;
- (NSData *)_finchEmptyTrackWithID:(uint32_t)trackID alternateGroup:(int16_t)alternateGroup movieTimescale:(uint32_t)movieTimescale
                   trackReferences:(NSDictionary<NSString *, NSArray<NSNumber *> *> *)trackReferences edit:(int64_t)edit;
- (NSData *)_finchTakenTrackWithID:(uint32_t)trackID alternateGroup:(int16_t)alternateGroup movieTimescale:(uint32_t)movieTimescale sessionStart:(CMTime)start
                         quickTime:(BOOL)quickTime trackReferences:(NSDictionary<NSString *, NSArray<NSNumber *> *> *)trackReferences
                          duration:(int64_t *)durationOut;
- (void)_finchPutChunkOf:(AVFFragmentTrack *)part from:(size_t)first at:(uint64_t)offset;
- (void)_finchForgetSamples;
- (size_t)_finchPending;
- (BOOL)_finchWaits;
- (size_t)_finchPendingBefore:(CMTime)time;
- (size_t)_finchPendingUntilSyncAt:(CMTime)time shownAt:(CMTime *)shown;
- (CMTime)_finchStart;
- (int64_t)_finchFirstPictureOffset;
- (int64_t)_finchFirstOffset;
- (NSArray<NSArray *> *)_finchTake:(size_t)count part:(AVFFragmentTrack *)part sessionEnd:(CMTime)end;
- (AVFFragmentDefaults)_finchDefaults;
- (int64_t)_finchShift;
- (BOOL)_finchHasFormat;
@end

@interface AVAssetWriter ()
- (BOOL)_finchWriteBytes:(const void *)bytes length:(size_t)length offset:(uint64_t *)offsetOut;
- (void)_finchFailWithError:(NSError *)error;
- (AVFSoundOutput *)_finchSoundOutputWithFormat:(CMFormatDescriptionRef)format;
- (BOOL)_finchSoundFile;
- (BOOL)_finchScenarist;
- (BOOL)_finchWriteScenarist:(NSData *)sample at:(CMTime)time;
- (BOOL)_finchTimedText;
- (BOOL)_finchQuickTime;
- (BOOL)_finchFragments;
- (BOOL)_finchSampleAdded;
- (BOOL)_finchInterleaves;
- (BOOL)_finchStartsSegmentAt:(CMTime)time after:(CMTime)before;
- (int16_t)_finchAlternateGroupForInput:(AVAssetWriterInput *)input;
- (NSDictionary<NSString *, NSArray<NSNumber *> *> *)_finchTrackReferencesForInput:(AVAssetWriterInput *)input
                                                                          trackIDs:(NSDictionary<NSValue *, NSNumber *> *)trackIDs;
@end

static NSArray<AVFileType> *
writer_types(void)
{
    return @[ AVFileTypeQuickTimeMovie, AVFileTypeMPEG4, AVFileTypeAppleM4V, AVFileTypeAppleM4A, AVFileType3GPP,
              AVFileTypeWAVE, AVFileTypeAIFF, AVFileTypeAIFC, AVFileTypeCoreAudioFormat, AVFileTypeSCC,
              AVFileTypeAppleiTT ];
}

static uint32_t
codec_of(NSDictionary *settings)
{
    NSString *c = settings[AVVideoCodecKey];
    if (![c isKindOfClass:NSString.class])
        return 0;
    NSData *d = [c dataUsingEncoding:NSMacOSRomanStringEncoding];
    const uint8_t *b = d.bytes;
    return d.length == 4 ? (uint32_t)b[0] << 24 | (uint32_t)b[1] << 16 | (uint32_t)b[2] << 8 | b[3] : 0;
}

static void
bad_settings(NSString *format, ...)
{
    va_list arguments;
    va_start(arguments, format);
    NSString *what = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    [NSException raise:NSInvalidArgumentException format:@"*** -[AVAssetWriterInput initWithMediaType:outputSettings:sourceFormatHint:] %@", what];
}

static void
need_keys(NSDictionary *settings, NSArray<NSString *> *keys)
{
    for (NSString *key in keys)
        if (!settings[key])
            bad_settings(@"Missing required key %@", key);
}

static NSArray *
encoding_values(AudioFormatPropertyID property, const void *specifier, UInt32 specifierSize)
{
    UInt32 size = 0;
    if (AudioFormatGetPropertyInfo(property, specifierSize, specifier, &size) || !size)
        return @[];
    NSMutableData *data = [NSMutableData dataWithLength:size];
    if (AudioFormatGetProperty(property, specifierSize, specifier, &size, data.mutableBytes))
        return @[];
    NSMutableArray *out = [NSMutableArray array];
    if (property == kAudioFormatProperty_EncodeFormatIDs) {
        const UInt32 *v = data.bytes;
        for (UInt32 i = 0; i < size / 4; i++)
            [out addObject:@(v[i])];
    } else {
        const AudioValueRange *v = data.bytes;
        for (UInt32 i = 0; i < size / sizeof *v; i++)
            [out addObject:@(v[i].mMinimum)];
    }
    return out;
}

/* Whether an encoder has a layout of more than two channels. */
static BOOL
encoder_takes_layout(UInt32 format, AudioChannelLayoutTag tag)
{
    AudioStreamBasicDescription a = {.mFormatID = format, .mChannelsPerFrame = AudioChannelLayoutTag_GetNumberOfChannels(tag)};
    UInt32 size = 0;
    if (AudioFormatGetPropertyInfo(kAudioFormatProperty_AvailableEncodeChannelLayoutTags, sizeof a, &a, &size) || !size)
        return NO;
    NSMutableData *tags = [NSMutableData dataWithLength:size];
    if (AudioFormatGetProperty(kAudioFormatProperty_AvailableEncodeChannelLayoutTags, sizeof a, &a, &size, tags.mutableBytes))
        return NO;
    for (UInt32 i = 0; i < size / 4; i++)
        if (((const AudioChannelLayoutTag *)tags.bytes)[i] == tag)
            return YES;
    return NO;
}

/* What the settings lack or have wrong raises, as on macOS. */
static void
check_settings(AVMediaType type, NSDictionary *settings)
{
    if (!settings)
        return;
    if (!settings.count && ([type isEqualToString:AVMediaTypeText] || [type isEqualToString:AVMediaTypeClosedCaption]))
        return; /* (captions are made into what the file has) */
    if (!settings.count)
        bad_settings(@"Output settings dictionary is empty and valid");
    if ([type isEqualToString:AVMediaTypeAudio]) {
        UInt32 format = [settings[AVFormatIDKey] unsignedIntValue];
        if (format == kAudioFormatLinearPCM) {
            need_keys(settings, @[ AVLinearPCMIsBigEndianKey, AVLinearPCMIsFloatKey ]);
            if (!settings[AVLinearPCMBitDepthKey])
                bad_settings(@"If one of AVLinearPCMIsFloatKey and AVLinearPCMBitDepthKey is specified, both must be specified");
        }
        if (format != kAudioFormatLinearPCM && format != kAudioFormatMPEG4AAC && format != kAudioFormatAppleLossless && format != kAudioFormatFLAC)
            return;
        need_keys(settings, @[ AVSampleRateKey ]);
        if (!settings[AVChannelLayoutKey] && (!settings[AVNumberOfChannelsKey] || [settings[AVNumberOfChannelsKey] intValue] > 2))
            need_keys(settings, @[ AVChannelLayoutKey ]);
        if (format == kAudioFormatAppleLossless)
            need_keys(settings, @[ AVEncoderBitDepthHintKey ]);
        if (format == kAudioFormatMPEG4AAC &&
            ![encoding_values(kAudioFormatProperty_AvailableEncodeSampleRates, &format, sizeof format) containsObject:settings[AVSampleRateKey]])
            bad_settings(@"%@ Hz is not a valid sample rate for Format ID 'aac '.  Use kAudioFormatProperty_AvailableEncodeSampleRates "
                         @"(<AudioToolbox/AudioFormat.h>) to enumerate available rates for a given format.", settings[AVSampleRateKey]);
        return;
    }
    if (![type isEqualToString:AVMediaTypeVideo])
        return;
    uint32_t codec = codec_of(settings);
    if (settings[AVVideoWidthKey] && !settings[AVVideoHeightKey])
        bad_settings(@"AVVideoSettings dictionary must specify a height if it specifies a width");
    if (settings[AVVideoHeightKey] && !settings[AVVideoWidthKey])
        bad_settings(@"AVVideoSettings dictionary must specify a width if it specifies a height");
    if (codec != 'avc1' && codec != 'jpeg')
        return;
    need_keys(settings, @[ AVVideoHeightKey, AVVideoWidthKey ]);
    if ([settings[AVVideoWidthKey] doubleValue] <= 0)
        bad_settings(@"AVVideoSettings dictionary must specify a positive width");
    if ([settings[AVVideoHeightKey] doubleValue] <= 0)
        bad_settings(@"AVVideoSettings dictionary must specify a positive height");
    NSString *scaling = settings[AVVideoScalingModeKey];
    NSArray *modes = @[ AVVideoScalingModeResizeAspectFill, AVVideoScalingModeFit, AVVideoScalingModeResizeAspect, AVVideoScalingModeResize ];
    if (scaling && ![modes containsObject:scaling])
        bad_settings(@"Value for AVVideoScalingModeKey must be one of: %@", [modes componentsJoinedByString:@", "]);
    if ([scaling isEqualToString:AVVideoScalingModeFit])
        bad_settings(@"AVAssetWriterInput does not currently support AVVideoScalingModeFit");
    static NSSet<NSString *> *known;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CFDictionaryRef supported = NULL;
        NSMutableSet *names = [NSMutableSet setWithArray:@[
            AVVideoAverageBitRateKey, AVVideoQualityKey, AVVideoMaxKeyFrameIntervalKey, AVVideoMaxKeyFrameIntervalDurationKey,
            AVVideoAllowFrameReorderingKey, AVVideoProfileLevelKey, AVVideoH264EntropyModeKey, AVVideoExpectedSourceFrameRateKey,
            AVVideoAverageNonDroppableFrameRateKey, AVVideoCleanApertureKey, AVVideoPixelAspectRatioKey
        ]];
        if (VTCopySupportedPropertyDictionaryForEncoder(640, 480, kCMVideoCodecType_H264, NULL, NULL, &supported) == noErr && supported)
            [names addObjectsFromArray:((__bridge_transfer NSDictionary *)supported).allKeys];
        known = names;
    });
    for (NSString *key in settings[AVVideoCompressionPropertiesKey])
        if (codec == 'jpeg' ? ![key isEqualToString:AVVideoQualityKey] : ![known containsObject:key])
            bad_settings(@"Compression property %@ is not supported for video codec type %@", key, settings[AVVideoCodecKey]);
}

@implementation AVAssetWriterInputPassDescription
- (instancetype)_finchInit { return [super init]; }
- (NSArray<NSValue *> *)sourceTimeRanges { return @[ [NSValue valueWithCMTimeRange:CMTimeRangeMake(kCMTimeZero, kCMTimePositiveInfinity)] ]; }
@end

/* What the media of a track is called. */
typedef struct {
    uint32_t media;
    __unsafe_unretained NSString *name;
} AVFMediaKind;

static const AVFMediaKind *
media_kind(AVMediaType type)
{
    static const AVFMediaKind kinds[] = {
        {'vide', @"Core Media Video"}, {'soun', @"Core Media Audio"}, {'meta', @"Core Media Metadata"}, {'tmcd', @"Core Media Time Code"},
        {'text', @"Core Media Text"}, {'sbtl', @"Core Media Subtitle"}, {'clcp', @"Core Media Closed Caption"},
    };
    const char *name = type.UTF8String;
    uint32_t media = name && strlen(name) == 4 ? (uint32_t)(uint8_t)name[0] << 24 | (uint32_t)(uint8_t)name[1] << 16 | (uint32_t)(uint8_t)name[2] << 8 | (uint8_t)name[3] : 0;
    for (size_t i = 0; i < sizeof kinds / sizeof *kinds; i++)
        if (kinds[i].media == media)
            return &kinds[i];
    return kinds;
}

/* The media header of what is neither pictures nor sound: QuickTime's 'gmhd', where text says how it is placed and time codes
   how they are drawn; nothing in ISO files. */
static NSData *
generic_media_header(uint32_t handler, BOOL quickTime)
{
    if (!quickTime)
        return full_box('nmhd', 0, ^(NSMutableData *d) {});
    NSMutableArray *parts = [NSMutableArray arrayWithObject:full_box('gmin', 0, ^(NSMutableData *d) {
        w16(d, 0x40), w16(d, 0x8000), w16(d, 0x8000), w16(d, 0x8000), w32(d, 0);
    })];
    if (handler == 'text') {
        NSMutableData *placed = [NSMutableData data];
        static const uint32_t matrix[9] = {0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x40000000};
        for (int i = 0; i < 9; i++)
            w32(placed, matrix[i]);
        [parts addObject:box('text', placed)];
    } else if (handler == 'tmcd' || handler == 'tc64') {
        [parts addObject:boxes(handler, @[full_box('tcmi', 0, ^(NSMutableData *d) {
            static const uint16_t look[] = {22, 0, 12, 0, 0, 0, 0, 0xffff, 0xffff, 0xffff}; /* font, face, size, its colour, the ground's */
            for (size_t i = 0; i < sizeof look / sizeof *look; i++)
                w16(d, look[i]);
            w8(d, 7);
            [d appendBytes:"Courier" length:7];
        })])];
    }
    return boxes('gmhd', parts);
}

@interface AVAssetWriterInputPassDescription (Finch)
- (instancetype)_finchInit;
@end

@implementation AVAssetWriterInput {
    dispatch_block_t _ending;
    AVMediaType _ftype;
    NSDictionary *_fsettings;
    CMFormatDescriptionRef _hint, _written;     /* _written: the first of _descriptions */
    NSMutableArray *_descriptions;
    uint32_t _description;              /* of the samples being written */
    __weak AVAssetWriter *_fwriter;
    BOOL _ready, _finished, _realTime, _flushed;
    CMTimeScale _timescale;
    CGAffineTransform _transform;
    float _volume;
    NSString *_language;
    NSString *_fextendedLanguageTag;
    BOOL _fenabled;
    NSArray *_metadata;
    NSMutableDictionary<NSString *, NSMutableArray<AVAssetWriterInput *> *> *_fassociations;

    NSMutableData *_samples;            /* AVFWrittenSample */
    NSMutableData *_chunk;              /* samples not in the file yet: about a second of them */
    size_t _chunkFirst;                 /* (in fragments: the first sample that isn't in one, whose data starts the chunk) */
    BOOL _rolls;                        /* packets that need the one before them, and say so */
    CMTime _lastPicture;
    int64_t _shift;                     /* what the movie's table adds to when pictures are shown */
    uint32_t _chunks;
    int64_t _chunkStart;
    int64_t _audioAt;                   /* audio written, media timescale */
    BOOL _stored;                       /* samples come with times of their own */

    NSMutableArray<AVFWrittenEdit *> *_edits;
    int64_t _base, _next;               /* where the piece of stored media being written starts, and where the next can */
    CMTimeScale _givenScale; /* of the first sample's time, of what is neither sound nor pictures */
    CMTime _pieceTime, _pieceDecodeTime, _decodeStart, _lastTime;
    BOOL _newPiece, _outOfOrder;
    BOOL _asksForPasses, _passed;       /* passed: the one pass over the media is over */
    AVAssetWriterInputPassDescription *_pass;
    dispatch_queue_t _passQueue;
    dispatch_block_t _passBlock;
    CMTime _audioOut, _audioMedia;      /* where the last stored audio ended */

    AudioConverterRef _converter, _toFloat;
    AudioStreamBasicDescription _outFormat, _inFormat;
    NSData *_mix; /* gains, a row for each channel that comes in, when it's mixed to others */
    UInt32 _mixedChannels;
    NSMutableData *_pcm;                /* for the encoder */
    size_t _pcmAt;
    NSData *_pcmGiven;
    BOOL _pcmEnds;
    int64_t _framesIn;
    UInt32 _packetSize;

    VTCompressionSessionRef _encoder;
    VTPixelTransferSessionRef _scaler;
    CVPixelBufferPoolRef _scaled;
}

+ (instancetype)assetWriterInputWithMediaType:(AVMediaType)mediaType outputSettings:(NSDictionary<NSString *, id> *)outputSettings
{
    return [[self alloc] initWithMediaType:mediaType outputSettings:outputSettings sourceFormatHint:NULL];
}

+ (instancetype)assetWriterInputWithMediaType:(AVMediaType)mediaType
                               outputSettings:(NSDictionary<NSString *, id> *)outputSettings
                             sourceFormatHint:(CMFormatDescriptionRef)sourceFormatHint
{
    return [[self alloc] initWithMediaType:mediaType outputSettings:outputSettings sourceFormatHint:sourceFormatHint];
}

- (instancetype)initWithMediaType:(AVMediaType)mediaType outputSettings:(NSDictionary<NSString *, id> *)outputSettings
{
    return [self initWithMediaType:mediaType outputSettings:outputSettings sourceFormatHint:NULL];
}

- (instancetype)initWithMediaType:(AVMediaType)mediaType
                   outputSettings:(NSDictionary<NSString *, id> *)outputSettings
                 sourceFormatHint:(CMFormatDescriptionRef)sourceFormatHint
{
    check_settings(mediaType, outputSettings);
    if ((self = [super init])) {
        _ftype = [mediaType copy];
        _fsettings = [outputSettings copy];
        if (sourceFormatHint)
            _hint = (CMFormatDescriptionRef)CFRetain(sourceFormatHint);
        _transform = CGAffineTransformIdentity;
        _volume = [mediaType isEqualToString:AVMediaTypeAudio] ? 1 : 0;
        _fenabled = YES;
        _samples = [NSMutableData data];
        _chunk = [NSMutableData data];
        _descriptions = [NSMutableArray array];
        _edits = [NSMutableArray array];
        _fassociations = [NSMutableDictionary dictionary];
        _audioOut = _audioMedia = _lastPicture = _decodeStart = _lastTime = kCMTimeInvalid;
        _newPiece = YES;
    }
    return self;
}

- (void)dealloc
{
    if (_hint)
        CFRelease(_hint);
    if (_written)
        CFRelease(_written);
    if (_converter)
        AudioConverterDispose(_converter);
    if (_toFloat)
        AudioConverterDispose(_toFloat);
    if (_encoder) {
        VTCompressionSessionInvalidate(_encoder);
        CFRelease(_encoder);
    }
    if (_scaler)
        CFRelease(_scaler);
    CVPixelBufferPoolRelease(_scaled);
}

- (AVMediaType)mediaType { return _ftype; }
- (NSDictionary *)outputSettings { return _fsettings; }
- (CMFormatDescriptionRef)sourceFormatHint { return _hint; }
- (BOOL)isReadyForMoreMediaData { return _ready && !_finished && !_passed; }
- (BOOL)expectsMediaDataInRealTime { return _realTime; }
- (void)setExpectsMediaDataInRealTime:(BOOL)flag { _realTime = flag; }
- (CMTimeScale)mediaTimeScale { return _timescale; }
- (void)setMediaTimeScale:(CMTimeScale)mediaTimeScale
{
    if (_fwriter && _fwriter.status != AVAssetWriterStatusUnknown)
        [NSException raise:NSInternalInconsistencyException
                    format:@"*** -[AVAssetWriterInput setMediaTimeScale:] Cannot call method when status is %ld", (long)_fwriter.status];
    if (mediaTimeScale < 0)
        [NSException raise:NSInvalidArgumentException format:@"*** -[AVAssetWriterInput setMediaTimeScale:] invalid parameter not satisfying: mediaTimeScale >= 0"];
    if (mediaTimeScale && self._finchAudio)
        [NSException raise:NSInvalidArgumentException
                    format:@"*** -[AVAssetWriterInput setMediaTimeScale:] Cannot set a non-default media time scale on an asset writer input "
                           @"with media type AVMediaTypeAudio"];
    _timescale = mediaTimeScale;
}
- (CGAffineTransform)transform { return _transform; }
- (void)setTransform:(CGAffineTransform)transform { _transform = transform; }
- (float)preferredVolume { return _volume; }
- (void)setPreferredVolume:(float)volume { _volume = volume; }
- (NSString *)languageCode { return _language; }
- (void)setLanguageCode:(NSString *)languageCode { _language = [languageCode copy]; }
- (NSArray<AVMetadataItem *> *)metadata { return _metadata ?: @[]; }
- (void)setMetadata:(NSArray<AVMetadataItem *> *)metadata { _metadata = [metadata copy]; }
- (void)setMarksOutputTrackAsEnabled:(BOOL)enabled { _fenabled = enabled; }
- (BOOL)marksOutputTrackAsEnabled { return _fenabled; }
- (NSString *)extendedLanguageTag { return _fextendedLanguageTag; }
- (void)setExtendedLanguageTag:(NSString *)tag { _fextendedLanguageTag = [tag copy]; }

/* Passes: Finch's encoders do with one, over everything. */
- (BOOL)performsMultiPassEncodingIfSupported { return _asksForPasses; }
- (void)setPerformsMultiPassEncodingIfSupported:(BOOL)performs
{
    if (_fwriter && _fwriter.status != AVAssetWriterStatusUnknown)
        [NSException raise:NSInternalInconsistencyException
                    format:@"*** -[AVAssetWriterInput setPerformsMultiPassEncodingIfSupported:] Cannot call method when status is %ld", (long)_fwriter.status];
    _asksForPasses = performs;
}
/* (as asked for until writing starts, when it is known) */
- (BOOL)canPerformMultiplePasses { return _asksForPasses && !_pass && !_passed; }
- (AVAssetWriterInputPassDescription *)currentPassDescription { return _pass; }

- (void)respondToEachPassDescriptionOnQueue:(dispatch_queue_t)queue usingBlock:(dispatch_block_t)block
{
    if (!_pass && !_passed)
        [NSException raise:NSInternalInconsistencyException
                    format:@"*** -[AVAssetWriterInput respondToEachPassDescriptionOnQueue:usingBlock:] cannot be called before attaching to an instance of AVAssetWriter and "
                           @"calling -startWriting on this attached asset writer"];
    _passQueue = queue;
    _passBlock = [block copy];
    dispatch_async(queue, _passBlock);
}

- (void)markCurrentPassAsFinished
{
    if (!_pass && !_passed)
        [NSException raise:NSInternalInconsistencyException format:@"*** -[AVAssetWriterInput markCurrentPassAsFinished] Cannot call method when status is 0"];
    [self willChangeValueForKey:@"readyForMoreMediaData"];
    [self willChangeValueForKey:@"currentPassDescription"];
    _passed = YES;
    _pass = nil;
    [self didChangeValueForKey:@"currentPassDescription"];
    [self didChangeValueForKey:@"readyForMoreMediaData"];
    if (_passBlock)
        dispatch_async(_passQueue, _passBlock);
}
- (BOOL)_finchFinished { return _finished; }
- (BOOL)_finchOutOfOrder { return _outOfOrder; }
- (AVAssetWriter *)_finchWriter { return _fwriter; }
- (void)_finchAttachWriter:(AVAssetWriter *)writer { _fwriter = writer; }
- (BOOL)_finchHasSamples { return _samples.length != 0; }
- (NSDictionary<NSString *,NSArray<AVAssetWriterInput *> *> *)_finchTrackAssociations
{
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    [_fassociations enumerateKeysAndObjectsUsingBlock:^(NSString *type, NSMutableArray *inputs, BOOL *stop) {
        out[type] = [inputs copy];
    }];
    return out;
}

- (void)_finchStartWithWriter:(AVAssetWriter *)writer
{
    _fwriter = writer;
    [self willChangeValueForKey:@"readyForMoreMediaData"];
    _ready = YES;
    _pass = [[AVAssetWriterInputPassDescription alloc] _finchInit];
    [self didChangeValueForKey:@"readyForMoreMediaData"];
}

/* What an adaptor has yet to append is, before the end. */
- (void)_finchWhenEnding:(dispatch_block_t)block { _ending = [block copy]; }
- (void)_finchEnd
{
    dispatch_block_t ending = _ending;
    _ending = nil;
    if (ending && _fwriter.status == AVAssetWriterStatusWriting && !_finished)
        ending();
}

- (void)markAsFinished
{
    [self _finchEnd];
    [self willChangeValueForKey:@"readyForMoreMediaData"];
    _finished = YES;
    [self didChangeValueForKey:@"readyForMoreMediaData"];
    AVAssetWriter *w = _fwriter;
    if (w._finchFragments && w.status == AVAssetWriterStatusWriting) /* (nothing waits for it any more) */
        [self _finchFlush] && [w _finchSampleAdded];
}

- (void)requestMediaDataWhenReadyOnQueue:(dispatch_queue_t)queue usingBlock:(void (^)(void))block
{
    void (^b)(void) = [block copy];
    __weak AVAssetWriterInput *weakSelf = self;
    dispatch_async(queue, ^{
        AVAssetWriterInput *s = weakSelf;
        while (s && s.readyForMoreMediaData) {
            NSUInteger before = s->_samples.length;
            b();
            if (s->_samples.length == before && s.readyForMoreMediaData)
                break;
        }
    });
}

/* Settings Finch can write in a type of file: H.264 and JPEG video, linear PCM and what AudioToolbox encodes,
   or none (samples as they're given). */
+ (BOOL)_finchCanWriteSettings:(NSDictionary *)settings mediaType:(AVMediaType)mediaType fileType:(AVFileType)fileType
{
    BOOL phone = [fileType isEqualToString:AVFileType3GPP], captions = [mediaType isEqualToString:AVMediaTypeText] || [mediaType isEqualToString:AVMediaTypeClosedCaption];
    if ([fileType isEqualToString:AVFileTypeAppleiTT]) /* (captions, that have to be made into it) */
        return settings && !settings.count && [mediaType isEqualToString:AVMediaTypeText];
    if (!settings) { /* (as it comes: what the file has a place for) */
        NSArray *kinds = AVFIsSoundOutputType(fileType) ? @[ AVMediaTypeAudio ]
            : [fileType isEqualToString:AVFileTypeSCC] ? @[ AVMediaTypeClosedCaption ]
            : phone ? @[ AVMediaTypeVideo, AVMediaTypeAudio, AVMediaTypeText ]
            : [fileType isEqualToString:AVFileTypeMPEG4] ? @[ AVMediaTypeVideo, AVMediaTypeAudio, AVMediaTypeText, AVMediaTypeSubtitle, AVMediaTypeClosedCaption, AVMediaTypeMetadata ]
            : [@[ AVFileTypeAppleM4V, AVFileTypeAppleM4A ] containsObject:fileType] ? @[ AVMediaTypeVideo, AVMediaTypeAudio, AVMediaTypeText, AVMediaTypeSubtitle, AVMediaTypeClosedCaption ] : nil;
        return !kinds || [kinds containsObject:mediaType];
    }
    if (captions && !settings.count && !AVFIsSoundOutputType(fileType))
        return ![fileType isEqualToString:AVFileTypeSCC] || [mediaType isEqualToString:AVMediaTypeClosedCaption];
    if (AVFIsSoundOutputType(fileType) &&
        !([mediaType isEqualToString:AVMediaTypeAudio] && AVFSoundOutputTakesSettings(fileType, settings)))
        return NO;
    if ([mediaType isEqualToString:AVMediaTypeVideo]) {
        uint32_t c = codec_of(settings);
        NSInteger width = [settings[AVVideoWidthKey] integerValue], height = [settings[AVVideoHeightKey] integerValue];
        if (c == 'avc1')
            return width > 0 && height > 0 && !(width & 1) && !(height & 1);
        return c == 'jpeg' && width > 0 && height > 0;
    }
    if (![mediaType isEqualToString:AVMediaTypeAudio])
        return NO;
    UInt32 format = [settings[AVFormatIDKey] unsignedIntValue];
    if (phone && format != kAudioFormatMPEG4AAC)
        return NO;
    if (settings[AVEncoderBitDepthHintKey] && format != kAudioFormatAppleLossless && format != kAudioFormatLinearPCM)
        return NO;
    NSData *layout = settings[AVChannelLayoutKey];
    BOOL laws = format == kAudioFormatULaw || format == kAudioFormatALaw, free = laws || format == kAudioFormatFLAC;
    if (layout.length >= 4 && !free && format != kAudioFormatLinearPCM) {
        AudioChannelLayoutTag tag = *(const AudioChannelLayoutTag *)layout.bytes;
        if (AudioChannelLayoutTag_GetNumberOfChannels(tag) > 2 &&
            !(format != kAudioFormatOpus && format != kAudioFormatAppleIMA4 && encoder_takes_layout(format, tag)))
            return NO;
    }
    if (AVFIsSoundOutputType(fileType))
        return YES;
    if (format == kAudioFormatLinearPCM)
        return [settings[AVLinearPCMBitDepthKey] intValue] != 64;
    BOOL movie = [fileType isEqualToString:AVFileTypeQuickTimeMovie] || [fileType isEqualToString:AVFileTypeAppleM4V];
    if (laws || format == kAudioFormatAppleIMA4)
        return movie;
    if (format == kAudioFormatOpus)
        return movie || [fileType isEqualToString:AVFileTypeMPEG4];
    return format == kAudioFormatMPEG4AAC || format == kAudioFormatAppleLossless || format == kAudioFormatFLAC;
}

#pragma mark Appending

- (CMTimeScale)_finchTimescale
{
    if (_timescale)
        return _timescale;
    if ([_ftype isEqualToString:AVMediaTypeAudio]) {
        double rate = _fsettings[AVSampleRateKey] ? [_fsettings[AVSampleRateKey] doubleValue] : _inFormat.mSampleRate;
        CMFormatDescriptionRef format = _written ?: _hint;
        if (!rate && format) {
            const AudioStreamBasicDescription *a = CMAudioFormatDescriptionGetStreamBasicDescription(format);
            rate = a ? a->mSampleRate : 0;
        }
        return rate > 0 ? (CMTimeScale)rate : 44100;
    }
    return MAX(_givenScale, 600);
}

- (BOOL)_finchAudio { return [_ftype isEqualToString:AVMediaTypeAudio]; }

- (int64_t)_finchMediaTime:(CMTime)t
{
    return CMTimeConvertScale(t, [self _finchTimescale], kCMTimeRoundingMethod_RoundHalfAwayFromZero).value;
}

- (int64_t)_finchMediaTime:(CMTime)t at:(double)speed
{
    if (fabs(speed - 1) < 1e-6 || speed <= 0)
        return [self _finchMediaTime:t];
    return llround(CMTimeGetSeconds(t) / speed * [self _finchTimescale]);
}

/* A second of a track is stored together; half of one where there are several. */
- (int64_t)_finchChunkLength { return MAX([self _finchTimescale] / (_fwriter._finchInterleaves ? 2 : 1), 1); }

- (BOOL)_finchWriteChunk
{
    if (!_chunk.length || _fwriter._finchFragments)
        return YES;
    AVAssetWriter *w = _fwriter;
    uint64_t at = 0;
    if (!w || ![w _finchWriteBytes:_chunk.bytes length:_chunk.length offset:&at])
        return NO;
    AVFWrittenSample *s = _samples.mutableBytes;
    for (size_t i = _chunkFirst; i < _samples.length / sizeof *s; i++)
        s[i].offset += at;
    _chunk.length = 0;
    _chunks++;
    return YES;
}

/* A sample, or a run of frames, onto the track. Samples that arrive in a second go into the file together. */
- (BOOL)_finchWrite:(const void *)bytes length:(size_t)length sample:(AVFWrittenSample)s
{
    if (_fwriter.status != AVAssetWriterStatusWriting)
        return NO;
    if (_fwriter._finchSoundFile) {
        AVFSoundOutput *sound = [_fwriter _finchSoundOutputWithFormat:_written];
        OSStatus status = sound ? [sound writeBytes:bytes length:length frames:s.duration count:s.count] : noErr;
        if (status)
            [self _finchFail:AVFError(AVErrorUnknown, [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:nil])];
        return sound && !status;
    }
    if (_fwriter._finchFragments) {
        @synchronized(_fwriter) {
            s.offset = _chunk.length;
            s.description = _description;
            [_chunk appendBytes:bytes length:length];
            [_samples appendBytes:&s length:sizeof s];
        }
        return [_fwriter _finchSampleAdded];
    }
    int64_t second = [self _finchChunkLength];
    const AVFWrittenSample *last = _samples.length ? (const AVFWrittenSample *)_samples.bytes + _samples.length / sizeof s - 1 : NULL;
    BOOL full = self._finchAudio ? s.dts + (int64_t)s.duration * s.count - _chunkStart > second : s.dts - _chunkStart >= second;
    if (_chunk.length && (full || (last && last->description != _description)) && ![self _finchWriteChunk])
        return NO;
    if (!_chunk.length) {
        _chunkFirst = _samples.length / sizeof s;
        _chunkStart = s.dts;
    }
    s.offset = _chunk.length;
    s.chunk = _chunks;
    s.description = _description;
    [_chunk appendBytes:bytes length:length];
    [_samples appendBytes:&s length:sizeof s];
    return YES;
}

- (void)_finchSetWritten:(CMFormatDescriptionRef)fd
{
    if (!fd)
        return;
    if (!_written)
        _written = (CMFormatDescriptionRef)CFRetain(fd);
    for (_description = 0; _description < _descriptions.count; _description++)
        if (CMFormatDescriptionEqual((__bridge CMFormatDescriptionRef)_descriptions[_description], fd))
            return;
    [_descriptions addObject:(__bridge id)fd];
}

- (AVFWrittenEdit *)_finchEditAt:(CMTime)target source:(int64_t)source
{
    AVFWrittenEdit *last = _edits.lastObject;
    if (last && !CMTIME_IS_VALID(last->duration))
        last->duration = CMTimeSubtract(target, last->target);
    AVFWrittenEdit *edit = [AVFWrittenEdit new];
    edit->target = target;
    edit->source = source;
    edit->duration = kCMTimeInvalid;
    edit->rate = 1;
    @synchronized(_fwriter) {
        [_edits addObject:edit];
    }
    return edit;
}

- (BOOL)_finchFail:(NSError *)error
{
    [_fwriter _finchFailWithError:error];
    return NO;
}

#pragma mark Video

- (BOOL)_finchAppendJPEGFromPixelBuffer:(CVPixelBufferRef)pb time:(CMTime)pts
{
    NSInteger width = [_fsettings[AVVideoWidthKey] integerValue], height = [_fsettings[AVVideoHeightKey] integerValue];
    double quality = 0.75;
    NSDictionary *props = _fsettings[AVVideoCompressionPropertiesKey];
    if (props[AVVideoQualityKey])
        quality = [props[AVVideoQualityKey] doubleValue];
    CGImageRef im = AVFCopyImageOfPixelBuffer(pb);
    if (!im)
        return [self _finchFail:AVFError(AVErrorEncodeFailed, nil)];
    /* A codec without alpha takes the colours as they are. */
    CGImageAlphaInfo alpha = CGImageGetAlphaInfo(im);
    if (alpha != kCGImageAlphaNone && alpha != kCGImageAlphaNoneSkipFirst && alpha != kCGImageAlphaNoneSkipLast) {
        BOOL front = alpha == kCGImageAlphaPremultipliedFirst || alpha == kCGImageAlphaFirst;
        CGImageRef whole = CGImageCreate(CGImageGetWidth(im), CGImageGetHeight(im), CGImageGetBitsPerComponent(im), CGImageGetBitsPerPixel(im),
                                         CGImageGetBytesPerRow(im), CGImageGetColorSpace(im),
                                         (CGImageGetBitmapInfo(im) & ~(CGBitmapInfo)kCGBitmapAlphaInfoMask) |
                                             (CGBitmapInfo)(front ? kCGImageAlphaNoneSkipFirst : kCGImageAlphaNoneSkipLast),
                                         CGImageGetDataProvider(im), NULL, false, kCGRenderingIntentDefault);
        CGImageRelease(im);
        im = whole;
        if (!im)
            return [self _finchFail:AVFError(AVErrorEncodeFailed, nil)];
    }
    NSMutableData *jpeg = [NSMutableData data];
    CGImageDestinationRef dst = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)jpeg, CFSTR("public.jpeg"), 1, NULL);
    CGImageDestinationAddImage(dst, im, (__bridge CFDictionaryRef) @{(id)kCGImageDestinationLossyCompressionQuality : @(quality)});
    BOOL ok = CGImageDestinationFinalize(dst);
    CFRelease(dst);
    CGImageRelease(im);
    if (!ok)
        return [self _finchFail:AVFError(AVErrorEncodeFailed, nil)];
    if (!_written) {
        CMVideoFormatDescriptionRef fd = NULL;
        NSDictionary *ext = @{
            (id)kCMFormatDescriptionExtension_FormatName : @"Photo - JPEG",
            (id)kCMFormatDescriptionExtension_Depth : @24,
            (id)kCMFormatDescriptionExtension_TemporalQuality : @512,
            (id)kCMFormatDescriptionExtension_SpatialQuality : @512,
            (id)kCMFormatDescriptionExtension_Vendor : @"appl",
            (id)kCMFormatDescriptionExtension_Version : @0,
            (id)kCMFormatDescriptionExtension_RevisionLevel : @0
        };
        CMVideoFormatDescriptionCreate(NULL, 'jpeg', (int32_t)width, (int32_t)height, (__bridge CFDictionaryRef)ext, &fd);
        [self _finchSetWritten:fd];
        if (fd)
            CFRelease(fd);
    }
    return [self _finchAppendPicture:jpeg.bytes length:jpeg.length time:pts sync:YES dependency:0];
}

/* An encoded picture, in the order they're shown: Finch's encoders don't reorder. */
- (BOOL)_finchAppendPicture:(const void *)bytes length:(size_t)length time:(CMTime)pts sync:(BOOL)sync dependency:(uint8_t)dependency
{
    int64_t t = [self _finchMediaTime:pts];
    if (!_edits.count) {
        [self _finchEditAt:pts source:0];
        _base = t;
    }
    AVFWrittenSample s = {.size = (uint32_t)length, .count = 1, .pts = t - _base, .dts = t - _base, .sync = sync, .dependency = dependency};
    return [self _finchWrite:bytes length:length sample:s];
}

/* The picture at the size it's written: stretched to it, or in proportion with bars or cut off. */
- (CVPixelBufferRef)_finchCopyScaled:(CVPixelBufferRef)pb
{
    size_t width = [_fsettings[AVVideoWidthKey] unsignedLongValue], height = [_fsettings[AVVideoHeightKey] unsignedLongValue];
    if (CVPixelBufferGetWidth(pb) == width && CVPixelBufferGetHeight(pb) == height)
        return CVPixelBufferRetain(pb);
    if (!_scaler) {
        if (VTPixelTransferSessionCreate(NULL, &_scaler))
            return NULL;
        NSString *mode = _fsettings[AVVideoScalingModeKey];
        VTSessionSetProperty(_scaler, kVTPixelTransferPropertyKey_ScalingMode,
                             [mode isEqualToString:AVVideoScalingModeResizeAspect]       ? kVTScalingMode_Letterbox
                             : [mode isEqualToString:AVVideoScalingModeResizeAspectFill] ? kVTScalingMode_Trim
                                                                                         : kVTScalingMode_Normal);
        NSDictionary *attributes = @{
            (id)kCVPixelBufferPixelFormatTypeKey : @(CVPixelBufferGetPixelFormatType(pb)), (id)kCVPixelBufferWidthKey : @(width),
            (id)kCVPixelBufferHeightKey : @(height), (id)kCVPixelBufferIOSurfacePropertiesKey : @{}
        };
        CVPixelBufferPoolCreate(NULL, NULL, (__bridge CFDictionaryRef)attributes, &_scaled);
    }
    CVPixelBufferRef out = NULL;
    if (!_scaled || CVPixelBufferPoolCreatePixelBuffer(NULL, _scaled, &out))
        return NULL;
    CVBufferPropagateAttachments(pb, out);
    if (VTPixelTransferSessionTransferImage(_scaler, pb, out)) {
        CVPixelBufferRelease(out);
        return NULL;
    }
    return out;
}

- (OSStatus)_finchSetUpEncoder
{
    OSStatus status = VTCompressionSessionCreate(NULL, [_fsettings[AVVideoWidthKey] intValue], [_fsettings[AVVideoHeightKey] intValue],
                                                 kCMVideoCodecType_H264, NULL, NULL, NULL, NULL, NULL, &_encoder);
    if (status)
        return status;
    /* (AVFoundation's names for them are VideoToolbox's; what the encoder hasn't got stays as it is) */
    [(NSDictionary *)_fsettings[AVVideoCompressionPropertiesKey] enumerateKeysAndObjectsUsingBlock:^(NSString *key, id value, BOOL *stop) {
        VTSessionSetProperty(self->_encoder, (__bridge CFStringRef)key, (__bridge CFTypeRef)value);
    }];
    NSDictionary *colors = _fsettings[AVVideoColorPropertiesKey];
    if (colors[AVVideoColorPrimariesKey])
        VTSessionSetProperty(_encoder, kVTCompressionPropertyKey_ColorPrimaries, (__bridge CFTypeRef)colors[AVVideoColorPrimariesKey]);
    if (colors[AVVideoTransferFunctionKey])
        VTSessionSetProperty(_encoder, kVTCompressionPropertyKey_TransferFunction, (__bridge CFTypeRef)colors[AVVideoTransferFunctionKey]);
    if (colors[AVVideoYCbCrMatrixKey])
        VTSessionSetProperty(_encoder, kVTCompressionPropertyKey_YCbCrMatrix, (__bridge CFTypeRef)colors[AVVideoYCbCrMatrixKey]);
    return VTCompressionSessionPrepareToEncodeFrames(_encoder);
}

- (BOOL)_finchAppendPixelBuffer:(CVPixelBufferRef)pb time:(CMTime)pts
{
    if (!self.readyForMoreMediaData)
        [NSException raise:NSInternalInconsistencyException
                    format:@"*** -[AVAssetWriterInputPixelBufferAdaptor appendPixelBuffer:withPresentationTime:] A pixel buffer cannot be "
                           @"appended when readyForMoreMediaData is NO."];
    uint32_t codec = codec_of(_fsettings);
    if (codec != 'jpeg' && codec != 'avc1')
        return [self _finchFail:AVFError(AVErrorEncoderNotFound, nil)];
    CVPixelBufferRef scaled = [self _finchCopyScaled:pb];
    if (!scaled)
        return [self _finchFail:AVFError(AVErrorEncodeFailed, nil)];
    BOOL ok;
    if (codec == 'jpeg') {
        ok = [self _finchAppendJPEGFromPixelBuffer:scaled time:pts];
    } else {
        OSStatus status = _encoder ? noErr : [self _finchSetUpEncoder];
        __block BOOL written = YES;
        /* (a segment starts with a picture that needs no other) */
        NSDictionary *options = [_fwriter _finchStartsSegmentAt:pts after:_lastPicture] ? @{(id)kVTEncodeFrameOptionKey_ForceKeyFrame : @YES} : nil;
        _lastPicture = pts;
        if (!status)
            status = VTCompressionSessionEncodeFrameWithOutputHandler(_encoder, scaled, pts, kCMTimeInvalid, (__bridge CFDictionaryRef)options, NULL,
                                                                      ^(OSStatus result, VTEncodeInfoFlags flags, CMSampleBufferRef sample) {
                written = !result && (!sample || [self _finchAppendEncoded:sample]);
            });
        ok = !status && written;
        if (!ok)
            [self _finchFail:AVFError(AVErrorEncodeFailed, status ? [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:nil] : nil)];
    }
    CVPixelBufferRelease(scaled);
    return ok;
}

static NSMutableData *
bytes_of(CMSampleBufferRef sample)
{
    CMBlockBufferRef block = CMSampleBufferGetDataBuffer(sample);
    NSMutableData *data = [NSMutableData dataWithLength:block ? CMBlockBufferGetDataLength(block) : 0];
    if (data.length)
        CMBlockBufferCopyDataBytes(block, 0, data.length, data.mutableBytes);
    return data;
}

static BOOL
flag_of(NSDictionary *attachments, CFStringRef key)
{
    return [attachments[(__bridge id)key] boolValue];
}

/* What a picture depends on, as 'sdtp' has it. */
static uint8_t
dependency_of(NSDictionary *attachments)
{
    id depends = attachments[(id)kCMSampleAttachmentKey_DependsOnOthers], needed = attachments[(id)kCMSampleAttachmentKey_IsDependedOnByOthers];
    uint8_t out = depends ? ([depends boolValue] ? 0x10 : 0x20) : 0;
    if (needed)
        out |= [needed boolValue] ? 0x04 : 0x08;
    return out;
}

- (BOOL)_finchAppendEncoded:(CMSampleBufferRef)sample
{
    NSArray *all = (__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(sample, false);
    NSDictionary *attachments = all.firstObject;
    [self _finchSetWritten:CMSampleBufferGetFormatDescription(sample)];
    NSData *data = bytes_of(sample);
    return [self _finchAppendPicture:data.bytes length:data.length time:CMSampleBufferGetPresentationTimeStamp(sample)
                                sync:!flag_of(attachments, kCMSampleAttachmentKey_NotSync) dependency:dependency_of(attachments)];
}

#pragma mark Audio

static OSStatus
give_pcm(AudioConverterRef converter, UInt32 *packets, AudioBufferList *list, AudioStreamPacketDescription **descriptions, void *info)
{
    AVAssetWriterInput *self = (__bridge AVAssetWriterInput *)info;
    size_t frame = self->_inFormat.mBytesPerFrame, there = (self->_pcm.length - self->_pcmAt) / frame;
    if (!there && !self->_pcmEnds) {
        *packets = 0;
        return 'wait';
    }
    if (*packets > there)
        *packets = (UInt32)there;
    /* (the bytes must stay until the next call) */
    self->_pcmGiven = [self->_pcm subdataWithRange:NSMakeRange(self->_pcmAt, *packets * frame)];
    self->_pcmAt += *packets * frame;
    list->mBuffers[0].mData = (void *)self->_pcmGiven.bytes;
    list->mBuffers[0].mDataByteSize = (UInt32)self->_pcmGiven.length;
    list->mBuffers[0].mNumberChannels = self->_inFormat.mChannelsPerFrame;
    return noErr;
}

/* The gains from the sound's channels to the settings', where they aren't the same ones. */
- (void)_finchMixTo:(UInt32)channels from:(CMFormatDescriptionRef)source
{
    if (channels == _inFormat.mChannelsPerFrame)
        return;
    _mix = AVFMixMatrix(source, _inFormat.mChannelsPerFrame, _fsettings[AVChannelLayoutKey], channels);
}

- (OSStatus)_finchSetUpConverter:(const AudioStreamBasicDescription *)in from:(CMFormatDescriptionRef)source
{
    _inFormat = *in;
    AudioStreamBasicDescription out = {0};
    out.mFormatID = [_fsettings[AVFormatIDKey] unsignedIntValue];
    out.mSampleRate = _fsettings[AVSampleRateKey] ? [_fsettings[AVSampleRateKey] doubleValue] : in->mSampleRate;
    out.mChannelsPerFrame = _fsettings[AVNumberOfChannelsKey] ? [_fsettings[AVNumberOfChannelsKey] unsignedIntValue] : in->mChannelsPerFrame;
    OSStatus status = noErr;
    if (out.mFormatID == kAudioFormatLinearPCM) {
        BOOL isFloat = [_fsettings[AVLinearPCMIsFloatKey] boolValue];
        out.mBitsPerChannel = _fsettings[AVLinearPCMBitDepthKey] ? [_fsettings[AVLinearPCMBitDepthKey] unsignedIntValue] : 16;
        out.mFormatFlags = kAudioFormatFlagIsPacked | (isFloat ? kAudioFormatFlagIsFloat : kAudioFormatFlagIsSignedInteger) |
                           ([_fsettings[AVLinearPCMIsBigEndianKey] boolValue] ? kAudioFormatFlagIsBigEndian : 0);
        out.mBytesPerFrame = out.mBitsPerChannel / 8 * out.mChannelsPerFrame;
        out.mBytesPerPacket = out.mBytesPerFrame;
        out.mFramesPerPacket = 1;
    } else {
        if (out.mFormatID == kAudioFormatAppleLossless || out.mFormatID == kAudioFormatFLAC) {
            int depth = _fsettings[AVEncoderBitDepthHintKey] ? [_fsettings[AVEncoderBitDepthHintKey] intValue] : 16;
            out.mFormatFlags = depth <= 16   ? kAppleLosslessFormatFlag_16BitSourceData
                               : depth <= 20 ? kAppleLosslessFormatFlag_20BitSourceData
                               : depth <= 24 ? kAppleLosslessFormatFlag_24BitSourceData
                                             : kAppleLosslessFormatFlag_32BitSourceData;
        }
        UInt32 size = sizeof out;
        status = AudioFormatGetProperty(kAudioFormatProperty_FormatInfo, 0, NULL, &size, &out);
    }
    AudioStreamBasicDescription from = *in;
    [self _finchMixTo:out.mChannelsPerFrame from:source];
    if (_mix) { /* (the mix makes float of it) */
        from = (AudioStreamBasicDescription){in->mSampleRate, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked,
                                             4 * out.mChannelsPerFrame, 1, 4 * out.mChannelsPerFrame, out.mChannelsPerFrame, 32, 0};
        AudioStreamBasicDescription each = from;
        each.mChannelsPerFrame = in->mChannelsPerFrame;
        each.mBytesPerFrame = each.mBytesPerPacket = 4 * in->mChannelsPerFrame;
        if (!status)
            status = AudioConverterNew(in, &each, &_toFloat);
        _mixedChannels = in->mChannelsPerFrame;
        _inFormat = from;
    }
    if (!status)
        status = AudioConverterNew(&from, &out, &_converter);
    if (status)
        return status;
    _pcm = [NSMutableData data];
    if (out.mFormatID != kAudioFormatLinearPCM) {
        UInt32 rate = [_fsettings[AVEncoderBitRateKey] unsignedIntValue];
        if (!rate)
            rate = [_fsettings[AVEncoderBitRatePerChannelKey] unsignedIntValue] * out.mChannelsPerFrame;
        if (rate && out.mFormatID == kAudioFormatMPEG4AAC) {
            /* the nearest the encoder has */
            UInt32 size = 0;
            UInt32 best = rate;
            if (!AudioConverterGetPropertyInfo(_converter, kAudioConverterApplicableEncodeBitRates, &size, NULL) && size) {
                NSMutableData *rates = [NSMutableData dataWithLength:size];
                if (!AudioConverterGetProperty(_converter, kAudioConverterApplicableEncodeBitRates, &size, rates.mutableBytes)) {
                    const AudioValueRange *r = rates.bytes;
                    double off = DBL_MAX;
                    for (UInt32 i = 0; i < size / sizeof *r; i++) {
                        double near = MAX(r[i].mMinimum, MIN(r[i].mMaximum, (double)rate));
                        if (fabs(near - rate) < off)
                            off = fabs(near - rate), best = (UInt32)near;
                    }
                }
            }
            AudioConverterSetProperty(_converter, kAudioConverterEncodeBitRate, sizeof best, &best);
        }
        if (_fsettings[AVEncoderAudioQualityKey]) {
            UInt32 quality = [_fsettings[AVEncoderAudioQualityKey] unsignedIntValue];
            AudioConverterSetProperty(_converter, kAudioConverterCodecQuality, sizeof quality, &quality);
        }
        UInt32 size = sizeof _packetSize;
        if (AudioConverterGetProperty(_converter, kAudioConverterPropertyMaximumOutputPacketSize, &size, &_packetSize) || !_packetSize)
            _packetSize = 65536;
    }
    UInt32 size = sizeof out;
    AudioConverterGetProperty(_converter, kAudioConverterCurrentOutputStreamDescription, &size, &out);
    _outFormat = out;
    size = 0;
    NSMutableData *cookie = nil;
    if (!AudioConverterGetPropertyInfo(_converter, kAudioConverterCompressionMagicCookie, &size, NULL) && size) {
        cookie = [NSMutableData dataWithLength:size];
        if (AudioConverterGetProperty(_converter, kAudioConverterCompressionMagicCookie, &size, cookie.mutableBytes))
            cookie = nil;
        else
            cookie.length = size;
    }
    CMAudioFormatDescriptionRef fd = NULL;
    AudioChannelLayout usual = {.mChannelLayoutTag = out.mChannelsPerFrame == 1 ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_Stereo};
    NSData *layout = _fsettings[AVChannelLayoutKey];
    if (!layout && out.mChannelsPerFrame <= 2 && _fwriter._finchSoundFile)
        layout = [NSData dataWithBytes:&usual length:offsetof(AudioChannelLayout, mChannelDescriptions)];
    if (!_fwriter._finchSoundFile)
        layout = nil;
    CMAudioFormatDescriptionCreate(NULL, &out, layout.length, layout.bytes, cookie.length, cookie.bytes, NULL, &fd);
    [self _finchSetWritten:fd];
    if (fd)
        CFRelease(fd);
    return noErr;
}

/* What the converter makes of the sound so far, onto the track. */
- (BOOL)_finchEncodeAudio
{
    BOOL pcm = _outFormat.mFramesPerPacket == 1 && _outFormat.mBytesPerFrame; /* (and the laws: a sample is a frame) */
    UInt32 room = pcm ? 4096 : 1;
    NSMutableData *out = [NSMutableData dataWithLength:pcm ? room * _outFormat.mBytesPerFrame : _packetSize];
    for (;;) {
        AudioBufferList list = {1, {{_outFormat.mChannelsPerFrame, (UInt32)out.length, out.mutableBytes}}};
        AudioStreamPacketDescription packet = {0};
        UInt32 packets = room;
        OSStatus status = AudioConverterFillComplexBuffer(_converter, give_pcm, (__bridge void *)self, &packets, &list, pcm ? NULL : &packet);
        if (status && status != 'wait')
            return [self _finchFail:AVFError(AVErrorEncodeFailed, [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:nil])];
        if (!packets)
            break;
        _rolls = _outFormat.mFormatID == kAudioFormatMPEG4AAC;
        AVFWrittenSample s = {.pts = _audioAt, .dts = _audioAt, .sync = YES, .count = 1};
        if (pcm) {
            s.size = _outFormat.mBytesPerFrame, s.count = packets, s.duration = 1;
        } else {
            s.size = packet.mDataByteSize ?: list.mBuffers[0].mDataByteSize;
            s.duration = packet.mVariableFramesInPacket ?: _outFormat.mFramesPerPacket;
        }
        size_t length = pcm ? packets * _outFormat.mBytesPerFrame : s.size;
        _audioAt += (int64_t)s.duration * s.count;
        if (![self _finchWrite:(const uint8_t *)out.bytes + (pcm ? 0 : packet.mStartOffset) length:length sample:s])
            return NO;
        if (status == 'wait')
            break;
    }
    if (_pcmAt) {
        [_pcm replaceBytesInRange:NSMakeRange(0, _pcmAt) withBytes:NULL length:0];
        _pcmAt = 0;
    }
    return YES;
}

- (int64_t)_finchPriming
{
    AudioConverterPrimeInfo prime = {0};
    UInt32 size = sizeof prime;
    if (_outFormat.mFormatID == kAudioFormatLinearPCM || !_converter ||
        AudioConverterGetProperty(_converter, kAudioConverterPrimeInfo, &size, &prime))
        return 0;
    return prime.leadingFrames;
}

- (BOOL)_finchAppendPCM:(CMSampleBufferRef)sample format:(const AudioStreamBasicDescription *)a
{
    CMTime pts = CMSampleBufferGetPresentationTimeStamp(sample);
    CMItemCount n = CMSampleBufferGetNumSamples(sample);
    NSMutableData *data = bytes_of(sample);
    if (!_fsettings) {
        [self _finchSetWritten:CMSampleBufferGetFormatDescription(sample)];
        [self _finchFollowStoredAudio:sample at:_audioAt];
        /* (a frame is one tick, or some when the track began at a higher rate) */
        double ticks = [self _finchTimescale] / a->mSampleRate;
        if (ticks < 1 || ticks != floor(ticks))
            return [self _finchFail:AVFError(AVErrorOperationNotSupportedForAsset, nil)];
        AVFWrittenSample s = {.size = a->mBytesPerFrame, .count = (uint32_t)(data.length / a->mBytesPerFrame), .duration = (uint32_t)ticks,
                              .sync = YES, .pts = _audioAt, .dts = _audioAt};
        _audioAt += (int64_t)s.count * s.duration;
        return [self _finchWrite:data.bytes length:data.length sample:s];
    }
    if (a->mFormatFlags & kAudioFormatFlagIsNonInterleaved && a->mChannelsPerFrame > 1) {
        /* a channel after the other, to frames */
        size_t width = a->mBytesPerFrame, channels = a->mChannelsPerFrame;
        NSMutableData *woven = [NSMutableData dataWithLength:data.length];
        for (size_t c = 0; c < channels; c++)
            for (size_t i = 0; i < (size_t)n && (c * (size_t)n + i + 1) * width <= data.length; i++)
                memcpy((uint8_t *)woven.mutableBytes + (i * channels + c) * width, (const uint8_t *)data.bytes + (c * (size_t)n + i) * width, width);
        data = woven;
    }
    if (!_converter) {
        AudioStreamBasicDescription in = *a;
        if (in.mFormatFlags & kAudioFormatFlagIsNonInterleaved) {
            in.mFormatFlags &= ~(UInt32)kAudioFormatFlagIsNonInterleaved;
            in.mBytesPerFrame *= in.mChannelsPerFrame;
            in.mBytesPerPacket = in.mBytesPerFrame;
        }
        OSStatus status = [self _finchSetUpConverter:&in from:CMSampleBufferGetFormatDescription(sample)];
        if (status)
            return [self _finchFail:AVFError(AVErrorEncoderNotFound, [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:nil])];
        [self _finchEditAt:pts source:[self _finchPriming]];
    }
    if (_mix) {
        UInt32 from = _mixedChannels, to = _inFormat.mChannelsPerFrame, size = n * from * 4;
        NSMutableData *each = [NSMutableData dataWithLength:size], *mixed = [NSMutableData dataWithLength:n * to * 4];
        OSStatus status = AudioConverterConvertBuffer(_toFloat, (UInt32)data.length, data.bytes, &size, each.mutableBytes);
        if (status)
            return [self _finchFail:AVFError(AVErrorUnknown, [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:nil])];
        const float *a = each.bytes, *gain = _mix.bytes;
        float *b = mixed.mutableBytes;
        for (CMItemCount k = 0; k < n; k++, a += from, b += to)
            for (UInt32 i = 0; i < from; i++)
                for (UInt32 o = 0; o < to; o++)
                    b[o] += a[i] * gain[i * to + o];
        data = mixed;
    }
    [_pcm appendData:data];
    _framesIn += n;
    return [self _finchEncodeAudio];
}

/* Where stored sound plays: its output times, without what's trimmed. Sound that goes on from the last needs no new edit. */
- (void)_finchFollowStoredAudio:(CMSampleBufferRef)sample at:(int64_t)media
{
    CMTimeScale scale = [self _finchTimescale];
    CMTime pts = CMSampleBufferGetPresentationTimeStamp(sample), out = CMSampleBufferGetOutputPresentationTimeStamp(sample);
    CMTime trim = kCMTimeZero;
    CFTypeRef start = CMGetAttachment(sample, kCMSampleBufferAttachmentKey_TrimDurationAtStart, NULL);
    if (start)
        trim = CMTimeMakeFromDictionary(start);
    CMTime last = CMSampleBufferGetOutputDuration(sample);
    CMTime first = CMTimeAdd(CMTimeMake(media, scale), trim);
    BOOL same = CMTIME_IS_VALID(_audioOut) && CMTimeCompare(out, _audioOut) == 0 && CMTimeCompare(first, _audioMedia) == 0;
    if (!same && !(CMTIME_IS_VALID(_audioOut) && !_edits.lastObject->empty && !CMTIME_IS_VALID(_edits.lastObject->duration) &&
                   CMTimeCompare(out, pts) == 0)) {
        AVFWrittenEdit *edit = [self _finchEditAt:out source:[self _finchMediaTime:first]];
        CFNumberRef speed = CMGetAttachment(sample, kCMSampleBufferAttachmentKey_SpeedMultiplier, NULL);
        if (speed)
            edit->rate = ((__bridge NSNumber *)speed).doubleValue;
        if (CMTimeCompare(out, pts) != 0 || start)
            edit->duration = last;
    } else if (same && CMTIME_IS_VALID(_edits.lastObject->duration)) {
        _edits.lastObject->duration = CMTimeAdd(_edits.lastObject->duration, last);
    }
    _audioOut = CMTimeAdd(out, last);
    _audioMedia = CMTimeAdd(first, CMTimeMultiplyByFloat64(last, _edits.lastObject->rate));
}

#pragma mark Samples as they are

/* A buffer with no samples says what's at a time: an edit, or nothing. */
- (void)_finchAppendMarker:(CMSampleBufferRef)sample
{
    CMTime out = CMSampleBufferGetOutputPresentationTimeStamp(sample);
    AVFWrittenEdit *last = _edits.lastObject;
    if (CMGetAttachment(sample, kCMSampleBufferAttachmentKey_EmptyMedia, NULL)) {
        if (last && !CMTIME_IS_VALID(last->duration))
            last->duration = CMTimeSubtract(out, last->target);
        _newPiece = YES;
    } else if (CMGetAttachment(sample, CFSTR("EditBoundary"), NULL)) {
        AVFWrittenEdit *edit = [self _finchEditAt:out source:0];
        CFNumberRef speed = CMGetAttachment(sample, kCMSampleBufferAttachmentKey_SpeedMultiplier, NULL);
        if (speed)
            edit->rate = ((__bridge NSNumber *)speed).doubleValue;
        _pieceTime = CMSampleBufferGetPresentationTimeStamp(sample);
        _newPiece = YES;
    }
}

/* The first of sound's packets says whether they need the one before. In a file, AAC that says nothing of what its encoder
   added gets as much before it: its first packet, over again. */
- (BOOL)_finchStartStoredAudio:(CMSampleBufferRef)sample packets:(const AudioStreamPacketDescription *)packets size:(size_t)size
{
    if (!_written || CMFormatDescriptionGetMediaSubType(_written) != kAudioFormatMPEG4AAC)
        return YES;
    CFTypeRef refresh = CMGetAttachment(sample, CFSTR("IsGradualDecoderRefreshAuthoritative"), NULL);
    _rolls = refresh && CFEqual(refresh, kCFBooleanTrue);
    if (_rolls || !_fwriter.outputURL || CMGetAttachment(sample, kCMSampleBufferAttachmentKey_TrimDurationAtStart, NULL))
        return YES;
    NSData *data = bytes_of(sample);
    size_t from = packets ? (size_t)packets[0].mStartOffset : 0, length = packets ? packets[0].mDataByteSize : size;
    if (!length || from + length > data.length)
        return YES;
    for (uint32_t k = 0; k < (AVFAACPriming(kAudioFormatMPEG4AAC) + 1023) / 1024; k++) {
        AVFWrittenSample s = {.count = 1, .size = (uint32_t)length, .sync = YES, .duration = 1024, .pts = _audioAt, .dts = _audioAt};
        _audioAt += s.duration;
        if (![self _finchWrite:(const uint8_t *)data.bytes + from length:length sample:s])
            return NO;
    }
    return YES;
}

- (BOOL)_finchAppendStored:(CMSampleBufferRef)sample
{
    CMItemCount n = CMSampleBufferGetNumSamples(sample);
    if (!_givenScale && !self._finchAudio && ![_ftype isEqualToString:AVMediaTypeVideo])
        _givenScale = MAX(CMSampleBufferGetPresentationTimeStamp(sample).timescale, 600);
    [self _finchSetWritten:CMSampleBufferGetFormatDescription(sample)];
    NSData *data = bytes_of(sample);
    if (_fwriter._finchTimedText) /* (only captions are) */
        return [self _finchFail:AVFError(AVErrorUnknown, [NSError errorWithDomain:NSOSStatusErrorDomain code:-12780 userInfo:nil])];
    if (_fwriter._finchScenarist)
        return [_fwriter _finchWriteScenarist:data at:CMSampleBufferGetPresentationTimeStamp(sample)];
    CMItemCount sizeCount = 0, timeCount = 0;
    CMSampleBufferGetSampleSizeArray(sample, 0, NULL, &sizeCount);
    CMSampleBufferGetSampleTimingInfoArray(sample, 0, NULL, &timeCount);
    NSMutableData *sizes = [NSMutableData dataWithLength:(size_t)MAX(sizeCount, 1) * sizeof(size_t)];
    CMSampleBufferGetSampleSizeArray(sample, sizeCount, sizes.mutableBytes, NULL);
    const size_t *size = sizes.bytes;
    NSArray<NSDictionary *> *all = (__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(sample, false);
    BOOL audio = self._finchAudio;
    const AudioStreamPacketDescription *packets = NULL;
    size_t packetBytes = 0;
    if (audio) {
        CMSampleBufferGetAudioStreamPacketDescriptionsPtr(sample, &packets, &packetBytes);
        if (!_stored && ![self _finchStartStoredAudio:sample packets:packets size:size[0]])
            return NO;
        [self _finchFollowStoredAudio:sample at:_audioAt];
    }
    const AudioStreamBasicDescription *a = audio && _written ? CMAudioFormatDescriptionGetStreamBasicDescription(_written) : NULL;
    _stored = YES;
    size_t at = 0;
    for (CMItemCount i = 0; i < n; i++) {
        size_t bytes = sizeCount == 1 ? size[0] : i < sizeCount ? size[i] : 0;
        CMSampleTimingInfo timing = {kCMTimeInvalid, kCMTimeInvalid, kCMTimeInvalid};
        CMSampleBufferGetSampleTimingInfo(sample, i, &timing);
        AVFWrittenSample s = {.count = 1, .size = (uint32_t)bytes, .sync = YES};
        size_t from = at;
        if (audio) {
            if (packets && (size_t)i < packetBytes / sizeof *packets) {
                from = (size_t)packets[i].mStartOffset;
                s.size = packets[i].mDataByteSize;
                s.duration = packets[i].mVariableFramesInPacket;
            }
            if (!s.duration)
                s.duration = CMTIME_IS_NUMERIC(timing.duration) && timing.duration.value > 0 ? (uint32_t)[self _finchMediaTime:timing.duration]
                             : a && a->mFramesPerPacket                                      ? a->mFramesPerPacket
                                                                                             : 1;
            s.pts = s.dts = _audioAt;
            _audioAt += s.duration;
        } else {
            NSDictionary *attachments = i < (CMItemCount)all.count ? all[(NSUInteger)i] : nil;
            s.sync = !flag_of(attachments, kCMSampleAttachmentKey_NotSync);
            s.dependency = dependency_of(attachments);
            /* (pictures played at another speed are written at it: as far apart as they're shown) */
            CFNumberRef speeds = CMGetAttachment(sample, kCMSampleBufferAttachmentKey_SpeedMultiplier, NULL);
            double speed = speeds ? ((__bridge NSNumber *)speeds).doubleValue : 1;
            CMTime pts = timing.presentationTimeStamp, dts = CMTIME_IS_NUMERIC(timing.decodeTimeStamp) ? timing.decodeTimeStamp : pts;
            if (_newPiece) {
                /* the first is what a piece is counted from; pieces come after one another */
                _newPiece = NO;
                _base = _next;
                AVFWrittenEdit *edit = _edits.lastObject;
                if (!edit || CMTIME_IS_VALID(edit->duration)) {
                    CMTime out = CMSampleBufferGetOutputPresentationTimeStamp(sample);
                    edit = [self _finchEditAt:CMTIME_IS_NUMERIC(out) && !speeds ? out : pts source:0];
                    _pieceTime = pts;
                }
                /* (media starts where its first picture is decoded) */
                edit->source = _base + [self _finchMediaTime:_pieceTime at:speed] - [self _finchMediaTime:dts at:speed];
                edit->rate = 1;
                _pieceDecodeTime = dts;
                if (!CMTIME_IS_VALID(_decodeStart))
                    _decodeStart = dts;
            }
            s.pts = _base + [self _finchMediaTime:pts at:speed] - [self _finchMediaTime:_pieceDecodeTime at:speed];
            s.dts = _base + [self _finchMediaTime:dts at:speed] - [self _finchMediaTime:_pieceDecodeTime at:speed];
            if (CMTIME_IS_NUMERIC(timing.duration) && timing.duration.value > 0)
                s.duration = (uint32_t)[self _finchMediaTime:timing.duration at:speed];
            /* (what is out of order is found when the file is finished, as Apple's finds it) */
            if (![_ftype isEqualToString:AVMediaTypeVideo] && CMTIME_IS_VALID(_lastTime) && CMTimeCompare(dts, _lastTime) < 0)
                _outOfOrder = YES;
            _lastTime = dts;
            _next = MAX(_next, MAX(s.pts, s.dts) + (int64_t)MAX(s.duration, 1u));
        }
        if (!s.size || from + s.size > data.length || ![self _finchWrite:(const uint8_t *)data.bytes + from length:s.size sample:s])
            return s.size ? NO : [self _finchFail:AVFError(AVErrorUnknown, [_ftype isEqualToString:AVMediaTypeText] ? [NSError errorWithDomain:NSOSStatusErrorDomain code:-17612 userInfo:nil] : nil)];
        at += bytes;
    }
    return YES;
}

- (BOOL)appendSampleBuffer:(CMSampleBufferRef)sampleBuffer
{
    if (_fwriter.status == AVAssetWriterStatusFailed)
        return NO;
    if (!self.readyForMoreMediaData)
        [NSException raise:NSInternalInconsistencyException
                    format:@"*** -[AVAssetWriterInput appendSampleBuffer:] A sample buffer cannot be appended when readyForMoreMediaData is NO."];
    AVAssetWriter *w = _fwriter;
    if (!w || w.status != AVAssetWriterStatusWriting)
        return NO;
    CVImageBufferRef image = CMSampleBufferGetImageBuffer(sampleBuffer);
    if (image)
        return [self _finchAppendPixelBuffer:image time:CMSampleBufferGetOutputPresentationTimeStamp(sampleBuffer)];
    if (!CMSampleBufferGetNumSamples(sampleBuffer)) {
        [self _finchAppendMarker:sampleBuffer];
        return YES;
    }
    CMFormatDescriptionRef format = CMSampleBufferGetFormatDescription(sampleBuffer);
    if (self._finchAudio && format) {
        const AudioStreamBasicDescription *a = CMAudioFormatDescriptionGetStreamBasicDescription(format);
        if (a && a->mFormatID == kAudioFormatLinearPCM)
            return [self _finchAppendPCM:sampleBuffer format:a];
    }
    if (_fsettings)
        return [self _finchFail:AVFError(AVErrorEncoderNotFound, nil)];
    return [self _finchAppendStored:sampleBuffer];
}

/* The encoder's last packets, and the last chunk. */
- (BOOL)_finchFlush
{
    if (_flushed)
        return YES;
    [self _finchEnd];
    _flushed = YES;
    if (_encoder)
        VTCompressionSessionCompleteFrames(_encoder, kCMTimeInvalid);
    if (_converter) {
        _pcmEnds = YES;
        if (![self _finchEncodeAudio])
            return NO;
        AVFWrittenEdit *edit = _edits.lastObject;
        if (edit && !CMTIME_IS_VALID(edit->duration))
            edit->duration = CMTimeMake(_framesIn, (int32_t)_inFormat.mSampleRate);
    }
    return [self _finchWriteChunk];
}

- (OSStatus)_finchCloseSound:(AVFSoundOutput *)sound
{
    return [sound closeWithPriming:[self _finchPriming] frames:_framesIn * _outFormat.mSampleRate / MAX(_inFormat.mSampleRate, 1)];
}

#pragma mark Fragments

/* When a time in the media is, in the movie. */
- (CMTime)_finchTimeOf:(int64_t)media
{
    AVFWrittenEdit *edit = _edits.firstObject;
    for (AVFWrittenEdit *each in _edits)
        if (each->source <= media)
            edit = each;
    CMTimeScale scale = [self _finchTimescale];
    if (!edit)
        return CMTimeMake(media, scale);
    CMTime past = CMTimeMake(media - edit->source, scale);
    return CMTimeAdd(edit->target, edit->rate == 1 ? past : CMTimeMultiplyByFloat64(past, 1 / edit->rate));
}

- (const AVFWrittenSample *)_finchPendingSamples { return (const AVFWrittenSample *)_samples.bytes + _chunkFirst; }
- (size_t)_finchPending { return _samples.length / sizeof(AVFWrittenSample) - _chunkFirst; }
- (BOOL)_finchWaits { return !_finished; }
- (BOOL)_finchHasFormat { return _written || _hint; }
- (int64_t)_finchShift { return _shift; }

/* The first that something is heard (or seen) of. */
- (AVFWrittenEdit *)_finchFirstEdit
{
    for (AVFWrittenEdit *edit in _edits)
        if (!edit->empty && (!CMTIME_IS_NUMERIC(edit->duration) || edit->duration.value > 0))
            return edit;
    return _edits.firstObject;
}

/* When a sample counts as being, for where a fragment ends: pictures in the order they're decoded in, and in segments
   sound as if its encoder had added nothing before it. */
- (CMTime)_finchTimeOfSample:(const AVFWrittenSample *)s
{
    CMTimeScale scale = [self _finchTimescale];
    const AVFWrittenSample *first = _samples.bytes;
    AVFWrittenEdit *plays = [self _finchFirstEdit];
    if (self._finchAudio)
        return plays ? CMTimeAdd(plays->target, CMTimeMake(s->dts - (_fwriter.outputURL ? plays->source : 0), scale)) : CMTimeMake(s->dts, scale);
    /* (what the first was said to be decoded at, which needn't fit where it's shown) */
    return CMTimeAdd(CMTIME_IS_NUMERIC(_decodeStart) ? _decodeStart : [self _finchTimeOf:first->pts], CMTimeMake(s->dts - first->dts, scale));
}

/* How many samples come before a time; NSNotFound: there may be more yet. */
- (size_t)_finchPendingBefore:(CMTime)time
{
    const AVFWrittenSample *s = [self _finchPendingSamples];
    size_t n = [self _finchPending];
    for (size_t i = 0; i < n; i++)
        if (CMTimeCompare([self _finchTimeOfSample:&s[i]], time) >= 0)
            return i;
    return NSNotFound;
}

/* The same, up to the first picture from a time on that needs no other. */
- (size_t)_finchPendingUntilSyncAt:(CMTime)time shownAt:(CMTime *)shown
{
    const AVFWrittenSample *s = [self _finchPendingSamples];
    size_t n = [self _finchPending];
    for (size_t i = 1; i < n; i++)
        if (s[i].sync && CMTimeCompare(*shown = [self _finchTimeOf:s[i].pts], time) >= 0)
            return i;
    return NSNotFound;
}

/* When the first sample is decoded, which may be before the movie starts. */
- (CMTime)_finchStart
{
    const AVFWrittenSample *s = _samples.bytes;
    return CMTimeSubtract([self _finchTimeOf:s->pts], CMTimeMake(s->pts - s->dts, [self _finchTimescale]));
}

/* How long after that it's shown (or heard). */
- (int64_t)_finchFirstPictureOffset
{
    const AVFWrittenSample *s = _samples.bytes;
    return s->pts - s->dts;
}

- (int64_t)_finchFirstOffset
{
    const AVFWrittenSample *s = _samples.bytes;
    AVFWrittenEdit *plays = [self _finchFirstEdit];
    return s->pts - s->dts + (plays ? plays->source - s->pts : 0);
}

- (AVFFragmentDefaults)_finchDefaults
{
    const AVFWrittenSample *s = _samples.bytes;
    size_t n = _samples.length / sizeof *s;
    return (AVFFragmentDefaults){n > 1 && s[1].dts > s[0].dts && !self._finchAudio ? (uint32_t)(s[1].dts - s[0].dts) : s[0].duration, s[0].size,
                                 AVFFragmentFlags(&s[n > 1])};
}

/* The next samples, for a fragment: what it says of them, and their chunks (when each starts, its data and where it
   starts in the samples). They count as written from then on. */
- (NSArray<NSArray *> *)_finchTake:(size_t)count part:(AVFFragmentTrack *)part sessionEnd:(CMTime)end
{
    AVFWrittenSample *s = (AVFWrittenSample *)_samples.mutableBytes + _chunkFirst;
    size_t n = [self _finchPending];
    BOOL audio = self._finchAudio;
    int64_t length = [self _finchChunkLength];
    NSMutableArray *chunks = [NSMutableArray array];
    size_t taken = count < n ? s[count].offset : _chunk.length;
    for (size_t i = 0, first = 0; i < count; i++) {
        /* (a chunk has one description) */
        BOOL full = audio ? s[i].dts + (int64_t)s[i].duration * s[i].count - s[first].dts > length : s[i].dts - s[first].dts >= length;
        if (i > first && (full || s[i].description != s[first].description)) {
            first = i;
            _chunks++;
        }
        s[i].chunk = _chunks;
        size_t to = i + 1 < n ? s[i + 1].offset : _chunk.length, from = s[first].offset;
        NSArray *chunk = @[ [NSValue valueWithCMTime:[self _finchTimeOfSample:&s[first]]], [_chunk subdataWithRange:NSMakeRange(from, to - from)], @(first) ];
        if (i == first)
            [chunks addObject:chunk];
        else
            chunks[chunks.count - 1] = chunk;
    }
    _chunks++;
    NSMutableData *out = [NSMutableData dataWithBytes:s length:count * sizeof *s];
    AVFWrittenSample *o = out.mutableBytes;
    for (size_t i = 0; i < count && !audio; i++) {
        int64_t lasts = o[i].duration;
        if (i + 1 < n)
            lasts = s[i + 1].dts - s[i].dts;
        else if (!lasts && CMTIME_IS_NUMERIC(end))
            lasts = [self _finchMediaTime:CMTimeSubtract(end, [self _finchTimeOf:s[i].pts])];
        o[i].duration = (uint32_t)(lasts > 0 ? lasts : i ? o[i - 1].duration : [self _finchTimescale] / 15);
    }
    part->samples = out;
    part->audio = audio;
    part->mediaType = _ftype;
    part->timescale = [self _finchTimescale];
    part->rolls = _rolls;
    if (count) {
        CMTime start = CMTimeSubtract([self _finchTimeOf:s->pts], CMTimeMake(s->pts - s->dts, part->timescale));
        part->start = CMTimeConvertScale(start, part->timescale, kCMTimeRoundingMethod_RoundHalfAwayFromZero).value;
    }
    _chunkFirst += count;
    [_chunk replaceBytesInRange:NSMakeRange(0, taken) withBytes:NULL length:0];
    for (size_t i = count; i < n; i++)
        s[i].offset -= taken;
    return chunks;
}

/* Where a chunk of them went: the samples from one on, until another chunk's. */
- (void)_finchPutChunkOf:(AVFFragmentTrack *)part from:(size_t)first at:(uint64_t)offset
{
    AVFWrittenSample *o = part->samples.length ? (AVFWrittenSample *)((NSMutableData *)part->samples).mutableBytes : NULL;
    size_t count = part->samples.length / sizeof *o;
    AVFWrittenSample *s = (AVFWrittenSample *)_samples.mutableBytes + _chunkFirst - count;
    uint64_t was = o[first].offset;
    for (size_t i = first; i < count && o[i].chunk == o[first].chunk; i++) {
        o[i].offset = o[i].offset - was + offset;
        s[i].offset = o[i].offset;
    }
}

/* (segments that were given away need nothing kept of them but the first sample, that times are counted from) */
- (void)_finchForgetSamples
{
    if (_chunkFirst < 2)
        return;
    [_samples replaceBytesInRange:NSMakeRange(sizeof(AVFWrittenSample), (_chunkFirst - 1) * sizeof(AVFWrittenSample)) withBytes:NULL length:0];
    _chunkFirst = 1;
}

#pragma mark The track

/* 'stsd'. */
- (NSData *)_finchDescriptionsQuickTime:(BOOL)quickTime
{
    const AudioStreamBasicDescription *format = NULL;
    NSMutableData *entries = [NSMutableData data];
    uint32_t entryCount = 0;
    for (id each in _descriptions) {
        CMFormatDescriptionRef written = (__bridge CMFormatDescriptionRef)each;
        CMBlockBufferRef bb = NULL;
        CMMediaType mt = CMFormatDescriptionGetMediaType(written);
        if (mt == kCMMediaType_Video) {
            CMVideoFormatDescriptionCopyAsBigEndianImageDescriptionBlockBuffer(NULL, written, kCFStringEncodingUTF8,
                                                                              quickTime ? NULL : kCMImageDescriptionFlavor_ISOFamily, &bb);
        } else if (mt == kCMMediaType_Audio) {
            const AudioStreamBasicDescription *a = CMAudioFormatDescriptionGetStreamBasicDescription(written);
            BOOL compressed = a && a->mFormatID != kAudioFormatLinearPCM;
            uint32_t each = a ? a->mBytesPerPacket : 0; /* (none where packets vary) */
            format = format ?: a;
            CMAudioFormatDescriptionCopyAsBigEndianSoundDescriptionBlockBuffer(NULL, written,
                                                                              !quickTime   ? kCMSoundDescriptionFlavor_ISOFamily
                                                                              : compressed && !each ? NULL
                                                                                           : kCMSoundDescriptionFlavor_QuickTimeMovieV2,
                                                                              &bb);
        } else {
            if (mt == kCMMediaType_Metadata)
                CMMetadataFormatDescriptionCopyAsBigEndianMetadataDescriptionBlockBuffer(NULL, written, NULL, &bb);
            else if (mt == kCMMediaType_TimeCode)
                CMTimeCodeFormatDescriptionCopyAsBigEndianTimeCodeDescriptionBlockBuffer(NULL, written, NULL, &bb);
            else if (mt == kCMMediaType_Text || mt == kCMMediaType_Subtitle)
                CMTextFormatDescriptionCopyAsBigEndianTextDescriptionBlockBuffer(NULL, written, NULL, &bb);
            else if (mt == kCMMediaType_ClosedCaption)
                CMClosedCaptionFormatDescriptionCopyAsBigEndianClosedCaptionDescriptionBlockBuffer(NULL, written, NULL, &bb);
        }
        if (!bb)
            [self _finchFail:AVFError(AVErrorUnknown, [NSError errorWithDomain:NSOSStatusErrorDomain code:kCMFormatDescriptionBridgeError_IncompatibleFormatDescription userInfo:nil])];
        if (!bb)
            continue;
        NSMutableData *d = [NSMutableData dataWithLength:CMBlockBufferGetDataLength(bb)];
        CMBlockBufferCopyDataBytes(bb, 0, d.length, d.mutableBytes);
        /* (the data reference is the first) */
        if (d.length >= 16) {
            uint8_t *p = d.mutableBytes;
            p[14] = 0, p[15] = 1;
        }
        [entries appendData:d];
        entryCount++;
        CFRelease(bb);
    }
    return full_box('stsd', 0, ^(NSMutableData *d) {
        w32(d, entryCount);
        [d appendData:entries];
    });
}

- (NSData *)_finchSampleTableQuickTime:(BOOL)quickTime durations:(const uint32_t *)durations shift:(int64_t)shift mediaEnd:(int64_t)mediaEnd
{
    const AVFWrittenSample *s = _samples.bytes;
    size_t n = _samples.length / sizeof *s;
    BOOL audio = self._finchAudio;
    NSMutableArray *parts = [NSMutableArray arrayWithObject:[self _finchDescriptionsQuickTime:quickTime]];
    const AudioStreamBasicDescription *format = audio && _written ? CMAudioFormatDescriptionGetStreamBasicDescription(_written) : NULL;
    if (format && _rolls) {
        /* every packet needs the one before it */
        uint32_t packets = 0;
        while (packets < n && s[packets].description == s[0].description)
            packets++;
        [parts addObject:full_box('sgpd', 0x01000000, ^(NSMutableData *d) {
            w32(d, 'roll'), w32(d, 2), w32(d, 1), w16(d, 0xffff);
        })];
        [parts addObject:full_box('sbgp', 0, ^(NSMutableData *d) {
            w32(d, 'roll'), w32(d, 1), w32(d, packets), w32(d, 1);
        })];
    }
    /* runs of the same value: stts, and ctts when pictures are reordered */
    NSData * (^runs)(uint32_t, uint32_t (^)(size_t)) = ^(uint32_t type, uint32_t (^value)(size_t)) {
        NSMutableData *body = [NSMutableData data];
        uint32_t count = 0, last = 0, entries = 0;
        for (size_t i = 0; i < n; i++) {
            uint32_t v = value(i);
            if (count && v != last) {
                w32(body, count), w32(body, last);
                entries++;
                count = 0;
            }
            last = v;
            count += s[i].count;
        }
        if (count) {
            w32(body, count), w32(body, last);
            entries++;
        }
        return full_box(type, 0, ^(NSMutableData *d) {
            w32(d, entries);
            [d appendData:body];
        });
    };
    [parts addObject:runs('stts', ^(size_t i) { return durations[i]; })];
    BOOL allSync = YES, reordered = NO, dependencies = NO;
    int64_t least = 0, most = 0, first = INT64_MAX;
    for (size_t i = 0; i < n; i++) {
        int64_t offset = s[i].pts + shift - s[i].dts;
        allSync &= s[i].sync;
        reordered |= s[i].pts != s[i].dts;
        dependencies |= s[i].dependency != 0;
        least = MIN(least, offset), most = MAX(most, offset), first = MIN(first, s[i].pts);
    }
    if (reordered) {
        [parts addObject:runs('ctts', ^(size_t i) { return (uint32_t)(int32_t)(s[i].pts + shift - s[i].dts); })];
        if (quickTime)
            [parts addObject:full_box('cslg', 0, ^(NSMutableData *d) {
                w32(d, (uint32_t)-least), w32(d, (uint32_t)(int32_t)least), w32(d, (uint32_t)most), w32(d, (uint32_t)first), w32(d, (uint32_t)mediaEnd);
            })];
    }
    if (!audio && !allSync)
        [parts addObject:full_box('stss', 0, ^(NSMutableData *d) {
            uint32_t k = 0;
            for (size_t i = 0; i < n; i++)
                k += s[i].sync;
            w32(d, k);
            for (size_t i = 0; i < n; i++)
                if (s[i].sync)
                    w32(d, (uint32_t)i + 1);
        })];
    if (!audio && dependencies && !allSync)
        [parts addObject:full_box('sdtp', 0, ^(NSMutableData *d) {
            for (size_t i = 0; i < n; i++)
                w8(d, s[i].dependency);
        })];
    /* chunks */
    NSMutableData *chunkOffsets = [NSMutableData data], *stscBody = [NSMutableData data];
    uint32_t chunks = 0, stscEntries = 0, lastPer = 0, lastDescription = 0;
    BOOL wide = NO;
    for (size_t i = 0; i < n;) {
        size_t j = i;
        uint32_t per = 0;
        for (; j < n && s[j].chunk == s[i].chunk; j++)
            per += s[j].count;
        chunks++;
        [chunkOffsets appendBytes:&s[i].offset length:8];
        wide |= s[i].offset > UINT32_MAX;
        if (per != lastPer || s[i].description != lastDescription) {
            w32(stscBody, chunks), w32(stscBody, per), w32(stscBody, s[i].description + 1);
            stscEntries++;
            lastPer = per;
            lastDescription = s[i].description;
        }
        i = j;
    }
    [parts addObject:full_box('stsc', 0, ^(NSMutableData *d) {
        w32(d, stscEntries);
        [d appendData:stscBody];
    })];
    [parts addObject:full_box('stsz', 0, ^(NSMutableData *d) {
        uint32_t frames = 0;
        for (size_t i = 0; i < n; i++)
            frames += s[i].count;
        BOOL same = n > 0;
        for (size_t i = 1; i < n && same; i++)
            same = s[i].size == s[0].size;
        w32(d, same ? s[0].size : 0), w32(d, frames);
        for (size_t i = 0; i < n && !same; i++)
            for (uint32_t k = 0; k < s[i].count; k++)
                w32(d, s[i].size);
    })];
    const uint64_t *offs = chunkOffsets.bytes;
    [parts addObject:full_box(wide ? 'co64' : 'stco', 0, ^(NSMutableData *d) {
        w32(d, chunks);
        for (uint32_t i = 0; i < chunks; i++) {
            if (wide)
                w64(d, offs[i]);
            else
                w32(d, (uint32_t)offs[i]);
        }
    })];
    return boxes('stbl', parts);
}

/* Encoded pictures' decode times are their times in order. */
static int
by_time(const void *a, const void *b)
{
    int64_t x = *(const int64_t *)a, y = *(const int64_t *)b;
    return x < y ? -1 : x > y;
}

- (NSData *)_finchTrackWithID:(uint32_t)trackID alternateGroup:(int16_t)alternateGroup movieTimescale:(uint32_t)movieTimescale sessionStart:(CMTime)start
                    sessionEnd:(CMTime)end quickTime:(BOOL)quickTime trackReferences:(NSDictionary<NSString *,NSArray<NSNumber *> *> *)trackReferences
                     duration:(int64_t *)durationOut
{
    AVFWrittenSample *s = _samples.mutableBytes;
    size_t n = _samples.length / sizeof *s;
    if (!n)
        return nil;
    BOOL audio = self._finchAudio;
    CMTimeScale ts = [self _finchTimescale];
    if (!CMTIME_IS_NUMERIC(start))
        start = kCMTimeZero;
    /* stored pictures out of order without decode times get them */
    BOOL ordered = YES;
    for (size_t i = 1; i < n; i++)
        ordered &= s[i].dts >= s[i - 1].dts;
    if (!ordered) {
        int64_t *times = calloc(n, sizeof *times);
        for (size_t i = 0; i < n; i++)
            times[i] = s[i].pts;
        qsort(times, n, sizeof *times, by_time);
        for (size_t i = 0; i < n; i++)
            s[i].dts = times[i];
        free(times);
    }
    /* durations: until the next sample; the last its own, or until the session's end, or as long as the one before */
    uint32_t *durations = calloc(n, sizeof(uint32_t));
    int64_t mediaDuration = 0, mediaEnd = 0, shift = 0, latest = 0;
    AVFWrittenEdit *lastEdit = _edits.lastObject;
    for (size_t i = 0; i < n; i++)
        latest = MAX(latest, s[i].pts);
    for (size_t i = 0; i < n; i++) {
        if (audio) {
            durations[i] = s[i].duration;
        } else if (i + 1 < n) {
            durations[i] = (uint32_t)MAX(s[i + 1].dts - s[i].dts, 0);
        } else {
            int64_t left = 0;
            if (s[i].duration)
                left = s[i].duration;
            else if (CMTIME_IS_NUMERIC(end) && lastEdit)
                left = [self _finchMediaTime:CMTimeSubtract(end, lastEdit->target)] + lastEdit->source - latest;
            if (left <= 0)
                left = i ? durations[i - 1] : ts / 15;
            durations[i] = (uint32_t)left;
        }
        mediaDuration += (int64_t)durations[i] * s[i].count;
        mediaEnd = MAX(mediaEnd, s[i].pts + (int64_t)durations[i] * s[i].count);
        shift = MAX(shift, s[i].dts - s[i].pts);
    }
    if (quickTime)
        shift = 0;      /* (its composition offsets are signed) */
    _shift = shift;
    /* the edits, in the session */
    NSMutableData *list = [NSMutableData data];
    __block uint32_t entries = 0;
    int64_t (^ticks)(CMTime) = ^(CMTime length) {
        return CMTimeConvertScale(length, (int32_t)movieTimescale, kCMTimeRoundingMethod_RoundTowardZero).value;
    };
    int64_t at = 0;
    CMTime reached = start, began = start;
    /* (without a roll group what the encoder added at the start is left out before edits are applied) */
    int64_t implied = audio && !_rolls && _written ? AVFAACPriming(CMFormatDescriptionGetMediaSubType(_written)) : 0;
    AVFWrittenEdit *before = nil;       /* the entry before, while more can go on from it */
    CMTime ended = kCMTimeInvalid;
    uint32_t rate = 0, first = 0;
    for (AVFWrittenEdit *edit in _edits) {
        CMTime from = edit->target, length = edit->duration;
        if (!CMTIME_IS_NUMERIC(length))
            length = CMTimeMake(mediaEnd - edit->source, ts);
        CMTime to = CMTimeAdd(from, length);
        int64_t source = edit->source;
        if (CMTIME_IS_NUMERIC(end) && CMTimeCompare(to, end) > 0)
            to = end;
        if (CMTimeCompare(from, start) < 0) {
            source += [self _finchMediaTime:CMTimeMultiplyByFloat64(CMTimeSubtract(start, from), edit->rate)];
            from = start;
        }
        if (CMTimeCompare(to, from) <= 0)
            continue;
        int64_t gap = ticks(CMTimeSubtract(from, reached));
        if (gap > 0) {
            w32(list, (uint32_t)gap), w32(list, UINT32_MAX), w32(list, 0x10000);
            entries++;
            at += gap;
        }
        CMTime media = CMTimeMake(source, ts);
        if (before && gap <= 0 && before->rate == edit->rate && CMTimeCompare(media, ended) == 0) {
            /* the media goes on too: one entry */
            list.length -= 12;
            entries--;
            at -= ticks(CMTimeSubtract(reached, began));
        } else {
            began = from;
            first = (uint32_t)(MAX(source - implied, 0) + shift);
            rate = (uint32_t)lround(edit->rate * 65536);
        }
        int64_t lasts = ticks(CMTimeSubtract(to, began));
        w32(list, (uint32_t)lasts), w32(list, first), w32(list, rate);
        entries++;
        before = edit;
        reached = to;
        ended = CMTimeAdd(media, edit->rate == 1 ? CMTimeSubtract(to, from) : CMTimeMultiplyByFloat64(CMTimeSubtract(to, from), edit->rate));
        at += lasts;
    }
    *durationOut = at;
    NSData *stbl = [self _finchSampleTableQuickTime:quickTime durations:durations shift:shift mediaEnd:mediaEnd];
    free(durations);
    NSData *elst = full_box('elst', 0, ^(NSMutableData *d) {
        w32(d, entries);
        [d appendData:list];
    });
    return [self _finchTrackWithID:trackID alternateGroup:alternateGroup quickTime:quickTime trackReferences:trackReferences
                          duration:at mediaDuration:mediaDuration edits:elst table:stbl];
}

/* The track with only the samples that were taken for the file. */
- (NSData *)_finchTakenTrackWithID:(uint32_t)trackID alternateGroup:(int16_t)alternateGroup movieTimescale:(uint32_t)movieTimescale sessionStart:(CMTime)start
                         quickTime:(BOOL)quickTime trackReferences:(NSDictionary<NSString *, NSArray<NSNumber *> *> *)trackReferences
                          duration:(int64_t *)durationOut
{
    NSMutableData *all = _samples;
    _samples = [NSMutableData dataWithBytes:all.bytes length:_chunkFirst * sizeof(AVFWrittenSample)];
    NSData *track = [self _finchTrackWithID:trackID alternateGroup:alternateGroup movieTimescale:movieTimescale sessionStart:start
                                 sessionEnd:kCMTimeInvalid quickTime:quickTime trackReferences:trackReferences duration:durationOut];
    _samples = all;
    return track;
}

/* A track whose samples are all in fragments; edit: where in the media it begins (0: it has none). */
- (NSData *)_finchEmptyTrackWithID:(uint32_t)trackID alternateGroup:(int16_t)alternateGroup movieTimescale:(uint32_t)movieTimescale
                   trackReferences:(NSDictionary<NSString *, NSArray<NSNumber *> *> *)trackReferences edit:(int64_t)edit
{
    if (!_descriptions.count && _hint)
        [self _finchSetWritten:_hint];
    NSMutableArray *parts = [NSMutableArray arrayWithObject:[self _finchDescriptionsQuickTime:NO]];
    for (NSNumber *kind in @[ @((uint32_t)'stts'), @((uint32_t)'stsc'), @((uint32_t)'stsz'), @((uint32_t)'stco') ])
        [parts addObject:full_box(kind.unsignedIntValue, 0, ^(NSMutableData *d) {
            w32(d, 0);
            if (kind.unsignedIntValue == 'stsz')
                w32(d, 0);
        })];
    NSData *elst = edit <= 0 ? nil : full_box('elst', 0, ^(NSMutableData *d) { w32(d, 1), w32(d, 0), w32(d, (uint32_t)edit), w32(d, 0x10000); });
    return [self _finchTrackWithID:trackID alternateGroup:alternateGroup quickTime:NO trackReferences:trackReferences duration:0 mediaDuration:0
                             edits:elst table:boxes('stbl', parts)];
}

- (NSData *)_finchTrackWithID:(uint32_t)trackID alternateGroup:(int16_t)alternateGroup quickTime:(BOOL)quickTime
              trackReferences:(NSDictionary<NSString *, NSArray<NSNumber *> *> *)trackReferences duration:(int64_t)trackDuration
                mediaDuration:(int64_t)mediaDuration edits:(NSData *)elst table:(NSData *)stbl
{
    BOOL audio = self._finchAudio, video = [_ftype isEqualToString:AVMediaTypeVideo];
    CMTimeScale ts = [self _finchTimescale];
    uint32_t flags = (quickTime ? 0xE : 0) | (_fenabled ? 1 : 0);
    CMVideoDimensions dim = video && _written ? CMVideoFormatDescriptionGetDimensions(_written) : (CMVideoDimensions){0, 0};
    NSData *tkhd = full_box('tkhd', flags, ^(NSMutableData *d) {
        uint32_t now = (uint32_t)([[NSDate date] timeIntervalSince1970] + 2082844800.0);
        w32(d, now), w32(d, now);
        w32(d, trackID), w32(d, 0);
        w32(d, (uint32_t)trackDuration);
        w32(d, 0), w32(d, 0);
        /* (captions are in front) */
        w16(d, [self->_ftype isEqualToString:AVMediaTypeClosedCaption] ? 0xffff : 0), w16(d, (uint16_t)alternateGroup);
        w16(d, (uint32_t)lround(self->_volume * 256)), w16(d, 0);
        matrix(d, self->_transform);
        w32(d, (uint32_t)dim.width << 16), w32(d, (uint32_t)dim.height << 16);
    });
    NSData *mdhd = full_box('mdhd', 0, ^(NSMutableData *d) {
        uint32_t now = (uint32_t)([[NSDate date] timeIntervalSince1970] + 2082844800.0);
        w32(d, now), w32(d, now);
        w32(d, (uint32_t)ts), w32(d, (uint32_t)mediaDuration);
        w16(d, writer_language_code(self->_language)), w16(d, 0);
    });
    const AVFMediaKind *kind = media_kind(_ftype);
    FourCharCode format = _written ? CMFormatDescriptionGetMediaSubType(_written) : 0;
    /* (the media of 64-bit time codes has their name) */
    uint32_t handler = kind->media == 'tmcd' && (format == kCMTimeCodeFormatType_TimeCode64 || format == kCMTimeCodeFormatType_Counter64) ? 'tc64' : kind->media;
    NSData *mediaHeader = !audio && !video ? generic_media_header(handler, quickTime) : !audio ? full_box('vmhd', 1, ^(NSMutableData *d) {
        w16(d, quickTime ? 0x40 : 0);
        for (int k = 0; k < 3; k++)
            w16(d, quickTime ? 0x8000 : 0);
    })
                                 : full_box('smhd', 0, ^(NSMutableData *d) { w32(d, 0); });
    NSData *dinf = boxes('dinf', @[ full_box('dref', 0, ^(NSMutableData *d) {
                             w32(d, 1);
                             [d appendData:full_box(quickTime ? 'alis' : 'url ', 1, ^(NSMutableData *x) {
                                })];
                         }) ]);
    NSMutableArray *minf = [NSMutableArray arrayWithObject:mediaHeader];
    if (quickTime)
        [minf addObject:hdlr_box(YES, 'dhlr', 'alis', @"Core Media Data Handler")];
    [minf addObjectsFromArray:@[ dinf, stbl ]];
    NSData *mdia = boxes('mdia', @[
        mdhd, hdlr_box(quickTime, 'mhlr', handler, kind->name),
        boxes('minf', minf)
    ]);
    NSMutableArray *trak = [NSMutableArray arrayWithObject:tkhd];
    if (quickTime && video) {
        NSMutableArray *sizes = [NSMutableArray array];
        for (NSNumber *kind in @[ @((uint32_t)'clef'), @((uint32_t)'prof'), @((uint32_t)'enof') ])
            [sizes addObject:full_box(kind.unsignedIntValue, 0, ^(NSMutableData *d) {
                w32(d, (uint32_t)dim.width << 16), w32(d, (uint32_t)dim.height << 16);
            })];
        [trak addObject:boxes('tapt', sizes)];
    }
    if (elst)
        [trak addObject:boxes('edts', @[ elst ])];
    [trak addObject:mdia];
    NSMutableArray *references = [NSMutableArray array];
    [trackReferences enumerateKeysAndObjectsUsingBlock:^(NSString *type, NSArray<NSNumber *> *ids, BOOL *stop) {
        if (type.length != 4 || !ids.count)
            return;
        uint32_t code = (uint32_t)[type characterAtIndex:0] << 24 | (uint32_t)[type characterAtIndex:1] << 16 |
                        (uint32_t)[type characterAtIndex:2] << 8 | (uint32_t)[type characterAtIndex:3];
        NSMutableData *body = [NSMutableData data];
        for (NSNumber *referenceID in ids)
            w32(body, referenceID.unsignedIntValue);
        [references addObject:box(code, body)];
    }];
    if (references.count)
        [trak addObject:boxes('tref', references)];
    [trak addObjectsFromArray:AVFMetadataBoxes(_metadata, _fwriter.outputFileType, YES)];
    return boxes('trak', trak);
}

- (BOOL)canAddTrackAssociationWithTrackOfInput:(AVAssetWriterInput *)input type:(NSString *)type
{
    AVAssetWriter *writer = _fwriter;
    if (!input || input == self || !type.length || !writer || writer != input._finchWriter ||
        writer.status != AVAssetWriterStatusUnknown || ![writer _finchQuickTime])
        return NO;
    static NSSet<NSString *> *supported;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        supported = [NSSet setWithArray:@[ AVTrackAssociationTypeAudioFallback, AVTrackAssociationTypeChapterList,
            AVTrackAssociationTypeForcedSubtitlesOnly, AVTrackAssociationTypeMetadataReferent,
            AVTrackAssociationTypeRenderMetadataSource, AVTrackAssociationTypeSelectionFollower,
            AVTrackAssociationTypeTimecode ]];
    });
    if (![supported containsObject:type])
        return NO;
    if ([type isEqualToString:AVTrackAssociationTypeAudioFallback])
        return [self.mediaType isEqualToString:AVMediaTypeAudio] && [input.mediaType isEqualToString:AVMediaTypeAudio];
    if ([type isEqualToString:AVTrackAssociationTypeForcedSubtitlesOnly])
        return [self.mediaType isEqualToString:AVMediaTypeSubtitle] && [input.mediaType isEqualToString:AVMediaTypeSubtitle];
    if ([type isEqualToString:AVTrackAssociationTypeChapterList])
        return ![self.mediaType isEqualToString:AVMediaTypeMetadata] &&
               ([input.mediaType isEqualToString:AVMediaTypeText] || [input.mediaType isEqualToString:AVMediaTypeSubtitle] ||
                [input.mediaType isEqualToString:AVMediaTypeClosedCaption] || [input.mediaType isEqualToString:AVMediaTypeMetadata]);
    if ([type isEqualToString:AVTrackAssociationTypeMetadataReferent])
        return [self.mediaType isEqualToString:AVMediaTypeMetadata];
    if ([type isEqualToString:AVTrackAssociationTypeRenderMetadataSource])
        return [self.mediaType isEqualToString:AVMediaTypeMetadata] && [input.mediaType isEqualToString:AVMediaTypeVideo];
    if ([type isEqualToString:AVTrackAssociationTypeTimecode])
        return [input.mediaType isEqualToString:AVMediaTypeTimecode];
    return YES;
}

- (void)addTrackAssociationWithTrackOfInput:(AVAssetWriterInput *)input type:(NSString *)type
{
    if (![self canAddTrackAssociationWithTrackOfInput:input type:type])
        [NSException raise:NSInvalidArgumentException format:@"The track association cannot be added to this writer"];
    NSMutableArray *inputs = _fassociations[type];
    if (!inputs) {
        inputs = [NSMutableArray array];
        _fassociations[type] = inputs;
    }
    if (![inputs containsObject:input])
        [inputs addObject:input];
}

@end

#pragma mark - The adaptor

@implementation AVAssetWriterInputPixelBufferAdaptor {
    AVAssetWriterInput *_finput;
    NSDictionary *_fattributes;
    CVPixelBufferPoolRef _fpool;
}

+ (instancetype)assetWriterInputPixelBufferAdaptorWithAssetWriterInput:(AVAssetWriterInput *)input
                                           sourcePixelBufferAttributes:(NSDictionary<NSString *, id> *)sourcePixelBufferAttributes
{
    return [[self alloc] initWithAssetWriterInput:input sourcePixelBufferAttributes:sourcePixelBufferAttributes];
}

- (instancetype)initWithAssetWriterInput:(AVAssetWriterInput *)input
             sourcePixelBufferAttributes:(NSDictionary<NSString *, id> *)sourcePixelBufferAttributes
{
    if ((self = [super init])) {
        _finput = input;
        _fattributes = [sourcePixelBufferAttributes copy];
        [input addObserver:self forKeyPath:@"readyForMoreMediaData" options:0 context:NULL];
    }
    return self;
}

- (void)dealloc
{
    [_finput removeObserver:self forKeyPath:@"readyForMoreMediaData"];
    if (_fpool)
        CVPixelBufferPoolRelease(_fpool);
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context
{
    if (!_fpool && _finput.readyForMoreMediaData) {
        NSMutableDictionary *a = [NSMutableDictionary dictionaryWithDictionary:_fattributes ?: @{}];
        /* (what its encoder likes best, when nothing is said) */
        NSString *codec = _finput.outputSettings[AVVideoCodecKey];
        if (!a[(id)kCVPixelBufferPixelFormatTypeKey])
            a[(id)kCVPixelBufferPixelFormatTypeKey] = @([codec isEqualToString:AVVideoCodecTypeJPEG]  ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                                                        : [codec isEqualToString:AVVideoCodecTypeH264] ? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                                                                                                       : kCVPixelFormatType_32BGRA);
        if (!a[(id)kCVPixelBufferIOSurfacePropertiesKey])
            a[(id)kCVPixelBufferIOSurfacePropertiesKey] = @{};
        if (!a[(id)kCVPixelBufferWidthKey] && _finput.outputSettings[AVVideoWidthKey])
            a[(id)kCVPixelBufferWidthKey] = _finput.outputSettings[AVVideoWidthKey];
        if (!a[(id)kCVPixelBufferHeightKey] && _finput.outputSettings[AVVideoHeightKey])
            a[(id)kCVPixelBufferHeightKey] = _finput.outputSettings[AVVideoHeightKey];
        CVPixelBufferPoolCreate(NULL, NULL, (__bridge CFDictionaryRef)a, &_fpool);
    }
}

- (AVAssetWriterInput *)assetWriterInput { return _finput; }
- (NSDictionary *)sourcePixelBufferAttributes { return _fattributes; }

- (CVPixelBufferPoolRef)pixelBufferPool
{
    if (!_fpool && _finput.readyForMoreMediaData)
        [self observeValueForKeyPath:nil ofObject:nil change:nil context:NULL];
    return _fpool;
}

- (BOOL)appendPixelBuffer:(CVPixelBufferRef)pixelBuffer withPresentationTime:(CMTime)presentationTime
{
    return [_finput _finchAppendPixelBuffer:pixelBuffer time:presentationTime];
}

@end

#pragma mark - The writer

/* What is set before writing starts. */
#define SETTABLE                                                                                                                    \
    if (_fstatus != AVAssetWriterStatusUnknown)                                                                                     \
        [NSException raise:NSInternalInconsistencyException format:@"*** -[AVAssetWriter %@] Cannot call method when status is %ld", \
                           NSStringFromSelector(_cmd), (long)_fstatus]
#define SATISFYING(condition, words)                                                                                                \
    if (!(condition))                                                                                                               \
        [NSException raise:NSInvalidArgumentException format:@"*** -[AVAssetWriter %@] invalid parameter not satisfying: %s",        \
                           NSStringFromSelector(_cmd), words]

@implementation AVAssetWriter {
    NSURL *_furl;
    AVFileType _ffileType;
    NSMutableArray *_finputs;
    NSMutableArray<AVAssetWriterInputGroup *> *_finputGroups;
    AVAssetWriterStatus _fstatus;
    NSError *_ferror;
    NSArray *_fmetadata;
    CMTime _fstart, _fend, _fmovieFragmentInterval, _foverallDurationHint, _finitialFragmentInterval, _fsegmentInterval, _fsegmentStart;
    NSInteger _fsequence;
    BOOL _fcombinable;
    AVFileTypeProfile _fprofile;
    __weak id<AVAssetWriterDelegate> _fdelegate;
    CMTimeScale _fmovieTimeScale;
    BOOL _foptimize;
    FILE *_ffile;
    uint64_t _fmdatStart, _fat;
    NSURL *_fdirectory;
    AVFSoundOutput *_fsound;
    NSMutableArray<AVCaption *> *_fcaptions; /* of iTunes Timed Text */

    int64_t _cuts;              /* fragments (or segments) so far */
    uint64_t _headStart;        /* the first 'mdat', which in the end holds everything */
    int64_t _segmentAt;         /* which interval the next segment ends after */
    NSMutableDictionary<NSValue *, NSNumber *> *_ftrackIDs; /* once there's a movie to say them in */
    uint32_t _fmovieScale;
    CMTime _earliest;           /* segments' times are counted from here, when it's before 0 */
    dispatch_queue_t _deliveries;
}

+ (instancetype)assetWriterWithURL:(NSURL *)outputURL fileType:(AVFileType)outputFileType error:(NSError **)outError
{
    return [[self alloc] initWithURL:outputURL fileType:outputFileType error:outError];
}

- (instancetype)initWithURL:(NSURL *)outputURL fileType:(AVFileType)outputFileType error:(NSError **)outError
{
    NSArray *types = writer_types();
    if (![types containsObject:outputFileType])
        [NSException raise:NSInvalidArgumentException
                    format:@"*** -[AVAssetWriter initWithURL:fileType:error:] Invalid file type UTI.  Available file types are: %@",
                           [types componentsJoinedByString:@", "]];
    if ((self = [super init])) {
        _furl = [outputURL copy];
        _ffileType = [outputFileType copy];
        _finputs = [NSMutableArray array];
        _finputGroups = [NSMutableArray array];
        [self _finchSetDefaults];
    }
    return self;
}

- (void)_finchSetDefaults
{
    _fstart = _fend = _fmovieFragmentInterval = _foverallDurationHint = kCMTimeInvalid;
    _finitialFragmentInterval = _fsegmentInterval = _fsegmentStart = kCMTimeInvalid;
    _fsequence = 1;
}

- (instancetype)initWithContentType:(UTType *)outputContentType
{
    if (!outputContentType)
        [NSException raise:NSInvalidArgumentException
                    format:@"*** -[AVAssetWriter initWithContentType:] invalid parameter not satisfying: outputContentType != nil"];
    if (![writer_types() containsObject:outputContentType.identifier])
        [NSException raise:NSInvalidArgumentException
                    format:@"*** -[AVAssetWriter initWithContentType:] Invalid file type UTI.  Available file types are: %@",
                           [writer_types() componentsJoinedByString:@", "]];
    if ((self = [super init])) {
        _ffileType = [outputContentType.identifier copy];
        _finputs = [NSMutableArray array];
        _finputGroups = [NSMutableArray array];
        _deliveries = dispatch_queue_create("com.apple.avfoundation.assetwriter.segments", DISPATCH_QUEUE_SERIAL);
        [self _finchSetDefaults];
    }
    return self;
}

- (void)dealloc
{
    if (_ffile)
        fclose(_ffile);
}

- (NSURL *)outputURL { return _furl; }
- (AVFileType)outputFileType { return _ffileType; }
- (AVAssetWriterStatus)status { return _fstatus; }
- (NSError *)error { return _ferror; }
- (NSArray<AVAssetWriterInput *> *)inputs { return [_finputs copy]; }
- (NSArray<AVMetadataItem *> *)metadata { return _fmetadata ?: @[]; }
- (void)setMetadata:(NSArray<AVMetadataItem *> *)metadata { SETTABLE; _fmetadata = [metadata copy]; }
- (BOOL)shouldOptimizeForNetworkUse { return _foptimize; }
- (void)setShouldOptimizeForNetworkUse:(BOOL)flag { SETTABLE; _foptimize = flag; }
- (CMTimeScale)movieTimeScale { return _fmovieTimeScale; }
- (void)setMovieTimeScale:(CMTimeScale)movieTimeScale
{
    SETTABLE;
    SATISFYING(movieTimeScale >= 0, "movieTimeScale >= 0");
    _fmovieTimeScale = movieTimeScale;
}
- (CMTime)movieFragmentInterval { return _fmovieFragmentInterval; }
- (void)setMovieFragmentInterval:(CMTime)interval
{
    SETTABLE;
    SATISFYING(!CMTIME_IS_VALID(interval) || CMTimeCompare(interval, kCMTimeZero) >= 0, "CMTIME_COMPARE_INLINE(interval, >=, kCMTimeZero)");
    _fmovieFragmentInterval = interval;
}
- (CMTime)initialMovieFragmentInterval { return _finitialFragmentInterval; }
- (void)setInitialMovieFragmentInterval:(CMTime)interval
{
    SETTABLE;
    SATISFYING(!CMTIME_IS_VALID(interval) || CMTimeCompare(interval, kCMTimeZero) >= 0, "CMTIME_COMPARE_INLINE(interval, >=, kCMTimeZero)");
    _finitialFragmentInterval = interval;
}
- (NSInteger)initialMovieFragmentSequenceNumber { return _fsequence; }
- (void)setInitialMovieFragmentSequenceNumber:(NSInteger)sequenceNumber
{
    SETTABLE;
    SATISFYING(0 < sequenceNumber, "0 < sequenceNumber");
    _fsequence = sequenceNumber;
}
- (BOOL)producesCombinableFragments { return _fcombinable; }
- (void)setProducesCombinableFragments:(BOOL)combinable { SETTABLE; _fcombinable = combinable; }
- (CMTime)preferredOutputSegmentInterval { return _fsegmentInterval; }
- (void)setPreferredOutputSegmentInterval:(CMTime)interval { SETTABLE; _fsegmentInterval = interval; }
- (CMTime)initialSegmentStartTime { return _fsegmentStart; }
- (void)setInitialSegmentStartTime:(CMTime)time { SETTABLE; _fsegmentStart = time; }
- (AVFileTypeProfile)outputFileTypeProfile { return _fprofile; }
- (void)setOutputFileTypeProfile:(AVFileTypeProfile)profile { SETTABLE; _fprofile = [profile copy]; }
- (id<AVAssetWriterDelegate>)delegate { return _fdelegate; }
- (void)setDelegate:(id<AVAssetWriterDelegate>)delegate { SETTABLE; _fdelegate = delegate; }
- (CMTime)overallDurationHint { return _foverallDurationHint; }
- (void)setOverallDurationHint:(CMTime)hint
{
    SETTABLE;
    SATISFYING(!CMTIME_IS_VALID(hint) || (CMTIME_IS_NUMERIC(hint) && CMTimeCompare(hint, kCMTimeZero) >= 0),
               "(CMTIME_IS_NUMERIC(hint) && CMTIME_COMPARE_INLINE(hint, >=, kCMTimeZero)) || CMTIME_IS_INVALID(hint)");
    _foverallDurationHint = hint;
}
- (NSURL *)directoryForTemporaryFiles { return _fdirectory; }
- (void)setDirectoryForTemporaryFiles:(NSURL *)directory { SETTABLE; _fdirectory = [directory copy]; }

- (NSArray<AVMediaType> *)availableMediaTypes
{
    if (self._finchSoundFile)
        return @[ AVMediaTypeAudio ];
    if (self._finchScenarist)
        return @[ AVMediaTypeClosedCaption ];
    if (self._finchTimedText)
        return @[ AVMediaTypeText ];
    return @[
        AVMediaTypeSubtitle, AVMediaTypeHaptic, AVMediaTypeMetadata, AVMediaTypeText, AVMediaTypeAudio, AVMediaTypeAuxiliaryPicture,
        AVMediaTypeClosedCaption, AVMediaTypeTimecode, @"scen", AVMediaTypeVideo
    ];
}

- (BOOL)canApplyOutputSettings:(NSDictionary<NSString *, id> *)outputSettings forMediaType:(AVMediaType)mediaType
{
    return [AVAssetWriterInput _finchCanWriteSettings:outputSettings mediaType:mediaType fileType:_ffileType];
}

- (BOOL)canAddInput:(AVAssetWriterInput *)input
{
    /* (samples as they are need a format to go by, but in QuickTime files) */
    if (self._finchSoundFile && !input.outputSettings) {
        const AudioStreamBasicDescription *a = [input.mediaType isEqualToString:AVMediaTypeAudio] && input.sourceFormatHint
                                                   ? CMAudioFormatDescriptionGetStreamBasicDescription(input.sourceFormatHint)
                                                   : NULL;
        if (!a || !AVFSoundOutputTakesFormat(_ffileType, a))
            return NO;
    }
    return _fstatus == AVAssetWriterStatusUnknown && input && ![_finputs containsObject:input] &&
           (input.outputSettings || input.sourceFormatHint || [self _finchQuickTime]) &&
           (input.outputSettings || [self _finchTakesStored:input.sourceFormatHint media:input.mediaType]) &&
           [AVAssetWriterInput _finchCanWriteSettings:input.outputSettings mediaType:input.mediaType fileType:_ffileType];
}

/* Whether a type of file has media other than pictures and sound: QuickTime's all, the others some. */
- (BOOL)_finchTakesStored:(CMFormatDescriptionRef)format media:(AVMediaType)media
{
    if (self._finchTimedText)
        return [media isEqualToString:AVMediaTypeText] && format && CMFormatDescriptionGetMediaSubType(format) == 'aitt';
    if (self._finchScenarist)
        return [media isEqualToString:AVMediaTypeClosedCaption] && format && CMFormatDescriptionGetMediaSubType(format) == kCMClosedCaptionFormatType_CEA608;
    if (self._finchQuickTime || [media isEqualToString:AVMediaTypeVideo] || [media isEqualToString:AVMediaTypeAudio])
        return YES;
    if ([media isEqualToString:AVMediaTypeTimecode])
        return NO;
    if ([_ffileType isEqualToString:AVFileType3GPP]) /* (text, described in full) */
        return [media isEqualToString:AVMediaTypeText] && format && CMFormatDescriptionGetExtensions(format);
    if ([media isEqualToString:AVMediaTypeMetadata]) /* (its keys have to be known) */
        return [_ffileType isEqualToString:AVFileTypeMPEG4] && format && CMFormatDescriptionGetExtension(format, CFSTR("MetadataKeyTable"));
    return !([_ffileType isEqualToString:AVFileTypeAppleM4A] && format && CMFormatDescriptionGetMediaSubType(format) == 'wvtt');
}

- (void)addInput:(AVAssetWriterInput *)input
{
    if (_fstatus != AVAssetWriterStatusUnknown)
        [NSException raise:NSInternalInconsistencyException format:@"*** -[AVAssetWriter addInput:] Cannot call method when status is %ld", (long)_fstatus];
    if (input && (self._finchSoundFile || self._finchScenarist || self._finchTimedText) && ![self.availableMediaTypes containsObject:input.mediaType])
        [NSException raise:NSInvalidArgumentException format:@"*** -[AVAssetWriter addInput:] media type %@ is not allowed for this asset writer", input.mediaType];
    if (input && !input.outputSettings && !input.sourceFormatHint && !self._finchQuickTime && !self._finchSoundFile)
        [NSException raise:NSInvalidArgumentException
                    format:@"*** -[AVAssetWriter addInput:] In order to perform passthrough to file type %@, please provide a format hint in "
                           @"the AVAssetWriterInput initializer", _ffileType];
    if (input && !input.outputSettings && !self._finchSoundFile && ![self _finchTakesStored:input.sourceFormatHint media:input.mediaType])
        [NSException raise:NSInvalidArgumentException
                    format:@"*** -[AVAssetWriter addInput:] AVAssetWriter does not support passthrough for media type %@ to file type %@.", input.mediaType, _ffileType];
    if (input && ![_finputs containsObject:input]) {
        [_finputs addObject:input];
        [input _finchAttachWriter:self];
    }
}

- (BOOL)canAddInputGroup:(AVAssetWriterInputGroup *)inputGroup
{
    if (_fstatus != AVAssetWriterStatusUnknown || ![self _finchQuickTime] ||
        ![inputGroup isKindOfClass:AVAssetWriterInputGroup.class] || inputGroup.inputs.count < 2)
        return NO;
    AVMediaType type = inputGroup.inputs.firstObject.mediaType;
    for (AVAssetWriterInput *input in inputGroup.inputs) {
        if (![_finputs containsObject:input] || ![input.mediaType isEqualToString:type]) return NO;
        for (AVAssetWriterInputGroup *existing in _finputGroups)
            if ([existing.inputs containsObject:input]) return NO;
    }
    return YES;
}
- (void)addInputGroup:(AVAssetWriterInputGroup *)inputGroup
{
    if (_fstatus != AVAssetWriterStatusUnknown)
        [NSException raise:NSInternalInconsistencyException format:@"Cannot add an input group after writing starts"];
    if (![self canAddInputGroup:inputGroup])
        [NSException raise:NSInvalidArgumentException format:@"The input group cannot be added to this writer"];
    [_finputGroups addObject:inputGroup];
    for (AVAssetWriterInput *input in inputGroup.inputs)
        input.marksOutputTrackAsEnabled = input == inputGroup.defaultInput;
}
- (NSArray<AVAssetWriterInputGroup *> *)inputGroups { return [_finputGroups copy]; }
- (int16_t)_finchAlternateGroupForInput:(AVAssetWriterInput *)input
{
    for (NSUInteger index = 0; index < _finputGroups.count; index++)
        if ([_finputGroups[index].inputs containsObject:input])
            return (int16_t)MIN(index + 1, INT16_MAX);
    return 0;
}

- (NSDictionary<NSString *, NSArray<NSNumber *> *> *)_finchTrackReferencesForInput:(AVAssetWriterInput *)input
                                                                          trackIDs:(NSDictionary<NSValue *, NSNumber *> *)trackIDs
{
    NSMutableDictionary *references = [NSMutableDictionary dictionary];
    [[input _finchTrackAssociations] enumerateKeysAndObjectsUsingBlock:^(NSString *type, NSArray<AVAssetWriterInput *> *inputs, BOOL *stop) {
        NSMutableArray *ids = [NSMutableArray array];
        for (AVAssetWriterInput *other in inputs) {
            NSNumber *trackID = trackIDs[[NSValue valueWithNonretainedObject:other]];
            if (trackID)
                [ids addObject:trackID];
        }
        if (ids.count)
            references[type] = [ids copy];
    }];
    return references;
}

- (BOOL)_finchSoundFile { return AVFIsSoundOutputType(_ffileType); }

/* (made when the first sound says what's in it) */
- (AVFSoundOutput *)_finchSoundOutputWithFormat:(CMFormatDescriptionRef)format
{
    if (_fsound || !format)
        return _fsound;
    AVFSoundOutput *sound = [AVFSoundOutput new];
    OSStatus status = [sound openURL:_furl type:_ffileType format:format];
    if (status) {
        [self _finchFailWithError:AVFError(AVErrorUnknown, [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:nil])];
        return nil;
    }
    return _fsound = sound;
}

- (BOOL)_finchQuickTime
{
    return ![@[ AVFileTypeMPEG4, AVFileTypeAppleM4V, AVFileTypeAppleM4A, AVFileType3GPP, AVFileTypeSCC, AVFileTypeAppleiTT ] containsObject:_ffileType];
}

- (BOOL)_finchScenarist { return [_ffileType isEqualToString:AVFileTypeSCC]; }
- (BOOL)_finchWriteScenarist:(NSData *)sample at:(CMTime)time
{
    int64_t frame = llround(CMTimeGetSeconds(time) * AVFCaptionScale / AVFCaptionFrame);
    NSData *line = [[(_fat ? @"" : AVFScenaristHeader) stringByAppendingString:AVFScenaristLine(frame, sample)] dataUsingEncoding:NSASCIIStringEncoding];
    uint64_t at;
    return [self _finchWriteBytes:line.bytes length:line.length offset:&at];
}

- (BOOL)_finchTimedText { return [_ffileType isEqualToString:AVFileTypeAppleiTT]; }
- (void)_finchAddTimedText:(AVCaption *)caption
{
    if (!_fcaptions)
        _fcaptions = [NSMutableArray array];
    [_fcaptions addObject:caption];
}

- (void)_finchFinishTimedText
{
    uint64_t at;
    AVAssetWriterInput *input = _finputs.firstObject;
    NSString *language = input.extendedLanguageTag ?: input.languageCode;
    if (_fcaptions && !language) {
        NSString *what = @"iTT requires languageCode or extendedLanguageTag property to be set";
        NSMutableDictionary *info = [AVFError(AVErrorUnknown, [NSError errorWithDomain:NSOSStatusErrorDomain code:-17540 userInfo:nil]).userInfo mutableCopy];
        info[NSDebugDescriptionErrorKey] = what;
        [self _finchWriteBytes:"\n" length:1 offset:&at]; /* (all that is in the file, as with no captions) */
        [self _finchFailWithError:[NSError errorWithDomain:AVFoundationErrorDomain code:AVErrorUnknown userInfo:info]];
        return;
    }
    NSString *made = _fcaptions ? AVFTimedText(_fcaptions, language) : @"\n";
    NSData *text = [made ?: @"\n" dataUsingEncoding:NSUTF8StringEncoding];
    [self _finchWriteBytes:text.bytes length:text.length offset:&at];
    if (!made)
        [self _finchFailWithError:AVFError(AVErrorUnknown, [NSError errorWithDomain:NSOSStatusErrorDomain code:-12780 userInfo:nil])];
}

- (void)_finchFailWithError:(NSError *)error
{
    if (_fstatus == AVAssetWriterStatusFailed)
        return;
    [self willChangeValueForKey:@"status"];
    _ferror = error;
    _fstatus = AVAssetWriterStatusFailed;
    [self didChangeValueForKey:@"status"];
}

/* Why it can't start as it's set up. */
- (NSString *)_finchMisconfigured
{
    BOOL delegate = self._finchDelivers, whole = CMTIME_IS_INDEFINITE(_fsegmentInterval);
    NSArray *profiles = @[ AVFileTypeProfileMPEG4AppleHLS, AVFileTypeProfileMPEG4CMAFCompliant ];
    if (_furl) {
        if (delegate)
            return @"The outputURL and the delegate method to output segment data cannot be specified at same time. Only one of them must be specified.";
        return ![profiles containsObject:_fprofile ?: @""] ? nil
            : [NSString stringWithFormat:@"AVAssetWriter supports file type profile %@ if the delegate method to output segment data is implemented. "
                                         @"Please use -initWithContentType: initializer and implement -assetWriter:didOutputSegmentData:segmentType:"
                                         @"segmentReport: or -assetWriter:didOutputSegmentData:segmentType: delegate method.", _fprofile];
    }
    if (!delegate)
        return @"Neither the outputURL nor the delegate method to output segment data is specified. One of them must be specified.";
    if (![_ffileType isEqualToString:AVFileTypeMPEG4])
        return [NSString stringWithFormat:@"AVAssetWriter does not supports file type %@ if the delegate method to output segment data is implemented.",
                                          _ffileType];
    if (![profiles containsObject:_fprofile ?: @""])
        return @"The value of the outputFileTypeProfile property must be file type profile AppleHLS or CMAFCompliant to output segment data.";
    if (!whole && !(CMTIME_IS_NUMERIC(_fsegmentInterval) && _fsegmentInterval.value > 0))
        return @"The value of the preferredOutputSegmentInterval property must be kCMTimeIndefinite or a positive numeric time to output segment data.";
    if (!whole && !CMTIME_IS_NUMERIC(_fsegmentStart))
        return @"The value of the initialSegmentStartTime property must be a numeric time to output segment data.";
    int video = 0, audio = 0, stored = 0;
    for (AVAssetWriterInput *input in _finputs) {
        video += [input.mediaType isEqualToString:AVMediaTypeVideo];
        audio += [input.mediaType isEqualToString:AVMediaTypeAudio];
        stored += !input.outputSettings;
    }
    if ([_fprofile isEqualToString:AVFileTypeProfileMPEG4CMAFCompliant] ? _finputs.count > 1 : video > 1 || audio > 1)
        return [NSString stringWithFormat:@"More than one %@track is not allowed for file type profile %@.",
                                          ![_fprofile isEqualToString:AVFileTypeProfileMPEG4AppleHLS] ? @"" : video > 1 ? @"video " : @"audio ", _fprofile];
    if (whole && stored < (int)_finputs.count)
        return [NSString stringWithFormat:@"If the value of the preferredOutputSegmentInterval property is kCMTimeIndefinite, AVAssetWriter only supports "
                                          @"pssthrough for file type profile %@. Please specify nil for all AVAssetWriterInput's output settings.", _fprofile];
    if (!whole && stored && _finputs.count > 1)
        return [NSString stringWithFormat:@"If the value of the preferredOutputSegmentInterval property is a positive numeric time, AVAssetWriter does not "
                                          @"support passthrough of video track and audio track at same time for file type profile %@. Please specify a non-nil "
                                          @"output settings dictionary for both AVAssetWriterInput. Otherwise, please add one of them.", _fprofile];
    return nil;
}

- (BOOL)startWriting
{
    if (_fstatus != AVAssetWriterStatusUnknown)
        [NSException raise:NSInternalInconsistencyException format:@"*** -[AVAssetWriter startWriting] Cannot call method when status is %ld", (long)_fstatus];
    NSString *misconfigured = self._finchMisconfigured;
    if (misconfigured) {
        [self _finchFailWithError:[NSError errorWithDomain:AVFoundationErrorDomain code:AVErrorIncorrectlyConfigured userInfo:@{
            NSLocalizedDescriptionKey : @"Cannot start file writing",
            NSLocalizedFailureReasonErrorKey : @"The file writing cannot be performed for this configuration.",
            NSDebugDescriptionErrorKey : misconfigured
        }]];
        return NO;
    }
    if (!_furl) {
        [self _finchBegin];
        return YES;
    }
    if ([[NSFileManager defaultManager] fileExistsAtPath:_furl.path]) {
        [self _finchFailWithError:AVFError(AVErrorFileAlreadyExists, nil)];
        return NO;
    }
    _ffile = fopen(_furl.fileSystemRepresentation, "w+b");
    if (!_ffile) {
        [self _finchFailWithError:AVFFileError(errno, YES)];
        return NO;
    }
    if (self._finchSoundFile) {
        if (_finputs.count > 1) {
            [self _finchFailWithError:AVFError(AVErrorUnknown, [NSError errorWithDomain:NSOSStatusErrorDomain code:-12780 userInfo:nil])];
            fclose(_ffile);
            _ffile = NULL;
            return NO;
        }
        [self _finchBegin];
        return YES;
    }
    if (self._finchTimedText && _finputs.count > 1) {
        [self _finchFailWithError:AVFError(AVErrorUnknown, [NSError errorWithDomain:NSOSStatusErrorDomain code:-12782 userInfo:nil])];
        fclose(_ffile);
        _ffile = NULL;
        return NO;
    }
    if (self._finchScenarist || self._finchTimedText) {
        [self _finchBegin];
        return YES;
    }
    NSMutableData *head = [NSMutableData data];
    BOOL qt = [self _finchQuickTime];
    NSMutableData *ftyp = [NSMutableData data];
    if (qt) {
        w32(ftyp, 'qt  '), w32(ftyp, 0), w32(ftyp, 'qt  ');
    } else {
        BOOL phone = [_ffileType isEqualToString:AVFileType3GPP], audio = [_ffileType isEqualToString:AVFileTypeAppleM4A];
        if (phone)
            w32(ftyp, '3gp4'), w32(ftyp, 0), w32(ftyp, 'isom'), w32(ftyp, '3gp4');
        else if (audio)
            w32(ftyp, 'M4A '), w32(ftyp, 0), w32(ftyp, 'M4A '), w32(ftyp, 'isom'), w32(ftyp, 'mp42');
        else if ([_ffileType isEqualToString:AVFileTypeAppleM4V])
            w32(ftyp, 'M4V '), w32(ftyp, 1), w32(ftyp, 'M4V '), w32(ftyp, 'M4A '), w32(ftyp, 'isom'), w32(ftyp, 'mp42');
        else
            w32(ftyp, 'mp42'), w32(ftyp, 1), w32(ftyp, 'isom'), w32(ftyp, 'mp41'), w32(ftyp, 'mp42');
    }
    [head appendData:box('ftyp', ftyp)];
    w32(head, 8), w32(head, 'wide');
    _fmdatStart = _headStart = head.length;
    w32(head, 8), w32(head, 'mdat');
    fwrite(head.bytes, 1, head.length, _ffile);
    _fat = head.length;
    [self _finchBegin];
    return YES;
}

- (void)_finchBegin
{
    [self willChangeValueForKey:@"status"];
    _fstatus = AVAssetWriterStatusWriting;
    [self didChangeValueForKey:@"status"];
    for (AVAssetWriterInput *i in _finputs)
        [i _finchStartWithWriter:self];
}

- (BOOL)_finchWriteBytes:(const void *)bytes length:(size_t)length offset:(uint64_t *)offsetOut
{
    if (_fstatus != AVAssetWriterStatusWriting || !_ffile)
        return NO;
    if (fwrite(bytes, 1, length, _ffile) != length) {
        [self _finchFailWithError:AVFError(AVErrorDiskFull, nil)];
        return NO;
    }
    *offsetOut = _fat;
    _fat += length;
    return YES;
}

- (void)startSessionAtSourceTime:(CMTime)startTime { _fstart = startTime; }
- (void)endSessionAtSourceTime:(CMTime)endTime { _fend = endTime; }
- (BOOL)_finchHasSession { return CMTIME_IS_VALID(_fstart); }

- (void)_finchFinish
{
    for (AVAssetWriterInput *input in _finputs)
        if (input._finchOutOfOrder || ![input _finchFlush]) {
            [self _finchFailWithError:AVFError(AVErrorUnknown, input._finchOutOfOrder ? [NSError errorWithDomain:NSOSStatusErrorDomain code:-16364 userInfo:nil] : nil)];
            if (_ffile)
                fclose(_ffile);
            _ffile = NULL;
            return;
        }
    if (self._finchSoundFile) {
        OSStatus status = [_finputs.firstObject _finchCloseSound:_fsound];
        fclose(_ffile);
        _ffile = NULL;
        if (status) {
            [self _finchFailWithError:AVFError(AVErrorUnknown, [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:nil])];
            return;
        }
        [self willChangeValueForKey:@"status"];
        _fstatus = AVAssetWriterStatusCompleted;
        [self didChangeValueForKey:@"status"];
        return;
    }
    if (self._finchFragments && ![self _finchFinishFragments])
        return;
    if (self._finchScenarist || self._finchTimedText) {
        if (self._finchTimedText)
            [self _finchFinishTimedText];
        fclose(_ffile);
        _ffile = NULL;
        if (_fstatus == AVAssetWriterStatusFailed)
            return;
    } else if (_furl) {
        NSData *moov = [self _finchMovieSoFar:NO];
        if (_fstatus == AVAssetWriterStatusFailed) { /* (a format this type of file has no description for) */
            fclose(_ffile);
            _ffile = NULL;
            return;
        }
        fwrite(moov.bytes, 1, moov.length, _ffile);
        [self _finchCloseMediaDataAt:_headStart];
        fclose(_ffile);
        _ffile = NULL;
    }
    [self willChangeValueForKey:@"status"];
    _fstatus = AVAssetWriterStatusCompleted;
    [self didChangeValueForKey:@"status"];
}

/* Which track an input's is: the ones that had samples when it was first asked, then the others. */
- (NSNumber *)_finchTrackIDOf:(AVAssetWriterInput *)input { return _ftrackIDs[[NSValue valueWithNonretainedObject:input]]; }

- (void)_finchNumberTracks
{
    if (!_ftrackIDs)
        _ftrackIDs = [NSMutableDictionary dictionary];
    for (AVAssetWriterInput *input in _finputs)
        if (([input _finchHasSamples] || (!_furl && [input _finchHasFormat])) && ![self _finchTrackIDOf:input])
            _ftrackIDs[[NSValue valueWithNonretainedObject:input]] = @(_ftrackIDs.count + 1);
    if (_fmovieScale)
        return;
    _fmovieScale = 600;
    for (AVAssetWriterInput *input in _finputs)
        if ([self _finchTrackIDOf:input])
            _fmovieScale = MAX(_fmovieScale, input.outputSettings ? (uint32_t)[input _finchTimescale] : 600);
    if (_fmovieTimeScale)
        _fmovieScale = (uint32_t)_fmovieTimeScale;
}

/* 'moov' for the samples there are; goesOn: with more of them to come in fragments. */
- (NSData *)_finchMovieSoFar:(BOOL)goesOn
{
    BOOL qt = [self _finchQuickTime], segments = !_furl, cmaf = [_fprofile isEqualToString:AVFileTypeProfileMPEG4CMAFCompliant];
    [self _finchNumberTracks];
    uint32_t movieTimescale = _fmovieScale;
    NSMutableArray *traks = [NSMutableArray array], *extends = [NSMutableArray array];
    int64_t movieDuration = 0;
    NSDictionary *trackIDs = _ftrackIDs;
    if (goesOn && CMTIME_IS_NUMERIC(_foverallDurationHint))
        [extends addObject:full_box('mehd', 0, ^(NSMutableData *d) {
            w32(d, (uint32_t)CMTimeConvertScale(self->_foverallDurationHint, (int32_t)movieTimescale, kCMTimeRoundingMethod_RoundHalfAwayFromZero).value);
        })];
    for (AVAssetWriterInput *i in _finputs) {
        NSNumber *number = [self _finchTrackIDOf:i];
        if (!number)
            continue;
        int64_t d = 0;
        AVFFragmentDefaults usual = segments ? (AVFFragmentDefaults){0} : [i _finchDefaults];
        if (goesOn)
            [extends addObject:full_box('trex', 0, ^(NSMutableData *b) {
                w32(b, number.unsignedIntValue), w32(b, 1), w32(b, usual.duration), w32(b, usual.size), w32(b, usual.flags);
            })];
        NSDictionary *references = [self _finchTrackReferencesForInput:i trackIDs:trackIDs];
        int16_t group = [self _finchAlternateGroupForInput:i];
        NSData *t = segments ? [i _finchEmptyTrackWithID:number.unsignedIntValue alternateGroup:group movieTimescale:movieTimescale
                                         trackReferences:references edit:cmaf && i._finchAudio && [i _finchHasSamples] ? [i _finchFirstOffset] : 0]
                  : goesOn   ? [i _finchTakenTrackWithID:number.unsignedIntValue alternateGroup:group movieTimescale:movieTimescale sessionStart:_fstart
                                               quickTime:qt trackReferences:references duration:&d]
                             : [i _finchTrackWithID:number.unsignedIntValue alternateGroup:group movieTimescale:movieTimescale sessionStart:_fstart
                                         sessionEnd:_fend quickTime:qt trackReferences:references duration:&d];
        if (t) {
            [traks addObject:t];
            movieDuration = MAX(movieDuration, d);
        }
    }
    uint32_t trackID = (uint32_t)trackIDs.count + 1;
    NSData *mvhd = full_box('mvhd', 0, ^(NSMutableData *d) {
        uint32_t now = (uint32_t)([[NSDate date] timeIntervalSince1970] + 2082844800.0);
        w32(d, now), w32(d, now);
        w32(d, movieTimescale), w32(d, (uint32_t)movieDuration);
        w32(d, 0x10000), w16(d, 0x100);
        w16(d, 0), w32(d, 0), w32(d, 0);
        matrix(d, CGAffineTransformIdentity);
        for (int k = 0; k < 6; k++)
            w32(d, 0);
        w32(d, trackID);
    });
    NSMutableArray *moovParts = [NSMutableArray arrayWithObject:mvhd];
    [moovParts addObjectsFromArray:traks];
    if (extends.count)
        [moovParts addObject:boxes('mvex', extends)];
    [moovParts addObjectsFromArray:AVFMetadataBoxes([self metadata], _ffileType, NO)];
    return boxes('moov', moovParts);
}

/* The media data up to where it was written to is one box: 'wide' and 'mdat', or 'mdat' with a 64-bit size in both's place
   (in MPEG-4 always). */
- (void)_finchCloseMediaDataAt:(uint64_t)start
{
    uint64_t size = _fat - start;
    NSMutableData *h = [NSMutableData data];
    if (size > UINT32_MAX || !self._finchQuickTime)
        w32(h, 1), w32(h, 'mdat'), w64(h, size + 8);
    else
        w32(h, 8), w32(h, 'wide'), w32(h, (uint32_t)size), w32(h, 'mdat');
    fseeko(_ffile, (off_t)start - 8, SEEK_SET);
    fwrite(h.bytes, 1, h.length, _ffile);
    fseeko(_ffile, 0, SEEK_END);
}

#pragma mark Fragments and segments

- (BOOL)_finchDelivers
{
    id delegate = _fdelegate;
    return [delegate respondsToSelector:@selector(assetWriter:didOutputSegmentData:segmentType:segmentReport:)] ||
           [delegate respondsToSelector:@selector(assetWriter:didOutputSegmentData:segmentType:)];
}

- (BOOL)_finchInterleaves { return _finputs.count > 1; }

- (BOOL)_finchFragments
{
    return !_furl || (CMTIME_IS_NUMERIC(_fmovieFragmentInterval) && _fmovieFragmentInterval.value > 0 && !self._finchSoundFile && !self._finchScenarist && !self._finchTimedText);
}

/* Which segment a time is in. */
- (int64_t)_finchIntervalOf:(CMTime)time
{
    return (int64_t)floor(CMTimeGetSeconds(CMTimeSubtract(time, _fsegmentStart)) / CMTimeGetSeconds(_fsegmentInterval) + 1e-9);
}

- (BOOL)_finchStartsSegmentAt:(CMTime)time after:(CMTime)before
{
    if (_furl || !CMTIME_IS_NUMERIC(_fsegmentInterval) || !CMTIME_IS_NUMERIC(before))
        return NO;
    int64_t now = [self _finchIntervalOf:time];
    return now > 0 && now > [self _finchIntervalOf:before];
}

/* How many samples of each input go in the next fragment, once there's enough of all of them; nil: not yet. all: there won't be more. */
- (NSArray<NSNumber *> *)_finchNextCut:(BOOL)all
{
    if (!_furl && CMTIME_IS_INDEFINITE(_fsegmentInterval))
        return nil;
    CMTime end;
    if (_furl) {
        CMTime first = CMTIME_IS_NUMERIC(_finitialFragmentInterval) && _finitialFragmentInterval.value > 0 ? _finitialFragmentInterval
                                                                                                           : _fmovieFragmentInterval;
        end = CMTimeAdd(CMTimeAdd(CMTIME_IS_NUMERIC(_fstart) ? _fstart : kCMTimeZero, first), CMTimeMultiply(_fmovieFragmentInterval, (int32_t)_cuts));
    } else {
        end = CMTimeAdd(_fsegmentStart, CMTimeMultiply(_fsegmentInterval, (int32_t)(_segmentAt + 1)));
    }
    NSMutableArray *counts = [NSMutableArray array];
    AVAssetWriterInput *leader = nil;
    size_t led = 0;
    if (!_furl) /* a segment ends where a picture can start another */
        for (AVAssetWriterInput *input in _finputs)
            if (!leader && [input.mediaType isEqualToString:AVMediaTypeVideo]) {
                CMTime shown = end;
                led = [input _finchPendingUntilSyncAt:end shownAt:&shown];
                if (led == NSNotFound && input._finchWaits && !all)
                    return nil;
                leader = input;
                if (led != NSNotFound)
                    end = shown;
            }
    BOOL any = NO, waits = NO, far = NO;
    CMTime later = CMTimeAdd(end, CMTimeMultiply(_furl ? _fmovieFragmentInterval : _fsegmentInterval, 2));
    for (AVAssetWriterInput *input in _finputs) {
        size_t n = input == leader ? led : [input _finchPendingBefore:end];
        any |= n != NSNotFound;
        waits |= n == NSNotFound && input._finchWaits && !all;
        far |= [input _finchPendingBefore:later] != NSNotFound;
        [counts addObject:@(n == NSNotFound ? [input _finchPending] : n)];
    }
    /* (what's written doesn't wait for ever for an input nobody gives anything) */
    return any && (!waits || (_furl && far)) ? counts : nil;
}

- (BOOL)_finchSampleAdded
{
    @synchronized(self) {
        for (NSArray *counts; _fstatus == AVAssetWriterStatusWriting && (counts = [self _finchNextCut:NO]);)
            if (![self _finchCut:counts last:NO])
                return NO;
        return _fstatus == AVAssetWriterStatusWriting;
    }
}

- (BOOL)_finchFinishFragments
{
    @synchronized(self) {
        for (NSArray *counts; (counts = [self _finchNextCut:YES]);)
            if (![self _finchCut:counts last:NO])
                return NO;
        NSMutableArray *rest = [NSMutableArray array];
        for (AVAssetWriterInput *input in _finputs)
            [rest addObject:@([input _finchPending])];
        if (![self _finchCut:rest last:YES])
            return NO;
    }
    if (_deliveries)
        dispatch_sync(_deliveries, ^{});
    return YES;
}

- (void)flushSegment
{
    if (!self._finchDelivers)
        [NSException raise:NSInternalInconsistencyException
                    format:@"*** -[AVAssetWriter flushSegment] -flushSegment can be called only if the delegate method to output segment data is implemented."];
    if (!CMTIME_IS_INDEFINITE(_fsegmentInterval))
        [NSException raise:NSInternalInconsistencyException
                    format:@"*** -[AVAssetWriter flushSegment] -flushSegment can be called only if the value of the preferredOutputSegmentInterval "
                           @"property is kCMTimeIndefinite."];
    if (_fstatus != AVAssetWriterStatusWriting)
        [NSException raise:NSInternalInconsistencyException format:@"*** -[AVAssetWriter flushSegment] Cannot call method when status is %ld", (long)_fstatus];
    @synchronized(self) {
        NSMutableArray *counts = [NSMutableArray array];
        for (AVAssetWriterInput *input in _finputs)
            [counts addObject:@([input _finchPending])];
        [self _finchCut:counts last:NO];
    }
}

/* The samples up to here go out: into the file, or to the delegate. last: there won't be more, and a file will have a whole movie. */
- (BOOL)_finchCut:(NSArray<NSNumber *> *)counts last:(BOOL)last
{
    size_t all = 0;
    for (NSNumber *n in counts)
        all += n.unsignedLongValue;
    if (!all) {
        _cuts += _furl && _cuts; /* (an interval with nothing in it) */
        _segmentAt++;
        return YES;
    }
    BOOL first = !_cuts;
    [self _finchNumberTracks];
    if (!_furl && first) {
        _earliest = kCMTimeZero;
        for (AVAssetWriterInput *input in _finputs)
            if ([input _finchHasSamples] && ![_fprofile isEqualToString:AVFileTypeProfileMPEG4CMAFCompliant])
                _earliest = CMTimeMinimum(_earliest, [input _finchStart]);
        NSMutableData *brands = [NSMutableData data], *start = [NSMutableData data];
        w32(brands, 'iso5'), w32(brands, 1), w32(brands, 'isom'), w32(brands, 'iso5'), w32(brands, 'hlsf');
        if ([_fprofile isEqualToString:AVFileTypeProfileMPEG4CMAFCompliant])
            w32(brands, 'cmfc');
        [start appendData:box('ftyp', brands)];
        [start appendData:[self _finchMovieSoFar:YES]];
        if (_fstatus == AVAssetWriterStatusFailed)
            return NO;
        [self _finchDeliver:start type:AVAssetSegmentTypeInitialization report:nil];
    }
    /* the inputs' chunks, one after another by when they start */
    NSMutableArray<AVFFragmentTrack *> *parts = [NSMutableArray array];
    NSMutableArray<AVAssetWriterInput *> *inputs = [NSMutableArray array];
    NSMutableArray<NSArray *> *chunks = [NSMutableArray array];
    for (NSUInteger k = 0; k < _finputs.count; k++) {
        if (!counts[k].unsignedLongValue)
            continue;
        AVAssetWriterInput *input = _finputs[k];
        AVFFragmentTrack *part = [AVFFragmentTrack new];
        for (NSArray *chunk in [input _finchTake:counts[k].unsignedLongValue part:part sessionEnd:last ? _fend : kCMTimeInvalid])
            [chunks addObject:[chunk arrayByAddingObject:@(parts.count)]];
        part->trackID = [self _finchTrackIDOf:input].unsignedIntValue;
        [parts addObject:part];
        [inputs addObject:input];
    }
    [chunks sortWithOptions:NSSortStable usingComparator:^(NSArray *a, NSArray *b) {
        return (NSComparisonResult)CMTimeCompare([a[0] CMTimeValue], [b[0] CMTimeValue]);
    }];
    if (_furl) {
        if (!first) {
            NSMutableData *h = [NSMutableData data];
            w32(h, 8), w32(h, 'wide');
            fwrite(h.bytes, 1, 8, _ffile);
            h.length = 0;
            w32(h, 8), w32(h, 'mdat');
            fwrite(h.bytes, 1, 8, _ffile);
            _fmdatStart = _fat + 8;
            _fat += 16;
        }
        for (NSArray *chunk in chunks) {
            uint64_t at = 0;
            if (![self _finchWriteBytes:[chunk[1] bytes] length:[chunk[1] length] offset:&at])
                return NO;
            NSUInteger part = [chunk[3] unsignedIntegerValue];
            [inputs[part] _finchPutChunkOf:parts[part] from:[chunk[2] unsignedLongValue] at:at];
        }
        [self _finchCloseMediaDataAt:_fmdatStart];
        NSData *header;
        if (first) {
            header = [self _finchMovieSoFar:YES];
        } else {
            for (NSUInteger k = 0; k < parts.count; k++) {
                parts[k]->defaults = [inputs[k] _finchDefaults];
                [self _finchShift:parts[k] by:self._finchQuickTime ? 0 : [inputs[k] _finchShift]];
            }
            header = AVFFragmentForFile((uint32_t)(_fsequence + _cuts - 1), parts, self._finchQuickTime);
        }
        uint64_t at = 0;
        if (_fstatus == AVAssetWriterStatusFailed || ![self _finchWriteBytes:header.bytes length:header.length offset:&at])
            return NO;
        fflush(_ffile);
    } else {
        for (AVFFragmentTrack *part in parts)
            if ([part->mediaType isEqualToString:AVMediaTypeVideo] && !((const AVFWrittenSample *)part->samples.bytes)->sync) {
                [self _finchFailWithError:[NSError errorWithDomain:AVFoundationErrorDomain code:AVErrorSegmentStartedWithNonSyncSample userInfo:@{
                    NSLocalizedDescriptionKey : @"File writing Stopped",
                    NSLocalizedFailureReasonErrorKey : @"Segment is not allowed to start with a non-sync sample.",
                    NSDebugDescriptionErrorKey : @"Media writing - segment is not allowed to star with a non-sync sample.",
                    NSUnderlyingErrorKey : [NSError errorWithDomain:NSOSStatusErrorDomain code:-17543 userInfo:nil]
                }]];
                return NO;
            }
        NSMutableData *data = [NSMutableData data];
        for (NSArray *chunk in chunks) {
            NSUInteger part = [chunk[3] unsignedIntegerValue];
            [inputs[part] _finchPutChunkOf:parts[part] from:[chunk[2] unsignedLongValue] at:data.length];
            [data appendData:chunk[1]];
        }
        BOOL cmaf = [_fprofile isEqualToString:AVFileTypeProfileMPEG4CMAFCompliant];
        for (AVFFragmentTrack *part in parts) {
            CMTime start = CMTimeSubtract(CMTimeMake(part->start, part->timescale), _earliest);
            if (cmaf) {
                /* (the first picture of the movie is decoded when it's shown; sound has an edit that takes its start away) */
                AVAssetWriterInput *input = inputs[[parts indexOfObject:part]];
                int64_t ahead = part->audio ? [input _finchFirstOffset] : [input _finchFirstPictureOffset];
                if (!part->audio)
                    [self _finchShift:part by:-ahead];
                start = CMTimeAdd(start, CMTimeMake(ahead, part->timescale));
            }
            part->start = MAX(CMTimeConvertScale(start, part->timescale, kCMTimeRoundingMethod_RoundHalfAwayFromZero).value, 0);
        }
        NSMutableData *segment = [AVFFragmentForSegment((uint32_t)(_fsequence + _cuts), parts, _fcombinable) mutableCopy];
        AVAssetSegmentReport *report = AVFSegmentReport(parts, segment.length + 8);
        [segment appendData:box('mdat', data)];
        [self _finchDeliver:segment type:AVAssetSegmentTypeSeparable report:report];
        for (AVAssetWriterInput *input in inputs) {
            [input _finchForgetSamples];
        }
    }
    _cuts++;
    _segmentAt++;
    return YES;
}

/* (as the movie's own table has them) */
- (void)_finchShift:(AVFFragmentTrack *)part by:(int64_t)shift
{
    AVFWrittenSample *s = ((NSMutableData *)part->samples).mutableBytes;
    for (size_t i = 0; i < part->samples.length / sizeof *s; i++)
        s[i].pts += shift;
}

- (void)_finchDeliver:(NSData *)data type:(AVAssetSegmentType)type report:(AVAssetSegmentReport *)report
{
    dispatch_async(_deliveries, ^{
        id<AVAssetWriterDelegate> delegate = self->_fdelegate;
        if ([delegate respondsToSelector:@selector(assetWriter:didOutputSegmentData:segmentType:segmentReport:)])
            [delegate assetWriter:self didOutputSegmentData:data segmentType:type segmentReport:report];
        else if ([delegate respondsToSelector:@selector(assetWriter:didOutputSegmentData:segmentType:)])
            [delegate assetWriter:self didOutputSegmentData:data segmentType:type];
    });
}

- (void)finishWritingWithCompletionHandler:(void (^)(void))handler
{
    void (^done)(void) = [handler copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        if (self->_fstatus == AVAssetWriterStatusWriting)
            [self _finchFinish];
        if (done)
            done();
    });
}

- (BOOL)finishWriting
{
    if (_fstatus == AVAssetWriterStatusWriting)
        [self _finchFinish];
    return _fstatus == AVAssetWriterStatusCompleted;
}

- (void)cancelWriting
{
    if (_ffile) {
        fclose(_ffile);
        _ffile = NULL;
        [[NSFileManager defaultManager] removeItemAtURL:_furl error:NULL];
    }
    [self willChangeValueForKey:@"status"];
    _fstatus = AVAssetWriterStatusCancelled;
    [self didChangeValueForKey:@"status"];
}

@end
