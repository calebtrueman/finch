/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Sound files that aren't movies (WAVE, AIFF, CAF, NeXT/Sun, MPEG layers 1 to 3, ADTS, FLAC and
 * whatever else AudioToolbox opens) as an asset of one track, whose samples are the packets where
 * they lie in the file. As on macOS the file's extension chooses this reader, and the bytes say
 * which kind it is.
 *
 * Streams of packets that tell nothing of their length (MPEG, ADTS, FLAC by its extension) are only
 * exact when asked for with AVURLAssetPreferPreciseDurationAndTimingKey: else the duration is all of
 * their packets', which Finch counts and macOS may guess from the first ones.
 *
 * Metadata: ID3 tags, FLAC's comments, and else what AudioToolbox says of the file.
 */
#import "AVFMovie.h"
#import "AVFInternal.h"
#include "../AudioToolbox/ID3Names.h"
#include <AudioToolbox/AudioToolbox.h>

/* (AudioToolbox's, for this) */
extern AudioStreamPacketDescription *FinchAudioFileCopyPackets(AudioFileID file, SInt64 *count);
extern CFDataRef FinchAudioFileCopyOggComments(AudioFileID file, SInt64 *soundAt);

enum { OggType = 'Oggf' };

AVFSample
AVFSampleAt(const AVFTrack *t, size_t i)
{
    if (t->samples)
        return t->samples[i];
    const AVFRun *r = &t->run;
    size_t chunk = i / r->perChunk, first = chunk * r->perChunk, count = MIN((size_t)r->perChunk, t->sampleCount - first);
    return (AVFSample){.offset = r->offset + (uint64_t)i * r->size, .size = r->size, .duration = r->duration, .decodeTime = (int64_t)i * r->duration,
                       .chunkOffset = r->offset + (uint64_t)first * r->size, .chunkLength = (uint64_t)count * r->size,
                       .chunkIndex = (uint32_t)chunk + 1, .chunkSampleIndex = (uint32_t)(i - first), .chunkSampleCount = (uint32_t)count,
                       .chunkHasUniformSampleSizes = true, .sync = true};
}

BOOL
AVFIsSoundFileExtension(NSString *extension)
{
    return [@[ @"wav", @"aif", @"aiff", @"aifc", @"caf", @"au", @"w64", @"aa", @"mp1", @"mp2", @"mp3", @"mpa", @"aac", @"adts", @"ac3", @"ec3", @"eac3",
               @"flac", @"amr", @"awb", @"loas", @"latm", @"ogg", @"oga", @"opus" ] containsObject:extension.lowercaseString];
}

/* (the data outlives the file that reads it) */
static OSStatus
read_data(void *data, SInt64 position, UInt32 count, void *buffer, UInt32 *got)
{
    NSData *d = (__bridge NSData *)data;
    *got = position < 0 || (UInt64)position >= d.length ? 0 : (UInt32)MIN((UInt64)count, d.length - (UInt64)position);
    if (*got)
        memcpy(buffer, (const char *)d.bytes + position, *got);
    return noErr;
}

static SInt64
size_of_data(void *data)
{
    return (SInt64)((__bridge NSData *)data).length;
}

/* Extensions whose files are exact as they are. */
static BOOL
exact_extension(NSString *extension)
{
    return [@[ @"wav", @"aif", @"aiff", @"aifc", @"caf", @"au", @"w64", @"aa" ] containsObject:extension.lowercaseString];
}

#pragma mark - Metadata

static AVFMetadataEntry *
entry_of(NSString *space, NSString *key, id value)
{
    AVFMetadataEntry *e = [AVFMetadataEntry new];
    e->keySpace = space;
    e->key = key;
    e->value = value;
    return e;
}

static uint32_t
be32(const uint8_t *p)
{
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}

static uint32_t
sevens(const uint8_t *p)
{
    return (uint32_t)(p[0] & 127) << 21 | (uint32_t)(p[1] & 127) << 14 | (uint32_t)(p[2] & 127) << 7 | (p[3] & 127);
}

