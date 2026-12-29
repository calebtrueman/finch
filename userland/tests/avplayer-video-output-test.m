/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* AVPlayerVideoOutput and AVVideoOutputSpecification: what they take, which tag collections a film fits, and
 * the pictures, times and configurations they give while a player is at rest, sought, playing, without the
 * output, and with another item. The same lines on macOS and on Finch. (Not compared: how late a picture comes
 * after a seek, and how far ahead of the player's time one can be asked for, which macOS limits to the few
 * pictures it has decoded.) */
#import "avfoundation-overlay-test.h"
#import <AVFoundation/AVFoundation.h>
#import <dlfcn.h>

static void
run(double seconds)
{
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

static CMTime
host(double ahead)
{
    return CMTimeAdd(CMClockGetTime(CMClockGetHostTimeClock()), CMTimeMakeWithSeconds(ahead, 1000000000));
}

static NSString *
flat(CMTagCollectionRef c)
{
    if (!c)
        return @"none";
    NSString *s = [(__bridge_transfer NSString *)CMTagCollectionCopyDescription(NULL, c) stringByReplacingOccurrencesOfString:@"\n" withString:@""];
    return [s substringFromIndex:[s rangeOfString:@"{"].location]; /* (it may be a mutable one) */
}

static CMTagCollectionRef
preset(CMTagCollectionVideoOutputPreset p)
{
    CMTagCollectionRef c = NULL;
    CMTagCollectionCreateWithVideoOutputPreset(NULL, p, &c);
    return c;
}

static void
try_it(const char *what, void (^block)(void))
{
    @try {
        block();
        printf("  %s: ok\n", what);
    } @catch (NSException *e) {
        printf("  %s: %s %s\n", what, e.name.UTF8String, e.reason.UTF8String);
    }
}

static NSString *
picture(CVPixelBufferRef b)
{
    if (!b)
        return @"nil";
    OSType f = CVPixelBufferGetPixelFormatType(b);
    char name[5] = { (char)(f >> 24), (char)(f >> 16), (char)(f >> 8), (char)f };
    NSMutableString *s = [NSMutableString stringWithFormat:@"%s %zux%zu surface %d", name, CVPixelBufferGetWidth(b), CVPixelBufferGetHeight(b), CVPixelBufferGetIOSurface(b) != NULL];
    CVPixelBufferLockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    if (f == kCVPixelFormatType_32BGRA) {
        const uint8_t *p = (const uint8_t *)CVPixelBufferGetBaseAddress(b) + CVPixelBufferGetHeight(b) / 2 * CVPixelBufferGetBytesPerRow(b) + CVPixelBufferGetWidth(b) / 2 * 4;
        [s appendFormat:@" %d,%d,%d", (p[0] + 8) / 32, (p[1] + 8) / 32, (p[2] + 8) / 32];
    }
    CVPixelBufferUnlockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    return s;
}

static CMTime
show(AVPlayerVideoOutput *output, const char *what, CMTime at, BOOL whole)
{
    CMTime time = CMTimeMake(7, 7);
    AVPlayerVideoOutputConfiguration *configuration = nil;
    CMTaggedBufferGroupRef group = [output copyTaggedBufferGroupForHostTime:at presentationTimeStamp:&time activeConfiguration:&configuration];
    if (!what) {
        if (group)
            CFRelease(group);
        return group ? time : kCMTimeInvalid;
    }
    printf("  %s: %s at %lld/%d %x", what, group ? "" : "none", time.value, time.timescale, time.flags);
    for (CMItemCount i = 0; group && i < CMTaggedBufferGroupGetCount(group); i++)
        printf(" %s%s", picture(CMTaggedBufferGroupGetCVPixelBufferAtIndex(group, i)).UTF8String,
               whole ? [@" " stringByAppendingString:flat(CMTaggedBufferGroupGetTagCollectionAtIndex(group, i))].UTF8String : "");
    if (group)
        CFRelease(group);
    if (whole && configuration) {
        CGAffineTransform t = configuration.preferredTransform;
        double ago = CMTimeGetSeconds(CMTimeSubtract(host(0), configuration.activationTime));
        printf(" item %d channels", configuration.sourcePlayerItem != nil);
        for (id c in configuration.dataChannelDescriptions)
            printf(" %s", flat((__bridge CMTagCollectionRef)c).UTF8String);
        printf(" transform %g,%g,%g,%g,%g,%g active %d", t.a, t.b, t.c, t.d, t.tx, t.ty, ago >= 0 && ago < 2);
    }
    puts("");
    return group ? time : kCMTimeInvalid;
}

static AVPlayerItem *
item_of(NSURL *url)
{
    return [AVPlayerItem playerItemWithURL:url];
}
static void
ready(AVPlayerItem *item)
{
    for (int i = 0; i < 500 && item.status == AVPlayerItemStatusUnknown; i++)
        run(0.02);
    run(0.3);
}

#define FORMAT(f) (@{ (id)kCVPixelBufferPixelFormatTypeKey : @(f) })

static void
specifications(void)
{
    CMTagCollectionRef mono = preset(0), stereo = preset(1), none = NULL;
    printf("mono %s\nstereo %s\n", flat(mono).UTF8String, flat(stereo).UTF8String);
    printf("other preset %d\n", (int)CMTagCollectionCreateWithVideoOutputPreset(NULL, 7, &none));
    id m = (__bridge id)mono, s = (__bridge id)stereo;
    try_it("nil", ^{ (void)[[AVVideoOutputSpecification alloc] initWithTagCollections:(id)nil]; });
    try_it("empty", ^{ (void)[[AVVideoOutputSpecification alloc] initWithTagCollections:@[]]; });
    try_it("strings", ^{ (void)[[AVVideoOutputSpecification alloc] initWithTagCollections:@[ @"a" ]]; });
    try_it("no specification", ^{ (void)[[AVPlayerVideoOutput alloc] initWithSpecification:(id)nil]; });
    NSMutableArray *list = [NSMutableArray arrayWithObject:m];
    AVVideoOutputSpecification *spec = [[AVVideoOutputSpecification alloc] initWithTagCollections:list];
    [list addObject:s];
    printf("  count %lu same %d defaults %d %d\n", spec.preferredTagCollections.count, spec.preferredTagCollections[0] == m, spec.defaultOutputSettings == nil, spec.defaultPixelBufferAttributes == nil);
    CMTagCollectionRef equal = preset(0);
    try_it("for its own", ^{ [spec setOutputSettings:FORMAT(kCVPixelFormatType_32BGRA) forTagCollection:mono]; });
    try_it("for an equal one", ^{ [spec setOutputSettings:FORMAT(kCVPixelFormatType_32BGRA) forTagCollection:equal]; });
    try_it("nil for its own", ^{ [spec setOutputSettings:nil forTagCollection:mono]; });
    @try {
        [spec setOutputSettings:FORMAT(kCVPixelFormatType_32BGRA) forTagCollection:stereo];
    } @catch (NSException *e) { printf("  for another: %s %s\n", e.name.UTF8String, [e.reason substringToIndex:100].UTF8String); }
    try_it("compressed for its own", ^{ [spec setOutputSettings:@{ AVVideoCodecKey : AVVideoCodecTypeH264 } forTagCollection:mono]; });
    try_it("compressed attributes", ^{ [spec setOutputPixelBufferAttributes:@{ AVVideoCodecKey : AVVideoCodecTypeH264 } forTagCollection:mono]; });
    struct { const char *name; NSDictionary *settings; } tries[] = {
        { "compressed", @{ AVVideoCodecKey : AVVideoCodecTypeH264 } }, { "empty", @{} }, { "unknown", @{ @"junk" : @1 } },
        { "unknown too", @{ (id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA), @"junk" : @1 } },
        { "width", @{ (id)kCVPixelBufferWidthKey : @32 } }, { "encoder's width", @{ AVVideoWidthKey : @32 } }, { "clean", @{ AVVideoCleanApertureKey : @{} } },
        { "colours", @{ AVVideoColorPropertiesKey : @{} } }, { "wide", @{ AVVideoAllowWideColorKey : @YES } },
        { "scaling", @{ AVVideoScalingModeKey : AVVideoScalingModeFit } }, { "formats", @{ (id)kCVPixelBufferPixelFormatTypeKey : @[ @(kCVPixelFormatType_32BGRA) ] } },
        { "surface", @{ (id)kCVPixelBufferIOSurfacePropertiesKey : @{} } }, { "metal", @{ (id)kCVPixelBufferMetalCompatibilityKey : @YES } },
        { "alignment", @{ (id)kCVPixelBufferBytesPerRowAlignmentKey : @64 } }, { "extended", @{ (id)kCVPixelBufferExtendedPixelsLeftKey : @1 } },
        { "image", @{ (id)kCVPixelBufferCGImageCompatibilityKey : @YES } }, { "plane", @{ (id)kCVPixelBufferPlaneAlignmentKey : @16 } },
    };
    for (size_t i = 0; i < sizeof tries / sizeof *tries; i++) {
        NSDictionary *settings = tries[i].settings;
        try_it(tries[i].name, ^{ spec.defaultOutputSettings = settings; });
        printf("    %lu %lu %d\n", spec.defaultOutputSettings.count, spec.defaultPixelBufferAttributes.count, [spec.defaultOutputSettings isEqual:settings]);
    }
    try_it("attributes", ^{ spec.defaultPixelBufferAttributes = FORMAT(kCVPixelFormatType_32BGRA); });
    try_it("unknown attributes", ^{ spec.defaultPixelBufferAttributes = @{ @"junk" : @1 }; });
    AVVideoOutputSpecification *copy = [spec copy];
    printf("  copy %d equal %d %lu %d\n", copy != spec, [copy isEqual:spec], copy.preferredTagCollections.count, [copy.defaultOutputSettings isEqual:spec.defaultOutputSettings]);
    try_it("nil default", ^{ spec.defaultOutputSettings = nil; });
    printf("  %d %d %d\n", spec.defaultOutputSettings == nil, spec.defaultPixelBufferAttributes == nil, copy.defaultOutputSettings == nil);
}

static void
fits(NSURL *url)
{
    CMTag video = kCMTagMediaTypeVideo, one = CMTagMakeWithSInt64Value(kCMTagCategory_ChannelID, 1), two = CMTagMakeWithSInt64Value(kCMTagCategory_ChannelID, 2);
    struct { const char *name; CMTag tags[4]; int count; } tries[] = {
        { "nothing", { video }, 0 }, { "video", { video }, 1 }, { "no eye", { kCMTagStereoNone }, 1 }, { "sound", { kCMTagMediaTypeAudio }, 1 },
        { "left", { video, kCMTagStereoLeftEye }, 2 }, { "right", { video, kCMTagStereoRightEye }, 2 }, { "both", { video, kCMTagStereoLeftAndRightEye }, 2 },
        { "video, no eye", { video, kCMTagStereoNone }, 2 }, { "round", { video, kCMTagProjectionTypeEquirectangular }, 2 },
        { "side by side", { video, kCMTagPackingTypeSideBySide }, 2 }, { "channel 1", { video, one }, 2 }, { "channel 2", { video, two }, 2 },
        { "channel only", { one }, 1 }, { "layer 1", { video, CMTagMakeWithSInt64Value(kCMTagCategory_VideoLayerID, 1) }, 2 },
        { "format", { video, CMTagMakeWithOSTypeValue(kCMTagCategory_PixelFormat, kCVPixelFormatType_32BGRA) }, 2 }, { "sound, no eye", { kCMTagMediaTypeAudio, kCMTagStereoNone }, 2 },
    };
    for (size_t i = 0; i < sizeof tries / sizeof *tries; i++) @autoreleasepool {
        CMTagCollectionRef c = NULL;
        CMTagCollectionCreate(NULL, tries[i].tags, tries[i].count, &c);
        AVPlayerVideoOutput *output = [[AVPlayerVideoOutput alloc] initWithSpecification:[[AVVideoOutputSpecification alloc] initWithTagCollections:@[ (__bridge id)c ]]];
        AVPlayer *player = [AVPlayer new];
        player.muted = YES;
        player.videoOutput = output;
        AVPlayerItem *item = item_of(url);
        [player replaceCurrentItemWithPlayerItem:item];
        ready(item);
        show(output, tries[i].name, host(0), YES);
        CFRelease(c);
    }
}

static void
plays(const char *name, NSURL *url, NSURL *other, AVVideoOutputSpecification *spec, BOOL late)
{
    printf("== %s\n", name);
    AVPlayerVideoOutput *output = [[AVPlayerVideoOutput alloc] initWithSpecification:spec];
    show(output, "alone", host(0), NO);
    AVPlayerItem *item = item_of(url);
    AVPlayer *player = [AVPlayer playerWithPlayerItem:item];
    player.muted = YES;
    printf("  none yet %d\n", player.videoOutput == nil);
    if (!late)
        player.videoOutput = output;
    ready(item);
    if (late) {
        player.videoOutput = output;
        run(0.3);
    }
    printf("  is %d\n", player.videoOutput == output);
    player.videoOutput = output;
    show(output, "ready", host(0), YES);
    show(output, "again", host(0), NO);
    show(output, "ahead, at rest", host(1), NO);
    show(output, "no time", kCMTimeInvalid, NO);
    for (int i = 1; i <= 3; i++) {
        [player seekToTime:CMTimeMake(i * 3, 10) toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
        run(0.3);
        show(output, "sought", host(0), NO);
    }
    [player seekToTime:kCMTimeZero toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
    run(0.3);
    [player play];
    int given = 0, right = 0, backwards = 0;
    CMTime last = kCMTimeZero;
    for (int i = 0; i < 30; i++) {
        run(0.02);
        CMTime at = show(output, NULL, host(0), NO);
        double behind = CMTimeGetSeconds(CMTimeSubtract(player.currentTime, at));
        given += CMTIME_IS_VALID(at);
        right += behind > -0.05 && behind < 0.25;
        backwards += CMTIME_IS_VALID(at) && CMTimeCompare(at, last) < 0;
        last = at;
    }
    BOOL any = given > 0;
    printf("  playing: given %s, with the player's time %s, never back %d, moved %d\n", given >= 28 ? "all" : any ? "some" : "none", right >= 27 ? "yes" : any ? "no" : "-", backwards == 0,
           any && CMTimeGetSeconds(last) > 0.2);
    [player pause];
    run(0.2);
    [player seekToTime:CMTimeMake(1, 2) toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
    run(0.3);
    show(output, "paused", host(0), NO);
    if (other) {
        AVPlayer *second = [AVPlayer new];
        try_it("a second player", ^{ second.videoOutput = output; });
        player.videoOutput = nil;
        show(output, "taken off", host(0), NO);
        try_it("a second player then", ^{ second.videoOutput = output; });
        second.videoOutput = nil;
        printf("  off %d\n", second.videoOutput == nil);
        player.videoOutput = output;
        AVPlayerItem *next = item_of(other);
        [player replaceCurrentItemWithPlayerItem:next];
        ready(next);
        show(output, "another item", host(0), YES);
        [player replaceCurrentItemWithPlayerItem:nil];
        run(0.2);
        show(output, "no item", host(0), NO);
        AVPlayerVideoOutput *held = [[AVPlayerVideoOutput alloc] initWithSpecification:spec];
        second.videoOutput = held;
        try_it("one that is taken", ^{ second.videoOutput = output; });
        printf("  keeps its own %d\n", second.videoOutput == held);
        try_it("its own, free now", ^{ player.videoOutput = held; });
    }
    player.videoOutput = nil;
}

int
main(void)
{
    @autoreleasepool {
        Dl_info image;
        dladdr((__bridge void *)AVPlayerVideoOutput.class, &image);
        printf("AVFoundation: %s\n", image.dli_fname);
        NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"avplayer-video-output-%d.mov", getpid()]]];
        [AVFoundationOverlayTestMovie() writeToURL:url atomically:YES];
        specifications();
        fits(url);
        id mono = (__bridge_transfer id)preset(0), stereo = (__bridge_transfer id)preset(1);
        AVVideoOutputSpecification *spec = [[AVVideoOutputSpecification alloc] initWithTagCollections:@[ mono ]];
        plays("the decoder's format", url, url, spec, NO);
        spec.defaultOutputSettings = FORMAT(kCVPixelFormatType_32BGRA);
        plays("a format by default", url, nil, spec, NO);
        plays("joined late", url, nil, spec, YES);
        [spec setOutputSettings:@{ (id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA), (id)kCVPixelBufferWidthKey : @32, (id)kCVPixelBufferHeightKey : @16 }
               forTagCollection:(__bridge CMTagCollectionRef)mono];
        plays("a collection's own", url, nil, spec, NO);
        plays("both eyes", url, nil, [[AVVideoOutputSpecification alloc] initWithTagCollections:@[ stereo ]], NO);
        plays("both eyes, or none", url, nil, [[AVVideoOutputSpecification alloc] initWithTagCollections:@[ stereo, mono ]], NO);
        plays("no eye, or both", url, nil, [[AVVideoOutputSpecification alloc] initWithTagCollections:@[ mono, stereo ]], NO);
        plays("no eye, twice", url, nil, [[AVVideoOutputSpecification alloc] initWithTagCollections:@[ mono, mono ]], NO);
        [NSFileManager.defaultManager removeItemAtURL:url error:NULL];
    }
    return 0;
}
