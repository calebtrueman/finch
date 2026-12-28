/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * AVAssetWriter, AVAssetWriterInput and AVAssetWriterInputPixelBufferAdaptor, writing
 * QuickTime and MPEG-4 files with Finch's own muxer: 'ftyp' ('qt  ', or 'mp42' with
 * 'mp41', 'mp42' and 'isom'), 'wide', 'mdat' as samples arrive, then 'moov' with a
 * track per input (edit list, sample table, the sample description CoreMedia writes)
 * and the metadata ('meta' with 'keys' and 'ilst' for QuickTime metadata, 'udta' text
 * for user data). As Apple's (macOS 26.4, avwriter-test.m):
 *   - Inputs are ready for data once writing has started; the adaptor's pool exists from
 *     then on. Inputs can't be added after starting (NSInternalInconsistencyException).
 *   - A file already at the URL fails startWriting with AVErrorFileAlreadyExists.
 *   - Video is encoded as H.264 (VideoToolbox) or JPEG (ImageIO; AVVideoQualityKey, 0.75
 *     otherwise), at the size the settings ask for; audio as linear PCM, AAC, Apple Lossless or
 *     FLAC by AudioToolbox; inputs without settings write the samples they're given as they are,
 *     and follow the edits and trims an asset reader's stored samples come with.
 *   - The movie's timescale is the largest of its media's, 600 at least (or movieTimeScale);
 *     video media has 600, audio its sample rate. Media starts at its first sample; when that
 *     plays, after an encoder's priming and in the session's time, is the edit list's. A video
 *     sample lasts until the next; the last until the session's end (or as long as the one
 *     before). About a second of a track goes into the file at a time.
 *   - WAVE, AIFF, AIFC and CAF files are AudioToolbox's (AVFSoundOutput.m).
 * HEVC and ProRes have no encoder: settings that ask for them can't be applied. AMR isn't written.
 */
#import "AVFBoxes.h"
#import "AVFInternal.h"
#import "AVFTimeline.h"
#import <AudioToolbox/AudioToolbox.h>
#import <CoreVideo/CoreVideo.h>
#import <ImageIO/ImageIO.h>
#import <VideoToolbox/VideoToolbox.h>

#pragma mark - Inputs

typedef struct {
    uint64_t offset;         /* in the chunk until that is written, then in the file */
    uint32_t size, count;    /* count > 1: a run of frames of the same size (PCM) */
    int64_t pts, dts;        /* media timescale */
    uint32_t duration;       /* per sample; 0: until the next */
    uint32_t chunk;
    uint32_t description;    /* which of the track's, from 0 */
    BOOL sync;
    uint8_t dependency;      /* as in 'sdtp'; 0: not known */
} AVFWrittenSample;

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
@end

@interface AVAssetWriter ()
- (BOOL)_finchWriteBytes:(const void *)bytes length:(size_t)length offset:(uint64_t *)offsetOut;
- (void)_finchFailWithError:(NSError *)error;
- (AVFSoundOutput *)_finchSoundOutputWithFormat:(CMFormatDescriptionRef)format;
- (BOOL)_finchSoundFile;
- (BOOL)_finchQuickTime;
- (int16_t)_finchAlternateGroupForInput:(AVAssetWriterInput *)input;
- (NSDictionary<NSString *, NSArray<NSNumber *> *> *)_finchTrackReferencesForInput:(AVAssetWriterInput *)input
                                                                          trackIDs:(NSDictionary<NSValue *, NSNumber *> *)trackIDs;
@end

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

extern const char *uloc_getISO3Language(const char *locale); /* (ICU's) */

static uint16_t
text_language_code(NSString *tag)
{
    return writer_language_code(tag ? @(uloc_getISO3Language([tag stringByReplacingOccurrencesOfString:@"-" withString:@"_"].UTF8String)) : nil);
}