/* A string in one of ID3's encodings, up to its zero (or the end); *p goes on after it. */
static NSString *
id3_text(int encoding, const uint8_t **p, const uint8_t *end)
{
    const uint8_t *start = *p, *at = start;
    BOOL wide = encoding == 1 || encoding == 2;
    if (wide) {
        while (at + 1 < end && (at[0] || at[1]))
            at += 2;
        *p = MIN(at + 2, end);
    } else {
        while (at < end && *at)
            at++;
        *p = MIN(at + 1, end);
    }
    BOOL marked = at - start >= 2 && ((start[0] == 0xfe && start[1] == 0xff) || (start[0] == 0xff && start[1] == 0xfe));
    NSStringEncoding e = encoding == 0 ? NSISOLatin1StringEncoding : encoding == 1 ? (marked ? NSUTF16StringEncoding : NSUTF16LittleEndianStringEncoding)
                       : encoding == 2 ? NSUTF16BigEndianStringEncoding : NSUTF8StringEncoding;
    return [[NSString alloc] initWithBytes:start length:(NSUInteger)(at - start) encoding:e] ?: @"";
}

static NSString *
picture_kind(uint8_t kind)
{
    return @(finch_id3_pictures[kind < sizeof finch_id3_pictures / sizeof *finch_id3_pictures ? kind : 0]);
}

/* "(17)" and "(17)Mine" are numbers in ID3's list of genres; other names in brackets are none (nil). */
static NSString *
genre(NSString *text)
{
    const char *p = text.UTF8String;
    if (!p || *p != '(')
        return text;
    while (*p == '(')
        p++;
    unsigned long number = isdigit((unsigned char)*p) ? strtoul(p, NULL, 10) : ULONG_MAX;
    return number < sizeof finch_id3_genres / sizeof *finch_id3_genres ? @(finch_id3_genres[number]) : nil;
}

/* The zeros that keep a tag from looking like sound are taken out: 0xFF 0 is 0xFF. */
static NSData *
synchronised(const uint8_t *p, size_t n)
{
    NSMutableData *out = [NSMutableData dataWithLength:n];
    uint8_t *o = out.mutableBytes;
    size_t k = 0;
    for (size_t i = 0; i < n; i++) {
        o[k++] = p[i];
        if (p[i] == 0xff && i + 1 < n && !p[i + 1])
            i++;
    }
    out.length = k;
    return out;
}

/* Version 1's 128 bytes. */
static void
read_old_id3(const uint8_t *b, NSMutableArray<AVFMetadataEntry *> *out)
{
    static const struct {
        const char *key;
        uint8_t at, size;
    } parts[] = {{"TIT2", 3, 30}, {"TPE1", 33, 30}, {"TALB", 63, 30}, {"TYER", 93, 4}, {"COMM", 97, 30}};
    for (size_t i = 0; i < sizeof parts / sizeof *parts; i++) {
        size_t n = 0;
        while (n < parts[i].size && b[parts[i].at + n])
            n++;
        while (n && b[parts[i].at + n - 1] == ' ')
            n--;
        if (!n)
            continue;
        AVFMetadataEntry *e = entry_of(AVMetadataKeySpaceID3, @(parts[i].key),
                                       [[NSString alloc] initWithBytes:b + parts[i].at length:n encoding:NSISOLatin1StringEncoding]);
        if (parts[i].at == 97) {
            e->extra = @{AVMetadataExtraAttributeInfoKey : @""};
            e->language = @"en";
        }
        [out addObject:e];
    }
    if (b[127] < sizeof finch_id3_genres / sizeof *finch_id3_genres)
        [out addObject:entry_of(AVMetadataKeySpaceID3, @"TCON", @(finch_id3_genres[b[127]]))];
    if (!b[125] && b[126])
        [out addObject:entry_of(AVMetadataKeySpaceID3, @"TRCK", [NSString stringWithFormat:@"%d", b[126]])];
}

