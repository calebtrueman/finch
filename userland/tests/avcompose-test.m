/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-avcompose-test: compositions made of real clips, and what they play: every edit's
 * segments, the frames and the sound read back, layers with opacity, transforms and
 * crops, custom compositors, Core Image filters, and audio mixes. Run against Apple's and
 * Finch's to compare (tools/host-tests.sh); pictures are told by their colour and sound by
 * its loudness, so the lines don't depend on a codec's last bit.
 */
#import "avclips.h"
#import <CoreImage/CoreImage.h>
#include <dlfcn.h>

#define RANGE(a, b, c, d) CMTimeRangeMake(CMTimeMake(a, b), CMTimeMake(c, d))

static void
edits(AVAsset *x, AVAsset *y)
{
    NSError *error = nil;
    AVMutableComposition *c = [AVMutableComposition composition];
#define STEP(text, call)                              \
    printf("%s: ", text);                             \
    error = nil;                                      \
    printf("%d %ld, ", call, (long)error.code);       \
    print_tracks(c)
    STEP("an asset", [c insertTimeRange:RANGE(0, 1, 1, 2) ofAsset:x atTime:kCMTimeZero error:&error]);
    STEP("another in the middle", [c insertTimeRange:RANGE(1, 10, 1, 3) ofAsset:y atTime:CMTimeMake(1, 4) error:&error]);
    STEP("at the end", [c insertTimeRange:RANGE(0, 1, 1, 5) ofAsset:y atTime:c.duration error:&error]);
    STEP("past the end", [c insertTimeRange:RANGE(0, 1, 1, 5) ofAsset:x atTime:CMTimeMake(2, 1) error:&error]);
    [c removeTimeRange:RANGE(1, 5, 1, 2)];
    printf("less: ");
    print_tracks(c);
    [c scaleTimeRange:RANGE(1, 10, 1, 5) toDuration:CMTimeMake(3, 5)];
    printf("slower: ");
    print_tracks(c);
    [c insertEmptyTimeRange:RANGE(1, 4, 1, 8)];
    printf("a gap: ");
    print_tracks(c);

    c = [AVMutableComposition composition];
    AVMutableCompositionTrack *v = [c addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:kCMPersistentTrackID_Invalid];
    AVAssetTrack *source = track_of(x, AVMediaTypeVideo);
    printf("no segments: ");
    print_tracks(c);
    STEP("longer than its source", [v insertTimeRange:RANGE(1, 2, 1, 1) ofTrack:source atTime:kCMTimeZero error:&error]);
    STEP("within", [v insertTimeRange:RANGE(1, 5, 1, 5) ofTrack:source atTime:CMTimeMake(1, 4) error:&error]);
    STEP("far", [v insertTimeRange:RANGE(2, 5, 1, 5) ofTrack:source atTime:CMTimeMake(3, 1) error:&error]);
    STEP("at the end", [v insertTimeRange:RANGE(2, 5, 1, 5) ofTrack:source atTime:kCMTimeInvalid error:&error]);
    AVMutableCompositionTrack *first = v;
    c = [AVMutableComposition composition];
    v = [c addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:kCMPersistentTrackID_Invalid];
    STEP("of a composition", [v insertTimeRange:RANGE(1, 10, 1, 1) ofTrack:first atTime:kCMTimeZero error:&error]);
    v = [c addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:kCMPersistentTrackID_Invalid];
    STEP("all of it", [v insertTimeRange:source.timeRange ofTrack:source atTime:kCMTimeZero error:&error]);
    [v scaleTimeRange:v.timeRange toDuration:CMTimeMake(1, 5)];
    printf("faster: ");
    print_tracks(c);
}

