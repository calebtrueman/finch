/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-avstreamparser-test: AVStreamDataParser, which WebKit's MediaSource gives what a page loads. Movies in
 * fragments made here (H.264, AAC, Opus, FLAC) go in whole, in pieces and out of order; what the parser tells its
 * delegate, and when, is compared with macOS. The samples' bytes are made up.
 */
#import <AVFoundation/AVFoundation.h>
#include <CommonCrypto/CommonDigest.h>
#import "../AVFoundation/AVFBoxes.h"

@interface AVStreamDataParser : NSObject
+ (NSArray<NSString *> *)audiovisualMIMETypes;
+ (BOOL)canParseExtendedMIMEType:(NSString *)type;
+ (NSString *)outputMIMECodecParameterForInputMIMECodecParameter:(NSString *)codecs;
- (void)setDelegate:(id)delegate;
- (id)delegate;
- (AVAsset *)asset;
- (NSInteger)status;
- (NSError *)error;
- (void)appendStreamData:(NSData *)data;
- (void)appendStreamData:(NSData *)data withFlags:(NSUInteger)flags;
- (void)setShouldProvideMediaData:(BOOL)provide forTrackID:(CMPersistentTrackID)track;
- (BOOL)shouldProvideMediaDataForTrackID:(CMPersistentTrackID)track;
- (void)providePendingMediaData;
@end

static void
say_time(const char *name, CMTime t)
{
    if (CMTIME_IS_NUMERIC(t))
        printf(" %s %lld/%d", name, t.value, t.timescale);
    else
        printf(" %s %s", name, CMTIME_IS_INDEFINITE(t) ? "indefinite" : CMTIME_IS_INVALID(t) ? "-" : "infinite");
}

static NSString *
plain(CFTypeRef v)
{
    if (!v)
        return @"-";
    if (CFGetTypeID(v) == CFDictionaryGetTypeID() || CFGetTypeID(v) == CFBooleanGetTypeID() || CFGetTypeID(v) == CFNumberGetTypeID() || CFGetTypeID(v) == CFStringGetTypeID()) {
        if (CFGetTypeID(v) != CFDictionaryGetTypeID())
            return [(__bridge id)v description];
        NSDictionary *d = (__bridge NSDictionary *)v;
        NSMutableArray *parts = [NSMutableArray array];
        for (NSString *k in [d.allKeys sortedArrayUsingSelector:@selector(compare:)])
            [parts addObject:[NSString stringWithFormat:@"%@=%@", k, plain((__bridge CFTypeRef)d[k])]];
        return [parts componentsJoinedByString:@","];
    }
    return [NSString stringWithFormat:@"(%@)", (__bridge_transfer NSString *)CFCopyTypeIDDescription(CFGetTypeID(v))];
}

