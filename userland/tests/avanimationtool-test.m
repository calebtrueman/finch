/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * AVVideoCompositionCoreAnimationTool: composed frames shown in layers, and layers as a track of their own, read,
 * exported and refused where macOS refuses them. Prints what a grid of places looks like at each time, coarsely (none,
 * some and all of each colour and of the alpha), to be the same with Apple's frameworks and Finch's.
 */
#import "avfoundation-overlay-test.h"
#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#include <stdio.h>

typedef AVVideoCompositionCoreAnimationTool Tool;
/* Makes a tool, and may change the layer instructions. */
typedef Tool * (^Make)(NSMutableArray<AVVideoCompositionLayerInstruction *> *instructions);

#define TRY(what, ...)                                                                 \
    @try {                                                                             \
        __VA_ARGS__                                                                    \
    } @catch (NSException * e) {                                                       \
        printf("%s: %s %s\n", what, e.name.UTF8String, e.reason.UTF8String);           \
    }

static NSURL *movie;

static CALayer *
box(CGRect frame, CGFloat r, CGFloat g, CGFloat b)
{
    CALayer *l = [CALayer layer];
    l.frame = frame;
    CGColorRef c = CGColorCreateSRGB(r, g, b, 1);
    l.backgroundColor = c;
    CGColorRelease(c);
    return l;
}

static char
level(uint8_t v)
{
    return v < 100 ? '.' : v < 168 ? '-' : '#';
}

static void
print_grid(double time, CVPixelBufferRef frame)
{
    CVPixelBufferLockBaseAddress(frame, kCVPixelBufferLock_ReadOnly);
    size_t w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame), row = CVPixelBufferGetBytesPerRow(frame);
    const uint8_t *p = CVPixelBufferGetBaseAddress(frame);
    printf("  %.3f %zux%zu", time, w, h);
    for (size_t y = 0; y < 4; y++) {
        printf(" |");
        for (size_t x = 0; x < 6; x++) {
            const uint8_t *q = p + (2 * y + 1) * h / 8 * row + (2 * x + 1) * w / 12 * 4;
            printf(" %c%c%c%c", level(q[2]), level(q[1]), level(q[0]), level(q[3]));
        }
    }
    printf("\n");
    CVPixelBufferUnlockBaseAddress(frame, kCVPixelBufferLock_ReadOnly);
}

static AVMutableVideoComposition *
compose(AVAsset *asset, Make make)
{
    AVAssetTrack *track = [asset tracksWithMediaType:AVMediaTypeVideo].firstObject;
    AVMutableVideoComposition *c = [AVMutableVideoComposition videoComposition];
    c.renderSize = CGSizeMake(96, 64);
    c.frameDuration = CMTimeMake(1, 4);
    AVMutableVideoCompositionInstruction *i = [AVMutableVideoCompositionInstruction videoCompositionInstruction];
    i.timeRange = CMTimeRangeMake(kCMTimeZero, asset.duration);
    CGColorRef blue = CGColorCreateSRGB(0, 0, 1, 1);
    i.backgroundColor = blue;
    CGColorRelease(blue);
    NSMutableArray *layers = [NSMutableArray arrayWithObject:[AVMutableVideoCompositionLayerInstruction videoCompositionLayerInstructionWithAssetTrack:track]];
    c.animationTool = make(layers);
    i.layerInstructions = layers;
    c.instructions = @[ i ];
    return c;
}

static void
read_frames(const char *name, Make make)
{
    @autoreleasepool {
        AVURLAsset *asset = [AVURLAsset assetWithURL:movie];
        AVMutableVideoComposition *c = compose(asset, make);
        printf("%s: valid %d\n", name, [c isValidForAsset:asset timeRange:CMTimeRangeMake(kCMTimeZero, asset.duration) validationDelegate:nil]);
        AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:NULL];
        AVAssetReaderVideoCompositionOutput *output = [AVAssetReaderVideoCompositionOutput
            assetReaderVideoCompositionOutputWithVideoTracks:[asset tracksWithMediaType:AVMediaTypeVideo]
                                               videoSettings:@{(id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA)}];
        output.videoComposition = c;
        [reader addOutput:output];
        [reader startReading];
        for (CMSampleBufferRef sb; (sb = [output copyNextSampleBuffer]); CFRelease(sb))
            print_grid(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb)), CMSampleBufferGetImageBuffer(sb));
        printf("  status %ld, error %ld\n", (long)reader.status, (long)reader.error.code);
    }
}