static void
playing(AVAsset *x, AVAsset *y)
{
    AVMutableComposition *c = [AVMutableComposition composition];
    AVMutableCompositionTrack *v = [c addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:kCMPersistentTrackID_Invalid];
    AVMutableCompositionTrack *a = [c addMutableTrackWithMediaType:AVMediaTypeAudio preferredTrackID:kCMPersistentTrackID_Invalid];
    CMTimeRange half = RANGE(1, 5, 3, 10);
    [v insertTimeRange:half ofTrack:track_of(x, AVMediaTypeVideo) atTime:kCMTimeZero error:nil];
    [a insertTimeRange:half ofTrack:track_of(x, AVMediaTypeAudio) atTime:kCMTimeZero error:nil];
    [v insertTimeRange:half ofTrack:track_of(y, AVMediaTypeVideo) atTime:CMTimeMake(1, 2) error:nil];
    [a insertTimeRange:half ofTrack:track_of(y, AVMediaTypeAudio) atTime:CMTimeMake(1, 2) error:nil];
    printf("cut together:\n");
    print_frames(c, [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:v outputSettings:bgra()], kCMTimeRangeInvalid, 80, 60);
    print_loudness(read_audio(c, [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:a outputSettings:float_audio()], 2, 44100), 2, 44100, 0);
    printf("a part:\n");
    print_frames(c, [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:v outputSettings:bgra()], RANGE(1, 5, 2, 5), 80, 60);

    AVMutableCompositionTrack *other = [c addMutableTrackWithMediaType:AVMediaTypeAudio preferredTrackID:kCMPersistentTrackID_Invalid];
    [other insertTimeRange:RANGE(0, 1, 4, 5) ofTrack:track_of(y, AVMediaTypeAudio) atTime:kCMTimeZero error:nil];
    AVMutableAudioMix *mix = [AVMutableAudioMix audioMix];
    AVMutableAudioMixInputParameters *silent = [AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:a];
    [silent setVolume:0 atTime:kCMTimeZero];
    AVMutableAudioMixInputParameters *fading = [AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:other];
    [fading setVolumeRampFromStartVolume:1 toEndVolume:0 timeRange:RANGE(1, 5, 2, 5)];
    mix.inputParameters = @[ silent, fading ];
    AVAssetReaderAudioMixOutput *mixed = [AVAssetReaderAudioMixOutput assetReaderAudioMixOutputWithAudioTracks:@[ a, other ] audioSettings:float_audio()];
    mixed.audioMix = mix;
    printf("mixed, one fading:\n");
    NSData *sound = read_audio(c, mixed, 2, 44100);
    print_loudness(sound, 2, 44100, 0);
    print_loudness(sound, 2, 44100, 1);

    [c scaleTimeRange:RANGE(0, 1, 3, 10) toDuration:CMTimeMake(3, 5)];
    printf("half as fast:\n");
    print_frames(c, [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:v outputSettings:bgra()], kCMTimeRangeInvalid, 80, 60);
}

static AVMutableVideoComposition *
composition_over(CMTime duration, NSArray *layers)
{
    AVMutableVideoComposition *vc = [AVMutableVideoComposition videoComposition];
    vc.renderSize = CGSizeMake(320, 240);
    vc.frameDuration = CMTimeMake(1, 10);
    AVMutableVideoCompositionInstruction *instruction = [AVMutableVideoCompositionInstruction videoCompositionInstruction];
    instruction.timeRange = CMTimeRangeMake(kCMTimeZero, duration);
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGFloat red[] = {1, 0, 0, 1};
    CGColorRef color = CGColorCreate(space, red);
    instruction.backgroundColor = color;
    CGColorRelease(color);
    CGColorSpaceRelease(space);
    instruction.layerInstructions = layers;
    vc.instructions = @[ instruction ];
    return vc;
}

static AVAssetReaderVideoCompositionOutput *
composed(NSArray *tracks, AVVideoComposition *vc)
{
    AVAssetReaderVideoCompositionOutput *output = [AVAssetReaderVideoCompositionOutput assetReaderVideoCompositionOutputWithVideoTracks:tracks
                                                                                                                          videoSettings:bgra()];
    output.videoComposition = vc;
    return output;
}