/* 'meta' for the QuickTime metadata keys; 'udta' text for user data. */
NSArray<NSData *> *
AVFMetadataBoxes(NSArray<AVMetadataItem *> *metadata)
{
    NSMutableArray *out = [NSMutableArray array];
    NSMutableArray *mdta = [NSMutableArray array], *udta = [NSMutableArray array];
    for (AVMetadataItem *m in metadata) {
        if ([m.keySpace isEqualToString:AVMetadataKeySpaceQuickTimeMetadata] && [m.key isKindOfClass:[NSString class]])
            [mdta addObject:m];
        else if ([m.keySpace isEqualToString:AVMetadataKeySpaceQuickTimeUserData])
            [udta addObject:m];
    }
    if (mdta.count) {
        NSData *hdlr = full_box('hdlr', 0, ^(NSMutableData *d) {
            w32(d, 0), w32(d, 'mdta'), w32(d, 0), w32(d, 0), w32(d, 0), w16(d, 0);
        });
        NSData *keys = full_box('keys', 0, ^(NSMutableData *d) {
            w32(d, (uint32_t)mdta.count);
            for (AVMetadataItem *m in mdta) {
                NSData *k = [(NSString *)m.key dataUsingEncoding:NSUTF8StringEncoding];
                w32(d, (uint32_t)(8 + k.length)), w32(d, 'mdta');
                [d appendData:k];
            }
        });
        NSMutableArray *items = [NSMutableArray array];
        [mdta enumerateObjectsUsingBlock:^(AVMetadataItem *m, NSUInteger i, BOOL *stop) {
            NSMutableData *data = [NSMutableData data];
            id v = m.value;
            if ([v isKindOfClass:[NSString class]]) {
                w32(data, 1), w32(data, 0);
                [data appendData:[v dataUsingEncoding:NSUTF8StringEncoding]];
            } else if ([v isKindOfClass:[NSData class]]) {
                w32(data, 0), w32(data, 0);
                [data appendData:v];
            } else if ([v isKindOfClass:[NSNumber class]]) {
                w32(data, 21), w32(data, 0), w32(data, (uint32_t)[v intValue]);
            } else if ([v isKindOfClass:[NSDate class]]) {
                w32(data, 1), w32(data, 0);
                [data appendData:[[[[NSISO8601DateFormatter alloc] init] stringFromDate:v] dataUsingEncoding:NSUTF8StringEncoding]];
            } else {
                return;
            }
            [items addObject:boxes((uint32_t)i + 1, @[ box('data', data) ])];
        }];
        [out addObject:boxes('meta', @[ hdlr, keys, boxes('ilst', items) ])];
    }
    if (udta.count) {
        NSMutableArray *items = [NSMutableArray array];
        for (AVMetadataItem *m in udta) {
            uint32_t code = [m.key isKindOfClass:[NSNumber class]] ? [(NSNumber *)m.key unsignedIntValue] : 0;
            NSString *text = [m.value isKindOfClass:[NSDate class]] ? [[[NSISO8601DateFormatter alloc] init] stringFromDate:(NSDate *)m.value] : m.stringValue;
            if (!code || !text)
                continue;
            NSData *t = [text dataUsingEncoding:NSUTF8StringEncoding];
            NSMutableData *d = [NSMutableData data];
            if (code >> 24 == 0xA9) { /* international text: the length, the language (0x7fff: not said), the text */
                w16(d, (uint32_t)t.length), w16(d, m.extendedLanguageTag ? text_language_code(m.extendedLanguageTag) : 0x7FFF);
                [d appendData:t];
            } else if (code == 'tnam') {
                w32(d, 0), w16(d, text_language_code(m.extendedLanguageTag));
                [d appendData:t];
                w8(d, 0);
            } else {
                [d appendData:t];
            }
            [items addObject:box(code, d)];
        }
        if (items.count)
            [out addObject:boxes('udta', items)];
    }
    return out;
}