static Make in_a_corner = ^Tool *(NSMutableArray *instructions) {
    CALayer *stage = box(CGRectMake(0, 0, 96, 64), 0, 1, 0), *video = [CALayer layer];
    video.frame = CGRectMake(16, 16, 64, 32);
    [stage addSublayer:video];
    [stage addSublayer:box(CGRectMake(0, 0, 16, 16), 1, 0, 0)];
    return [Tool videoCompositionCoreAnimationToolWithPostProcessingAsVideoLayer:video inLayer:stage];
};

static void
elsewhere(void)
{
    AVURLAsset *asset = [AVURLAsset assetWithURL:movie];
    AVMutableVideoComposition *c = compose(asset, in_a_corner);
    AVAssetImageGenerator *g = [AVAssetImageGenerator assetImageGeneratorWithAsset:asset];
    g.videoComposition = c;
    CGImageRef image = [g copyCGImageAtTime:kCMTimeZero actualTime:NULL error:NULL];
    printf("an image: %zux%zu\n", CGImageGetWidth(image), CGImageGetHeight(image));
    CGImageRelease(image);
    TRY("a player's item", [AVPlayerItem playerItemWithAsset:asset].videoComposition = c;)
    NSURL *out = [movie URLByAppendingPathExtension:@"mov"];
    AVAssetExportSession *session = [AVAssetExportSession exportSessionWithAsset:asset presetName:AVAssetExportPresetHighestQuality];
    session.videoComposition = c;
    session.outputURL = out;
    session.outputFileType = AVFileTypeQuickTimeMovie;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [session exportAsynchronouslyWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    printf("exported: status %ld, error %ld\n", (long)session.status, (long)session.error.code);
    asset = [AVURLAsset assetWithURL:out];
    AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:NULL];
    AVAssetReaderTrackOutput *output =
        [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:[asset tracksWithMediaType:AVMediaTypeVideo].firstObject
                                                   outputSettings:@{(id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA)}];
    [reader addOutput:output];
    [reader startReading];
    for (CMSampleBufferRef sb; (sb = [output copyNextSampleBuffer]); CFRelease(sb))
        if (CMSampleBufferGetImageBuffer(sb))
            print_grid(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb)), CMSampleBufferGetImageBuffer(sb));
    [NSFileManager.defaultManager removeItemAtURL:out error:NULL];
}