/* Colours at points of every frame, against what they should be. */
static void
check_points(AVAsset *asset, AVAssetReaderOutput *output, const char *what, size_t count, const size_t (*points)[2], int off,
             void (^expected)(double time, size_t point, int bgr[3]))
{
    AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:nil];
    [reader addOutput:output];
    [reader startReading];
    CMSampleBufferRef sample;
    int frames = 0, wrong = 0;
    while ((sample = [output copyNextSampleBuffer])) {
        CVPixelBufferRef buffer = CMSampleBufferGetImageBuffer(sample);
        double time = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample));
        for (size_t i = 0; buffer && i < count; i++) {
            int seen[3] = {-1, -1, -1}, wanted[3];
            color_at(buffer, points[i][0], points[i][1], seen);
            expected(time, i, wanted);
            if (!near_color(seen, wanted, off)) {
                wrong++;
                printf("  %.3f (%zu,%zu): %d,%d,%d, not %d,%d,%d\n", time, points[i][0], points[i][1], seen[0], seen[1], seen[2], wanted[0],
                       wanted[1], wanted[2]);
            }
        }
        frames++;
        CFRelease(sample);
    }
    printf("%s: %d frames, %d points wrong, status %ld\n", what, frames, wrong, (long)reader.status);
}

static void
layers(AVAsset *x, AVAsset *y)
{
    AVMutableComposition *c = [AVMutableComposition composition];
    AVMutableCompositionTrack *v = [c addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:kCMPersistentTrackID_Invalid];
    AVMutableCompositionTrack *w = [c addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:kCMPersistentTrackID_Invalid];
    CMTimeRange all = RANGE(0, 1, 4, 5);
    [v insertTimeRange:all ofTrack:track_of(x, AVMediaTypeVideo) atTime:kCMTimeZero error:nil];
    [w insertTimeRange:RANGE(0, 1, 2, 5) ofTrack:track_of(y, AVMediaTypeVideo) atTime:kCMTimeZero error:nil];
    [w scaleTimeRange:w.timeRange toDuration:CMTimeMake(4, 5)];
    AVMutableVideoCompositionLayerInstruction *top = [AVMutableVideoCompositionLayerInstruction videoCompositionLayerInstructionWithAssetTrack:v];
    AVMutableVideoCompositionLayerInstruction *under = [AVMutableVideoCompositionLayerInstruction videoCompositionLayerInstructionWithAssetTrack:w];
    [top setOpacityRampFromStartOpacity:1 toEndOpacity:0 timeRange:RANGE(0, 1, 1, 2)];
    [under setTransform:CGAffineTransformMakeTranslation(80, 40) atTime:kCMTimeZero];
    AVMutableVideoComposition *vc = composition_over(all.duration, @[ top, under ]);
    const size_t points[][2] = {{40, 20}, {120, 80}, {200, 100}, {300, 220}};
    check_points(c, composed(@[ v, w ], vc), "fading over another", 4, points, 6, ^(double time, size_t point, int bgr[3]) {
        int a[3], b[3], red[3] = {0, 0, 255};
        picture_color((int)(time * 30 + 0.01), a);
        picture_color((int)(time * 15 + 0.01), b);
        double opacity = MAX(0, 1 - time * 2);
        BOOL first = point < 2;
        const int *behind = point == 1 || point == 2 ? b : red;
        for (int k = 0; k < 3; k++)
            bgr[k] = first ? (int)lround(a[k] * opacity + behind[k] * (1 - opacity)) : behind[k];
    });
    printf("read as frames:\n");
    print_frames(c, composed(@[ v, w ], vc), RANGE(1, 4, 1, 3), 200, 100);

    top = [AVMutableVideoCompositionLayerInstruction videoCompositionLayerInstructionWithAssetTrack:v];
    [top setCropRectangle:CGRectMake(40, 30, 80, 60) atTime:kCMTimeZero];
    [top setTransform:CGAffineTransformMake(0, 2, -2, 0, 240, 0) atTime:kCMTimeZero];
    vc = composition_over(all.duration, @[ top ]);
    const size_t turned[][2] = {{120, 160}, {70, 90}, {170, 230}, {50, 160}, {190, 160}, {120, 60}};
    check_points(c, composed(@[ v ], vc), "cropped, turned and larger", 6, turned, 6, ^(double time, size_t point, int bgr[3]) {
        picture_color((int)(time * 30 + 0.01), bgr);
        if (point > 2)
            bgr[0] = bgr[1] = 0, bgr[2] = 255;
    });
    top = [AVMutableVideoCompositionLayerInstruction videoCompositionLayerInstructionWithAssetTrack:v];
    [top setTransformRampFromStartTransform:CGAffineTransformIdentity toEndTransform:CGAffineTransformMakeScale(2, 2) timeRange:RANGE(0, 1, 2, 5)];
    vc = composition_over(all.duration, @[ top ]);
    static const size_t growing[][2] = {{80, 60}, {195, 145}, {235, 175}, {300, 220}};
    check_points(c, composed(@[ v ], vc), "growing", 4, growing, 6, ^(double time, size_t point, int bgr[3]) {
        picture_color((int)(time * 30 + 0.01), bgr);
        double scale = MIN(2, 1 + time / 0.4);
        if (growing[point][0] >= 160 * scale)
            bgr[0] = bgr[1] = 0, bgr[2] = 255;
    });

    printf("an instruction too short: ");
    ((AVMutableVideoCompositionInstruction *)vc.instructions[0]).timeRange = RANGE(0, 1, 1, 2);
    print_frames(c, composed(@[ v ], vc), kCMTimeRangeInvalid, 80, 60);
    @try {
        vc.renderScale = 0.5;
        composed(@[ v ], vc);
        printf("a render scale is taken\n");
    } @catch (NSException *e) {
        printf("a render scale raises %s\n", e.name.UTF8String);
    }
    AVVideoComposition *own = [AVVideoComposition videoCompositionWithPropertiesOfAsset:c];
    printf("its own: %gx%g every %s\n", own.renderSize.width, own.renderSize.height, time_text(own.frameDuration));
    for (AVVideoCompositionInstruction *i in own.instructions) {
        printf(" %s+%s:", time_text(i.timeRange.start), time_text(i.timeRange.duration));
        for (AVVideoCompositionLayerInstruction *l in i.layerInstructions)
            printf(" %d", l.trackID);
        printf("\n");
    }
}

