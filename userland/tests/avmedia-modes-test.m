/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Asset readers that read again in other ranges (supportsRandomAccess), and asset writers' passes and
 * pools of pixel buffers. The same lines on macOS and on Finch. (Several ranges of stored samples at once,
 * which can stop for good on macOS, and decoded sound, which does so at the end, are not read here; and the marks
 * at the start of a range are left out, which macOS sometimes doesn't give.) */
#import <AVFoundation/AVFoundation.h>
#include <dlfcn.h>
#include "avfoundation-overlay-test.h"

static NSString *folder;

static NSString *
text(CMTime t)
{
    return CMTIME_IS_NUMERIC(t) ? [NSString stringWithFormat:@"%lld/%d", t.value, t.timescale] : CMTIME_IS_INVALID(t) ? @"invalid" : @"infinite";
}

static NSValue *
range(int start, int duration, int scale)
{
    return [NSValue valueWithCMTimeRange:CMTimeRangeMake(CMTimeMake(start, scale), CMTimeMake(duration, scale))];
}

static void
attempt(const char *name, dispatch_block_t block)
{
    @try {
        block();
        printf("  %s ok\n", name);
    } @catch (NSException *e) {
        printf("  %s: %s %s\n", name, e.name.UTF8String, e.reason.UTF8String);
    }
}

static void
read_all(AVAssetReader *reader, AVAssetReaderOutput *output)
{
    CMSampleBufferRef b;
    int n = 0;
    while ((b = [output copyNextSampleBuffer])) {
        NSDictionary *notes = CFBridgingRelease(CMCopyDictionaryOfAttachments(NULL, b, kCMAttachmentMode_ShouldPropagate));
        if (notes[@"EditBoundary"]) {
            CFRelease(b);
            continue;
        }
        n++;
        printf("   %d at %s, out %s, for %s, %s", (int)CMSampleBufferGetNumSamples(b), text(CMSampleBufferGetPresentationTimeStamp(b)).UTF8String,
               text(CMSampleBufferGetOutputPresentationTimeStamp(b)).UTF8String, text(CMSampleBufferGetDuration(b)).UTF8String,
               [[notes.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "].UTF8String ?: "");
        CVPixelBufferRef picture = CMSampleBufferGetImageBuffer(b);
        if (picture) {
            CVPixelBufferLockBaseAddress(picture, kCVPixelBufferLock_ReadOnly);
            printf(" %s", *(const uint32_t *)CVPixelBufferGetBaseAddress(picture) == 0xFF000000 ? "black" : "a picture");
            CVPixelBufferUnlockBaseAddress(picture, kCVPixelBufferLock_ReadOnly);
        }
        puts("");
        CFRelease(b);
    }
    printf("  read %d, status %d, error %d %d\n", n, (int)reader.status, (int)reader.error.code, (int)[reader.error.userInfo[NSUnderlyingErrorKey] code]);
}

static void
test_ranges(AVAsset *asset)
{
    NSDictionary<NSString *, NSArray *> *ranges = @{
        @"one" : @[ range(1, 1, 6) ],
        @"from the start" : @[ range(0, 3, 12) ],
        @"everything" : @[ [NSValue valueWithCMTimeRange:CMTimeRangeMake(kCMTimeZero, kCMTimePositiveInfinity)] ],
        @"past the end" : @[ range(4, 9, 6) ],
        @"of no length" : @[ range(2, 0, 6) ],
        @"after the end" : @[ range(100, 1, 1) ],
        @"none" : @[]
    };
    for (NSUInteger k = 0; k < 3; k++)
        for (int part = 0; part < 2; part++)
            for (NSString *name in [ranges.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
                AVAssetTrack *track = asset.tracks[k / 2];
                NSDictionary *settings = k == 1 ? @{(id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA)} : nil;
                AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:nil];
                AVAssetReaderTrackOutput *output = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track outputSettings:settings];
                printf("%s%s%s, %s\n", track.mediaType.UTF8String, settings ? " decoded" : "", part ? " in part" : "", name.UTF8String);
                output.supportsRandomAccess = YES;
                [reader addOutput:output];
                if (part)
                    reader.timeRange = CMTimeRangeMake(CMTimeMake(1, 6), CMTimeMake(3, 6));
                [reader startReading];
                read_all(reader, output);
                for (int again = 0; again < 2; again++) {
                    attempt("reset", ^{ [output resetForReadingTimeRanges:ranges[name]]; });
                    read_all(reader, output);
                }
                [output markConfigurationAsFinal];
                printf("  final, status %d\n", (int)reader.status);
            }
}

static void
test_refusals(AVAsset *asset)
{
    for (int k = 0; k < 4; k++) {
        AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:nil];
        AVAssetReaderTrackOutput *output = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:asset.tracks[0] outputSettings:nil];
        NSArray *one = @[ range(1, 1, 6) ];
        printf("refusals %d, random access %d\n", k, output.supportsRandomAccess);
        output.supportsRandomAccess = k > 0;
        if (k == 2)
            [output markConfigurationAsFinal];
        [reader addOutput:output];
        attempt("before reading", ^{ [output resetForReadingTimeRanges:one]; });
        [reader startReading];
        attempt("random access late", ^{ output.supportsRandomAccess = NO; });
        attempt("too soon", ^{ [output resetForReadingTimeRanges:one]; });
        CMSampleBufferRef b;
        while ((b = [output copyNextSampleBuffer]))
            CFRelease(b);
        if (k == 3) {
            [output resetForReadingTimeRanges:@[]];
            [output copyNextSampleBuffer];
        }
        attempt("nil", ^{ [output resetForReadingTimeRanges:(id _Nonnull)nil]; });
        attempt("not values", ^{ [output resetForReadingTimeRanges:(id)@[ @"a" ]]; });
        attempt("no time", ^{ [output resetForReadingTimeRanges:@[ [NSValue valueWithCMTimeRange:kCMTimeRangeInvalid] ]]; });
        attempt("out of order", ^{ [output resetForReadingTimeRanges:@[ range(2, 1, 6), range(0, 1, 6) ]]; });
        attempt("one", ^{ [output resetForReadingTimeRanges:one]; });
        attempt("final", ^{ [output markConfigurationAsFinal]; });
    }
}

static AVAssetWriter *
writer_to(NSString *name)
{
    NSURL *url = [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:name]];
    [NSFileManager.defaultManager removeItemAtURL:url error:nil];
    return [AVAssetWriter assetWriterWithURL:url fileType:AVFileTypeQuickTimeMovie error:nil];
}

