/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What WebKit's media needs of AVFoundation and MediaToolbox: which MIME types and codecs play, assets whose
 * bytes come from a resource loader's delegate or from an HTTP server (its own, on the loopback interface),
 * audio processing taps, and the names of media types and codecs. The sounds and the movie are its own.
 * Compared with Apple's.
 */
#import <AVFoundation/AVFoundation.h>
#import <MediaToolbox/MediaToolbox.h>
#import <netinet/in.h>
#import <sys/socket.h>
#include "avmovie.h"
#include "avframes.h"

@interface AVURLAsset (Private)
+ (BOOL)isPlayableExtendedMIMEType:(NSString *)type options:(NSDictionary *)options;
@end

static NSString *
error_string(NSError *e)
{
    return e ? [NSString stringWithFormat:@"%@ %ld", e.domain, (long)e.code] : @"none";
}

/* A sound of two seconds: 16-bit samples of one channel, 8 kHz, each a quarter or half of the loudest. */
static NSData *
sound(int rate, int channels)
{
    uint32_t bytes = (uint32_t)(2 * rate * channels * 2);
    const uint32_t head[] = {'FFIR', 36 + bytes, 'EVAW', ' tmf', 16, (uint32_t)channels << 16 | 1, (uint32_t)rate,
        (uint32_t)(rate * channels * 2), 16u << 16 | (uint32_t)channels * 2, 'atad', bytes};
    NSMutableData *d = [NSMutableData dataWithBytes:head length:sizeof head];
    [d increaseLengthBy:bytes];
    int16_t *samples = (int16_t *)((char *)d.mutableBytes + sizeof head);
    for (uint32_t i = 0; i < bytes / 2; i++)
        samples[i] = i / (uint32_t)channels % 8 < 4 ? 16384 : -16384;
    return d;
}

static dispatch_queue_t loader_queue; /* where the delegate is asked: it has said its last line once this is idle */

static void
show(AVURLAsset *a, double seconds)
{
    dispatch_semaphore_t s = dispatch_semaphore_create(0);
    NSArray *keys = @[ @"playable", @"tracks", @"duration" ];
    [a loadValuesAsynchronouslyForKeys:keys completionHandler:^{ dispatch_semaphore_signal(s); }];
    if (dispatch_semaphore_wait(s, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * 1e9))))
        printf("  still loading\n");
    if (loader_queue)
        dispatch_sync(loader_queue, ^{});
    for (NSString *key in keys) {
        NSError *e = nil;
        AVKeyValueStatus status = [a statusOfValueForKey:key error:&e];
        printf("  %s: status %ld, error %s\n", key.UTF8String, (long)status, error_string(e).UTF8String);
    }
    if ([a statusOfValueForKey:@"tracks" error:NULL] == AVKeyValueStatusLoaded)
        printf("  %lu tracks, %.1f seconds, playable %d\n", (unsigned long)a.tracks.count, CMTimeGetSeconds(a.duration), a.playable);
}

#pragma mark Types

static void
types(void)
{
    /* (not those that macOS plays and Finch doesn't: HEVC, HE-AAC, Dolby's, Vorbis, MPEG-4 video, ProRes, playlists) */
    puts("types");
    for (NSString *t in @[
        @"video/mp4", @"video/mp4; codecs=\"avc1.42E01E, mp4a.40.2\"", @"video/mp4; codecs=\"avc1.42E01E\"", @"video/mp4; codecs=avc1",
        @"video/mp4; codecs=\"avc1.640028\"", @"video/mp4; codecs=\"avc1.zz\"", @"video/mp4; codecs=\"theora\"", @"video/mp4; codecs=\"\"",
        @"video/mp4; codecs=\"mp4a\"", @"video/mp4; codecs=\"mp4a.40.99\"", @"video/mp4; codecs=\"alac\"", @"video/mp4; codecs=\"avc1.42E01E,theora\"",
        @"video/mp4;codecs=avc1.42E01E", @"video/mp4; profiles=\"x\"", @"VIDEO/MP4", @"video/quicktime", @"video/quicktime; codecs=\"avc1.42E01E\"",
        @"video/x-m4v", @"audio/mp4", @"audio/mp4; codecs=\"mp4a.40.2\"", @"audio/x-m4a", @"audio/mpeg", @"audio/mpeg; codecs=\"mp3\"",
        @"audio/mp3", @"audio/wav", @"audio/wav; codecs=\"1\"", @"audio/x-wav", @"audio/flac", @"audio/ogg",
        @"video/webm", @"video/webm; codecs=\"vp8, vorbis\"", @"video/ogg", @"application/ogg", @"video/nothing", @"text/html", @""
    ])
        printf("  %d %d '%s'\n", [AVURLAsset isPlayableExtendedMIMEType:t], [AVURLAsset isPlayableExtendedMIMEType:t options:@{}], t.UTF8String);
}