@implementation AVAssetWriterInput {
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
    size_t _chunkFirst;
    uint32_t _chunks;
    int64_t _chunkStart;
    int64_t _audioAt;                   /* audio written, media timescale */
    BOOL _stored;                       /* samples come with times of their own */

    NSMutableArray<AVFWrittenEdit *> *_edits;
    int64_t _base, _next;               /* where the piece of stored media being written starts, and where the next can */
    CMTime _pieceTime, _pieceDecodeTime;
    BOOL _newPiece;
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
        _audioOut = _audioMedia = kCMTimeInvalid;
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
- (BOOL)isReadyForMoreMediaData { return _ready && !_finished; }
- (BOOL)expectsMediaDataInRealTime { return _realTime; }
- (void)setExpectsMediaDataInRealTime:(BOOL)flag { _realTime = flag; }
- (CMTimeScale)mediaTimeScale { return _timescale; }
- (void)setMediaTimeScale:(CMTimeScale)mediaTimeScale { _timescale = mediaTimeScale; }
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
- (BOOL)performsMultiPassEncodingIfSupported { return NO; }
- (BOOL)canPerformMultiplePasses { return NO; }
- (BOOL)_finchFinished { return _finished; }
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
    [self didChangeValueForKey:@"readyForMoreMediaData"];
}

