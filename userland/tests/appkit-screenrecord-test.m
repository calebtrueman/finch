/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-appkit-screenrecord-test: recording, sound and colour spaces of ScreenCaptureKit,
 * on a headless window server of its own: a window's colour changes while it's recorded,
 * and the movie is read back; buffers in each pixel format and space hold what Core
 * Graphics makes of the colour on macOS (the numbers are its); sound is silence without
 * gaps. Finch-only (Apple's asks the user for screen access): compare with
 * appkit-screenrecord-test.expected.
 *
 *   finch-appkit-screenrecord-test [path to finch-windowserver]
 */
#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#include <dlfcn.h>
#include <spawn.h>
#include "../WindowServer/FinchWSProtocol.h"

extern char **environ;
bool FWSConnect(void);
void FWSSetCursorVisible(bool v);

@interface Fill : NSView
@property (strong) NSColor *color;
@end

@implementation Fill
- (void)drawRect:(NSRect)r
{
    [self.color setFill];
    NSRectFill(self.bounds);
}
@end

@interface Heard : NSObject <SCStreamOutput, SCRecordingOutputDelegate>
@property (strong) NSMutableArray *pictures, *sounds;
@property int started, finished;
@property (strong) NSError *failure;
@end

@implementation Heard
- (instancetype)init
{
    if ((self = [super init]))
        _pictures = [NSMutableArray array], _sounds = [NSMutableArray array];
    return self;
}
- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sb ofType:(SCStreamOutputType)type
{
    @synchronized(self) {
        [type == SCStreamOutputTypeScreen ? self.pictures : self.sounds addObject:(__bridge id)sb];
    }
}
- (void)recordingOutputDidStartRecording:(SCRecordingOutput *)output { self.started++; }
- (void)recordingOutputDidFinishRecording:(SCRecordingOutput *)output { self.finished++; }
- (void)recordingOutput:(SCRecordingOutput *)output didFailWithError:(NSError *)error { self.failure = error; }
@end

static void
pump(double seconds)
{
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    for (;;) {
        NSEvent *e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:until inMode:NSDefaultRunLoopMode dequeue:YES];
        if (!e)
            break;
        [NSApp sendEvent:e];
    }
}

/* (long: an emulated system on a busy host is slow) */
static void
wait_for(BOOL (^done)(void))
{
    for (NSDate *end = [NSDate dateWithTimeIntervalSinceNow:60]; !done() && end.timeIntervalSinceNow > 0;)
        pump(0.01);
}

static double
host_time(void)
{
    return CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()));
}

static NSInteger
run(SCStream *stream, BOOL start)
{
    __block BOOL done = NO;
    __block NSInteger code = 0;
    void (^handler)(NSError *) = ^(NSError *e) {
        code = e.code;
        done = YES;
    };
    if (start)
        [stream startCaptureWithCompletionHandler:handler];
    else
        [stream stopCaptureWithCompletionHandler:handler];
    wait_for(^{ return done; });
    return code;
}

static NSURL *
movie_url(void)
{
    static int n;
    NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-rec-%d-%d.mp4", getpid(), n++]]];
    [NSFileManager.defaultManager removeItemAtURL:url error:nil];
    return url;
}

static const char *
colour_in(CMSampleBufferRef sample)
{
    CVPixelBufferRef pb = CMSampleBufferGetImageBuffer(sample);
    if (!pb)
        return NULL;
    CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
    const uint8_t *p = (const uint8_t *)CVPixelBufferGetBaseAddress(pb) + CVPixelBufferGetHeight(pb) * 3 / 5 * CVPixelBufferGetBytesPerRow(pb) +
                       CVPixelBufferGetWidth(pb) / 2 * 4;
    const char *name = p[2] > 200 && p[1] < 60 && p[0] < 60   ? " red"
                       : p[2] < 60 && p[1] < 60 && p[0] > 200 ? " blue"
                       : p[2] < 60 && p[1] > 200 && p[0] < 60 ? " green"
                                                              : " another";
    CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
    return name;
}