static const char *
ranges_of(AVAssetWriterInputPassDescription *pass)
{
    NSMutableArray *all = [NSMutableArray array];
    for (NSValue *v in pass.sourceTimeRanges)
        [all addObject:[NSString stringWithFormat:@"%@+%@", text(v.CMTimeRangeValue.start), text(v.CMTimeRangeValue.duration)]];
    return pass ? [all componentsJoinedByString:@" "].UTF8String : "nil";
}

static void
test_passes(void)
{
    for (int multi = 0; multi < 2; multi++) {
        AVAssetWriter *writer = writer_to(@"passes.mov");
        AVAssetWriterInput *input =
            [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo
                                               outputSettings:@{AVVideoCodecKey : AVVideoCodecTypeJPEG, AVVideoWidthKey : @64, AVVideoHeightKey : @48}];
        AVAssetWriterInputPixelBufferAdaptor *adaptor =
            [AVAssetWriterInputPixelBufferAdaptor assetWriterInputPixelBufferAdaptorWithAssetWriterInput:input sourcePixelBufferAttributes:nil];
        printf("passes %d\n", multi);
        input.performsMultiPassEncodingIfSupported = multi;
        attempt("done early", ^{ [input markCurrentPassAsFinished]; });
        attempt("respond early", ^{ [input respondToEachPassDescriptionOnQueue:dispatch_get_main_queue() usingBlock:^{}]; });
        [writer addInput:input];
        printf("  asked %d can %d now %s\n", input.performsMultiPassEncodingIfSupported, input.canPerformMultiplePasses, ranges_of(input.currentPassDescription));
        [writer startWriting];
        [writer startSessionAtSourceTime:kCMTimeZero];
        printf("  asked %d can %d now %s\n", input.performsMultiPassEncodingIfSupported, input.canPerformMultiplePasses, ranges_of(input.currentPassDescription));
        dispatch_queue_t queue = dispatch_queue_create("org.finch.test.passes", NULL);
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block int pass = 0;
        [input respondToEachPassDescriptionOnQueue:queue usingBlock:^{
            printf("  pass %d %s\n", pass++, ranges_of(input.currentPassDescription));
            if (!input.currentPassDescription) {
                [input markAsFinished];
                dispatch_semaphore_signal(done);
                return;
            }
            __block int next = 0;
            [input requestMediaDataWhenReadyOnQueue:queue usingBlock:^{
                for (; input.readyForMoreMediaData && next < 6; next++) {
                    CVPixelBufferRef picture = NULL;
                    CVPixelBufferPoolCreatePixelBuffer(NULL, adaptor.pixelBufferPool, &picture);
                    if (![adaptor appendPixelBuffer:picture withPresentationTime:CMTimeMake(next, 10)])
                        printf("  not taken\n");
                    CVPixelBufferRelease(picture);
                }
                if (next == 6) {
                    next++;
                    [input markCurrentPassAsFinished];
                    printf("  over, now %s, ready %d\n", ranges_of(input.currentPassDescription), input.readyForMoreMediaData);
                }
            }];
        }];
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC)))
            printf("  timed out\n");
        [writer finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
        dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
        printf("  status %d, %s\n", (int)writer.status, text([AVURLAsset assetWithURL:writer.outputURL].duration).UTF8String);
    }
}