int
main(void)
{
    @autoreleasepool {
        setbuf(stdout, NULL);
        Dl_info i = {0};
        dladdr((__bridge const void *)[AVAsset class], &i);
        fprintf(stderr, "AVFoundation: %s\n", i.dli_fname);
        movie = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:[NSString stringWithFormat:@"finch-tool-%d.mov", getpid()]];
        [AVFoundationOverlayTestMovie() writeToURL:movie atomically:YES];

        static id none;
        TRY("no video layer", printf("%d\n", [Tool videoCompositionCoreAnimationToolWithPostProcessingAsVideoLayer:none inLayer:none] != nil);)
        printf("no layers %d, track 0 %d, bare %d\n",
               [Tool videoCompositionCoreAnimationToolWithPostProcessingAsVideoLayers:@[] inLayer:[CALayer layer]] != nil,
               [Tool videoCompositionCoreAnimationToolWithAdditionalLayer:[CALayer layer] asTrackID:0] != nil, [[Tool alloc] init] != nil);

        read_frames("no tool", ^Tool *(NSMutableArray *instructions) { return nil; });
        read_frames("in a corner", in_a_corner);
        read_frames("flipped", ^Tool *(NSMutableArray *instructions) {
            CALayer *stage = box(CGRectMake(0, 0, 96, 64), 0, 1, 0), *video = [CALayer layer];
            stage.geometryFlipped = YES;
            video.frame = CGRectMake(0, 0, 64, 32);
            [stage addSublayer:video];
            [stage addSublayer:box(CGRectMake(0, 0, 16, 16), 1, 0, 0)];
            return [Tool videoCompositionCoreAnimationToolWithPostProcessingAsVideoLayer:video inLayer:stage];
        });
        read_frames("twice", ^Tool *(NSMutableArray *instructions) {
            CALayer *stage = box(CGRectMake(0, 0, 96, 64), 0, 1, 0), *one = [CALayer layer], *other = [CALayer layer];
            one.frame = CGRectMake(0, 0, 48, 32);
            other.frame = CGRectMake(48, 32, 48, 32);
            [stage addSublayer:one];
            [stage addSublayer:other];
            return [Tool videoCompositionCoreAnimationToolWithPostProcessingAsVideoLayers:@[ one, other ] inLayer:stage];
        });
        read_frames("smaller than the frame", ^Tool *(NSMutableArray *instructions) {
            CALayer *stage = [CALayer layer], *video = [CALayer layer];
            stage.frame = CGRectMake(16, 0, 48, 32);
            video.frame = CGRectMake(0, 0, 32, 32);
            [stage addSublayer:video];
            return [Tool videoCompositionCoreAnimationToolWithPostProcessingAsVideoLayer:video inLayer:stage];
        });
        static const char *const animated[] = {"fades from the start", "fades from no time", "fades from 0.5", "fades and stays"};
        for (int k = 0; k < 4; k++)
            read_frames(animated[k], ^Tool *(NSMutableArray *instructions) {
                CALayer *stage = box(CGRectMake(0, 0, 96, 64), 0, 1, 0), *video = [CALayer layer], *fading = box(CGRectMake(0, 0, 96, 32), 1, 0, 0);
                video.frame = CGRectMake(0, 32, 96, 32);
                [stage addSublayer:video];
                [stage addSublayer:fading];
                CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"opacity"];
                a.fromValue = @1;
                a.toValue = @0;
                a.duration = k == 3 ? 0.5 : 1;
                if (k == 0 || k == 3)
                    a.beginTime = AVCoreAnimationBeginTimeAtZero;
                if (k == 2)
                    a.beginTime = 0.5;
                if (k == 3) {
                    a.removedOnCompletion = NO;
                    a.fillMode = kCAFillModeForwards;
                }
                [fading addAnimation:a forKey:@"fade"];
                return [Tool videoCompositionCoreAnimationToolWithPostProcessingAsVideoLayer:video inLayer:stage];
            });
        static const char *const extra[] = {"a track above", "a track below", "a track that isn't used", "a track moved, at half"};
        for (int k = 0; k < 4; k++)
            read_frames(extra[k], ^Tool *(NSMutableArray *instructions) {
                CALayer *stage = box(CGRectMake(0, 0, 48, 32), 1, 1, 0);
                [stage addSublayer:box(CGRectMake(0, 0, 16, 16), 1, 0, 0)];
                AVMutableVideoCompositionLayerInstruction *layer = [AVMutableVideoCompositionLayerInstruction videoCompositionLayerInstruction];
                layer.trackID = 9;
                if (k == 3) {
                    [layer setTransform:CGAffineTransformMakeTranslation(32, 0) atTime:kCMTimeZero];
                    [layer setOpacity:0.5 atTime:kCMTimeZero];
                }
                if (k != 2)
                    [instructions insertObject:layer atIndex:k == 1];
                return [Tool videoCompositionCoreAnimationToolWithAdditionalLayer:stage asTrackID:9];
            });
        elsewhere();
        [NSFileManager.defaultManager removeItemAtURL:movie error:NULL];
    }
    return 0;
}