/* A frame's name, in version 2.2 of three letters. */
static BOOL
is(const char *key, const char *name)
{
    static const char *const olds[][2] = {{"TXXX", "TXX"}, {"WXXX", "WXX"}, {"TCON", "TCO"}, {"COMM", "COM"}, {"USLT", "ULT"}, {"APIC", "PIC"}, {"GEOB", "GEO"}};
    for (size_t i = 0; !key[3] && i < sizeof olds / sizeof *olds; i++)
        if (!strcmp(name, olds[i][0]))
            name = olds[i][1];
    return !strcmp(key, name);
}

/* An ID3v2 tag's frames: texts, comments and lyrics, links and pictures; others as their bytes. */
static BOOL
read_id3(NSData *data, NSMutableArray<AVFMetadataEntry *> *out)
{
    const uint8_t *b = data.bytes;
    if (data.length == 128 && !memcmp(b, "TAG", 3)) {
        read_old_id3(b, out);
        return YES;
    }
    if (data.length < 10 || memcmp(b, "ID3", 3) || b[3] < 2)
        return NO;
    int version = b[3] > 4 ? 3 : b[3];
    const uint8_t *p = b + 10, *end = p + MIN(sevens(b + 6), data.length - 10);
    NSData *whole = nil;
    if (b[5] & 0x80 && version < 4) {
        whole = synchronised(p, (size_t)(end - p));
        p = whole.bytes;
        end = p + whole.length;
    }
    if (version > 2 && b[5] & 0x40 && end - p >= 4)
        p += MIN((size_t)(end - p), version == 3 ? be32(p) + 4 : sevens(p));
    size_t head = version == 2 ? 6 : 10;
    while ((size_t)(end - p) > head && *p) {
        char key[5] = {0};
        memcpy(key, p, version == 2 ? 3 : 4);
        size_t size = version == 2 ? (size_t)p[3] << 16 | (size_t)p[4] << 8 | p[5] : version == 3 ? be32(p + 4) : sevens(p + 4);
        uint8_t flags = version == 2 ? 0 : p[9];
        p += head;
        if (size > (size_t)(end - p))
            break;
        const uint8_t *f = p, *stop = p + size;
        p = stop;
        if (!size || (version > 2 && flags & (version == 3 ? 0xC0 : 0x0C))) /* (compressed or encrypted) */
            continue;
        if (version > 2 && flags & (version == 3 ? 0x20 : 0x40) && f < stop) /* (its group) */
            f++;
        if (version == 4 && flags & 1 && stop - f > 4)
            f += 4;
        NSData *part = nil;
        if (version == 4 && (flags & 2 || b[5] & 0x80)) {
            part = synchronised(f, (size_t)(stop - f));
            f = part.bytes;
            stop = f + part.length;
        }
        if (f >= stop)
            continue;
        NSString *name = [[NSString alloc] initWithCString:key encoding:NSISOLatin1StringEncoding];
        AVFMetadataEntry *e = entry_of(AVMetadataKeySpaceID3, name, nil);
        int encoding = *f;
        if (is(key, "TXXX") || is(key, "WXXX")) {
            f++;
            e->extra = @{AVMetadataExtraAttributeInfoKey : id3_text(encoding, &f, stop)};
            e->value = id3_text(key[0] == 'W' ? 0 : encoding, &f, stop);
        } else if (key[0] == 'T') {
            f++;
            NSString *text = id3_text(encoding, &f, stop);
            e->value = is(key, "TCON") && encoding != 1 && encoding != 2 ? genre(text) : text;
        } else if (key[0] == 'W') {
            e->value = id3_text(0, &f, stop);
        } else if ((is(key, "COMM") || is(key, "USLT")) && stop - f > 4) {
            char language[4] = {(char)f[1], (char)f[2], (char)f[3], 0};
            f += 4;
            e->extra = @{AVMetadataExtraAttributeInfoKey : id3_text(encoding, &f, stop)};
            e->value = id3_text(encoding, &f, stop);
            NSString *code = [[NSString alloc] initWithCString:language encoding:NSASCIIStringEncoding];
            e->language = code.length == 3 && ![code isEqualToString:@"XXX"] ? [NSLocale canonicalLanguageIdentifierFromString:code] : nil;
        } else if (is(key, "APIC")) {
            f++;
            NSString *kind;
            if (version == 2) {
                kind = [[NSString alloc] initWithBytes:f length:(NSUInteger)MIN(3, stop - f) encoding:NSISOLatin1StringEncoding];
                f = MIN(f + 3, stop);
            } else {
                kind = id3_text(0, &f, stop);
            }
            if (f >= stop)
                continue;
            NSString *role = picture_kind(*f++), *info = id3_text(encoding, &f, stop);
            e->value = [NSData dataWithBytes:f length:(NSUInteger)(stop - f)];
            NSString *form = kind.lowercaseString;
            e->dataType = (__bridge NSString *)([form hasSuffix:@"png"]   ? kCMMetadataBaseDataType_PNG
                                                : [form hasSuffix:@"gif"] ? kCMMetadataBaseDataType_GIF
                                                                          : kCMMetadataBaseDataType_JPEG);
            e->extra = @{@"dataType" : kind, @"dataTypeNamespace" : @"org.iana.media-type", AVMetadataExtraAttributeInfoKey : info, @"pictureType" : role};
        } else if (is(key, "GEOB")) {
            f++;
            NSString *kind = id3_text(0, &f, stop), *file = id3_text(encoding, &f, stop), *info = id3_text(encoding, &f, stop);
            if (f >= stop)
                continue;
            e->value = [NSData dataWithBytes:f length:(NSUInteger)(stop - f)];
            e->extra = @{@"dataType" : kind, @"dataTypeNamespace" : @"org.iana.media-type", AVMetadataExtraAttributeInfoKey : info, @"name" : file};
        } else if (!strcmp(key, "PRIV")) {
            NSString *owner = id3_text(0, &f, stop);
            e->value = [NSData dataWithBytes:f length:(NSUInteger)(stop - f)];
            e->extra = @{AVMetadataExtraAttributeInfoKey : owner};
        } else {
            e->value = [NSData dataWithBytes:f length:(NSUInteger)(stop - f)];
        }
        if (e->value)
            [out addObject:e];
    }
    return YES;
}