@interface Compositor : NSObject <AVVideoCompositing>
@end

@implementation Compositor {
    AVVideoCompositionRenderContext *_context;
    int _requests;
    NSMutableString *_log;
}
- (instancetype)init
{
    if ((self = [super init]))
        _log = [NSMutableString string];
    return self;
}
- (NSMutableString *)log { return _log; }
- (NSDictionary *)sourcePixelBufferAttributes { return bgra(); }
- (NSDictionary *)requiredPixelBufferAttributesForRenderContext { return bgra(); }
- (void)renderContextChanged:(AVVideoCompositionRenderContext *)context
{
    _context = context;
    printf(" context %gx%g scale %g pixels %ld:%ld edges %g high quality %d composition %d\n", context.size.width, context.size.height,
           context.renderScale, (long)context.pixelAspectRatio.horizontalSpacing, (long)context.pixelAspectRatio.verticalSpacing,
           context.edgeWidths.left, context.highQualityRendering, context.videoComposition != nil);
}
- (void)startVideoCompositionRequest:(AVAsynchronousVideoCompositionRequest *)request
{
    CVPixelBufferRef source = [request sourceFrameByTrackID:request.sourceTrackIDs.firstObject.intValue];
    if (_requests < 5)
        [_log appendFormat:@" %s tracks %lu picture %d of another %d instruction %d the context's %d\n", time_text(request.compositionTime),
           (unsigned long)request.sourceTrackIDs.count, source ? picture_at(source, 80, 60) : -1, [request sourceFrameByTrackID:77] != NULL,
           request.videoCompositionInstruction != nil, request.renderContext == _context];
    if (++_requests == 5) {
        [request finishWithError:[NSError errorWithDomain:@"a compositor" code:7 userInfo:nil]];
        return;
    }
    CVPixelBufferRef out = [request.renderContext newPixelBuffer];
    int color[3];
    picture_color(20 - _requests, color);
    draw_color(out, color);
    [request finishWithComposedVideoFrame:out];
    CVPixelBufferRelease(out);
}
@end