/* A movie's tracks, and the colours it shows one after the other. */
static double
print_movie(NSURL *url)
{
    AVURLAsset *asset = [AVURLAsset assetWithURL:url];
    AVAssetTrack *video = [asset tracksWithMediaType:AVMediaTypeVideo].firstObject;
    for (AVAssetTrack *t in asset.tracks) {
        FourCharCode codec = CMFormatDescriptionGetMediaSubType((__bridge CMFormatDescriptionRef)t.formatDescriptions.firstObject);
        printf("  %s %c%c%c%c %gx%g", t.mediaType.UTF8String, codec >> 24, codec >> 16 & 255, codec >> 8 & 255, codec & 255, t.naturalSize.width,
               t.naturalSize.height);
        const AudioStreamBasicDescription *a =
            t == video ? NULL : CMAudioFormatDescriptionGetStreamBasicDescription((__bridge CMFormatDescriptionRef)t.formatDescriptions.firstObject);
        if (a)
            printf(" %g Hz %u channels, as long as the movie %d", a->mSampleRate, a->mChannelsPerFrame,
                   fabs(CMTimeGetSeconds(t.timeRange.duration) - CMTimeGetSeconds(asset.duration)) < 0.1);
        printf("\n");
    }
    if (!video)
        return 0;
    AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:nil];
    AVAssetReaderTrackOutput *output = [AVAssetReaderTrackOutput
        assetReaderTrackOutputWithTrack:video
                         outputSettings:@{(id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA)}];
    [reader addOutput:output];
    [reader startReading];
    CMSampleBufferRef sample;
    const char *last = "";
    printf("  shows");
    while ((sample = [output copyNextSampleBuffer])) {
        const char *name = colour_in(sample);
        if (name) {
            if (strcmp(name, last))
                printf("%s", name);
            last = name;
        }
        CFRelease(sample);
    }
    printf(", status %ld\n", (long)reader.status);
    return CMTimeGetSeconds(asset.duration);
}

/* The colour in the middle of a buffer, as its format has it, against what's expected. */
static void
check_colour(const char *what, CMSampleBufferRef sb, const double expected[3])
{
    CVPixelBufferRef pb = sb ? CMSampleBufferGetImageBuffer(sb) : NULL;
    if (!pb) {
        printf("%s: no picture\n", what);
        return;
    }
    CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
    size_t x = CVPixelBufferGetWidth(pb) / 2, y = CVPixelBufferGetHeight(pb) * 3 / 5;
    OSType f = CVPixelBufferGetPixelFormatType(pb);
    double v[3] = {0};
    if (CVPixelBufferIsPlanar(pb)) {
        BOOL deep = f != '420v' && f != '420f', full = f == '420f' || f == 'xf44' || f == 'xf20';
        size_t down = f == 'xf44' || f == 'x444' ? 1 : 2;
        const uint8_t *yp = (const uint8_t *)CVPixelBufferGetBaseAddressOfPlane(pb, 0) + y * CVPixelBufferGetBytesPerRowOfPlane(pb, 0);
        const uint8_t *cp = (const uint8_t *)CVPixelBufferGetBaseAddressOfPlane(pb, 1) + y / down * CVPixelBufferGetBytesPerRowOfPlane(pb, 1);
        double unit = deep ? 4 : 1, top = deep ? 1023 : 255;
        double raw[3] = {deep ? ((const uint16_t *)yp)[x] >> 6 : yp[x], deep ? ((const uint16_t *)cp)[x / down * 2] >> 6 : cp[x / down * 2],
                         deep ? ((const uint16_t *)cp)[x / down * 2 + 1] >> 6 : cp[x / down * 2 + 1]};
        v[0] = full ? raw[0] / top : (raw[0] - 16 * unit) / (219 * unit);
        for (int c = 1; c < 3; c++)
            v[c] = (raw[c] - 128 * unit) / (full ? top : 224 * unit);
        CFStringRef matrix = CVBufferCopyAttachment(pb, kCVImageBufferYCbCrMatrixKey, NULL);
        BOOL wide = matrix && CFEqual(matrix, kCVImageBufferYCbCrMatrix_ITU_R_2020);
        double kr = wide ? 0.2627 : 0.2126, kb = wide ? 0.0593 : 0.0722;
        double r = v[0] + 2 * (1 - kr) * v[2], b = v[0] + 2 * (1 - kb) * v[1], g = (v[0] - kr * r - kb * b) / (1 - kr - kb);
        v[0] = r, v[1] = g, v[2] = b;
        if (matrix)
            CFRelease(matrix);
    } else {
        const uint8_t *row = (const uint8_t *)CVPixelBufferGetBaseAddress(pb) + y * CVPixelBufferGetBytesPerRow(pb);
        if (f == kCVPixelFormatType_64RGBAHalf) {
            for (int c = 0; c < 3; c++)
                v[c] = ((const __fp16 *)row)[x * 4 + (size_t)c];
        } else if (f == kCVPixelFormatType_ARGB2101010LEPacked) {
            uint32_t w = ((const uint32_t *)row)[x];
            v[0] = (w >> 20 & 1023) / 1023.0, v[1] = (w >> 10 & 1023) / 1023.0, v[2] = (w & 1023) / 1023.0;
        } else {
            v[0] = row[x * 4 + 2] / 255.0, v[1] = row[x * 4 + 1] / 255.0, v[2] = row[x * 4] / 255.0;
        }
    }
    CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
    BOOL right = YES;
    for (int c = 0; c < 3; c++)
        right &= fabs(v[c] - expected[c]) < 0.006;
    CFStringRef transfer = CVBufferCopyAttachment(pb, kCVImageBufferTransferFunctionKey, NULL);
    CFStringRef primaries = CVBufferCopyAttachment(pb, kCVImageBufferColorPrimariesKey, NULL);
    printf("%s: %c%c%c%c %s, %s %s", what, f >> 24, f >> 16 & 255, f >> 8 & 255, f & 255, right ? "right" : "wrong",
           [(__bridge NSString *)primaries UTF8String], [(__bridge NSString *)transfer UTF8String]);
    if (!right)
        printf(" (%.4f %.4f %.4f)", v[0], v[1], v[2]);
    printf("\n");
    if (transfer)
        CFRelease(transfer);
    if (primaries)
        CFRelease(primaries);
}

