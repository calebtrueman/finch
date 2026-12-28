/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-avfragment-test: movies in fragments. What AVAssetWriter puts in a file with a movie
 * fragment interval, half-way and at the end; the segments and reports it gives its delegate; what
 * it refuses; and what AVAsset, AVAssetReader, AVFragmentedAsset, AVMovie and the minders read of
 * them. The samples are made up and stored as they are, so every byte is compared with macOS.
 */
#import <AVFoundation/AVFoundation.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <CommonCrypto/CommonDigest.h>
#include <dlfcn.h>

static NSURL *
file(NSString *name)
{
    NSURL *u = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[@"finch-avfragment-test-" stringByAppendingString:name]]];
    [NSFileManager.defaultManager removeItemAtURL:u error:nil];
    return u;
}

static uint32_t
be32(const uint8_t *p)
{
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}

/* The boxes of a movie, and what's in the ones that say where samples are. */
static void
boxes(const uint8_t *d, size_t from, size_t to, int depth)
{
    for (size_t at = from; at + 8 <= to;) {
        uint64_t size = be32(d + at), header = 8;
        const char *type = (const char *)d + at + 4;
        if (size == 1)
            size = (uint64_t)be32(d + at + 8) << 32 | be32(d + at + 12), header = 16;
        if (size < header || size > to - at) {
            printf("%*s(%.4s says %llu of %zu)\n", depth * 2, "", type, size, to - at);
            return;
        }
        uint8_t hash[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(d + at, (CC_LONG)size, hash);
        BOOL dated = !memcmp(type, "mvhd", 4) || !memcmp(type, "tkhd", 4) || !memcmp(type, "mdhd", 4);
        BOOL inside = NO;
        for (const char *c = "moov trak mdia minf stbl edts mvex moof traf "; *c; c += 5)
            inside |= !memcmp(type, c, 4);
        printf("%*s%.4s %llu", depth * 2, "", type, size);
        if (dated) /* (when it was made, and by whom) */
            printf(" scale %u duration %u", be32(d + at + (type[0] == 't' ? 24 : 20)), be32(d + at + (type[0] == 't' ? 28 : 24)));
        else if (!inside && memcmp(type, "mdat", 4) && memcmp(type, "hdlr", 4) && memcmp(type, "stsd", 4))
            printf(" %02x%02x%02x%02x", hash[0], hash[1], hash[2], hash[3]);
        if (!memcmp(type, "tf", 2) || !memcmp(type, "mfhd", 4) || !memcmp(type, "trex", 4) || !memcmp(type, "mehd", 4) || !memcmp(type, "elst", 4))
            for (size_t i = 8; i + 4 <= size; i += 4)
                printf(" %x", be32(d + at + i));
        printf("\n");
        if (inside)
            boxes(d, at + header, at + size, depth + 1);
        at += size;
    }
}

static void
show_file(NSURL *u)
{
    NSData *d = [NSData dataWithContentsOfURL:u];
    boxes(d.bytes, 0, d.length, 1);
}

#pragma mark Samples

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

static CMFormatDescriptionRef
audio_format(void)
{
    static CMFormatDescriptionRef f;
    static const uint8_t cookie[] = {0x03, 0x80, 0x80, 0x80, 0x22, 0,    0,    0,    0x04, 0x80, 0x80, 0x80, 0x14, 0x40, 0x14, 0,    0x18, 0,    0,    0,
                                     0xfa, 0,    0,    0,    0xfa, 0,    0x05, 0x80, 0x80, 0x80, 0x02, 0x12, 0x10, 0x06, 0x80, 0x80, 0x80, 0x01, 0x02};
    AudioStreamBasicDescription a = {44100, kAudioFormatMPEG4AAC, 0, 0, 1024, 0, 2, 0, 0};
    if (!f)
        CMAudioFormatDescriptionCreate(NULL, &a, 0, NULL, sizeof cookie, cookie, NULL, &f);
    return f;
}

static CMBlockBufferRef
made_up(size_t length, int seed)
{
    CMBlockBufferRef b = NULL;
    CMBlockBufferCreateWithMemoryBlock(NULL, NULL, length, NULL, NULL, 0, length, kCMBlockBufferAssureMemoryNowFlag, &b);
    char *p = NULL;
    CMBlockBufferGetDataPointer(b, 0, NULL, NULL, &p);
    for (size_t i = 0; i < length; i++)
        p[i] = (char)(i * 7 + (size_t)seed * 13);
    /* (a unit's length, as H.264's are stored) */
    p[0] = p[1] = 0, p[2] = (char)((length - 4) >> 8), p[3] = (char)(length - 4), p[4] = seed % 12 ? 0x41 : 0x65;
    return b;
}

/* Thirty pictures a second, the first of every twelve on its own; reordered: shown in another order than decoded. */
static CMSampleBufferRef
picture(int k, BOOL reordered)
{
    static const int moved[] = {0, 2, -1, -1};
    size_t size = 40 + (size_t)(k * 17 % 23) + (k % 12 ? 0 : 100);
    CMBlockBufferRef data = made_up(size, k);
    CMSampleTimingInfo t = {CMTimeMake(20, 600), CMTimeMake(20 * (k + (reordered ? moved[k & 3] + 1 : 0)), 600), reordered ? CMTimeMake(20 * k, 600) : kCMTimeInvalid};
    CMSampleBufferRef s = NULL;
    CMSampleBufferCreateReady(NULL, data, video_format(), 1, 1, &t, 1, &size, &s);
    CFRelease(data);
    if (k % 12) {
        CFMutableDictionaryRef a = (CFMutableDictionaryRef)CFArrayGetValueAtIndex(CMSampleBufferGetSampleAttachmentsArray(s, true), 0);
        CFDictionarySetValue(a, kCMSampleAttachmentKey_NotSync, kCFBooleanTrue);
        CFDictionarySetValue(a, kCMSampleAttachmentKey_DependsOnOthers, kCFBooleanTrue);
    }
    return s;
}

/* bare: without what an encoder says of its packets, that they need the one before and what it added at the start. */
static BOOL bare;

static CMSampleBufferRef
packet(int k)
{
    size_t size = 60 + (size_t)(k * 11 % 31);
    CMBlockBufferRef data = made_up(size, k);
    AudioStreamPacketDescription d = {0, 0, (UInt32)size};
    CMSampleBufferRef s = NULL;
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(NULL, data, audio_format(), 1, CMTimeMake(1024 * k, 44100), &d, &s);
    CFRelease(data);
    if (!bare) {
        int trim = MIN(MAX(2112 - 1024 * k, 0), 1024);
        CMSetAttachment(s, kCMSampleBufferAttachmentKey_GradualDecoderRefresh, (__bridge CFNumberRef)@1, kCMAttachmentMode_ShouldPropagate);
        CMSetAttachment(s, CFSTR("IsGradualDecoderRefreshAuthoritative"), kCFBooleanTrue, kCMAttachmentMode_ShouldPropagate);
        if (trim) {
            CFDictionaryRef t = CMTimeCopyAsDictionary(CMTimeMake(trim, 44100), NULL);
            CMSetAttachment(s, kCMSampleBufferAttachmentKey_TrimDurationAtStart, t, kCMAttachmentMode_ShouldPropagate);
            CFRelease(t);
        }
    }
    return s;
}

static BOOL
append(AVAssetWriterInput *in, CMSampleBufferRef s)
{
    for (int i = 0; i < 5000 && !in.readyForMoreMediaData; i++)
        usleep(1000);
    BOOL ok = [in appendSampleBuffer:s];
    CFRelease(s);
    return ok;
}

static AVAssetWriterInput *
stored(AVMediaType type)
{
    BOOL video = [type isEqualToString:AVMediaTypeVideo];
    AVAssetWriterInput *in = [AVAssetWriterInput assetWriterInputWithMediaType:type outputSettings:nil sourceFormatHint:video ? video_format() : audio_format()];
    in.expectsMediaDataInRealTime = YES;
    return in;
}

static void
finish(AVAssetWriter *w)
{
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [w finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    printf("  status %ld error %ld\n", (long)w.status, (long)w.error.code);
}

#pragma mark Files

/* A file that is being written, up to the last box that is all there. */
static NSData *
so_far(NSURL *u)
{
    NSData *d = [NSData dataWithContentsOfURL:u];
    const uint8_t *p = d.bytes;
    size_t at = 0;
    while (at + 16 <= d.length) {
        uint64_t size = be32(p + at);
        if (size == 1)
            size = (uint64_t)be32(p + at + 8) << 32 | be32(p + at + 12);
        if (size < 8 || size > d.length - at || (!memcmp(p + at + 4, "wide", 4) && at + size + 8 <= d.length && be32(p + at + size) == 0))
            break;
        at += size;
    }
    return [d subdataWithRange:NSMakeRange(0, at)];
}

static NSURL *
write_file(const char *what, NSString *name, AVFileType type, BOOL sound, BOOL reordered, int seconds, NSURL *half, void (^set)(AVAssetWriter *))
{
    printf("%s\n", what);
    NSURL *u = file(name);
    AVAssetWriter *w = [AVAssetWriter assetWriterWithURL:u fileType:type error:nil];
    AVAssetWriterInput *in = stored(sound ? AVMediaTypeAudio : AVMediaTypeVideo);
    [w addInput:in];
    set(w);
    printf("  start %d\n", [w startWriting]);
    [w startSessionAtSourceTime:kCMTimeZero];
    int count = sound ? seconds * 44100 / 1024 : seconds * 30;
    for (int k = 0; k < count; k++) {
        if (half && k == count * 3 / 4) {
            usleep(300000);
            [so_far(u) writeToURL:half atomically:NO];
        }
        if (!append(in, sound ? packet(k) : picture(k, reordered))) {
            printf("  sample %d wasn't taken: %ld\n", k, (long)w.error.code);
            break;
        }
    }
    [in markAsFinished];
    finish(w);
    return u;
}

#pragma mark Segments

@interface Segments : NSObject <AVAssetWriterDelegate> {
@public
    NSMutableData *all;
    BOOL quiet;
}
@end

@implementation Segments
- (void)assetWriter:(AVAssetWriter *)writer didOutputSegmentData:(NSData *)data segmentType:(AVAssetSegmentType)type segmentReport:(AVAssetSegmentReport *)report
{
    printf("  segment type %ld, report type %ld of %lu tracks\n", (long)type, (long)report.segmentType, (unsigned long)report.trackReports.count);
    for (AVAssetSegmentTrackReport *t in report.trackReports) {
        CMTime e = t.earliestPresentationTimeStamp, d = t.duration;
        AVAssetSegmentReportSampleInformation *s = t.firstVideoSampleInformation;
        printf("    track %d %s from %lld/%d for %lld/%d", t.trackID, t.mediaType.UTF8String, e.value, e.timescale, d.value, d.timescale);
        if (s && !quiet)
            printf(", first at %lld/%d: %ld + %ld sync %d", s.presentationTimeStamp.value, s.presentationTimeStamp.timescale, (long)s.offset, (long)s.length, s.isSyncSample);
        printf("\n");
    }
    if (!quiet)
        boxes(data.bytes, 0, data.length, 2);
    if (!all)
        all = [NSMutableData data];
    [all appendData:data];
}
@end

@interface Plain : NSObject <AVAssetWriterDelegate>
@end
@implementation Plain
- (void)assetWriter:(AVAssetWriter *)writer didOutputSegmentData:(NSData *)data segmentType:(AVAssetSegmentType)type
{
    printf("  segment type %ld of %lu bytes\n", (long)type, (unsigned long)data.length);
}
@end

static AVAssetWriter *
segment_writer(id delegate)
{
    AVAssetWriter *w = [[AVAssetWriter alloc] initWithContentType:UTTypeMPEG4Movie];
    w.outputFileTypeProfile = AVFileTypeProfileMPEG4AppleHLS;
    w.preferredOutputSegmentInterval = CMTimeMake(1, 1);
    w.initialSegmentStartTime = kCMTimeZero;
    w.delegate = delegate;
    return w;
}

/* flushEvery: pictures between flushes; 0: at an interval. */
static NSURL *
write_segments(const char *what, BOOL video, BOOL audio, BOOL reordered, int flushEvery, void (^set)(AVAssetWriter *))
{
    printf("%s\n", what);
    Segments *segments = [Segments new];
    segments->quiet = video && audio; /* (how sound is interleaved with pictures is the writer's own) */
    AVAssetWriter *w = segment_writer(segments);
    AVAssetWriterInput *v = video ? stored(AVMediaTypeVideo) : nil, *a = audio ? stored(AVMediaTypeAudio) : nil;
    if (v)
        [w addInput:v];
    if (a)
        [w addInput:a];
    if (flushEvery)
        w.preferredOutputSegmentInterval = kCMTimeIndefinite;
    if (set)
        set(w);
    printf("  start %d\n", [w startWriting]);
    [w startSessionAtSourceTime:kCMTimeZero];
    for (int k = 0, sound = 0; k < 80 && w.status == AVAssetWriterStatusWriting; k++) {
        for (; a && sound * 1024 * 30 < (k + 1) * 44100; sound++)
            if (!append(a, packet(sound)))
                printf("  packet %d wasn't taken: %ld\n", sound, (long)w.error.code);
        if (flushEvery && k && k % flushEvery == 0)
            [w flushSegment];
        if (v && !append(v, picture(k, reordered)))
            break; /* (macOS may only notice at the end) */
    }
    [v markAsFinished];
    [a markAsFinished];
    if (w.status == AVAssetWriterStatusWriting)
        finish(w);
    else {
        usleep(300000); /* (what's still on its way to the delegate) */
        printf("  status %ld error %ld\n", (long)w.status, (long)w.error.code);
    }
    NSURL *u = file(@"segments.mp4");
    [segments->all writeToURL:u atomically:NO];
    return segments->all ? u : nil;
}

#pragma mark Reading

static void
read_back(const char *what, NSURL *u)
{
    printf("%s\n", what);
    AVURLAsset *a = [AVURLAsset assetWithURL:u];
    CMTime d = a.duration, h = a.overallDurationHint;
    printf("  fragments %d %d, lasts %lld/%d, hint %lld/%d\n", a.canContainFragments, a.containsFragments, d.value, d.timescale, h.value, h.timescale);
    for (AVAssetTrack *t in a.tracks) {
        CMTimeRange r = t.timeRange;
        printf("  %s %d: %.4f + %.4f, %lld bytes, rate %.3f\n", t.mediaType.UTF8String, t.trackID, CMTimeGetSeconds(r.start), CMTimeGetSeconds(r.duration), t.totalSampleDataLength,
               t.nominalFrameRate);
        for (AVAssetTrackSegment *s in t.segments)
            printf("    segment empty %d %.4f + %.4f at %.4f\n", s.empty, CMTimeGetSeconds(s.timeMapping.source.start), CMTimeGetSeconds(s.timeMapping.source.duration),
                   CMTimeGetSeconds(s.timeMapping.target.start));
        AVAssetReader *r2 = [AVAssetReader assetReaderWithAsset:a error:nil];
        AVAssetReaderTrackOutput *o = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:t outputSettings:nil];
        [r2 addOutput:o];
        [r2 startReading];
        CC_SHA256_CTX sum;
        CC_SHA256_Init(&sum);
        long samples = 0, sync = 0;
        CMTime last = kCMTimeInvalid;
        for (CMSampleBufferRef s; (s = [o copyNextSampleBuffer]); CFRelease(s)) {
            CMItemCount n = CMSampleBufferGetNumSamples(s);
            samples += n;
            if (!n)
                continue;
            last = CMSampleBufferGetOutputPresentationTimeStamp(s);
            CMBlockBufferRef data = CMSampleBufferGetDataBuffer(s);
            NSMutableData *bytes = [NSMutableData dataWithLength:CMBlockBufferGetDataLength(data)];
            CMBlockBufferCopyDataBytes(data, 0, bytes.length, bytes.mutableBytes);
            CC_SHA256_Update(&sum, bytes.bytes, (CC_LONG)bytes.length);
            NSArray *at = (__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(s, false);
            for (CMItemCount i = 0; i < n; i++)
                sync += ![at.count > (NSUInteger)i ? at[(NSUInteger)i][(id)kCMSampleAttachmentKey_NotSync] : nil boolValue];
        }
        uint8_t hash[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256_Final(hash, &sum);
        printf("    %ld samples, %ld sync, %02x%02x%02x%02x, status %ld", samples, sync, hash[0], hash[1], hash[2], hash[3], (long)r2.status);
        if ([t.mediaType isEqualToString:AVMediaTypeVideo])
            printf(", last at %.4f", CMTimeGetSeconds(last));
        printf("\n");
    }
}

static void
movies(NSURL *u)
{
    printf("as movies\n");
    AVMovie *m = [AVMovie movieWithURL:u options:nil];
    printf("  AVMovie %d %d %.4f\n", m.canContainMovieFragments, m.containsMovieFragments, CMTimeGetSeconds(m.duration));
    AVMutableMovie *x = [AVMutableMovie movieWithURL:u options:nil error:nil];
    printf("  AVMutableMovie %d %d %.4f, %lu tracks\n", x.canContainMovieFragments, x.containsMovieFragments, CMTimeGetSeconds(x.duration), (unsigned long)x.tracks.count);
    [x removeTimeRange:CMTimeRangeMake(kCMTimeZero, CMTimeMake(1, 2))];
    printf("  half a second less: %.4f\n", CMTimeGetSeconds(x.duration));
}

static void
minders(NSURL *half, NSURL *whole)
{
    printf("minders\n");
    NSURL *u = file(@"grows.mov");
    [NSFileManager.defaultManager copyItemAtURL:half toURL:u error:nil];
    AVFragmentedAsset *a = [AVFragmentedAsset fragmentedAssetWithURL:u options:nil];
    AVFragmentedMovie *m = [[AVFragmentedMovie alloc] initWithURL:u options:nil];
    printf("  %s %s, minded %d %d\n", NSStringFromClass([a.tracks.firstObject class]).UTF8String, NSStringFromClass([m.tracks.firstObject class]).UTF8String,
           a.associatedWithFragmentMinder, m.associatedWithFragmentMinder);
    printf("  %.4f %.4f\n", CMTimeGetSeconds(a.duration), CMTimeGetSeconds(m.duration));
    __block int lengths = 0;
    NSMutableArray *seen = [NSMutableArray array];
    dispatch_semaphore_t grown = dispatch_semaphore_create(0);
    for (NSNotificationName n in @[ AVAssetDurationDidChangeNotification, AVAssetContainsFragmentsDidChangeNotification, AVAssetWasDefragmentedNotification,
                                    AVFragmentedMovieDurationDidChangeNotification, AVFragmentedMovieContainsMovieFragmentsDidChangeNotification ])
        [NSNotificationCenter.defaultCenter addObserverForName:n object:nil queue:nil usingBlock:^(NSNotification *note) {
            if (note.object != a && note.object != m)
                return;
            @synchronized(seen) {
                NSString *line = [NSString stringWithFormat:@"%@ from %s", n, note.object == a ? "the asset" : "the movie"];
                if (![seen containsObject:line])
                    [seen addObject:line];
            }
            if ([n hasSuffix:@"DurationDidChangeNotification"] && ++lengths == 2)
                dispatch_semaphore_signal(grown);
        }];
    AVFragmentedAssetMinder *am = [AVFragmentedAssetMinder fragmentedAssetMinderWithAsset:a mindingInterval:0.1];
    AVFragmentedMovieMinder *mm = [AVFragmentedMovieMinder fragmentedMovieMinderWithMovie:m mindingInterval:0.1];
    printf("  minding %lu %lu every %.1f %.1f, minded %d %d\n", (unsigned long)am.assets.count, (unsigned long)mm.movies.count, am.mindingInterval, mm.mindingInterval,
           a.associatedWithFragmentMinder, m.associatedWithFragmentMinder);
    @try {
        [am removeFragmentedAsset:(id)[AVURLAsset assetWithURL:u]];
    } @catch (NSException *e) {
        printf("  %s\n", e.name.UTF8String);
    }
    usleep(300000);
    NSData *all = [NSData dataWithContentsOfURL:whole], *had = [NSData dataWithContentsOfURL:half];
    NSFileHandle *h = [NSFileHandle fileHandleForWritingToURL:u error:nil];
    [h seekToEndOfFile];
    [h writeData:[all subdataWithRange:NSMakeRange(had.length, all.length - had.length)]];
    [h closeFile];
    printf("  in time %d\n", !dispatch_semaphore_wait(grown, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)));
    usleep(300000);
    printf("  %.4f %.4f\n", CMTimeGetSeconds(a.duration), CMTimeGetSeconds(m.duration));
    [am removeFragmentedAsset:a];
    [mm removeFragmentedMovie:m];
    printf("  minded %d %d\n", a.associatedWithFragmentMinder, m.associatedWithFragmentMinder);
    @synchronized(seen) {
        for (NSString *s in [seen sortedArrayUsingSelector:@selector(compare:)])
            printf("  %s\n", s.UTF8String);
    }
}

#pragma mark What's refused

static void
refusal(const char *what, void (^block)(void))
{
    printf("%s: ", what);
    @try {
        block();
        printf("\n");
    } @catch (NSException *e) {
        printf("%s %s\n", e.name.UTF8String, e.reason.UTF8String);
    }
}

static AVAssetWriterInput *
encoded(AVMediaType type)
{
    return [AVAssetWriterInput assetWriterInputWithMediaType:type outputSettings:[type isEqualToString:AVMediaTypeVideo]
        ? @{AVVideoCodecKey : AVVideoCodecTypeH264, AVVideoWidthKey : @64, AVVideoHeightKey : @64}
        : @{AVFormatIDKey : @(kAudioFormatMPEG4AAC), AVSampleRateKey : @44100, AVNumberOfChannelsKey : @2}];
}

static void
start(AVAssetWriter *w)
{
    BOOL ok = [w startWriting];
    printf("%d status %ld %ld %s | %s | %s", ok, (long)w.status, (long)w.error.code, w.error.localizedDescription.UTF8String, w.error.localizedFailureReason.UTF8String,
           [w.error.userInfo[NSDebugDescriptionErrorKey] UTF8String]);
    if (ok)
        [w cancelWriting];
}

static AVAssetWriter *
file_writer(void)
{
    return [AVAssetWriter assetWriterWithURL:file(@"never.mp4") fileType:AVFileTypeMPEG4 error:nil];
}

static void
refusals(void)
{
    Plain *plain = [Plain new];
    AVMediaType v = AVMediaTypeVideo, a = AVMediaTypeAudio;
    AVAssetWriter *(^with)(NSArray *) = ^(NSArray *inputs) {
        AVAssetWriter *w = segment_writer(plain);
        for (AVAssetWriterInput *i in inputs)
            [w addInput:i];
        return w;
    };
    refusal("as it should be", ^{ start(with(@[ encoded(v), encoded(a) ])); });
    refusal("no delegate", ^{ AVAssetWriter *w = with(@[ encoded(v) ]); w.delegate = nil; start(w); });
    refusal("a delegate that takes nothing", ^{ id o = [NSObject new]; AVAssetWriter *w = with(@[ encoded(v) ]); w.delegate = o; start(w); });
    refusal("a file and a delegate", ^{ AVAssetWriter *w = file_writer(); [w addInput:encoded(a)]; w.delegate = plain; start(w); });
    refusal("a file for a profile", ^{ AVAssetWriter *w = file_writer(); [w addInput:encoded(a)]; w.outputFileTypeProfile = AVFileTypeProfileMPEG4CMAFCompliant; start(w); });
    refusal("no profile", ^{ AVAssetWriter *w = with(@[ encoded(v) ]); w.outputFileTypeProfile = nil; start(w); });
    refusal("no interval", ^{ AVAssetWriter *w = with(@[ encoded(v) ]); w.preferredOutputSegmentInterval = kCMTimeInvalid; start(w); });
    refusal("an interval of nothing", ^{ AVAssetWriter *w = with(@[ encoded(v) ]); w.preferredOutputSegmentInterval = kCMTimeZero; start(w); });
    refusal("no start", ^{ AVAssetWriter *w = with(@[ encoded(v) ]); w.initialSegmentStartTime = kCMTimeInvalid; start(w); });
    refusal("two videos", ^{ start(with(@[ encoded(v), encoded(v) ])); });
    refusal("two sounds", ^{ start(with(@[ encoded(a), encoded(a) ])); });
    refusal("CMAF with two", ^{ AVAssetWriter *w = with(@[ encoded(v), encoded(a) ]); w.outputFileTypeProfile = AVFileTypeProfileMPEG4CMAFCompliant; start(w); });
    refusal("flushed and encoded", ^{ AVAssetWriter *w = with(@[ encoded(v) ]); w.preferredOutputSegmentInterval = kCMTimeIndefinite; start(w); });
    refusal("both stored", ^{ start(with(@[ stored(v), stored(a) ])); });
    refusal("no hint", ^{ with(@[ [AVAssetWriterInput assetWriterInputWithMediaType:v outputSettings:nil] ]); });
    refusal("a sequence from 0", ^{ file_writer().initialMovieFragmentSequenceNumber = 0; });
    refusal("a negative interval", ^{ file_writer().movieFragmentInterval = CMTimeMake(-1, 1); });
    refusal("a negative first interval", ^{ file_writer().initialMovieFragmentInterval = CMTimeMake(-1, 1); });
    refusal("a negative hint", ^{ file_writer().overallDurationHint = CMTimeMake(-1, 1); });
    refusal("a negative scale", ^{ file_writer().movieTimeScale = -1; });
    refusal("a scale for sound", ^{ encoded(a).mediaTimeScale = 5; });
    refusal("a file flushed", ^{ [file_writer() flushSegment]; });
    refusal("flushed at an interval", ^{ [segment_writer(plain) flushSegment]; });
    refusal("flushed too early", ^{ AVAssetWriter *w = segment_writer(plain); w.preferredOutputSegmentInterval = kCMTimeIndefinite; [w flushSegment]; });
    AVAssetWriter *w = with(@[ encoded(v) ]);
    [w startWriting];
    refusal("late interval", ^{ w.movieFragmentInterval = kCMTimeInvalid; });
    refusal("late first interval", ^{ w.initialMovieFragmentInterval = kCMTimeInvalid; });
    refusal("late sequence", ^{ w.initialMovieFragmentSequenceNumber = 2; });
    refusal("late combining", ^{ w.producesCombinableFragments = YES; });
    refusal("late segments", ^{ w.preferredOutputSegmentInterval = CMTimeMake(1, 1); });
    refusal("late start", ^{ w.initialSegmentStartTime = kCMTimeZero; });
    refusal("late profile", ^{ w.outputFileTypeProfile = nil; });
    refusal("late delegate", ^{ w.delegate = nil; });
    refusal("late input's scale", ^{ w.inputs[0].mediaTimeScale = 40; });
    [w cancelWriting];
    AVAssetWriter *f = file_writer();
    printf("to begin with: %d %d %ld %d %d %d %s\n", CMTIME_IS_VALID(f.movieFragmentInterval), CMTIME_IS_VALID(f.initialMovieFragmentInterval),
           (long)f.initialMovieFragmentSequenceNumber, f.producesCombinableFragments, CMTIME_IS_VALID(f.preferredOutputSegmentInterval),
           CMTIME_IS_VALID(f.initialSegmentStartTime), f.outputFileTypeProfile.UTF8String);
}

int
main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        Dl_info i = {0};
        dladdr((__bridge const void *)AVAssetWriter.class, &i);
        fprintf(stderr, "AVFoundation: %s\n", i.dli_fname);

        NSURL *half = file(@"half.mov"), *halfSound = file(@"half.mp4");
        void (^second)(AVAssetWriter *) = ^(AVAssetWriter *w) { w.movieFragmentInterval = CMTimeMake(1, 1); };
        NSURL *movie = write_file("a movie", @"movie.mov", AVFileTypeQuickTimeMovie, NO, YES, 4, half, second);
        show_file(movie);
        printf("half-way\n");
        show_file(half);
        read_back("read", movie);
        read_back("read half-way", half);
        NSURL *sound = write_file("sound", @"sound.mp4", AVFileTypeMPEG4, YES, NO, 4, halfSound, ^(AVAssetWriter *w) {
            w.movieFragmentInterval = CMTimeMake(1, 1);
            w.overallDurationHint = CMTimeMake(4, 1);
        });
        show_file(sound);
        read_back("read", sound);
        read_back("read half-way", halfSound);
        show_file(write_file("another first interval, number and scale", @"other.mov", AVFileTypeQuickTimeMovie, NO, NO, 3, nil, ^(AVAssetWriter *w) {
            w.movieFragmentInterval = CMTimeMake(7, 10);
            w.initialMovieFragmentInterval = CMTimeMake(3, 10);
            w.initialMovieFragmentSequenceNumber = 9;
            w.movieTimeScale = 1000;
        }));
        show_file(write_file("shorter than its interval", @"short.mp4", AVFileTypeMPEG4, NO, YES, 1, nil, ^(AVAssetWriter *w) { w.movieFragmentInterval = CMTimeMake(5, 1); }));

        read_back("read", write_segments("video segments", YES, NO, YES, 0, nil));
        read_back("read", write_segments("sound segments", NO, YES, NO, 0, nil));
        bare = YES;
        read_back("read", write_file("bare sound", @"bare.mp4", AVFileTypeMPEG4, YES, NO, 1, nil, ^(AVAssetWriter *w) { w.shouldOptimizeForNetworkUse = NO; }));
        read_back("read", write_segments("bare sound segments", NO, YES, NO, 0, nil));
        bare = NO;
        read_back("read", write_segments("CMAF video", YES, NO, YES, 0, ^(AVAssetWriter *w) { w.outputFileTypeProfile = AVFileTypeProfileMPEG4CMAFCompliant; }));
        read_back("read", write_segments("CMAF sound", NO, YES, NO, 0, ^(AVAssetWriter *w) { w.outputFileTypeProfile = AVFileTypeProfileMPEG4CMAFCompliant; }));
        write_segments("to combine, from 5", YES, NO, NO, 0, ^(AVAssetWriter *w) {
            w.producesCombinableFragments = YES;
            w.initialMovieFragmentSequenceNumber = 5;
            w.initialSegmentStartTime = CMTimeMake(1, 2);
        });
        write_segments("flushed, both", YES, YES, YES, 24, nil);
        write_segments("flushed where a picture needs others", YES, NO, NO, 30, nil);
        Plain *plain = [Plain new];
        write_segments("without reports", YES, NO, NO, 0, ^(AVAssetWriter *w) { w.delegate = plain; });

        movies(half);
        minders(half, half ? write_file("a longer one", @"longer.mov", AVFileTypeQuickTimeMovie, NO, YES, 4, nil, second) : nil);
        refusals();
        for (NSString *n in @[ @"half.mov", @"half.mp4", @"movie.mov", @"sound.mp4", @"other.mov", @"short.mp4", @"segments.mp4", @"grows.mov", @"bare.mp4", @"longer.mov", @"never.mp4" ])
            file(n);
    }
    return 0;
}