#pragma mark A resource loader's delegate

typedef enum { Answers, Refuses, Fails, AnswersNonsense, NeverAnswers } Manner;
static const char *const manners[] = {"answers", "refuses", "fails", "answers nonsense", "never answers"};

@interface Loader : NSObject <AVAssetResourceLoaderDelegate> {
@public
    NSData *data;
    NSString *type;
    Manner manner;
}
@end

@implementation Loader
- (BOOL)resourceLoader:(AVAssetResourceLoader *)loader shouldWaitForLoadingOfRequestedResource:(AVAssetResourceLoadingRequest *)r
{
    AVAssetResourceLoadingDataRequest *d = r.dataRequest;
    AVAssetResourceLoadingContentInformationRequest *info = r.contentInformationRequest;
    printf("    request of %s: information %d, data %d from %lld, %ld bytes, to the end %d\n", r.request.URL.absoluteString.UTF8String,
        info != nil, d != nil, d.requestedOffset, (long)d.requestedLength, d.requestsAllDataToEndOfResource);
    if (manner == Refuses)
        return NO;
    if (manner == NeverAnswers)
        return YES;
    if (manner == Fails) {
        [r finishLoadingWithError:[NSError errorWithDomain:@"mine" code:7 userInfo:nil]];
        return YES;
    }
    info.contentType = type;
    info.contentLength = (long long)data.length;
    info.byteRangeAccessSupported = YES;
    if (d) {
        NSUInteger from = (NSUInteger)d.requestedOffset;
        NSUInteger to = d.requestsAllDataToEndOfResource ? data.length : MIN(data.length, from + (NSUInteger)d.requestedLength);
        [d respondWithData:[data subdataWithRange:NSMakeRange(from, to - from)]];
        printf("    given up to %lld\n", d.currentOffset);
    }
    [r finishLoading];
    printf("    finished %d, cancelled %d\n", r.finished, r.cancelled);
    return YES;
}

- (void)resourceLoader:(AVAssetResourceLoader *)loader didCancelLoadingRequest:(AVAssetResourceLoadingRequest *)r
{
    puts("    told that it was cancelled");
}
@end

static void
loader_delegates(NSDictionary<NSString *, NSData *> *files)
{
    loader_queue = dispatch_queue_create("loader", DISPATCH_QUEUE_SERIAL);
    for (NSString *name in @[ @"two.wav", @"movie.mov" ])
        for (Manner m = Answers; m <= NeverAnswers; m++) {
            printf("%s, a delegate that %s\n", name.UTF8String, manners[m]);
            Loader *l = [Loader new];
            l->data = m == AnswersNonsense ? [@"not a movie at all, not at all, sorry about it" dataUsingEncoding:NSUTF8StringEncoding] : files[name];
            l->type = [name hasSuffix:@"wav"] ? AVFileTypeWAVE : AVFileTypeQuickTimeMovie;
            l->manner = m;
            AVURLAsset *a = [AVURLAsset URLAssetWithURL:[NSURL URLWithString:[@"finch-test://h/" stringByAppendingString:name]] options:nil];
            [a.resourceLoader setDelegate:l queue:loader_queue];
            show(a, m == NeverAnswers ? 0.5 : 20);
            if (m == NeverAnswers) {
                puts(" and is cancelled");
                [a cancelLoading];
                usleep(500000);
                show(a, 0.5);
            }
            [a.resourceLoader setDelegate:nil queue:NULL];
        }
    loader_queue = nil;
    puts("no delegate");
    show([AVURLAsset URLAssetWithURL:[NSURL URLWithString:@"finch-test://h/none"] options:nil], 20);
}

#pragma mark HTTP