static void
colours(SCContentFilter *filter, Fill *fill)
{
    /* sRGB (0.2 0.5 0.8) in each space, from Core Graphics on macOS 26.4 */
    const struct {
        const char *what;
        CFStringRef space, matrix;
        OSType format;
        SCCaptureDynamicRange range;
        double expected[3];
    } all[] = {
        {"nothing asked for", NULL, NULL, kCVPixelFormatType_32BGRA, SCCaptureDynamicRangeSDR, {0.2, 0.5, 0.8}},
        {"8-bit video", NULL, NULL, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, SCCaptureDynamicRangeSDR, {0.2, 0.5, 0.8}},
        {"10-bit RGB", NULL, NULL, kCVPixelFormatType_ARGB2101010LEPacked, SCCaptureDynamicRangeSDR, {0.2, 0.5, 0.8}},
        {"Display P3", kCGColorSpaceDisplayP3, NULL, kCVPixelFormatType_32BGRA, SCCaptureDynamicRangeSDR, {0.2833, 0.4934, 0.7772}},
        {"BT.709", kCGColorSpaceITUR_709, NULL, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, SCCaptureDynamicRangeSDR, {0.2417, 0.5261, 0.8104}},
        {"BT.2020", kCGColorSpaceITUR_2020, kCVImageBufferYCbCrMatrix_ITU_R_2020, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
         SCCaptureDynamicRangeSDR, {0.4096, 0.5177, 0.7855}},
        {"linear P3", kCGColorSpaceExtendedLinearDisplayP3, NULL, kCVPixelFormatType_64RGBAHalf, SCCaptureDynamicRangeHDRLocalDisplay,
         {0.0652, 0.2080, 0.5659}},
        {"HDR, half floats", NULL, NULL, kCVPixelFormatType_64RGBAHalf, SCCaptureDynamicRangeHDRLocalDisplay, {0.2833, 0.4934, 0.7772}},
        {"HDR, P3 PQ", NULL, NULL, kCVPixelFormatType_444YpCbCr10BiPlanarFullRange, SCCaptureDynamicRangeHDRLocalDisplay, {0.3223, 0.4244, 0.5221}},
        {"HDR, 2100 PQ", kCGColorSpaceITUR_2100_PQ, kCVImageBufferYCbCrMatrix_ITU_R_2020, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
         SCCaptureDynamicRangeHDRCanonicalDisplay, {0.3723, 0.4234, 0.5210}},
        {"HDR, 2100 HLG", kCGColorSpaceITUR_2100_HLG, kCVImageBufferYCbCrMatrix_ITU_R_2020, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
         SCCaptureDynamicRangeHDRCanonicalDisplay, {0.3309, 0.4383, 0.6655}},
        {"HDR, P3 HLG", kCGColorSpaceDisplayP3_HLG, NULL, kCVPixelFormatType_ARGB2101010LEPacked, SCCaptureDynamicRangeHDRCanonicalDisplay,
         {0.2465, 0.4402, 0.6674}},
    };
    fill.color = [NSColor colorWithSRGBRed:0.2 green:0.5 blue:0.8 alpha:1];
    fill.needsDisplay = YES;
    pump(0.3);
    for (size_t i = 0; i < sizeof all / sizeof *all; i++) {
        SCStreamConfiguration *c = [SCStreamConfiguration new];
        c.width = 200, c.height = 160, c.showsCursor = NO, c.scalesToFit = YES;
        c.pixelFormat = all[i].format;
        c.colorSpaceName = all[i].space;
        c.colorMatrix = all[i].matrix;
        c.captureDynamicRange = all[i].range;
        const char *what = all[i].what;
        const double *expected = all[i].expected;
        __block BOOL done = NO;
        [SCScreenshotManager captureSampleBufferWithFilter:filter configuration:c completionHandler:^(CMSampleBufferRef sb, NSError *e) {
            check_colour(what, sb, expected);
            done = YES;
        }];
        wait_for(^{ return done; });
    }
    SCStreamConfiguration *c =
        [SCStreamConfiguration streamConfigurationWithPreset:SCStreamConfigurationPresetCaptureHDRScreenshotLocalDisplay];
    c.width = 200, c.height = 160, c.showsCursor = NO;
    __block BOOL done = NO;
    [SCScreenshotManager captureImageWithFilter:filter configuration:c completionHandler:^(CGImageRef image, NSError *e) {
        CFStringRef name = CGColorSpaceCopyName(CGImageGetColorSpace(image));
        printf("HDR image: %zu bits a component, floats %d, %s\n", CGImageGetBitsPerComponent(image),
               (CGImageGetBitmapInfo(image) & kCGBitmapFloatComponents) != 0, [(__bridge NSString *)name UTF8String]);
        if (name)
            CFRelease(name);
        done = YES;
    }];
    wait_for(^{ return done; });
}