static uint32_t
le32(const uint8_t *p)
{
    return (uint32_t)p[3] << 24 | (uint32_t)p[2] << 16 | (uint32_t)p[1] << 8 | p[0];
}

/* The comments of FLAC and Ogg files: who wrote the file, then "NAME=value". */
static void
read_comments(const uint8_t *p, const uint8_t *stop, NSMutableArray<AVFMetadataEntry *> *out)
{
    NSUInteger count = 0;
    for (NSUInteger i = 0; stop - p >= 4 && i <= count; i++) {
        uint32_t length = le32(p);
        p += 4;
        if (length > (size_t)(stop - p))
            return;
        NSString *text = [[NSString alloc] initWithBytes:p length:length encoding:NSUTF8StringEncoding];
        p += length;
        NSRange equals = [text rangeOfString:@"="];
        if (!i) {
            if (text)
                [out addObject:entry_of(@"vorb", @"VENDOR", text)];
            if (stop - p < 4)
                return;
            count = le32(p);
            p += 4;
        } else if (text && equals.location != NSNotFound) {
            [out addObject:entry_of(@"vorb", [text substringToIndex:equals.location].uppercaseString, [text substringFromIndex:NSMaxRange(equals)])];
        }
    }
}

/* FLAC's block of them. */
static void
read_flac_comments(NSData *data, NSMutableArray<AVFMetadataEntry *> *out)
{
    const uint8_t *p = data.bytes, *end = p + data.length;
    if (data.length < 8 || memcmp(p, "fLaC", 4))
        return;
    p += 4;
    while (end - p >= 4) {
        uint32_t head = be32(p), size = head & 0xFFFFFF;
        p += 4;
        if (size > (size_t)(end - p))
            return;
        if ((head >> 24 & 127) == 4) {
            read_comments(p, p + size, out);
            return;
        }
        p += size;
        if (head >> 31)
            return;
    }
}