static unsigned
sum(const void *p, size_t n)
{
    uint8_t h[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(p, (CC_LONG)n, h);
    return (unsigned)h[0] << 16 | (unsigned)h[1] << 8 | h[2];
}

static BOOL show_sets;

static void
show_sample(CMSampleBufferRef s)
{
    CMItemCount n = CMSampleBufferGetNumSamples(s);
    printf("%ld", (long)n);
    say_time("pts", CMSampleBufferGetPresentationTimeStamp(s));
    say_time("dts", CMSampleBufferGetDecodeTimeStamp(s));
    say_time("for", CMSampleBufferGetDuration(s));
    say_time("out", CMSampleBufferGetOutputPresentationTimeStamp(s));
    CMBlockBufferRef b = CMSampleBufferGetDataBuffer(s);
    NSMutableData *d = [NSMutableData dataWithLength:b ? CMBlockBufferGetDataLength(b) : 0];
    if (b)
        CMBlockBufferCopyDataBytes(b, 0, d.length, d.mutableBytes);
    printf(" %zu %06x", d.length, sum(d.bytes, d.length));
    CMFormatDescriptionRef f = CMSampleBufferGetFormatDescription(s);
    FourCharCode c = f ? CMFormatDescriptionGetMediaSubType(f) : 0;
    printf(" %c%c%c%c ready %d", c >> 24, c >> 16, c >> 8, c, CMSampleBufferDataIsReady(s));
    CMItemCount times = 0, sizes = 0;
    CMSampleBufferGetSampleTimingInfoArray(s, 0, NULL, &times);
    CMSampleBufferGetSampleSizeArray(s, 0, NULL, &sizes);
    printf(" timings %ld sizes %ld", (long)times, (long)sizes);
    if (show_sets) {
        CMVideoDimensions size = CMVideoFormatDescriptionGetDimensions(f);
        size_t count = 0;
        int length = 0;
        OSStatus e = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(f, 0, NULL, NULL, &count, &length);
        printf(" %dx%d sets %zu of %d %d", size.width, size.height, count, length, e);
        for (size_t i = 0; i < count; i++) {
            const uint8_t *set;
            size_t n;
            if (!CMVideoFormatDescriptionGetH264ParameterSetAtIndex(f, i, &set, &n, NULL, NULL))
                printf(" %zu/%06x", n, sum(set, n));
        }
    }
    CFArrayRef each = CMSampleBufferGetSampleAttachmentsArray(s, false);
    for (CFIndex i = 0; each && i < MIN(CFArrayGetCount(each), 2); i++)
        printf(" [%s]", plain(CFArrayGetValueAtIndex(each, i)).UTF8String);
    for (CMAttachmentMode m = 0; m < 2; m++) {
        NSDictionary *all = (__bridge_transfer NSDictionary *)CMCopyDictionaryOfAttachments(NULL, s, m);
        if (all.count)
            printf(" %s{%s}", m ? "goes on" : "stays", plain((__bridge CFTypeRef)all).UTF8String);
    }
    printf("\n");
}

@interface Listener : NSObject {
@public
    BOOL quiet;
    int samples;
}
@end

@implementation Listener
- (void)streamDataParser:(AVStreamDataParser *)parser didParseStreamDataAsAsset:(AVAsset *)asset withDiscontinuity:(BOOL)discontinuity
{
    printf("    asset %d status %ld same %d", discontinuity, (long)parser.status, asset == parser.asset);
    say_time("duration", asset.duration);
    say_time("hint", asset.overallDurationHint);
    printf("\n");
    for (AVAssetTrack *t in asset.tracks) {
        printf("      track %d %s enabled %d scale %d %gx%g \"%s\" \"%s\" asset %d provides %d formats %lu", t.trackID, t.mediaType.UTF8String, t.enabled,
               t.naturalTimeScale, t.naturalSize.width, t.naturalSize.height, t.languageCode.UTF8String ?: "-", t.extendedLanguageTag.UTF8String ?: "-", t.asset == asset,
               [parser shouldProvideMediaDataForTrackID:t.trackID], (unsigned long)t.formatDescriptions.count);
        for (id f in t.formatDescriptions) {
            FourCharCode c = CMFormatDescriptionGetMediaSubType((__bridge CMFormatDescriptionRef)f);
            printf(" %c%c%c%c", c >> 24, c >> 16, c >> 8, c);
        }
        say_time("from", t.timeRange.start);
        say_time("for", t.timeRange.duration);
        printf("\n");
    }
}
- (void)streamDataParser:(AVStreamDataParser *)parser didFailToParseStreamDataWithError:(NSError *)error
{
    printf("    failed: %s %ld status %ld error %d\n", error.domain.UTF8String, (long)error.code, (long)parser.status, parser.error == error);
}
- (void)streamDataParser:(AVStreamDataParser *)parser didProvideMediaData:(CMSampleBufferRef)s forTrackID:(CMPersistentTrackID)track mediaType:(NSString *)type flags:(NSUInteger)flags
{
    samples++;
    if (quiet)
        return;
    printf("    %d %s %lu: ", track, type.UTF8String, (unsigned long)flags);
    show_sample(s);
}
- (void)streamDataParser:(AVStreamDataParser *)parser didReachEndOfTrackWithTrackID:(CMPersistentTrackID)track mediaType:(NSString *)type
{
    printf("    end of %d %s\n", track, type.UTF8String);
}
@end

#pragma mark Movies

static CMFormatDescriptionRef
video_format(void)
{
    static const uint8_t sps[] = {0x67, 0x42, 0xc0, 0x0a, 0xda, 0x11, 0x10, 0x01, 0x10, 0x00, 0x00, 0x03, 0x00, 0x10, 0x00, 0x00, 0x03, 0x03, 0xc8, 0xf1, 0x22, 0x6a},
                         pps[] = {0x68, 0xce, 0x0f, 0xc8};
    static CMFormatDescriptionRef f;
    if (!f)
        CMVideoFormatDescriptionCreateFromH264ParameterSets(NULL, 2, (const uint8_t *const[]){sps, pps}, (const size_t[]){sizeof sps, sizeof pps}, 4, &f);
    return f;
}

/* Parameter sets to go before the key pictures of 'avc3': as they are above, or for pictures of 320x176. */
static NSData *before_keys;

static NSData *
in_stream(int which)
{
    CMFormatDescriptionRef f = video_format();
    if (which == 2) {
        static const uint8_t sps[] = {0x27, 0x42, 0x00, 0x0d, 0xab, 0x40, 0xa0, 0xbc, 0x80},
                             pps[] = {0x28, 0xce, 0x3c, 0x80};
        CMVideoFormatDescriptionCreateFromH264ParameterSets(NULL, 2, (const uint8_t *const[]){sps, pps}, (const size_t[]){sizeof sps, sizeof pps}, 4, &f);
    }
    NSMutableData *d = [NSMutableData data];
    for (size_t i = 0; i < 2; i++) {
        const uint8_t *set;
        size_t n;
        CMVideoFormatDescriptionGetH264ParameterSetAtIndex(f, i, &set, &n, NULL, NULL);
        w32(d, (uint32_t)n);
        [d appendBytes:set length:n];
    }
    return d;
}

typedef struct {
    uint32_t track, handler, scale, codec; /* codec: 'avc1', 'mp4a', 'Opus', 'fLaC'; 'he 1' and 'he 2' are High Efficiency 'mp4a' */
    int64_t starts;                        /* where its edit starts; -1: it has none; -1000: an empty edit of a second first */
    uint32_t duration;
} Track;

static NSData *
sample_entry(uint32_t codec)
{
    NSMutableData *d = [NSMutableData data];
    if (codec == 'avc1' || codec == 'avc3' || codec == 'no 3') { /* ('no 3': 'avc3' without sets in its description) */
        CMBlockBufferRef b = NULL;
        CMVideoFormatDescriptionCopyAsBigEndianImageDescriptionBlockBuffer(NULL, video_format(), kCFStringEncodingMacRoman, kCMImageDescriptionFlavor_ISOFamily, &b);
        d.length = CMBlockBufferGetDataLength(b);
        CMBlockBufferCopyDataBytes(b, 0, d.length, d.mutableBytes);
        CFRelease(b);
        if (codec != 'avc1')
            memcpy((char *)d.mutableBytes + 4, "avc3", 4);
        if (codec == 'no 3') {
            static const uint8_t none[] = {0, 0, 0, 15, 'a', 'v', 'c', 'C', 1, 0x42, 0xc0, 0x0a, 0xff, 0xe0, 0};
            [d replaceBytesInRange:NSMakeRange(86, d.length - 86) withBytes:none length:sizeof none];
            uint32_t size = CFSwapInt32HostToBig((uint32_t)d.length);
            memcpy(d.mutableBytes, &size, 4);
        }
        return d;
    }
    BOOL he = codec == 'he 1' || codec == 'he 2';
    uint32_t rate = codec == 'mp4a' || he ? 44100 : 48000;
    w32(d, 0), w16(d, 0), w16(d, 1), w32(d, 0), w32(d, 0), w16(d, 2), w16(d, 16), w32(d, 0), w32(d, rate << 16);
    if (codec == 'mp4a')
        [d appendData:full_box('esds', 0, ^(NSMutableData *e) {
            static const uint8_t es[] = {0x03, 0x19, 0, 0, 0, 0x04, 0x11, 0x40, 0x15, 0, 0, 0, 0, 1, 0xf4, 0, 0, 1, 0xf4, 0, 0x05, 0x02, 0x12, 0x10, 0x06, 0x01, 0x02};
            [e appendBytes:es length:sizeof es];
        })];
    else if (he)
        [d appendData:full_box('esds', 0, ^(NSMutableData *e) {
            uint8_t es[] = {0x03, 0x1b, 0, 0, 0, 0x04, 0x13, 0x40, 0x15, 0, 0, 0, 0, 1, 0xf4, 0, 0, 1, 0xf4, 0, 0x05, 0x04, 0x2b, 0x92, 0x08, 0x00, 0x06, 0x01, 0x02};
            if (codec == 'he 2') /* (one channel at 22050 Hz makes two at 44100) */
                es[22] = 0xeb, es[23] = 0x8a;
            [e appendBytes:es length:sizeof es];
        })];
    else if (codec == 'Opus') {
        NSMutableData *o = [NSMutableData data];
        w8(o, 0), w8(o, 2), w16(o, 312), w32(o, 48000), w16(o, 0), w8(o, 0);
        [d appendData:box('dOps', o)];
    } else
        [d appendData:full_box('dfLa', 0, ^(NSMutableData *e) {
            static const uint8_t info[] = {0x80, 0, 0, 34, 0x10, 0, 0x10, 0, 0, 0, 0, 0, 0, 0, 0x0b, 0xb8, 0x02, 0xf0};
            [e appendBytes:info length:sizeof info];
            e.length += 20;
        })];
    return box(he ? 'mp4a' : codec, d);
}

static NSData *
track_box(Track t)
{
    BOOL video = t.handler == 'vide';
    NSData *none = [NSData data];
    NSData *tkhd = full_box('tkhd', 3, ^(NSMutableData *d) {
        w32(d, 0), w32(d, 0), w32(d, t.track), w32(d, 0), w32(d, 0), w32(d, 0), w32(d, 0), w16(d, 0), w16(d, 0), w16(d, video ? 0 : 0x100), w16(d, 0);
        matrix(d, CGAffineTransformIdentity);
        w32(d, video ? 16 << 16 : 0), w32(d, video ? 16 << 16 : 0);
    });
    NSData *edts = t.starts == -1 ? none : boxes('edts', @[ full_box('elst', 0, ^(NSMutableData *d) {
        w32(d, t.starts < 0 ? 2 : 1);
        if (t.starts < 0)
            w32(d, 1000), w32(d, 0xFFFFFFFF), w32(d, 0x10000);
        w32(d, 0), w32(d, t.starts < 0 ? 0 : (uint32_t)t.starts), w32(d, 0x10000);
    }) ]);
    NSData *mdhd = full_box('mdhd', 0, ^(NSMutableData *d) { w32(d, 0), w32(d, 0), w32(d, t.scale), w32(d, 0), w16(d, writer_language_code(video ? @"und" : @"eng")), w16(d, 0); });
    NSData *dref = full_box('dref', 0, ^(NSMutableData *d) { w32(d, 1), [d appendData:full_box('url ', 1, ^(NSMutableData *u) {})]; });
    NSData *header = video ? full_box('vmhd', 1, ^(NSMutableData *d) { w32(d, 0), w32(d, 0); }) : full_box('smhd', 0, ^(NSMutableData *d) { w32(d, 0); });
    NSData *stbl = boxes('stbl', @[ full_box('stsd', 0, ^(NSMutableData *d) { w32(d, 1), [d appendData:sample_entry(t.codec)]; }), full_box('stts', 0, ^(NSMutableData *d) { w32(d, 0); }),
                                    full_box('stsc', 0, ^(NSMutableData *d) { w32(d, 0); }), full_box('stsz', 0, ^(NSMutableData *d) { w32(d, 0), w32(d, 0); }),
                                    full_box('stco', 0, ^(NSMutableData *d) { w32(d, 0); }) ]);
    return boxes('trak', @[ tkhd, edts, boxes('mdia', @[ mdhd, hdlr_box(NO, 0, t.handler, @"x"), boxes('minf', @[ header, boxes('dinf', @[ dref ]), stbl ]) ]) ]);
}

static NSData *
start(const Track *t, int n, uint32_t lasts, BOOL fragments)
{
    NSMutableData *ftyp = [NSMutableData data], *out = [NSMutableData data];
    w32(ftyp, 'iso5'), w32(ftyp, 0x200), w32(ftyp, 'iso5'), w32(ftyp, 'iso6'), w32(ftyp, 'mp41');
    [out appendData:box('ftyp', ftyp)];
    NSMutableArray *inside = [NSMutableArray arrayWithObject:full_box('mvhd', 0, ^(NSMutableData *d) {
        w32(d, 0), w32(d, 0), w32(d, 1000), w32(d, 0), w32(d, 0x10000), w16(d, 0x100), w16(d, 0), w32(d, 0), w32(d, 0);
        matrix(d, CGAffineTransformIdentity);
        d.length += 24;
        w32(d, 9);
    })];
    NSMutableArray *extends = [NSMutableArray array];
    if (lasts)
        [extends addObject:full_box('mehd', 0, ^(NSMutableData *d) { w32(d, lasts); })];
    for (int i = 0; i < n; i++) {
        [inside addObject:track_box(t[i])];
        [extends addObject:full_box('trex', 0, ^(NSMutableData *d) { w32(d, t[i].track), w32(d, 1), w32(d, t[i].duration), w32(d, 0), w32(d, 0); })];
    }
    if (fragments)
        [inside addObject:boxes('mvex', extends)];
    [out appendData:boxes('moov', inside)];
    return out;
}

enum { NoTime = 1, Moved = 2, Whole = 4, BaseOffset = 8, NoFlags = 16, SizeOfAll = 32, TwoRuns = 64 };

/* A fragment: count samples of each track, the first at a time (in thousandths). Pictures: every fourth is one of its own. */
static NSData *
fragment(const Track *t, int n, uint32_t sequence, uint32_t at, int count, int how)
{
    NSMutableData *media = [NSMutableData data];
    NSMutableArray *offsets = [NSMutableArray array], *sizes = [NSMutableArray array];
    for (int i = 0; i < n; i++) {
        [offsets addObject:@(media.length)];
        NSMutableArray *mine = [NSMutableArray array];
        for (int k = 0; k < count; k++) {
            uint32_t size = how & SizeOfAll ? 50 : 30 + (uint32_t)((k * 17 + (int)at + i) % 23);
            NSData *sets = k % 4 ? nil : before_keys;
            [mine addObject:@(size + sets.length)];
            [media appendData:sets ?: NSData.data];
            w32(media, size - 4);
            w8(media, k % 4 ? 0x41 : 0x65);
            for (uint32_t b = 5; b < size; b++)
                w8(media, b * 7 + (uint32_t)k * 13 + at);
        }
        [sizes addObject:mine];
    }
    NSData *(^moof)(uint32_t) = ^(uint32_t head) {
        NSMutableArray *inside = [NSMutableArray arrayWithObject:full_box('mfhd', 0, ^(NSMutableData *d) { w32(d, sequence); })];
        for (int i = 0; i < n; i++) {
            BOOL video = t[i].handler == 'vide';
            NSData *tfhd = full_box('tfhd', how & BaseOffset ? 1 : how & SizeOfAll ? 0x20010 : 0x20000, ^(NSMutableData *d) {
                w32(d, t[i].track);
                if (how & BaseOffset)
                    w64(d, 0);
                else if (how & SizeOfAll)
                    w32(d, 50);
            });
            uint64_t when = (uint64_t)at * t[i].scale / 1000;
            NSData *tfdt = how & NoTime ? [NSData data] : full_box('tfdt', i ? 0 : 0x1000000, ^(NSMutableData *d) { i ? w32(d, (uint32_t)when) : w64(d, when); });
            uint32_t flags = 1 | (how & SizeOfAll ? 0 : 0x200) | (video && !(how & NoFlags) ? 0x400 : 0) | (video && how & Moved ? 0x800 : 0);
            int cut = how & TwoRuns ? count / 2 : count;
            NSData *(^trun)(int, int) = ^(int from, int to) { return full_box('trun', 0x1000000 | (from ? flags & ~1u : flags), ^(NSMutableData *d) {
                w32(d, (uint32_t)(to - from));
                if (!from)
                    w32(d, head + [offsets[i] unsignedIntValue]);
                for (int k = from; k < to; k++) {
                    static const int moved[] = {0, 1, -1, 0};
                    if (flags & 0x200)
                        w32(d, [sizes[i][k] unsignedIntValue]);
                    if (flags & 0x400)
                        w32(d, k % 4 ? 0x1010000 : 0x2000000);
                    if (flags & 0x800)
                        w32(d, (uint32_t)(moved[k & 3] * (int)t[i].duration));
                }
            }); };
            [inside addObject:boxes('traf', @[ tfhd, tfdt, trun(0, cut), cut < count ? trun(cut, count) : [NSData data] ])];
        }
        return boxes('moof', inside);
    };
    NSMutableData *out = [NSMutableData dataWithData:moof((uint32_t)moof(0).length + 8)];
    [out appendData:box('mdat', media)];
    return out;
}

static const Track video = {1, 'vide', 600, 'avc1', -1, 20}, sound = {2, 'soun', 44100, 'mp4a', -1, 1024}, opus = {3, 'soun', 48000, 'Opus', -1, 960},
                   flac = {4, 'soun', 48000, 'fLaC', -1, 4096}, he1 = {2, 'soun', 44100, 'he 1', -1, 2048}, he2 = {2, 'soun', 44100, 'he 2', -1, 2048}, edited = {1, 'vide', 600, 'avc1', 40, 20},
                   late = {1, 'vide', 600, 'avc1', -1000, 20}, in1 = {1, 'vide', 600, 'avc3', -1, 20}, in2 = {1, 'vide', 600, 'no 3', -1, 20}, primed = {2, 'soun', 44100, 'mp4a', 1024, 1024}, primed2 = {2, 'soun', 44100, 'mp4a', 2112, 1024}, zero = {1, 'vide', 600, 'avc1', 0, 20};

static void
attempt(const char *name, void (^body)(AVStreamDataParser *, Listener *))
{
    @autoreleasepool {
        printf("%s\n", name);
        AVStreamDataParser *p = [AVStreamDataParser new];
        Listener *l = [Listener new];
        [p setDelegate:l];
        @try {
            body(p, l);
        } @catch (NSException *e) {
            printf("    %s: %s\n", e.name.UTF8String, e.reason.UTF8String);
        }
        printf("  samples %d status %ld error %ld\n", l->samples, (long)p.status, (long)p.error.code);
        [p setDelegate:nil];
    }
}

static void
give(AVStreamDataParser *p, const char *what, NSData *d)
{
    printf("  %s\n", what);
    [p appendStreamData:d];
}

static NSData *
joined(NSArray<NSData *> *parts)
{
    NSMutableData *d = [NSMutableData data];
    for (NSData *p in parts)
        [d appendData:p];
    return d;
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        printf("%s\n", [NSBundle bundleForClass:AVAsset.class].bundlePath.UTF8String);
        const char *only = argc > 1 ? argv[1] : NULL;
        const Track both[] = {video, sound};
        const Track *t = both;
        NSData *head = start(t, 2, 5000, YES), *one = fragment(t, 2, 1, 0, 8, 0), *two = fragment(t, 2, 2, 267, 8, 0), *far = fragment(t, 2, 9, 60000, 4, 0);
#define ATTEMPT(name) if (!only || !strcmp(only, name)) attempt(name, ^(AVStreamDataParser *p, Listener *l)
        ATTEMPT("nothing") {
            printf("  asset %d delegate %d provides %d\n", p.asset != nil, p.delegate == (id)l, [p shouldProvideMediaDataForTrackID:1]);
            [p appendStreamData:[NSData data]];
            [p providePendingMediaData];
        });
        ATTEMPT("two tracks") { give(p, "head", head), give(p, "one", one), give(p, "two", two); [p providePendingMediaData]; });
        ATTEMPT("head alone, then its asset") { give(p, "head", head); printf("  asset %s\n", p.asset ? "yes" : "no"); });
        ATTEMPT("all at once") { give(p, "all", joined(@[ head, one, two ])); });
        ATTEMPT("byte by byte") {
            NSData *all = joined(@[ head, one ]);
            for (NSUInteger i = 0; i < all.length; i++) {
                int before = l->samples;
                [p appendStreamData:[all subdataWithRange:NSMakeRange(i, 1)]];
                if (l->samples != before)
                    printf("    (byte %lu of %lu)\n", (unsigned long)i + 1, (unsigned long)all.length);
            }
        });
        ATTEMPT("half a fragment, then the rest") {
            give(p, "head", head);
            give(p, "half", [one subdataWithRange:NSMakeRange(0, one.length / 2)]);
            [p providePendingMediaData];
            give(p, "rest", [one subdataWithRange:NSMakeRange(one.length / 2, one.length - one.length / 2)]);
        });
        ATTEMPT("later, then earlier") { give(p, "head", head), give(p, "far", far), give(p, "two", two), give(p, "one", one); });
        ATTEMPT("half a fragment, then another after a break") {
            give(p, "head", head);
            give(p, "half", [one subdataWithRange:NSMakeRange(0, one.length / 2)]);
            printf("  far\n");
            [p appendStreamData:far withFlags:1];
            give(p, "two", two);
        });
        ATTEMPT("a new head after a break") {
            give(p, "head", head), give(p, "one", one);
            printf("  head\n");
            [p appendStreamData:head withFlags:1];
            give(p, "far", far);
        });
        ATTEMPT("a new head, no break") { give(p, "head", head), give(p, "one", one), give(p, "head", head), give(p, "two", two); });
        ATTEMPT("a fragment without a head") { give(p, "one", one); give(p, "head", head); });
        ATTEMPT("not a movie") { give(p, "text", [@"this is not a movie at all, but some text that is longer than a box" dataUsingEncoding:NSUTF8StringEncoding]); give(p, "head", head); });
        ATTEMPT("rubbish between") { give(p, "head", head); give(p, "text", [@"this is not a movie at all, but some text that is longer" dataUsingEncoding:NSUTF8StringEncoding]); give(p, "one", one); });
        ATTEMPT("other boxes between") {
            NSData *styp = [one subdataWithRange:NSMakeRange(0, 0)];
            NSMutableData *kind = [NSMutableData data];
            w32(kind, 'msdh'), w32(kind, 0), w32(kind, 'msdh');
            styp = box('styp', kind);
            NSData *sidx = full_box('sidx', 0, ^(NSMutableData *d) { w32(d, 1), w32(d, 600), w32(d, 0), w32(d, 0), w16(d, 0), w16(d, 1), w32(d, (uint32_t)one.length), w32(d, 160), w32(d, 0x90000000); });
            NSData *emsg = box('emsg', [@"\0\0\0\0urn:x\0\0" dataUsingEncoding:NSUTF8StringEncoding]);
            give(p, "head", head), give(p, "one", joined(@[ styp, sidx, emsg, box('free', [NSMutableData dataWithLength:9]), one ]));
        });
        ATTEMPT("a movie without fragments") { give(p, "head", start(t, 2, 0, NO)); give(p, "one", one); });
        ATTEMPT("one track not wanted") {
            give(p, "head", head);
            [p setShouldProvideMediaData:NO forTrackID:2];
            printf("  provides %d %d\n", [p shouldProvideMediaDataForTrackID:1], [p shouldProvideMediaDataForTrackID:2]);
            give(p, "one", one);
            [p setShouldProvideMediaData:YES forTrackID:2];
            give(p, "two", two);
        });
        ATTEMPT("no times of their own") { give(p, "head", head), give(p, "one", fragment(t, 2, 1, 0, 4, NoTime)), give(p, "two", fragment(t, 2, 2, 0, 4, NoTime)); });
        ATTEMPT("pictures shown out of order") { give(p, "head", start(&video, 1, 0, YES)), give(p, "one", fragment(&video, 1, 1, 100, 8, Moved)); });
        ATTEMPT("samples that say nothing") { give(p, "head", start(&video, 1, 0, YES)), give(p, "one", fragment(&video, 1, 1, 100, 4, NoFlags | SizeOfAll)); });
        ATTEMPT("an edit that starts later") { give(p, "head", start(&edited, 1, 0, YES)), give(p, "one", fragment(&edited, 1, 1, 0, 4, Moved)); });
        ATTEMPT("an edit from the start") { give(p, "head", start(&zero, 1, 0, YES)), give(p, "one", fragment(&zero, 1, 1, 0, 3, Moved)); });
        ATTEMPT("nothing for a second") { give(p, "head", start(&late, 1, 0, YES)), give(p, "one", fragment(&late, 1, 1, 0, 3, 0)); });
        ATTEMPT("AAC from its second packet") { give(p, "head", start(&primed, 1, 0, YES)), give(p, "one", fragment(&primed, 1, 1, 0, 5, 0)); });
        ATTEMPT("AAC from inside its third") { give(p, "head", start(&primed2, 1, 0, YES)), give(p, "one", fragment(&primed2, 1, 1, 0, 5, 0)); });
        ATTEMPT("two runs") { give(p, "head", head), give(p, "one", fragment(t, 2, 1, 0, 6, TwoRuns)); });
        ATTEMPT("two long runs") { give(p, "head", start(&sound, 1, 0, YES)), give(p, "one", fragment(&sound, 1, 1, 0, 80, TwoRuns)); });
        ATTEMPT("half of a run of sound") {
            NSData *d = fragment(&sound, 1, 1, 0, 60, 0);
            give(p, "head", start(&sound, 1, 0, YES));
            give(p, "most", [d subdataWithRange:NSMakeRange(0, d.length - 300)]);
            [p providePendingMediaData];
            give(p, "rest", [d subdataWithRange:NSMakeRange(d.length - 300, 300)]);
        });
        ATTEMPT("little by little") {
            for (NSNumber *n in @[ @3, @5, @4, @12, @500 ]) {
                static NSUInteger from;
                [p appendStreamData:[head subdataWithRange:NSMakeRange(from, n.unsignedIntegerValue)]];
                from += n.unsignedIntegerValue;
                printf("  %lu: status %ld\n", (unsigned long)from, (long)p.status);
            }
        });
        ATTEMPT("not a movie, then one after a break") {
            give(p, "text", [@"this is not a movie at all, but some text that is longer than a box" dataUsingEncoding:NSUTF8StringEncoding]);
            [p appendStreamData:joined(@[ head, two ]) withFlags:1];
        });
        ATTEMPT("a head without a kind") { give(p, "moov", [head subdataWithRange:NSMakeRange(28, head.length - 28)]), give(p, "two", two); });
        ATTEMPT("a head after a segment's kind") {
            NSMutableData *kind = [NSMutableData data];
            w32(kind, 'msdh'), w32(kind, 0), w32(kind, 'msdh');
            give(p, "all", joined(@[ box('styp', kind), head, two ]));
        });
        ATTEMPT("free room first") { give(p, "all", joined(@[ box('free', [NSMutableData dataWithLength:20]), head, two ])); });
        show_sets = YES;
        for (int bare = 0; bare < 2; bare++) {
            const Track *t = bare ? &in2 : &in1;
            ATTEMPT(bare ? "sets only among the samples" : "sets among the samples too") {
                give(p, "head", start(t, 1, 0, YES));
                before_keys = in_stream(1);
                give(p, "one", fragment(t, 1, 1, 0, 6, 0));
                before_keys = in_stream(2);
                give(p, "other pictures", fragment(t, 1, 2, 200, 5, 0));
                before_keys = nil;
                give(p, "without", fragment(t, 1, 3, 400, 2, 0));
            });
            ATTEMPT("the first without sets") { give(p, "head", start(t, 1, 0, YES)), give(p, "one", fragment(t, 1, 1, 0, 3, 0)); });
        }
        ATTEMPT("sets among samples that aren't said to have them") {
            before_keys = in_stream(2);
            give(p, "head", start(&video, 1, 0, YES)), give(p, "one", fragment(&video, 1, 1, 0, 2, 0));
            before_keys = nil;
        });
        show_sets = NO;
        ATTEMPT("AAC alone") { give(p, "head", start(&sound, 1, 0, YES)), give(p, "one", fragment(&sound, 1, 1, 0, 100, 0)), give(p, "two", fragment(&sound, 1, 2, 2322, 3, SizeOfAll)); });
        ATTEMPT("High Efficiency") { give(p, "head", start(&he1, 1, 0, YES)), give(p, "one", fragment(&he1, 1, 1, 0, 50, 0)), give(p, "two", fragment(&he1, 1, 2, 1161, 3, SizeOfAll)); });
        ATTEMPT("High Efficiency, version 2") { give(p, "head", start(&he2, 1, 0, YES)), give(p, "one", fragment(&he2, 1, 1, 0, 50, 0)), give(p, "two", fragment(&he2, 1, 2, 1161, 3, SizeOfAll)); });
        ATTEMPT("Opus") { give(p, "head", start(&opus, 1, 0, YES)), give(p, "one", fragment(&opus, 1, 1, 0, 60, 0)), give(p, "two", fragment(&opus, 1, 2, 1200, 5, 0)); });
        ATTEMPT("FLAC") { give(p, "head", start(&flac, 1, 0, YES)), give(p, "one", fragment(&flac, 1, 1, 0, 6, 0)), give(p, "two", fragment(&flac, 1, 2, 512, 5, 0)); });
        ATTEMPT("a track the head doesn't have") { give(p, "head", start(&video, 1, 0, YES)), give(p, "one", fragment(&sound, 1, 1, 0, 4, 0)), give(p, "two", fragment(&video, 1, 2, 0, 4, 0)); });
        ATTEMPT("two fragments, one of them cut") { give(p, "head", head), give(p, "one and a half", joined(@[ one, [two subdataWithRange:NSMakeRange(0, two.length - 100)] ])); [p providePendingMediaData]; });
        if (!only) {
            printf("types\n");
            for (NSString *c in @[ @"avc1.42E01E, mp4a.40.2", @"avc1.42E01E", @"mp4a.40.2", @"mp4a.40.5", @"mp4a.40.29", @"avc3.42E01E", @"mp4a.40.2,avc3.640028", @"mp4a.67", @"mp4a.69", @"mp4a.6B", @"Opus", @"opus", @"fLaC", @"flac", @"alac",
                                    @"mp3", @"av01.0.05M.08", @"vp09.00.10.08", @"stpp", @"bogus", @"avc1.42E01E, bogus", @"" ])
                printf("  %s: %d %d, %s\n", c.UTF8String, [AVStreamDataParser canParseExtendedMIMEType:[NSString stringWithFormat:@"video/mp4; codecs=\"%@\"", c]],
                       [AVStreamDataParser canParseExtendedMIMEType:[NSString stringWithFormat:@"audio/mp4; codecs=\"%@\"", c]],
                       [AVStreamDataParser outputMIMECodecParameterForInputMIMECodecParameter:c].UTF8String ?: "-");
            /* (what decoders there are is another matter: these are only named) */
            for (NSString *c in @[ @"avc3.42E01E", @"hev1.1.6.L93.B0, mp4a.40.2", @"mp4a.40.2, avc3.640028", @"hvc1.1.6.L93.B0", @"avc1.42E01E,avc3.42E01E", @" avc3.42E01E" ])
                printf("  %s: \"%s\"\n", c.UTF8String, [AVStreamDataParser outputMIMECodecParameterForInputMIMECodecParameter:c].UTF8String ?: "-");
            for (NSString *type in @[ @"video/mp4", @"audio/mp4", @"VIDEO/MP4", @"video/quicktime", @"video/x-m4v", @"audio/x-m4a", @"application/mp4", @"video/webm", @"text/plain", @"", @"video/mp4; codecs=avc1.42E01E", @"video/mp4;codecs=\"avc1.42E01E\"; x=y", @"video/mp4; codecs=\"\"" ])
                printf("  %s: %d\n", type.UTF8String, [AVStreamDataParser canParseExtendedMIMEType:type]);
        }
    }
    return 0;
}