static void
test_pools(void)
{
    NSDictionary *small = @{(id)kCVPixelBufferWidthKey : @32, (id)kCVPixelBufferHeightKey : @32, (id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA)};
    for (NSString *codec in @[ AVVideoCodecTypeJPEG, AVVideoCodecTypeH264 ])
        for (NSDictionary *attributes in @[ NSNull.null, @{}, small ]) {
            AVAssetWriter *writer = writer_to(@"pool.mov");
            AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo
                                                                           outputSettings:@{AVVideoCodecKey : codec, AVVideoWidthKey : @64, AVVideoHeightKey : @48}];
            AVAssetWriterInputPixelBufferAdaptor *adaptor = [AVAssetWriterInputPixelBufferAdaptor
                assetWriterInputPixelBufferAdaptorWithAssetWriterInput:input
                                           sourcePixelBufferAttributes:[attributes isKindOfClass:NSNull.class] ? nil : attributes];
            [writer addInput:input];
            BOOL early = adaptor.pixelBufferPool != NULL;
            [writer startWriting];
            NSDictionary *a = adaptor.pixelBufferPool ? (__bridge id)CVPixelBufferPoolGetPixelBufferAttributes(adaptor.pixelBufferPool) : nil;
            printf("pool of %s %d: before %d, %s %sx%s surfaces %d\n", codec.UTF8String, [attributes isKindOfClass:NSNull.class] ? -1 : (int)attributes.count, early,
                   [a[(id)kCVPixelBufferPixelFormatTypeKey] description].UTF8String, [a[(id)kCVPixelBufferWidthKey] description].UTF8String,
                   [a[(id)kCVPixelBufferHeightKey] description].UTF8String, a[(id)kCVPixelBufferIOSurfacePropertiesKey] != nil);
            [writer cancelWriting];
        }
}

static void
test_images(AVAsset *asset)
{
    AVAssetImageGenerator *generator = [AVAssetImageGenerator assetImageGeneratorWithAsset:asset];
    const CMTime times[] = {kCMTimeInvalid, kCMTimePositiveInfinity, kCMTimeNegativeInfinity, kCMTimeIndefinite, CMTimeMake(-1, 1), CMTimeMake(1, 2)};
    for (size_t k = 0; k < sizeof times / sizeof *times; k++) {
        NSError *error = nil;
        CMTime actual = CMTimeMake(7, 7);
        CGImageRef image = [generator copyCGImageAtTime:times[k] actualTime:&actual error:&error];
        printf("image %zu: %d at %s, error %d %d\n", k, image != NULL, text(actual).UTF8String, (int)error.code, (int)[error.userInfo[NSUnderlyingErrorKey] code]);
        CGImageRelease(image);
    }
}

int
main(void)
{
    @autoreleasepool {
        Dl_info where;
        if (dladdr((__bridge void *)AVAssetReader.class, &where))
            fprintf(stderr, "%s\n", where.dli_fname);
        folder = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-avmedia-modes-%d", getpid()]];
        [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
        NSURL *url = [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:@"source.mov"]];
        [AVFoundationOverlayTestMovie() writeToURL:url atomically:YES];
        AVAsset *asset = [AVURLAsset assetWithURL:url];
        test_ranges(asset);
        test_refusals(asset);
        test_passes();
        test_pools();
        test_images(asset);
        [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
    }
    return 0;
}