/* What AudioToolbox says of a file. */
static void
read_info(AudioFileID file, NSMutableArray<AVFMetadataEntry *> *out)
{
    CFDictionaryRef found = NULL;
    UInt32 size = sizeof found;
    if (AudioFileGetProperty(file, kAudioFilePropertyInfoDictionary, &size, &found) != noErr || !found)
        return;
    NSDictionary *all = CFBridgingRelease(found);
    for (NSString *key in [all.allKeys sortedArrayUsingSelector:@selector(compare:)])
        [out addObject:entry_of(@"caaf", [@"info-" stringByAppendingString:key], all[key])];
}

#pragma mark - The file

@implementation AVFMovie (SoundFile)

+ (instancetype)movieWithSoundFile:(NSData *)data URL:(NSURL *)url precise:(BOOL)precise error:(NSError **)error
{
    return [self movieWithSoundFile:data URL:url extension:url.pathExtension precise:precise error:error];
}

+ (instancetype)movieWithSoundFile:(NSData *)data URL:(NSURL *)url extension:(NSString *)extension precise:(BOOL)precise error:(NSError **)error
{
    AudioFileID file = NULL;
    OSStatus status = url.isFileURL ? AudioFileOpenURL((__bridge CFURLRef)url, kAudioFileReadPermission, 0, &file)
                                    : AudioFileOpenWithCallbacks((__bridge void *)data, read_data, NULL, size_of_data, NULL, 0, &file);
    AudioStreamBasicDescription format = {0};
    UInt32 size = sizeof format;
    if (status == noErr)
        status = AudioFileGetProperty(file, kAudioFilePropertyDataFormat, &size, &format);
    if (status != noErr || format.mSampleRate < 1 || format.mSampleRate > INT32_MAX ||
        (!format.mFramesPerPacket && format.mFormatID != kAudioFormatOpus && format.mFormatID != 'vorb')) {
        if (file)
            AudioFileClose(file);
        /* (nothing of a kind that is searched for in the bytes; or nothing at all) */
        if ((status == kAudioFileUnsupportedFileTypeError || status == kAudioFileUnspecifiedError) && (data.length < 12 || !exact_extension(extension)))
            status = -12873;
        if (error)
            *error = [NSError errorWithDomain:NSOSStatusErrorDomain code:status ?: -12848 userInfo:nil];
        return nil;
    }
    AVFMovie *m = [AVFMovie new];
    m->data = data;
    m->soundFile = YES;
    m->precise = precise || exact_extension(extension);
    m->rate = 1;
    m->volume = 1;
    m->matrix = CGAffineTransformIdentity;
    m->tracks = [NSMutableArray array];
    m->userData = [NSMutableArray array];
    m->metadata = [NSMutableArray array];
    m->timescale = (uint32_t)format.mSampleRate;

    AVFTrack *t = [AVFTrack new];
    t->trackID = 1;
    t->handler = 'soun';
    t->flags = 1;
    t->volume = 1;
    t->matrix = CGAffineTransformIdentity;
    t->selfContained = YES;
    t->formatDescriptions = [NSMutableArray array];
    t->storedDescriptions = [NSMutableArray array];
    t->files = [NSMutableArray array];
    t->userData = [NSMutableArray array];
    t->metadata = [NSMutableArray array];
    t->trackAssociationTypes = [NSMutableArray array];
    t->trackReferences = [NSMutableDictionary dictionary];
    t->url = url;
    t->timescale = m->timescale;

    AudioFileTypeID type = 0;
    size = sizeof type;
    AudioFileGetProperty(file, kAudioFilePropertyFileFormat, &size, &type);
    UInt32 cookieSize = 0, layoutSize = 0, writable;
    NSMutableData *cookie = nil, *layout = nil;
    if (AudioFileGetPropertyInfo(file, kAudioFilePropertyMagicCookieData, &cookieSize, &writable) == noErr && cookieSize) {
        cookie = [NSMutableData dataWithLength:cookieSize];
        if (AudioFileGetProperty(file, kAudioFilePropertyMagicCookieData, &cookieSize, cookie.mutableBytes) != noErr)
            cookie = nil;
    }
    if (AudioFileGetPropertyInfo(file, kAudioFilePropertyChannelLayout, &layoutSize, &writable) == noErr && layoutSize) {
        layout = [NSMutableData dataWithLength:MAX(layoutSize, sizeof(AudioChannelLayout))];
        if (AudioFileGetProperty(file, kAudioFilePropertyChannelLayout, &layoutSize, layout.mutableBytes) != noErr)
            layout = nil;
        else if ((type == kAudioFileAAC_ADTSType || (type == kAudioFileFLACType && layoutSize < sizeof(AudioChannelLayout))) && !m->precise)
            layout = nil;
        else if (type == kAudioFileCAFType && ((const AudioChannelLayout *)layout.bytes)->mChannelLayoutTag != kAudioChannelLayoutTag_UseChannelDescriptions)
            layoutSize = MIN(layoutSize, (UInt32)offsetof(AudioChannelLayout, mChannelDescriptions));
    }
    CMAudioFormatDescriptionRef description = NULL;
    CMAudioFormatDescriptionCreate(NULL, &format, layout ? layoutSize : 0, layout.bytes, cookie.length, cookie.bytes, NULL, &description);
    if (description)
        [t->formatDescriptions addObject:CFBridgingRelease(description)];
    [t->storedDescriptions addObject:NSNull.null];

    /* where the packets are */
    SInt64 count = 0, start = 0;
    size = sizeof start;
    AudioFileGetProperty(file, kAudioFilePropertyDataOffset, &size, &start);
    SInt64 soundAt = 0;
    NSData *comments = CFBridgingRelease(FinchAudioFileCopyOggComments(file, &soundAt));
    if (type == OggType) { /* (packets go on from page to page: they are read from the sound's bytes, put together) */
        UInt64 bytes = 0;
        size = sizeof bytes;
        AudioFileGetProperty(file, kAudioFilePropertyAudioDataByteCount, &size, &bytes);
        NSMutableData *sound = [NSMutableData dataWithLength:bytes];
        for (UInt64 at = 0; at < bytes;) {
            UInt32 n = (UInt32)MIN(bytes - at, 1u << 30);
            if (AudioFileReadBytes(file, false, (SInt64)at, &n, (uint8_t *)sound.mutableBytes + at) != noErr || !n)
                break;
            at += n;
        }
        m->data = sound;
        t->url = nil;
    }
    AudioStreamPacketDescription *packets = FinchAudioFileCopyPackets(file, &count);
    if (packets) {
        t->samples = calloc((size_t)count, sizeof *t->samples);
        int64_t time = 0;
        for (SInt64 i = 0; i < count; i++) {
            UInt32 frames = packets[i].mVariableFramesInPacket ?: format.mFramesPerPacket;
            uint64_t at = (uint64_t)packets[i].mStartOffset;
            t->samples[i] = (AVFSample){.offset = at, .size = packets[i].mDataByteSize, .duration = frames, .decodeTime = time, .chunkOffset = at,
                                        .chunkLength = packets[i].mDataByteSize, .chunkIndex = (uint32_t)i + 1, .chunkSampleCount = 1,
                                        .chunkHasUniformSampleSizes = true, .sync = true};
            time += frames;
        }
        t->mediaDuration = (uint64_t)time;
        free(packets);
    } else if (count > 0) {
        t->run = (AVFRun){.offset = (uint64_t)start, .size = format.mBytesPerPacket, .duration = format.mFramesPerPacket,
                          .perChunk = MAX(1u, (uint32_t)(format.mSampleRate / 2 / format.mFramesPerPacket))};
        t->mediaDuration = (uint64_t)count * format.mFramesPerPacket;
    }
    t->sampleCount = (size_t)MAX(count, 0);

    /* what of them is the sound */
    AudioFilePacketTableInfo valid = {0};
    size = sizeof valid;
    BOOL said = AudioFileGetProperty(file, kAudioFilePropertyPacketTableInfo, &size, &valid) == noErr && valid.mNumberValidFrames > 0;
    BOOL mpeg = type == kAudioFileMP1Type || type == kAudioFileMP2Type || type == kAudioFileMP3Type;
    if (mpeg && said && !m->precise && t->mediaDuration) { /* (its first frame tells the size of the stream) */
        uint64_t bytes = 0;
        for (size_t i = 0; i < t->sampleCount; i++)
            bytes += t->samples[i].size;
        t->dataRate = (float)((double)bytes * 8 * t->timescale / (double)t->mediaDuration);
    }
    if (mpeg)
        said = NO; /* (LAME's note of the priming isn't heeded) */
    int64_t priming = 0, frames = (int64_t)t->mediaDuration;
    if (type == OggType && said && !m->precise) {
        t->validStart = MAX(valid.mPrimingFrames, 0);
        t->validFrames = MIN(valid.mNumberValidFrames, frames - t->validStart);
        if (format.mFramesPerPacket)
            frames = t->validFrames;
    } else if (said && m->precise) {
        priming = MAX(valid.mPrimingFrames, 0);
        frames = MIN(valid.mNumberValidFrames, frames - priming);
    } else if (type == kAudioFileAAC_ADTSType && frames > 2112) {
        priming = 2112; /* (as Apple's encoder delays its sound) */
        frames -= priming;
    }
    t->soundFile = YES;
    t->endsEmpty = said && m->precise;
    t->readsWhole = !m->precise;
    m->duration = m->precise ? (uint64_t)frames : t->mediaDuration;
    if (type == OggType && !m->precise && !format.mFramesPerPacket) {
        /* guessed: as many packets as fit in the file, as big and as long as they are on average */
        double each = t->sampleCount ? (double)m->data.length / (double)t->sampleCount : 0, seconds = 0;
        if (each > 0)
            seconds = (double)t->mediaDuration / (double)t->sampleCount / t->timescale * floor((double)(data.length - (uint64_t)soundAt) / each);
        m->duration = (uint64_t)(seconds * t->timescale);
        frames = (int64_t)m->duration;
    }
    t->duration = (uint64_t)frames;
    t->edits = calloc(1, sizeof *t->edits);
    t->edits[0] = (AVFEdit){frames, priming, 1};
    t->editCount = frames > 0;
    [m->tracks addObject:t];

    if (type == OggType) {
        read_comments(comments.bytes, (const uint8_t *)comments.bytes + comments.length, m->metadata);
    } else if (type == kAudioFileFLACType) {
        read_flac_comments(data, m->metadata);
    } else {
        SInt64 tagAt = -1;
        size = sizeof tagAt;
        if (AudioFileGetProperty(file, kAudioFilePropertyID3TagOffset, &size, &tagAt) == noErr && tagAt >= 0 && (uint64_t)tagAt < data.length)
            m->tagged = read_id3([data subdataWithRange:NSMakeRange((NSUInteger)tagAt, data.length - (NSUInteger)tagAt)], m->metadata);
        if (!m->tagged && m->precise)
            read_info(file, m->metadata);
    }
    AudioFileClose(file);
    return m;
}

@end
