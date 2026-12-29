/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * AVAssetImageGenerator: the video frame on screen at a time, decoded (JPEG through
 * ImageIO), as Apple's (macOS 26.4, avimage-test.m): the sample whose presentation
 * covers the time, the last one past the end, its time as the actual time; sized to fit
 * maximumSize keeping its aspect; turned by the track's transform when asked. The
 * tolerances default to infinity; asynchronous requests are answered in order on a
 * background queue.
 */
#import "AVFTimeline.h"

@implementation AVAssetImageGenerator {
    AVAsset *_fasset;
    BOOL _ftransform;
    CGSize _fmax;
    AVAssetImageGeneratorApertureMode _faperture;
    CMTime _fbefore, _fafter;
    AVVideoComposition *_fcomposition;
    dispatch_queue_t _fqueue;
    BOOL _fcancelled;
    AVFVideoTimeline *_ftimeline;       /* the first video track's pictures */
    AVAssetTrack *_ftrack;
    AVFCompositor *_fcompositor;
}

+ (instancetype)assetImageGeneratorWithAsset:(AVAsset *)asset { return [[self alloc] initWithAsset:asset]; }

- (instancetype)initWithAsset:(AVAsset *)asset
{
    if ((self = [super init])) {
        _fasset = asset;
        _fbefore = kCMTimePositiveInfinity;
        _fafter = kCMTimePositiveInfinity;
        _fqueue = dispatch_queue_create("com.apple.avfoundation.imagegenerator", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (AVAsset *)asset { return _fasset; }
- (BOOL)appliesPreferredTrackTransform { return _ftransform; }
- (void)setAppliesPreferredTrackTransform:(BOOL)flag { _ftransform = flag; }
- (CGSize)maximumSize { return _fmax; }
- (void)setMaximumSize:(CGSize)size { _fmax = size; }
- (AVAssetImageGeneratorApertureMode)apertureMode { return _faperture; }
- (void)setApertureMode:(AVAssetImageGeneratorApertureMode)mode { _faperture = [mode copy]; }
- (CMTime)requestedTimeToleranceBefore { return _fbefore; }
- (void)setRequestedTimeToleranceBefore:(CMTime)t { _fbefore = t; }
- (CMTime)requestedTimeToleranceAfter { return _fafter; }
- (void)setRequestedTimeToleranceAfter:(CMTime)t { _fafter = t; }
- (AVVideoComposition *)videoComposition { return _fcomposition; }
- (void)setVideoComposition:(AVVideoComposition *)c
{
    @synchronized(self) {
        _fcomposition = [c copy];
        _fcompositor = c ? [[AVFCompositor alloc] initWithComposition:_fcomposition tracks:[_fasset tracksWithMediaType:AVMediaTypeVideo]] : nil;
    }
}
- (id<AVVideoCompositing>)customVideoCompositor { return _fcompositor.customCompositor; }
- (AVAssetImageGeneratorDynamicRangePolicy)dynamicRangePolicy { return AVAssetImageGeneratorDynamicRangePolicyForceSDR; }
- (void)setDynamicRangePolicy:(AVAssetImageGeneratorDynamicRangePolicy)policy {}

static CGImageRef
fitted(CGImageRef im, CGSize max, CGAffineTransform transform, BOOL turn)
{
    size_t w = CGImageGetWidth(im), h = CGImageGetHeight(im);
    CGRect turned = CGRectApplyAffineTransform(CGRectMake(0, 0, w, h), turn ? transform : CGAffineTransformIdentity);
    double tw = fabs(turned.size.width), th = fabs(turned.size.height);
    double scale = 1;
    if (max.width > 0 && max.height > 0)
        scale = MIN(1.0, MIN(max.width / tw, max.height / th));
    size_t ow = (size_t)lround(tw * scale), oh = (size_t)lround(th * scale);
    if (ow == w && oh == h && (!turn || CGAffineTransformIsIdentity(transform)))
        return CGImageRetain(im);
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, ow, oh, 8, 0, cs, (uint32_t)kCGImageAlphaNoneSkipLast | (uint32_t)kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!c)
        return NULL;
    CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
    CGContextScaleCTM(c, scale, scale);
    if (turn && !CGAffineTransformIsIdentity(transform)) {
        CGAffineTransform t = CGAffineTransformMake(transform.a, transform.b, transform.c, transform.d, 0, 0);
        CGRect r = CGRectApplyAffineTransform(CGRectMake(0, 0, w, h), t);
        CGContextTranslateCTM(c, -r.origin.x, -r.origin.y);
        CGContextConcatCTM(c, t);
    }
    CGContextDrawImage(c, CGRectMake(0, 0, w, h), im);
    CGImageRef out = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    return out;
}

- (CGImageRef)copyCGImageAtTime:(CMTime)requestedTime actualTime:(CMTime *)actualTime error:(NSError **)outError
{
    if (!CMTIME_IS_NUMERIC(requestedTime)) {
        if (outError)
            *outError = AVFError(AVErrorUnknown, [NSError errorWithDomain:NSOSStatusErrorDomain code:-12433 userInfo:nil]);
        return NULL;
    }
    @synchronized(self) {
        NSError *error = nil;
        AVAssetTrack *track = _ftrack ?: [_fasset tracksWithMediaType:AVMediaTypeVideo].firstObject;
        CMTime end = track ? CMTimeRangeGetEnd(track.timeRange) : kCMTimeZero;
        if (!track || CMTimeCompare(end, kCMTimeZero) <= 0) {
            if (outError)
                *outError = AVFError(AVErrorOperationNotSupportedForAsset, nil);
            return NULL;
        }
        if (!_fcompositor && !track.decodable) {
            if (outError)
                *outError = AVFError(AVErrorNoSourceTrack, nil);
            return NULL;
        }
        /* (a time outside the track shows its first or last frame) */
        CMTime time = AVFTimeInTrack(track, requestedTime), shown = kCMTimeInvalid;
        CVPixelBufferRef picture = NULL;
        if (_fcompositor) {
            shown = time;
            picture = [_fcompositor copyFrameAtTime:time error:&error];
        } else {
            if (!_ftimeline) {
                _ftrack = track;
                _ftimeline = [[AVFVideoTimeline alloc] initWithTrack:track attributes:@{(id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA)}];
            }
            picture = [_ftimeline copyPictureAtTime:time shown:&shown error:&error];
        }
        CGImageRef image = picture ? AVFCopyImageOfPixelBuffer(picture) : NULL;
        CVPixelBufferRelease(picture);
        if (!image) {
            if (outError)
                *outError = error ?: AVFError(AVErrorNoImageAtTime, nil);
            return NULL;
        }
        if (actualTime)
            *actualTime = shown;
        CGImageRef out = fitted(image, _fmax, track.preferredTransform, _ftransform && !_fcompositor);
        CGImageRelease(image);
        return out;
    }
}

- (void)generateCGImagesAsynchronouslyForTimes:(NSArray<NSValue *> *)requestedTimes
                             completionHandler:(AVAssetImageGeneratorCompletionHandler)handler
{
    AVAssetImageGeneratorCompletionHandler h = [handler copy];
    _fcancelled = NO;
    for (NSValue *v in requestedTimes) {
        CMTime requested = v.CMTimeValue;
        dispatch_async(_fqueue, ^{
            if (self->_fcancelled) {
                h(requested, NULL, kCMTimeInvalid, AVAssetImageGeneratorCancelled, nil);
                return;
            }
            CMTime actual = kCMTimeInvalid;
            NSError *e = nil;
            CGImageRef im = [self copyCGImageAtTime:requested actualTime:&actual error:&e];
            h(requested, im, actual, im ? AVAssetImageGeneratorSucceeded : AVAssetImageGeneratorFailed, e);
            CGImageRelease(im);
        });
    }
}

- (void)generateCGImageAsynchronouslyForTime:(CMTime)requestedTime
                           completionHandler:(void (^)(CGImageRef, CMTime, NSError *))handler
{
    void (^h)(CGImageRef, CMTime, NSError *) = [handler copy];
    dispatch_async(_fqueue, ^{
        CMTime actual = kCMTimeInvalid;
        NSError *e = nil;
        CGImageRef im = [self copyCGImageAtTime:requestedTime actualTime:&actual error:&e];
        h(im, actual, e);
        CGImageRelease(im);
    });
}

- (void)cancelAllCGImageGeneration { _fcancelled = YES; }

@end
