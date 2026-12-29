/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What the sample buffer video renderer and its layer show, and when, and the synchronizer that drives pictures and sound
 * together. The expected answers are from the SDK's headers: macOS gives the picture of a layer in a visible window only.
 * The sound is silence, and goes to a private server that writes a file.
 */
#include <mach/mach.h>
#include <servers/bootstrap.h>
#include "audioserver.h"
#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>

static void
run(double s)
{
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]];
}

/* Counts the sample buffers that are still kept. */
static _Atomic int kept;
@interface Kept : NSObject
@end
@implementation Kept
- (instancetype)init { kept++; return [super init]; }
- (void)dealloc { kept--; }
@end

static CMSampleBufferRef
picture(int gray, double time, CFStringRef attachment) CF_RETURNS_RETAINED
{
    static CVPixelBufferRef all[256];
    CVPixelBufferRef p = all[gray];
    if (!p) {
        CVPixelBufferCreate(NULL, 64, 64, kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef)@{ (id)kCVPixelBufferIOSurfacePropertiesKey : @{} }, &p);
        CVPixelBufferLockBaseAddress(p, 0);
        memset(CVPixelBufferGetBaseAddress(p), gray, CVPixelBufferGetBytesPerRow(p) * 64);
        CVPixelBufferUnlockBaseAddress(p, 0);
        all[gray] = p;
    }
    CMVideoFormatDescriptionRef f = NULL;
    CMVideoFormatDescriptionCreateForImageBuffer(NULL, p, &f);
    CMSampleTimingInfo t = {CMTimeMake(1, 2), CMTimeMakeWithSeconds(time, 1000), kCMTimeInvalid};
    CMSampleBufferRef s = NULL;
    CMSampleBufferCreateReadyWithImageBuffer(NULL, p, f, &t, &s);
    CFRelease(f);
    if (attachment)
        CFDictionarySetValue((CFMutableDictionaryRef)CFArrayGetValueAtIndex(CMSampleBufferGetSampleAttachmentsArray(s, true), 0), attachment, kCFBooleanTrue);
    CMSetAttachment(s, CFSTR("org.finch.test.kept"), (__bridge CFTypeRef)[Kept new], kCMAttachmentMode_ShouldNotPropagate);
    return s;
}

static CMSampleBufferRef
silence(double from, double seconds) CF_RETURNS_RETAINED
{
    AudioStreamBasicDescription a = {48000, kAudioFormatLinearPCM, kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, 4, 1, 4, 2, 16, 0};
    CMAudioFormatDescriptionRef f = NULL;
    CMAudioFormatDescriptionCreate(NULL, &a, 0, NULL, 0, NULL, NULL, &f);
    CMItemCount n = (CMItemCount)(seconds * 48000);
    CMBlockBufferRef b = NULL;
    CMBlockBufferCreateWithMemoryBlock(NULL, NULL, (size_t)n * 4, NULL, NULL, 0, (size_t)n * 4, kCMBlockBufferAssureMemoryNowFlag, &b);
    CMBlockBufferFillDataBytes(0, b, 0, (size_t)n * 4);
    CMSampleBufferRef s = NULL;
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(NULL, b, f, n, CMTimeMakeWithSeconds(from, 48000), NULL, &s);
    CFRelease(b);
    CFRelease(f);
    return s;
}