static void
compositors(AVAsset *x)
{
    AVAssetTrack *track = track_of(x, AVMediaTypeVideo);
    AVMutableVideoComposition *vc = composition_over(x.duration, @[ [AVMutableVideoCompositionLayerInstruction videoCompositionLayerInstructionWithAssetTrack:track] ]);
    vc.customVideoCompositorClass = Compositor.class;
    printf("a compositor:\n");
    AVAssetReaderVideoCompositionOutput *output = composed(@[ track ], vc);
    printf(" is a %s\n", NSStringFromClass([(id)output.customVideoCompositor class]).UTF8String);
    /* (macOS asks ahead of what's read, so how many frames come before the error isn't fixed) */
    AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:x error:nil];
    [reader addOutput:output];
    [reader startReading];
    CMSampleBufferRef sample;
    for (int i = 0; (sample = [output copyNextSampleBuffer]); i++) {
        if (i < 3)
            printf(" %s:%d\n", time_text(CMSampleBufferGetPresentationTimeStamp(sample)), picture_at(CMSampleBufferGetImageBuffer(sample), 80, 60));
        CFRelease(sample);
    }
    printf(" status %ld error %s %ld\n", (long)reader.status, reader.error.domain.UTF8String, (long)reader.error.code);
    printf("%s", [(Compositor *)output.customVideoCompositor log].UTF8String);

    AVVideoComposition *filtered = [AVMutableVideoComposition videoCompositionWithAsset:x
                                                           applyingCIFiltersWithHandler:^(AVAsynchronousCIImageFilteringRequest *request) {
        CGRect extent = request.sourceImage.extent;
        CIImage *image = [request.sourceImage imageByApplyingFilter:@"CIColorInvert" withInputParameters:nil];
        if (!CGRectEqualToRect(extent, CGRectMake(0, 0, 160, 120)) || request.renderSize.width != 160)
            printf(" a source of %gx%g\n", extent.size.width, extent.size.height);
        [request finishWithImage:image context:nil];
    }];
    printf("filters: %gx%g every %s by a %s\n", filtered.renderSize.width, filtered.renderSize.height, time_text(filtered.frameDuration),
           NSStringFromClass(filtered.customVideoCompositorClass).UTF8String);
    const size_t points[][2] = {{20, 20}, {80, 60}, {140, 100}};
    check_points(x, composed(@[ track ], filtered), "inverted", 3, points, 16, ^(double time, size_t point, int bgr[3]) {
        picture_color((int)(time * 30 + 0.01), bgr);
        for (int k = 0; k < 3; k++) {       /* in linear light */
            double v = bgr[k] / 255.0;
            v = 1 - (v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4));
            bgr[k] = (int)lround(255 * (v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055));
        }
    });
}

int
main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IONBF, 0);
        Dl_info image;
        dladdr((__bridge void *)[AVMutableComposition class], &image);
        printf("%s\n", image.dli_fname);
        AVAsset *x = make_clip(@"x.mov", AVFileTypeQuickTimeMovie, jpeg_video(), pcm_audio(), 24);
        AVAsset *y = make_clip(@"y.mov", AVFileTypeQuickTimeMovie, jpeg_video(), pcm_audio(), 24);
        if (!x || !y)
            return 1;
        learn_colors(x);
        edits(x, y);
        playing(x, y);
        layers(x, y);
        compositors(x);
        remove_clips();
    }
    return 0;
}
