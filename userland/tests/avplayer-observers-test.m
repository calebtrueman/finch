/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * AVPlayer's time observers: periodic ones are told at their interval's multiples on the film's own time, and when the clock
 * starts, stops, turns or jumps; boundary ones as they are passed, either way. What the player says of itself then, and the
 * order of things at the end. The film has pictures only: nothing is heard. Compared with macOS.
 *
 * Not compared: how often macOS tells of a jump or a turn while playing (once to three times), and playing on past the end.
 */
#import <AVFoundation/AVFoundation.h>
#include <dlfcn.h>

static void
run(double seconds)
{
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

static const char *
control(AVPlayer *p)
{
    return (const char *[]){"paused", "waiting", "playing"}[p.timeControlStatus];
}

static NSURL *
film(void)
{
    NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-observers-%d.mp4", getpid()]]];
    AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:url fileType:AVFileTypeMPEG4 error:NULL];
    AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo
        outputSettings:@{AVVideoCodecKey : AVVideoCodecTypeH264, AVVideoWidthKey : @64, AVVideoHeightKey : @64}];
    AVAssetWriterInputPixelBufferAdaptor *adaptor = [AVAssetWriterInputPixelBufferAdaptor assetWriterInputPixelBufferAdaptorWithAssetWriterInput:input sourcePixelBufferAttributes:nil];
    [writer addInput:input];
    [writer startWriting];
    [writer startSessionAtSourceTime:kCMTimeZero];
    for (int i = 0; i < 20; i++) {
        CVPixelBufferRef buffer = NULL;
        CVPixelBufferCreate(NULL, 64, 64, kCVPixelFormatType_32BGRA, NULL, &buffer);
        CVPixelBufferLockBaseAddress(buffer, 0);
        memset(CVPixelBufferGetBaseAddress(buffer), i * 10, 64 * CVPixelBufferGetBytesPerRow(buffer));
        CVPixelBufferUnlockBaseAddress(buffer, 0);
        while (!input.readyForMoreMediaData) run(0.005);
        [adaptor appendPixelBuffer:buffer withPresentationTime:CMTimeMake(i, 10)];
        CVPixelBufferRelease(buffer);
    }
    [input markAsFinished];
    [writer endSessionAtSourceTime:CMTimeMake(2, 1)];
    __block BOOL done = NO;
    [writer finishWritingWithCompletionHandler:^{ done = YES; }];
    while (!done) run(0.01);
    return url;
}

/* What was told, without what follows on the same time and state while it runs (see above); where it stopped isn't said. */
static NSMutableArray<NSString *> *told;
static NSString *leaves; /* (a time not said: macOS may tell of the one it jumps from) */

static void
step(const char *name, double seconds, dispatch_block_t action)
{
    [told removeAllObjects];
    action();
    run(seconds);
    printf("%s\n", name);
    NSString *last = nil;
    for (NSString *line in told) {
        if (leaves && [line hasPrefix:leaves]) continue;
        if (![line isEqualToString:last]) printf("  %s\n", line.UTF8String);
        last = line;
    }
}

static AVPlayer *
player(NSURL *url)
{
    AVPlayer *p = [AVPlayer playerWithPlayerItem:[AVPlayerItem playerItemWithURL:url]];
    p.muted = YES;
    return p;
}

static void
watch(AVPlayer *p, CMTime interval)
{
    __weak AVPlayer *weak = p;
    [p addPeriodicTimeObserverForInterval:interval queue:NULL usingBlock:^(CMTime time) {
        AVPlayer *s = weak;
        double t = CMTimeGetSeconds(time);
        [told addObject:s.rate ? [NSString stringWithFormat:@"%.2f rate %g", round(t * 20) / 20, s.rate] : [NSString stringWithFormat:@"stopped, %s", control(s)]];
    }];
}

static void
ready(AVPlayer *p)
{
    while (p.currentItem.status == AVPlayerItemStatusUnknown) run(0.02);
    run(0.2);
}

#define T(value, scale) CMTimeMake(value, scale)
#define SEEK(time) [p seekToTime:time toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero]

int
main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        Dl_info info;
        dladdr((__bridge void *)AVPlayer.class, &info);
        fprintf(stderr, "AVPlayer: %s\n", info.dli_fname);
        told = [NSMutableArray array];
        NSURL *url = film();

        puts("-- a quarter of a second");
        AVPlayer *p = player(url);
        watch(p, T(1, 4));
        [p addBoundaryTimeObserverForTimes:@[ [NSValue valueWithCMTime:T(6, 10)], [NSValue valueWithCMTime:T(8, 10)] ] queue:NULL usingBlock:^{
            [told addObject:[NSString stringWithFormat:@"boundary %.1f", CMTimeGetSeconds(p.currentTime)]];
        }];
        id token = [NSNotificationCenter.defaultCenter addObserverForName:AVPlayerItemDidPlayToEndTimeNotification object:p.currentItem queue:nil usingBlock:^(NSNotification *n) {
            [told addObject:[NSString stringWithFormat:@"ended, rate %g %s", p.rate, control(p)]];
        }];
        step("before it plays", 0, ^{ ready(p); });
        step("play", 0.68, ^{ [p play]; });
        step("pause", 0.1, ^{ [p pause]; });
        step("at half the speed", 0.4, ^{ p.rate = 0.5; });
        step("at the whole", 0.25, ^{ p.rate = 1; });
        step("pause", 0.1, ^{ [p pause]; });
        step("to 0.9", 0.1, ^{ SEEK(T(9, 10)); });
        step("back", 0.52, ^{ p.rate = -1; });
        step("pause", 0.1, ^{ [p pause]; });
        step("to 0.8", 0.1, ^{ SEEK(T(8, 10)); });
        step("play from a boundary", 0.1, ^{ [p play]; });
        leaves = @"0.";
        step("to 1.7 while playing", 0.7, ^{ SEEK(T(17, 10)); });
        leaves = nil;
        printf("at %.2f, rate %g %s\n", CMTimeGetSeconds(p.currentTime), p.rate, control(p));
        step("to 0.3", 0.1, ^{ SEEK(T(3, 10)); });
        step("back to the start", 0.6, ^{ p.rate = -1; });
        printf("at %.2f, rate %g %s\n", CMTimeGetSeconds(p.currentTime), p.rate, control(p));
        [NSNotificationCenter.defaultCenter removeObserver:token];

        puts("-- three tenths, from 0.4");
        AVPlayer *q = player(url);
        watch(q, T(3, 10));
        ready(q);
        step("to 0.4", 0.1, ^{ [q seekToTime:T(4, 10) toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero]; });
        step("play", 0.65, ^{ [q play]; printf("at once %s\n", control(q)); });
        step("pause", 0.1, ^{ [q pause]; });

        puts("-- without waiting");
        q = player(url);
        q.automaticallyWaitsToMinimizeStalling = NO;
        watch(q, T(1, 4));
        ready(q);
        step("play", 0.3, ^{ [q play]; printf("at once %s\n", control(q)); });
        [q pause];

        puts("-- played before it's ready");
        q = player(url);
        watch(q, T(1, 2));
        step("play", 0.3, ^{ [q play]; while (q.currentItem.status == AVPlayerItemStatusUnknown) run(0.02); });
        [q pause];

        @try {
            [q addPeriodicTimeObserverForInterval:kCMTimeZero queue:NULL usingBlock:^(CMTime t) {}];
        } @catch (NSException *e) {
            printf("no interval: %s\n", e.name.UTF8String);
        }
        [NSFileManager.defaultManager removeItemAtURL:url error:NULL];
    }
    return 0;
}