static int
shown(AVSampleBufferVideoRenderer *r)
{
    CVPixelBufferRef p = [r copyDisplayedPixelBuffer];
    if (!p)
        return -1;
    CVPixelBufferLockBaseAddress(p, kCVPixelBufferLock_ReadOnly);
    int v = *(uint8_t *)CVPixelBufferGetBaseAddress(p);
    CVPixelBufferUnlockBaseAddress(p, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferRelease(p);
    return v;
}

static void
enqueue(id<AVQueuedSampleBufferRendering> to, CMSampleBufferRef s CF_RELEASES_ARGUMENT)
{
    [to enqueueSampleBuffer:s];
    CFRelease(s);
}

int
main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IONBF, 0);
        audio_server_start();

        AVSampleBufferDisplayLayer *layer = [AVSampleBufferDisplayLayer layer];
        layer.frame = CGRectMake(0, 0, 64, 64);
        AVSampleBufferVideoRenderer *r = layer.sampleBufferRenderer;
        AVSampleBufferAudioRenderer *a = [AVSampleBufferAudioRenderer new];
        a.volume = 0;
        AVSampleBufferRenderSynchronizer *y = [AVSampleBufferRenderSynchronizer new];
        y.delaysRateChangeUntilHasSufficientMediaData = NO;
        [y addRenderer:layer];
        [y addRenderer:a];
        printf("renderers %lu, one timebase %d %d\n", (unsigned long)y.renderers.count, CFEqual(layer.timebase, y.timebase), CFEqual(a.timebase, y.timebase));

        /* (out of order from the third on, as they may be) */
        double times[] = {0, .5, 1.5, 1, 2, 2.5};
        for (int k = 0; k < 6; k++)
            enqueue(r, picture((int)(times[k] * 20) + 10, times[k], NULL));
        for (int k = 0; k < 4; k++)
            enqueue(a, silence(k, 1));
        run(.2);
        [y setRate:1 time:kCMTimeZero];
        for (int k = 0; k < 4; k++) {
            while (CMTimeGetSeconds(y.currentTime) < .25 + .5 * k)
                run(.01);
            int playing = shown(r);
            y.rate = 0;
            printf("picture at %.2f: %d, while playing %d\n", .25 + .5 * k, shown(r), playing);
            y.rate = 1;
        }
        y.rate = 0;
        run(.7);
        printf("paused: %d, pictures %ld sound %ld\n", shown(r), (long)r.status, (long)a.status);
        [y setRate:0 time:CMTimeMake(9, 4)];
        run(.2);
        printf("to 2.25: %d\n", shown(r));
        [y setRate:0 time:CMTimeMake(3, 1)];
        run(.2);
        printf("to 3: %d\n", shown(r));

        enqueue(r, picture(100, 100, kCMSampleAttachmentKey_DisplayImmediately));
        run(.2);
        printf("at once: %d\n", shown(r));
        enqueue(r, picture(101, 2.9, kCMSampleAttachmentKey_DoNotDisplay));
        run(.2);
        printf("not to be shown: %d\n", shown(r));
        enqueue(layer, picture(102, 2.95, NULL));
        run(.2);
        printf("through the layer: %d\n", shown(r));
        enqueue(r, picture(103, 4, NULL));
        run(.2);
        printf("not yet: %d\n", shown(r));
        [r flush];
        [y setRate:0 time:CMTimeMake(5, 1)];
        run(.2);
        printf("flushed before its time: %d\n", shown(r));
        [layer flushAndRemoveImage];
        run(.2);
        printf("removed: %d\n", shown(r));

        /* asked for on a queue */
        __block double next = 5;
        __block int given = 0;
        dispatch_queue_t q = dispatch_queue_create("asks", NULL);
        [r requestMediaDataWhenReadyOnQueue:q usingBlock:^{
            while (r.readyForMoreMediaData && given < 60) {
                enqueue(r, picture(150 + given, next, NULL));
                given++, next += 1 / 30.;
            }
            if (given == 60)
                [r stopRequestingMediaData];
        }];
        run(.3);
        __block int early;
        dispatch_sync(q, ^{ early = given; });
        printf("asked for some, not all: %d\n", early > 0 && early < 60);
        [y setRate:1 time:CMTimeMake(5, 1)];
        run(2.5);
        y.rate = 0;
        dispatch_sync(q, ^{ early = given; });
        printf("in the end: %d, %d\n", early, shown(r));
        [r loadVideoPerformanceMetricsWithCompletionHandler:^(AVVideoPerformanceMetrics *m) { printf("dropped few: %d\n", m.numberOfDroppedFrames < 10); }];
        run(.2);

        /* nobody asks whether there is room, and nobody shows them */
        [r flush];
        run(.2);
        int before = kept;
        for (int k = 0; k < 5000; k++)
            @autoreleasepool {
                enqueue(r, picture(200, 100 + k / 30., NULL));
            }
        run(.3);
        printf("ready with too many: %d, status %ld\n", r.readyForMoreMediaData, (long)r.status);
        printf("kept %d of 5000\n", kept - before);
        [r flush];
        run(.5);
        printf("after a flush: ready %d, kept %s\n", r.readyForMoreMediaData, kept < 50 ? "few" : "many");
        enqueue(r, picture(201, 0, NULL));
        run(.2);
        printf("and shows: %d\n", shown(r));

        __block BOOL gone = NO;
        [y removeRenderer:layer atTime:kCMTimeInvalid completionHandler:^(BOOL removed) { gone = removed; }];
        run(.2);
        printf("taken from the synchronizer: %d, left %lu\n", gone, (unsigned long)y.renderers.count);
    }
    return 0;
}