static void
answer(int fd, NSDictionary<NSString *, NSData *> *files)
{
    char b[4096];
    size_t have = 0;
    ssize_t n;
    while ((n = read(fd, b + have, sizeof b - 1 - have)) > 0) {
        have += (size_t)n;
        b[have] = 0;
        if (!strstr(b, "\r\n\r\n"))
            continue;
        have = 0;
        char path[100] = "";
        sscanf(b, "%*s /%99s", path);
        char *range = strcasestr(b, "\r\nrange: ");
        long from = -1, to = -1;
        if (range)
            sscanf(range + 9, "bytes=%ld-%ld", &from, &to);
        /* (the path is the way to answer and the file's name) */
        NSArray<NSString *> *parts = [@(path) componentsSeparatedByString:@"/"];
        NSString *how = parts.firstObject;
        NSData *all = files[parts.lastObject], *d = all;
        NSMutableString *head = [NSMutableString string];
        if ([how isEqualToString:@"missing"]) {
            d = [@"nope" dataUsingEncoding:NSUTF8StringEncoding];
            [head appendString:@"HTTP/1.1 404 Not Found\r\n"];
        } else if (from < 0 || [how isEqualToString:@"no-ranges"])
            [head appendString:@"HTTP/1.1 200 OK\r\n"];
        else {
            if (to < 0 || to >= (long)all.length)
                to = (long)all.length - 1;
            d = [all subdataWithRange:NSMakeRange((NSUInteger)from, (NSUInteger)(to - from + 1))];
            [head appendFormat:@"HTTP/1.1 206 Partial Content\r\nAccept-Ranges: bytes\r\nContent-Range: bytes %ld-%ld/%lu\r\n", from, to, (unsigned long)all.length];
        }
        const char *type = [how isEqualToString:@"as-text"] ? "text/html" : [parts.lastObject hasSuffix:@"wav"] ? "audio/wav" : "video/quicktime";
        [head appendFormat:@"Content-Type: %s\r\nContent-Length: %lu\r\n\r\n", type, (unsigned long)d.length];
        write(fd, head.UTF8String, strlen(head.UTF8String));
        write(fd, d.bytes, d.length);
    }
    close(fd);
}