- (void)markAsFinished
{
    [self willChangeValueForKey:@"readyForMoreMediaData"];
    _finished = YES;
    [self didChangeValueForKey:@"readyForMoreMediaData"];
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
    if (!settings)
        return YES;
    BOOL phone = [fileType isEqualToString:AVFileType3GPP];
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
    return 600;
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

- (BOOL)_finchWriteChunk
{
    if (!_chunk.length)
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
    int64_t second = [self _finchTimescale];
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
    [_edits addObject:edit];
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
        if (!status)
            status = VTCompressionSessionEncodeFrameWithOutputHandler(_encoder, scaled, pts, kCMTimeInvalid, NULL, NULL,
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
    size_t size = 0;
    const AudioChannelLayout *from = CMAudioFormatDescriptionGetChannelLayout(source, &size);
    NSData *given = _fsettings[AVChannelLayoutKey];
    AudioChannelLayout usual[2] = {{0}, {0}};
    UInt32 counts[2] = {_inFormat.mChannelsPerFrame, channels};
    const AudioChannelLayout *pair[2] = {size ? from : NULL, given.length ? given.bytes : NULL};
    for (int i = 0; i < 2; i++)
        if (!pair[i]) {
            if (counts[i] > 2)
                return; /* (nobody said which channels these are) */
            usual[i].mChannelLayoutTag = counts[i] == 1 ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_Stereo;
            pair[i] = &usual[i];
        }
    UInt32 bytes = counts[0] * counts[1] * 4;
    NSMutableData *mix = [NSMutableData dataWithLength:bytes];
    if (AudioFormatGetProperty(kAudioFormatProperty_MatrixMixMap, sizeof pair, pair, &bytes, mix.mutableBytes))
        return;
    _mix = mix;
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

- (BOOL)_finchAppendStored:(CMSampleBufferRef)sample
{
    CMItemCount n = CMSampleBufferGetNumSamples(sample);
    [self _finchSetWritten:CMSampleBufferGetFormatDescription(sample)];
    NSData *data = bytes_of(sample);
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
                if (!edit || CMTIME_IS_VALID(edit->duration))
                    edit = [self _finchEditAt:pts source:_base];
                else
                    edit->source = _base + [self _finchMediaTime:_pieceTime at:speed] - [self _finchMediaTime:pts at:speed];
                edit->rate = 1;
                _pieceTime = pts;
                _pieceDecodeTime = dts;
            }
            s.pts = _base + [self _finchMediaTime:pts at:speed] - [self _finchMediaTime:_pieceTime at:speed];
            s.dts = _base + [self _finchMediaTime:dts at:speed] - [self _finchMediaTime:_pieceDecodeTime at:speed];
            if (CMTIME_IS_NUMERIC(timing.duration) && timing.duration.value > 0)
                s.duration = (uint32_t)[self _finchMediaTime:timing.duration at:speed];
            _next = MAX(_next, MAX(s.pts, s.dts) + (int64_t)MAX(s.duration, 1u));
        }
        if (!s.size || from + s.size > data.length || ![self _finchWrite:(const uint8_t *)data.bytes + from length:s.size sample:s])
            return s.size ? NO : [self _finchFail:AVFError(AVErrorUnknown, nil)];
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

#pragma mark The track

- (NSData *)_finchSampleTableQuickTime:(BOOL)quickTime durations:(const uint32_t *)durations shift:(int64_t)shift mediaEnd:(int64_t)mediaEnd
{
    const AVFWrittenSample *s = _samples.bytes;
    size_t n = _samples.length / sizeof *s;
    BOOL audio = self._finchAudio;
    /* stsd */
    const AudioStreamBasicDescription *format = NULL;
    NSMutableData *entries = [NSMutableData data];
    uint32_t entryCount = 0;
    BOOL uniform = YES;         /* frames of the same size */
    uint32_t frameSize = 0;
    for (id each in _descriptions) {
        CMFormatDescriptionRef written = (__bridge CMFormatDescriptionRef)each;
        CMBlockBufferRef bb = NULL;
        CMMediaType mt = CMFormatDescriptionGetMediaType(written);
        if (mt == kCMMediaType_Video) {
            uniform = NO;
            CMVideoFormatDescriptionCopyAsBigEndianImageDescriptionBlockBuffer(NULL, written, kCFStringEncodingUTF8,
                                                                              quickTime ? NULL : kCMImageDescriptionFlavor_ISOFamily, &bb);
        } else if (mt == kCMMediaType_Audio) {
            const AudioStreamBasicDescription *a = CMAudioFormatDescriptionGetStreamBasicDescription(written);
            BOOL compressed = a && a->mFormatID != kAudioFormatLinearPCM;
            uint32_t each = a ? a->mBytesPerPacket : 0; /* (none where packets vary) */
            format = format ?: a;
            uniform = uniform && each && (!frameSize || frameSize == each);
            frameSize = each;
            CMAudioFormatDescriptionCopyAsBigEndianSoundDescriptionBlockBuffer(NULL, written,
                                                                              !quickTime   ? kCMSoundDescriptionFlavor_ISOFamily
                                                                              : compressed && !each ? NULL
                                                                                           : kCMSoundDescriptionFlavor_QuickTimeMovieV2,
                                                                              &bb);
        }
        if (!bb && (mt == kCMMediaType_Video || mt == kCMMediaType_Audio))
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
    NSData *stsd = full_box('stsd', 0, ^(NSMutableData *d) {
        w32(d, entryCount);
        [d appendData:entries];
    });
    NSMutableArray *parts = [NSMutableArray arrayWithObject:stsd];
    if (format && format->mFormatID == kAudioFormatMPEG4AAC) {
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
    int64_t least = 0, most = 0;
    for (size_t i = 0; i < n; i++) {
        int64_t offset = s[i].pts + shift - s[i].dts;
        allSync &= s[i].sync;
        reordered |= s[i].pts != s[i].dts;
        dependencies |= s[i].dependency != 0;
        least = MIN(least, offset), most = MAX(most, offset);
    }
    if (reordered) {
        [parts addObject:runs('ctts', ^(size_t i) { return (uint32_t)(int32_t)(s[i].pts + shift - s[i].dts); })];
        if (quickTime)
            [parts addObject:full_box('cslg', 0, ^(NSMutableData *d) {
                w32(d, (uint32_t)-least), w32(d, (uint32_t)(int32_t)least), w32(d, (uint32_t)most), w32(d, 0), w32(d, (uint32_t)mediaEnd);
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
        w32(d, uniform ? s[0].size : 0), w32(d, frames);
        for (size_t i = 0; i < n && !uniform; i++)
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
    BOOL audio = self._finchAudio, video = [_ftype isEqualToString:AVMediaTypeVideo];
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
    /* the edits, in the session */
    NSMutableData *list = [NSMutableData data];
    __block uint32_t entries = 0;
    int64_t (^movieTime)(CMTime) = ^(CMTime t) {
        return CMTimeConvertScale(CMTimeSubtract(t, start), (int32_t)movieTimescale, kCMTimeRoundingMethod_RoundHalfAwayFromZero).value;
    };
    int64_t at = 0, began = 0;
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
        int64_t a = movieTime(from), b = movieTime(to);
        if (b <= a)
            continue;
        if (a > at) {
            w32(list, (uint32_t)(a - at)), w32(list, UINT32_MAX), w32(list, 0x10000);
            entries++;
        }
        CMTime media = CMTimeMake(source, ts);
        if (before && a == at && before->rate == edit->rate && CMTimeCompare(media, ended) == 0) {
            /* the media goes on too: one entry */
            list.length -= 12;
            entries--;
            a = began;
        } else {
            first = (uint32_t)(source + shift);
            rate = (uint32_t)lround(edit->rate * 65536);
        }
        w32(list, (uint32_t)(b - a)), w32(list, first), w32(list, rate);
        entries++;
        before = edit;
        began = a;
        ended = CMTimeAdd(media, edit->rate == 1 ? CMTimeSubtract(to, from) : CMTimeMultiplyByFloat64(CMTimeSubtract(to, from), edit->rate));
        at = b;
    }
    int64_t trackDuration = at;
    *durationOut = trackDuration;
    NSData *stbl = [self _finchSampleTableQuickTime:quickTime durations:durations shift:shift mediaEnd:mediaEnd];
    free(durations);
    uint32_t flags = (quickTime ? 0xE : 0) | (_fenabled ? 1 : 0);
    CMVideoDimensions dim = video && _written ? CMVideoFormatDescriptionGetDimensions(_written) : (CMVideoDimensions){0, 0};
    NSData *tkhd = full_box('tkhd', flags, ^(NSMutableData *d) {
        uint32_t now = (uint32_t)([[NSDate date] timeIntervalSince1970] + 2082844800.0);
        w32(d, now), w32(d, now);
        w32(d, trackID), w32(d, 0);
        w32(d, (uint32_t)trackDuration);
        w32(d, 0), w32(d, 0);
        w16(d, 0), w16(d, (uint16_t)alternateGroup);
        w16(d, (uint32_t)lround(self->_volume * 256)), w16(d, 0);
        matrix(d, self->_transform);
        w32(d, (uint32_t)dim.width << 16), w32(d, (uint32_t)dim.height << 16);
    });
    NSData *elst = full_box('elst', 0, ^(NSMutableData *d) {
        w32(d, entries);
        [d appendData:list];
    });
    NSData *mdhd = full_box('mdhd', 0, ^(NSMutableData *d) {
        uint32_t now = (uint32_t)([[NSDate date] timeIntervalSince1970] + 2082844800.0);
        w32(d, now), w32(d, now);
        w32(d, (uint32_t)ts), w32(d, (uint32_t)mediaDuration);
        w16(d, writer_language_code(self->_language)), w16(d, 0);
    });
    NSData *mediaHeader = !audio ? full_box('vmhd', 1, ^(NSMutableData *d) {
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
        mdhd, hdlr_box(quickTime, 'mhlr', audio ? 'soun' : 'vide', audio ? @"Core Media Audio" : @"Core Media Video"),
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
    [trak addObjectsFromArray:@[ boxes('edts', @[ elst ]), mdia ]];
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
        if (!a[(id)kCVPixelBufferPixelFormatTypeKey])
            a[(id)kCVPixelBufferPixelFormatTypeKey] = @(kCVPixelFormatType_32BGRA);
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

@implementation AVAssetWriter {
    NSURL *_furl;
    AVFileType _ffileType;
    NSMutableArray *_finputs;
    NSMutableArray<AVAssetWriterInputGroup *> *_finputGroups;
    AVAssetWriterStatus _fstatus;
    NSError *_ferror;
    NSArray *_fmetadata;
    CMTime _fstart, _fend, _fmovieFragmentInterval, _foverallDurationHint;
    CMTimeScale _fmovieTimeScale;
    BOOL _foptimize;
    FILE *_ffile;
    uint64_t _fmdatStart, _fat;
    NSURL *_fdirectory;
    AVFSoundOutput *_fsound;
}

+ (instancetype)assetWriterWithURL:(NSURL *)outputURL fileType:(AVFileType)outputFileType error:(NSError **)outError
{
    return [[self alloc] initWithURL:outputURL fileType:outputFileType error:outError];
}

- (instancetype)initWithURL:(NSURL *)outputURL fileType:(AVFileType)outputFileType error:(NSError **)outError
{
    NSArray *types = @[ AVFileTypeQuickTimeMovie, AVFileTypeMPEG4, AVFileTypeAppleM4V, AVFileTypeAppleM4A, AVFileType3GPP,
                        AVFileTypeWAVE, AVFileTypeAIFF, AVFileTypeAIFC, AVFileTypeCoreAudioFormat ];
    if (![types containsObject:outputFileType])
        [NSException raise:NSInvalidArgumentException
                    format:@"*** -[AVAssetWriter initWithURL:fileType:error:] Invalid file type UTI.  Available file types are: %@",
                           [types componentsJoinedByString:@", "]];
    if ((self = [super init])) {
        _furl = [outputURL copy];
        _ffileType = [outputFileType copy];
        _finputs = [NSMutableArray array];
        _finputGroups = [NSMutableArray array];
        _fstart = kCMTimeInvalid;
        _fend = kCMTimeInvalid;
        _fmovieFragmentInterval = kCMTimeInvalid;
        _foverallDurationHint = kCMTimeInvalid;
    }
    return self;
}

- (instancetype)initWithContentType:(UTType *)outputContentType
{
    if ((self = [super init])) {
        _ffileType = [outputContentType.identifier copy];
        _finputs = [NSMutableArray array];
        _finputGroups = [NSMutableArray array];
        _fstart = kCMTimeInvalid;
        _fend = kCMTimeInvalid;
        _fmovieFragmentInterval = kCMTimeInvalid;
        _foverallDurationHint = kCMTimeInvalid;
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
- (void)setMetadata:(NSArray<AVMetadataItem *> *)metadata { _fmetadata = [metadata copy]; }
- (BOOL)shouldOptimizeForNetworkUse { return _foptimize; }
- (void)setShouldOptimizeForNetworkUse:(BOOL)flag { _foptimize = flag; }
- (CMTimeScale)movieTimeScale { return _fmovieTimeScale; }
- (void)setMovieTimeScale:(CMTimeScale)movieTimeScale { _fmovieTimeScale = movieTimeScale; }
- (CMTime)movieFragmentInterval { return _fmovieFragmentInterval; }
- (void)setMovieFragmentInterval:(CMTime)interval { _fmovieFragmentInterval = interval; }
- (CMTime)overallDurationHint { return _foverallDurationHint; }
- (void)setOverallDurationHint:(CMTime)hint { _foverallDurationHint = hint; }
- (NSURL *)directoryForTemporaryFiles { return _fdirectory; }
- (void)setDirectoryForTemporaryFiles:(NSURL *)directory { _fdirectory = [directory copy]; }

- (NSArray<AVMediaType> *)availableMediaTypes
{
    if (self._finchSoundFile)
        return @[ AVMediaTypeAudio ];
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
           [AVAssetWriterInput _finchCanWriteSettings:input.outputSettings mediaType:input.mediaType fileType:_ffileType];
}

- (void)addInput:(AVAssetWriterInput *)input
{
    if (_fstatus != AVAssetWriterStatusUnknown)
        [NSException raise:NSInternalInconsistencyException format:@"*** -[AVAssetWriter addInput:] Cannot call method when status is %ld", (long)_fstatus];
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
    return ![@[ AVFileTypeMPEG4, AVFileTypeAppleM4V, AVFileTypeAppleM4A, AVFileType3GPP ] containsObject:_ffileType];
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

- (BOOL)startWriting
{
    if (_fstatus != AVAssetWriterStatusUnknown)
        [NSException raise:NSInternalInconsistencyException format:@"*** -[AVAssetWriter startWriting] Cannot call method when status is %ld", (long)_fstatus];
    if ([[NSFileManager defaultManager] fileExistsAtPath:_furl.path]) {
        [self _finchFailWithError:AVFError(AVErrorFileAlreadyExists, nil)];
        return NO;
    }
    _ffile = fopen(_furl.fileSystemRepresentation, "w+b");
    if (!_ffile) {
        [self _finchFailWithError:AVFError(AVErrorUnknown, [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil])];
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
            w32(ftyp, 'M4V '), w32(ftyp, 1), w32(ftyp, 'isom'), w32(ftyp, 'M4V '), w32(ftyp, 'mp42');
        else
            w32(ftyp, 'mp42'), w32(ftyp, 1), w32(ftyp, 'isom'), w32(ftyp, 'mp41'), w32(ftyp, 'mp42');
    }
    [head appendData:box('ftyp', ftyp)];
    w32(head, 8), w32(head, 'wide');
    _fmdatStart = head.length;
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

- (void)_finchFinish
{
    for (AVAssetWriterInput *input in _finputs)
        if (![input _finchFlush]) {
            [self _finchFailWithError:AVFError(AVErrorUnknown, nil)];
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
    BOOL qt = [self _finchQuickTime];
    uint32_t movieTimescale = 600;
    for (AVAssetWriterInput *input in _finputs)
        if ([input _finchHasSamples])
            movieTimescale = MAX(movieTimescale, (uint32_t)[input _finchTimescale]);
    if (_fmovieTimeScale)
        movieTimescale = (uint32_t)_fmovieTimeScale;
    NSMutableArray *traks = [NSMutableArray array];
    int64_t movieDuration = 0;
    NSMutableDictionary<NSValue *, NSNumber *> *trackIDs = [NSMutableDictionary dictionary];
    uint32_t nextTrackID = 1;
    for (AVAssetWriterInput *input in _finputs)
        if ([input _finchHasSamples])
            trackIDs[[NSValue valueWithNonretainedObject:input]] = @(nextTrackID++);
    for (AVAssetWriterInput *i in _finputs) {
        NSNumber *number = trackIDs[[NSValue valueWithNonretainedObject:i]];
        if (!number)
            continue;
        int64_t d = 0;
        NSDictionary *references = [self _finchTrackReferencesForInput:i trackIDs:trackIDs];
        NSData *t = [i _finchTrackWithID:number.unsignedIntValue alternateGroup:[self _finchAlternateGroupForInput:i]
            movieTimescale:movieTimescale sessionStart:_fstart sessionEnd:_fend quickTime:qt
            trackReferences:references duration:&d];
        if (t) {
            [traks addObject:t];
            movieDuration = MAX(movieDuration, d);
        }
    }
    if (_fstatus == AVAssetWriterStatusFailed) { /* (a format this type of file has no description for) */
        fclose(_ffile);
        _ffile = NULL;
        return;
    }
    uint32_t trackID = nextTrackID;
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
    [moovParts addObjectsFromArray:AVFMetadataBoxes([self metadata])];
    NSData *moov = boxes('moov', moovParts);
    uint64_t mdatSize = _fat - _fmdatStart;
    fwrite(moov.bytes, 1, moov.length, _ffile);
    if (mdatSize > UINT32_MAX) {
        /* (the 'wide' before 'mdat' becomes its 64-bit size) */
        fseeko(_ffile, (off_t)_fmdatStart - 8, SEEK_SET);
        NSMutableData *h = [NSMutableData data];
        w32(h, 1), w32(h, 'mdat'), w64(h, mdatSize + 8);
        fwrite(h.bytes, 1, h.length, _ffile);
    } else {
        fseeko(_ffile, (off_t)_fmdatStart, SEEK_SET);
        NSMutableData *h = [NSMutableData data];
        w32(h, (uint32_t)mdatSize);
        fwrite(h.bytes, 1, h.length, _ffile);
    }
    fclose(_ffile);
    _ffile = NULL;
    [self willChangeValueForKey:@"status"];
    _fstatus = AVAssetWriterStatusCompleted;
    [self didChangeValueForKey:@"status"];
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

- (void)flushSegment {}

@end