static SCStreamConfiguration *
stream_config(void)
{
    SCStreamConfiguration *c = [SCStreamConfiguration new];
    c.width = 320, c.height = 240, c.showsCursor = NO, c.scalesToFit = YES;
    c.minimumFrameInterval = CMTimeMake(1, 30);
    return c;
}

/* A colour for a while, and until the stream has seen it. */
static void
show(Fill *fill, NSColor *color, Heard *heard, const char *name)
{
    fill.color = color;
    fill.needsDisplay = YES;
    pump(0.4);
    wait_for(^BOOL {
        @synchronized(heard) {
            const char *seen = heard.pictures.count ? colour_in((__bridge CMSampleBufferRef)heard.pictures.lastObject) : NULL;
            return seen && !strcmp(seen, name);
        }
    });
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        Dl_info library;
        dladdr((__bridge const void *)SCStream.class, &library);
        fprintf(stderr, "ScreenCaptureKit is %s\n", library.dli_fname);
        const char *server = argc > 1 ? argv[1] : "/usr/libexec/finch-windowserver";
        char sock[64];
        snprintf(sock, sizeof sock, "/tmp/finch-srec.%d", getpid());
        setenv(FWS_SOCKET_ENV, sock, 1);
        pid_t pid;
        char *args[] = {(char *)server, "--headless", "--size", "800x600", "--scale", "1", NULL};
        if (posix_spawn(&pid, server, NULL, NULL, args, environ)) {
            printf("can't start %s\n", server);
            return 1;
        }
        BOOL connected = NO;
        for (int i = 0; i < 3000 && !(connected = FWSConnect()); i++)
            usleep(20000);
        if (!connected) {
            /* (never another server's screen) */
            printf("no window server\n");
            kill(pid, SIGTERM);
            return 1;
        }
        FWSSetCursorVisible(false);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        [NSApp finishLaunching];
        NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(100, 100, 320, 240) styleMask:NSWindowStyleMaskBorderless
                                                         backing:NSBackingStoreBuffered
                                                           defer:NO];
        window.releasedWhenClosed = NO;
        window.title = @"Recorded";
        Fill *fill = [[Fill alloc] initWithFrame:NSZeroRect];
        fill.color = NSColor.redColor;
        window.contentView = fill;
        [window makeKeyAndOrderFront:nil];
        pump(0.4);
        __block SCContentFilter *filter = nil;
        __block BOOL done = NO;
        [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:YES
                                                     completionHandler:^(SCShareableContent *content, NSError *e) {
                                                         for (SCWindow *w in content.windows)
                                                             if (w.windowID == (CGWindowID)window.windowNumber)
                                                                 filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:w];
                                                         done = YES;
                                                     }];
        wait_for(^{ return done; });
        printf("window found %d\n", filter != nil);

        /* recorded from the start, with sound */
        Heard *heard = [Heard new];
        SCStreamConfiguration *c = stream_config();
        c.capturesAudio = YES;
        SCStream *stream = [[SCStream alloc] initWithFilter:filter configuration:c delegate:nil];
        /* (one queue, so in order: without any, the buffers come on a concurrent one) */
        dispatch_queue_t in_order = dispatch_queue_create("heard", DISPATCH_QUEUE_SERIAL);
        [stream addStreamOutput:heard type:SCStreamOutputTypeScreen sampleHandlerQueue:in_order error:nil];
        [stream addStreamOutput:heard type:SCStreamOutputTypeAudio sampleHandlerQueue:in_order error:nil];
        SCRecordingOutputConfiguration *rc = [SCRecordingOutputConfiguration new];
        NSURL *first = rc.outputURL = movie_url();
        SCRecordingOutput *recording = [[SCRecordingOutput alloc] initWithConfiguration:rc delegate:heard];
        NSError *error = nil;
        printf("recording added %d", [stream addRecordingOutput:recording error:&error]);
        printf(", a second %d", [stream addRecordingOutput:[[SCRecordingOutput alloc] initWithConfiguration:rc delegate:heard] error:&error]);
        printf(" %ld\n", (long)error.code);
        printf("started %ld\n", (long)run(stream, YES));
        show(fill, NSColor.redColor, heard, " red");
        show(fill, NSColor.blueColor, heard, " blue");
        wait_for(^BOOL { return heard.started && CMTimeGetSeconds(recording.recordedDuration) > 0.3; });
        printf("so far: started %d, has a length %d\n", heard.started, CMTimeGetSeconds(recording.recordedDuration) > 0.3);
        show(fill, NSColor.greenColor, heard, " green");
        /* the movie is from the first picture to the stop, which is somewhere between these two */
        double before = host_time();
        printf("stopped %ld\n", (long)run(stream, NO));
        double after = host_time();
        wait_for(^BOOL { return heard.finished || heard.failure; });
        printf("finished %d, failure %ld, has a size %d\n", heard.finished, (long)heard.failure.code, recording.recordedFileSize > 1000);
        double length = print_movie(first);
        double began = heard.pictures.count
            ? CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp((__bridge CMSampleBufferRef)heard.pictures.firstObject)) : 0;
        BOOL right = length > before - began - 0.05 && length < after - began + 0.05;
        printf("  as long as it took %d\n", right);
        if (!right)
            printf("  (%.3f, not %.3f to %.3f)\n", length, before - began, after - began);

        /* the sound that came along */
        BOOL whole = YES, silent = YES;
        CMTime next = kCMTimeInvalid;
        for (id each in heard.sounds) {
            CMSampleBufferRef sb = (__bridge CMSampleBufferRef)each;
            CMTime at = CMSampleBufferGetPresentationTimeStamp(sb);
            whole &= !CMTIME_IS_VALID(next) || CMTimeCompare(at, next) == 0;
            next = CMTimeAdd(at, CMSampleBufferGetDuration(sb));
            size_t size = CMBlockBufferGetDataLength(CMSampleBufferGetDataBuffer(sb));
            NSMutableData *bytes = [NSMutableData dataWithLength:size];
            CMBlockBufferCopyDataBytes(CMSampleBufferGetDataBuffer(sb), 0, size, bytes.mutableBytes);
            silent &= [bytes isEqual:[NSMutableData dataWithLength:size]];
        }
        CMSampleBufferRef sound = (__bridge CMSampleBufferRef)heard.sounds.firstObject;
        const AudioStreamBasicDescription *a =
            sound ? CMAudioFormatDescriptionGetStreamBasicDescription(CMSampleBufferGetFormatDescription(sound)) : NULL;
        if (a)
            printf("sound: %g Hz %u channels %u bits flags %x, %ld frames of %zu bytes; whole %d silent %d, enough %d\n", a->mSampleRate,
                   a->mChannelsPerFrame, a->mBitsPerChannel, a->mFormatFlags, (long)CMSampleBufferGetNumSamples(sound),
                   CMBlockBufferGetDataLength(CMSampleBufferGetDataBuffer(sound)), whole, silent, heard.sounds.count > 40);

        /* added to a stream that runs, of a window that doesn't change; and taken away */
        heard = [Heard new];
        stream = [[SCStream alloc] initWithFilter:filter configuration:stream_config() delegate:nil];
        Heard *seen = [Heard new];
        [stream addStreamOutput:seen type:SCStreamOutputTypeScreen sampleHandlerQueue:nil error:nil];
        run(stream, YES);
        wait_for(^BOOL { return seen.pictures.count > 0; });
        pump(0.3);
        NSURL *second = rc.outputURL = movie_url();
        recording = [[SCRecordingOutput alloc] initWithConfiguration:rc delegate:heard];
        double times[4] = {host_time()};
        BOOL added = [stream addRecordingOutput:recording error:nil];
        times[1] = host_time();
        printf("added while running %d\n", added);
        pump(0.5);
        times[2] = host_time();
        BOOL removed = [stream removeRecordingOutput:recording error:nil];
        times[3] = host_time();
        printf("removed %d, again %d\n", removed, [stream removeRecordingOutput:recording error:nil]);
        wait_for(^BOOL { return heard.finished || heard.failure; });
        length = print_movie(second);
        printf("  finished %d, as long as it was there %d\n", heard.finished, length > times[2] - times[1] - 0.05 && length < times[3] - times[0] + 0.05);
        /* over a movie that's there */
        heard = [Heard new];
        recording = [[SCRecordingOutput alloc] initWithConfiguration:rc delegate:heard];
        [stream addRecordingOutput:recording error:nil];
        wait_for(^BOOL { return heard.finished || heard.failure; });
        printf("over a file: finished %d, failed %d\n", heard.finished, heard.failure != nil);
        run(stream, NO);

        /* what can't be */
        rc.outputURL = movie_url();
        rc.videoCodecType = AVVideoCodecTypeHEVC;
        printf("HEVC %d\n", [stream addRecordingOutput:[[SCRecordingOutput alloc] initWithConfiguration:rc delegate:heard] error:nil]);
        rc.videoCodecType = AVVideoCodecTypeH264;
        SCStreamConfiguration *bright =
            [SCStreamConfiguration streamConfigurationWithPreset:SCStreamConfigurationPresetCaptureHDRStreamLocalDisplay];
        bright.width = 320, bright.height = 240;
        stream = [[SCStream alloc] initWithFilter:filter configuration:bright delegate:nil];
        printf("HDR recorded %d\n", [stream addRecordingOutput:[[SCRecordingOutput alloc] initWithConfiguration:rc delegate:heard] error:nil]);
        heard = [Heard new];
        [stream addStreamOutput:heard type:SCStreamOutputTypeScreen sampleHandlerQueue:nil error:nil];
        printf("HDR stream %ld", (long)run(stream, YES));
        wait_for(^BOOL { return heard.pictures.count > 0; });
        run(stream, NO);
        CVPixelBufferRef pb = heard.pictures.count ? CMSampleBufferGetImageBuffer((__bridge CMSampleBufferRef)heard.pictures.firstObject) : NULL;
        printf(", 10-bit 4:4:4 %d\n", pb && CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_444YpCbCr10BiPlanarFullRange);
        c = stream_config();
        c.captureMicrophone = YES;
        printf("microphone %ld\n", (long)run([[SCStream alloc] initWithFilter:filter configuration:c delegate:nil], YES));
        c = stream_config();
        c.capturesAudio = YES, c.sampleRate = 12345;
        printf("an odd rate %ld\n", (long)run([[SCStream alloc] initWithFilter:filter configuration:c delegate:nil], YES));

        colours(filter, fill);
        [NSFileManager.defaultManager removeItemAtURL:first error:nil];
        [NSFileManager.defaultManager removeItemAtURL:second error:nil];
        kill(pid, SIGTERM);
        unlink(sock);
    }
    return 0;
}