static void
http(NSDictionary<NSString *, NSData *> *files)
{
    int s = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in a = {.sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    socklen_t size = sizeof a;
    if (bind(s, (struct sockaddr *)&a, size) || listen(s, 9) || getsockname(s, (struct sockaddr *)&a, &size)) {
        perror("the server");
        return;
    }
    dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0);
    dispatch_async(q, ^{
        for (int fd; (fd = accept(s, NULL, NULL)) >= 0;)
            dispatch_async(q, ^{
                @autoreleasepool {
                    answer(fd, files);
                }
            });
    });
    for (NSString *path in @[ @"plainly/two.wav", @"plainly/movie.mov", @"as-text/movie.mov", @"no-ranges/movie.mov", @"missing/movie.mov", @"plainly/garbage.mov" ]) {
        printf("over HTTP, %s\n", path.UTF8String);
        NSURL *u = [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/%@", ntohs(a.sin_port), path]];
        show([AVURLAsset URLAssetWithURL:u options:nil], 20);
    }
}

#pragma mark Audio processing taps

static int tap_calls;
static CFIndex tap_frames;
static float tap_sets = -1;

static void
tap_init(MTAudioProcessingTapRef tap, void *info, void **storage)
{
    printf("    init: its information %d\n", info == (void *)7);
    *storage = calloc(1, 100);
}

static void
tap_finalize(MTAudioProcessingTapRef tap)
{
    puts("    finalize");
    free(MTAudioProcessingTapGetStorage(tap));
}

static void
tap_prepare(MTAudioProcessingTapRef tap, CMItemCount most, const AudioStreamBasicDescription *d)
{
    printf("    prepare: %ld frames at most, %.0f Hz, %u channels, flags %x, %u bytes a frame\n", (long)most, d->mSampleRate,
        (unsigned)d->mChannelsPerFrame, (unsigned)d->mFormatFlags, (unsigned)d->mBytesPerFrame);
}

static void
tap_unprepare(MTAudioProcessingTapRef tap)
{
    puts("    unprepare");
}

static void
tap_process(MTAudioProcessingTapRef tap, CMItemCount n, MTAudioProcessingTapFlags flags, AudioBufferList *l, CMItemCount *out, MTAudioProcessingTapFlags *flagsOut)
{
    CMTimeRange range = kCMTimeRangeInvalid;
    CMItemCount got = -1;
    OSStatus e = MTAudioProcessingTapGetSourceAudio(tap, n, l, flagsOut, &range, &got);
    float peak = 0;
    for (UInt32 b = 0; b < l->mNumberBuffers; b++)
        for (CMItemCount i = 0; i < got; i++) {
            float *sample = (float *)l->mBuffers[b].mData + i;
            peak = fmaxf(peak, fabsf(*sample));
            if (tap_sets >= 0)
                *sample = tap_sets;
        }
    if (tap_calls++ < 2)
        printf("    process: %ld frames, flags %x: %d, %ld frames, flags %x, from %.3f for %.3f, peak %.2f, %u buffers\n", (long)n, (unsigned)flags,
            (int)e, (long)got, (unsigned)*flagsOut, CMTimeGetSeconds(range.start), CMTimeGetSeconds(range.duration), peak, (unsigned)l->mNumberBuffers);
    tap_frames += got;
    *out = got;
}

/* (the structure is packed: its pointers can't be in an initial value) */
static MTAudioProcessingTapCallbacks
tap_callbacks(BOOL all)
{
    MTAudioProcessingTapCallbacks c;
    memset(&c, 0, sizeof c);
    c.version = kMTAudioProcessingTapCallbacksVersion_0;
    c.process = tap_process;
    if (all) {
        c.clientInfo = (void *)7;
        c.init = tap_init;
        c.finalize = tap_finalize;
        c.prepare = tap_prepare;
        c.unprepare = tap_unprepare;
    }
    return c;
}

static void
read_through_tap(NSURL *file, MTAudioProcessingTapCreationFlags flags, float volume)
{
    tap_calls = 0;
    tap_frames = 0;
    @autoreleasepool {
        AVURLAsset *a = [AVURLAsset URLAssetWithURL:file options:nil];
        NSArray *tracks = [a tracksWithMediaType:AVMediaTypeAudio];
        MTAudioProcessingTapCallbacks calls = tap_callbacks(YES);
        MTAudioProcessingTapRef tap = NULL;
        printf("   create: %d\n", (int)MTAudioProcessingTapCreate(NULL, &calls, flags, &tap));
        AVMutableAudioMixInputParameters *p = [AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:tracks[0]];
        p.audioTapProcessor = tap;
        CFRelease(tap);
        if (volume != 1)
            [p setVolume:volume atTime:kCMTimeZero];
        AVMutableAudioMix *mix = [AVMutableAudioMix audioMix];
        mix.inputParameters = @[ p ];
        AVAssetReader *r = [AVAssetReader assetReaderWithAsset:a error:NULL];
        AVAssetReaderAudioMixOutput *o = [AVAssetReaderAudioMixOutput assetReaderAudioMixOutputWithAudioTracks:tracks audioSettings:@{
            AVFormatIDKey : @(kAudioFormatLinearPCM), AVLinearPCMBitDepthKey : @32, AVLinearPCMIsFloatKey : @YES,
            AVLinearPCMIsNonInterleaved : @NO, AVLinearPCMIsBigEndianKey : @NO }];
        o.audioMix = mix;
        [r addOutput:o];
        [r startReading];
        long frames = 0;
        float peak = 0;
        for (CMSampleBufferRef s; (s = [o copyNextSampleBuffer]); CFRelease(s)) {
            CMBlockBufferRef b = CMSampleBufferGetDataBuffer(s);
            NSMutableData *d = [NSMutableData dataWithLength:CMBlockBufferGetDataLength(b)];
            CMBlockBufferCopyDataBytes(b, 0, d.length, d.mutableBytes);
            for (size_t i = 0; i < d.length / sizeof(float); i++)
                peak = fmaxf(peak, fabsf(((float *)d.mutableBytes)[i]));
            frames += CMSampleBufferGetNumSamples(s);
        }
        printf("   read %ld frames, peak %.3f, status %ld; the tap had %ld in %d calls\n", frames, peak, (long)r.status, (long)tap_frames, tap_calls);
    }
}

static void
taps(NSURL *file)
{
    for (int set = 0; set < 2; set++) {
        tap_sets = set ? 0.25f : -1;
        for (MTAudioProcessingTapCreationFlags f = 1; f <= 2; f++)
            for (int half = 0; half < 2; half++) {
                printf("a tap that %s, %s effects, %s volume\n", set ? "sets the samples" : "looks", f == 1 ? "before" : "after", half ? "half" : "full");
                read_through_tap(file, f, half ? 0.5f : 1);
            }
    }
    puts("creating taps");
    MTAudioProcessingTapCallbacks calls = tap_callbacks(NO);
    MTAudioProcessingTapRef tap;
    for (MTAudioProcessingTapCreationFlags f = 0; f < 5; f++) {
        tap = NULL;
        OSStatus e = MTAudioProcessingTapCreate(NULL, &calls, f, &tap);
        printf("  flags %u: %d, made %d\n", (unsigned)f, (int)e, tap != NULL);
        if (tap)
            CFRelease(tap);
    }
    tap = NULL;
    MTAudioProcessingTapCreate(NULL, &calls, 1, &tap);
    AudioBufferList l = {1, {{1, 0, NULL}}};
    printf("  no storage %d, its type %d, source audio outside a call: %d\n", MTAudioProcessingTapGetStorage(tap) == NULL,
        CFGetTypeID(tap) == MTAudioProcessingTapGetTypeID(), (int)MTAudioProcessingTapGetSourceAudio(tap, 10, &l, NULL, NULL, NULL));
    CFRelease(tap);
    calls.version = 1;
    printf("  version 1: %d\n", (int)MTAudioProcessingTapCreate(NULL, &calls, 1, &tap));
    calls.version = 0;
    calls.process = NULL;
    printf("  nothing to process with: %d\n", (int)MTAudioProcessingTapCreate(NULL, &calls, 1, &tap));
}

#pragma mark Names

static void
names(void)
{
    puts("names");
    for (NSString *t in [@"vide soun muxx text clcp sbtl tmcd meta pict zzzz" componentsSeparatedByString:@" "]) {
        const char *c = t.UTF8String;
        printf("  %s: %s\n", c, [CFBridgingRelease(MTCopyLocalizedNameForMediaType((FourCharCode)(c[0] << 24 | c[1] << 16 | c[2] << 8 | c[3]))) description].UTF8String);
    }
    for (NSString *t in [@"videavc1 videhvc1 videav01 videjpeg videapcn videap4h videmp4v videvp09 videmp2v videzzzz vide2vuy videv210 "
        @"sounaac  sounalac sounlpcm soun.mp3 sounac-3 sounec-3 sounflac sounopus sounulaw sounalaw sounima4 sounsamr sounzzzz "
        @"texttx3g sbtltx3g sbtlwvtt clcpc608 clcpc708 tmcdtmcd metamebx metaid3  muxxmp2t zzzzavc1" componentsSeparatedByString:@" "]) {
        if (!t.length)
            continue;
        char c[9] = "        ";
        memcpy(c, t.UTF8String, MIN(t.length, 8u));
        printf("  %.4s %.4s: %s\n", c, c + 4, [CFBridgingRelease(MTCopyLocalizedNameForMediaSubType(
            (FourCharCode)(c[0] << 24 | c[1] << 16 | c[2] << 8 | c[3]), (FourCharCode)(c[4] << 24 | c[5] << 16 | c[6] << 8 | c[7]))) description].UTF8String);
    }
}

int
main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        signal(SIGPIPE, SIG_IGN);
        printf("image: %s\n", [NSBundle bundleForClass:AVURLAsset.class].bundlePath.UTF8String);
        NSData *f0 = [NSData dataWithBytes:frame0 length:sizeof frame0], *f1 = [NSData dataWithBytes:frame1 length:sizeof frame1];
        NSDictionary *files = @{ @"two.wav" : sound(8000, 1), @"movie.mov" : build_movie_with_frames(@[ f0, f1, f0, f1, f0, f1 ]),
            @"garbage.mov" : [@"this isn't a movie, whatever its name says" dataUsingEncoding:NSUTF8StringEncoding] };
        types();
        loader_delegates(files);
        http(files);
        NSURL *tone = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-avloading-%d.wav", getpid()]]];
        [sound(44100, 2) writeToURL:tone atomically:YES];
        taps(tone);
        [NSFileManager.defaultManager removeItemAtURL:tone error:NULL];
        names();
        puts("done");
    }
    return 0;
}
