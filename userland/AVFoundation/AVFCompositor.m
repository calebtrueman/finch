/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Frames of video compositions, as Apple's (macOS 26.4, avcompose-test.m): each layer
 * instruction's track drawn with its transform, opacity and crop at the frame's time (from
 * the top left corner, the first layer on top) over the instruction's background, in
 * encoded values; or the frame that an app's own AVVideoCompositing makes from the sources,
 * or a Core Image filter handler. Requests are answered one at a time: a frame is waited
 * for before the next is asked for.
 */
#import "AVFTimeline.h"
#import <CoreImage/CoreImage.h>
#import <math.h>

@interface AVVideoComposition (FinchCompositor)
- (void)_finchSetInstructions:(NSArray<id<AVVideoCompositionInstruction>> *)instructions;
@end

@interface AVVideoCompositionLayerInstruction (FinchCompositor)
/* kind: 0 for transforms, 1 for opacity, 2 for crop rectangles */
- (BOOL)_finchRampOfKind:(int)kind atTime:(CMTime)time start:(NSValue **)start end:(NSValue **)end range:(CMTimeRange *)range;
@end

#pragma mark - What a custom compositor is given

static BOOL same(id a, id b) { return a == b || [a isEqual:b]; }

@interface AVVideoCompositionRenderContext ()
- (instancetype)initWithFinchComposition:(AVVideoComposition *)composition attributes:(NSDictionary *)attributes;
@end

@implementation AVVideoCompositionRenderContext {
    AVVideoComposition *_finchComposition;
    NSDictionary *_finchAttributes;
    CVPixelBufferPoolRef _finchPool;
}

- (instancetype)initWithFinchComposition:(AVVideoComposition *)composition attributes:(NSDictionary *)attributes
{
    if ((self = [super init])) {
        _finchComposition = composition;
        NSMutableDictionary *a = [attributes mutableCopy] ?: [NSMutableDictionary dictionary];
        CGSize size = composition.renderSize;
        id format = a[(id)kCVPixelBufferPixelFormatTypeKey];
        if ([format isKindOfClass:NSArray.class])
            format = [format firstObject];
        a[(id)kCVPixelBufferPixelFormatTypeKey] = format ?: @(kCVPixelFormatType_32BGRA);
        a[(id)kCVPixelBufferWidthKey] = @((size_t)lround(size.width * composition.renderScale));
        a[(id)kCVPixelBufferHeightKey] = @((size_t)lround(size.height * composition.renderScale));
        if (!a[(id)kCVPixelBufferIOSurfacePropertiesKey])
            a[(id)kCVPixelBufferIOSurfacePropertiesKey] = @{};
        _finchAttributes = a;
        CVPixelBufferPoolCreate(NULL, NULL, (__bridge CFDictionaryRef)a, &_finchPool);
    }
    return self;
}

- (void)dealloc { CVPixelBufferPoolRelease(_finchPool); }

- (CGSize)size { return _finchComposition.renderSize; }
- (float)renderScale { return _finchComposition.renderScale; }
- (CGAffineTransform)renderTransform { return CGAffineTransformMakeScale(self.renderScale, self.renderScale); }
- (AVPixelAspectRatio)pixelAspectRatio { return (AVPixelAspectRatio){1, 1}; }
- (AVEdgeWidths)edgeWidths { return (AVEdgeWidths){0, 0, 0, 0}; }
- (BOOL)highQualityRendering { return YES; }
- (AVVideoComposition *)videoComposition { return _finchComposition; }
- (CVPixelBufferRef)newPixelBuffer
{
    CVPixelBufferRef buffer = NULL;
    return _finchPool && CVPixelBufferPoolCreatePixelBuffer(NULL, _finchPool, &buffer) == kCVReturnSuccess ? buffer : NULL;
}

@end

@interface AVAsynchronousVideoCompositionRequest ()
- (instancetype)initWithFinchContext:(AVVideoCompositionRenderContext *)context time:(CMTime)time
                         instruction:(id<AVVideoCompositionInstruction>)instruction trackIDs:(NSArray<NSNumber *> *)trackIDs
                              frames:(NSDictionary<NSNumber *, id> *)frames samples:(NSDictionary<NSNumber *, id> *)samples;
/* Waits for the answer: a frame, an error, or neither when it was cancelled. */
- (CVPixelBufferRef)_finchCopyAnswer:(NSError **)error CF_RETURNS_RETAINED;
@end

/* (open: metadata tracks' samples and tagged buffers) */
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation AVAsynchronousVideoCompositionRequest {
    AVVideoCompositionRenderContext *_finchContext;
    CMTime _finchTime;
    id<AVVideoCompositionInstruction> _finchInstruction;
    NSArray<NSNumber *> *_finchTrackIDs;
    NSDictionary<NSNumber *, id> *_finchFrames, *_finchSamples;
    dispatch_semaphore_t _finchDone;
    CVPixelBufferRef _finchFrame;
    NSError *_finchError;
    BOOL _finchAnswered;
}

- (instancetype)initWithFinchContext:(AVVideoCompositionRenderContext *)context time:(CMTime)time
                         instruction:(id<AVVideoCompositionInstruction>)instruction trackIDs:(NSArray<NSNumber *> *)trackIDs
                              frames:(NSDictionary<NSNumber *, id> *)frames samples:(NSDictionary<NSNumber *, id> *)samples
{
    if ((self = [super init])) {
        _finchContext = context;
        _finchTime = time;
        _finchInstruction = instruction;
        _finchTrackIDs = [trackIDs copy];
        _finchFrames = [frames copy];
        _finchSamples = [samples copy];
        _finchDone = dispatch_semaphore_create(0);
    }
    return self;
}

- (void)dealloc { CVPixelBufferRelease(_finchFrame); }
- (id)copyWithZone:(NSZone *)zone { return self; }

- (AVVideoCompositionRenderContext *)renderContext { return _finchContext; }
- (CMTime)compositionTime { return _finchTime; }
- (NSArray<NSNumber *> *)sourceTrackIDs { return _finchTrackIDs; }
- (id<AVVideoCompositionInstruction>)videoCompositionInstruction { return _finchInstruction; }
- (CVPixelBufferRef)sourceFrameByTrackID:(CMPersistentTrackID)trackID { return (__bridge CVPixelBufferRef)_finchFrames[@(trackID)]; }

/* (samples of the tracks a composition and its instruction want data of) */
- (NSArray<NSNumber *> *)sourceSampleDataTrackIDs { return [_finchSamples.allKeys sortedArrayUsingSelector:@selector(compare:)] ?: @[]; }
- (CMSampleBufferRef)sourceSampleBufferByTrackID:(CMPersistentTrackID)trackID
{
    id sample = _finchSamples[@(trackID)];
    return sample == NSNull.null ? NULL : (__bridge CMSampleBufferRef)sample;
}
- (AVTimedMetadataGroup *)sourceTimedMetadataByTrackID:(CMPersistentTrackID)trackID
{
    CMSampleBufferRef sample = [self sourceSampleBufferByTrackID:trackID];
    return sample ? [[AVTimedMetadataGroup alloc] initWithSampleBuffer:sample] : nil;
}

/* (Finch decodes no video with several layers, whose pictures these would be) */
- (CMTaggedBufferGroupRef)sourceTaggedBufferGroupByTrackID:(CMPersistentTrackID)trackID { return NULL; }
- (void)finishWithComposedTaggedBufferGroup:(CMTaggedBufferGroupRef)taggedBufferGroup
{
    if (!_finchContext.videoComposition.outputBufferDescription)
        [NSException raise:NSInvalidArgumentException format:@"*** -[%@ %@] the video composition has no outputBufferDescription", self.class, NSStringFromSelector(_cmd)];
    [self _finchAnswer:NULL error:AVFError(AVErrorUnknown, nil)];
}

- (void)attachSpatialVideoConfiguration:(AVSpatialVideoConfiguration *)configuration toPixelBuffer:(CVPixelBufferRef)pixelBuffer
{
    AVSpatialVideoConfiguration *given = configuration ?: [AVSpatialVideoConfiguration new];
    BOOL known = NO;
    for (AVSpatialVideoConfiguration *c in _finchContext.videoComposition.spatialVideoConfigurations)
        known |= same(c.horizontalFieldOfView, given.horizontalFieldOfView) && same(c.cameraSystemBaseline, given.cameraSystemBaseline) &&
                 same(c.disparityAdjustment, given.disparityAdjustment) &&
                 same(c.cameraCalibrationDataLensCollection, given.cameraCalibrationDataLensCollection);
    if (!known)
        [NSException raise:NSInvalidArgumentException format:@"*** -[%@ %@] the configuration is not one of the video composition's", self.class, NSStringFromSelector(_cmd)];
    NSMutableDictionary *said = [NSMutableDictionary dictionary];
    said[(id)kCMFormatDescriptionExtension_HorizontalFieldOfView] = given.horizontalFieldOfView;
    said[(id)kCMFormatDescriptionExtension_StereoCameraBaseline] = given.cameraSystemBaseline;
    said[(id)kCMFormatDescriptionExtension_HorizontalDisparityAdjustment] = given.disparityAdjustment;
    said[(id)kCMFormatDescriptionExtension_CameraCalibrationDataLensCollection] = given.cameraCalibrationDataLensCollection;
    CVBufferSetAttachments(pixelBuffer, (__bridge CFDictionaryRef)said, kCVAttachmentMode_ShouldPropagate);
}

- (void)_finchAnswer:(CVPixelBufferRef)frame error:(NSError *)error
{
    @synchronized(self) {
        if (_finchAnswered)
            return;
        _finchAnswered = YES;
        _finchFrame = CVPixelBufferRetain(frame);
        _finchError = error;
    }
    dispatch_semaphore_signal(_finchDone);
}
- (void)finishWithComposedVideoFrame:(CVPixelBufferRef)composedVideoFrame { [self _finchAnswer:composedVideoFrame error:nil]; }
- (void)finishWithError:(NSError *)error { [self _finchAnswer:NULL error:error ?: AVFError(AVErrorUnknown, nil)]; }
- (void)finishCancelledRequest { [self _finchAnswer:NULL error:nil]; }

- (CVPixelBufferRef)_finchCopyAnswer:(NSError **)error
{
    dispatch_semaphore_wait(_finchDone, DISPATCH_TIME_FOREVER);
    if (error)
        *error = _finchError;
    return CVPixelBufferRetain(_finchFrame);
}

@end
#pragma clang diagnostic pop

#pragma mark - Core Image filters

typedef void (^AVFFilterHandler)(AVAsynchronousCIImageFilteringRequest *);

/* The instruction of a composition made with a filter handler. */
@interface AVCoreImageFilterVideoCompositionInstruction : AVVideoCompositionInstruction
@property (copy) AVFFilterHandler finchHandler;
@property CGAffineTransform finchTransform;
@end

@interface AVVideoCompositionInstruction (FinchCompositor)
- (void)_finchSetTimeRange:(CMTimeRange)timeRange;
- (void)_finchSetLayerInstructions:(NSArray<AVVideoCompositionLayerInstruction *> *)instructions;
@end

@implementation AVCoreImageFilterVideoCompositionInstruction
- (id)copyWithZone:(NSZone *)zone { return self; }
@end

@interface AVAsynchronousCIImageFilteringRequest ()
- (instancetype)initWithFinchRequest:(AVAsynchronousVideoCompositionRequest *)request image:(CIImage *)image context:(CIContext *)context;
@end

@implementation AVAsynchronousCIImageFilteringRequest {
    AVAsynchronousVideoCompositionRequest *_finchRequest;
    CIImage *_finchImage;
    CIContext *_finchContext;
}

- (instancetype)initWithFinchRequest:(AVAsynchronousVideoCompositionRequest *)request image:(CIImage *)image context:(CIContext *)context
{
    if ((self = [super init])) {
        _finchRequest = request;
        _finchImage = image;
        _finchContext = context;
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone { return self; }
- (CGSize)renderSize { return _finchRequest.renderContext.size; }
- (CMTime)compositionTime { return _finchRequest.compositionTime; }
- (CIImage *)sourceImage { return _finchImage; }
- (void)finishWithError:(NSError *)error { [_finchRequest finishWithError:error]; }

- (void)finishWithImage:(CIImage *)filteredImage context:(CIContext *)context
{
    CVPixelBufferRef frame = [_finchRequest.renderContext newPixelBuffer];
    if (!frame) {
        [_finchRequest finishWithError:AVFError(AVErrorOutOfMemory, nil)];
        return;
    }
    CGSize size = _finchRequest.renderContext.size;
    CGRect bounds = CGRectMake(0, 0, size.width, size.height);
    CIImage *black = [[CIImage imageWithColor:[CIColor colorWithRed:0 green:0 blue:0 alpha:1]] imageByCroppingToRect:bounds];
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    [context ?: _finchContext render:[filteredImage imageByCompositingOverImage:black]
                     toCVPixelBuffer:frame
                              bounds:bounds
                          colorSpace:space];
    CGColorSpaceRelease(space);
    [_finchRequest finishWithComposedVideoFrame:frame];
    CVPixelBufferRelease(frame);
}

@end

@interface AVCoreImageFilterCustomVideoCompositor : NSObject <AVVideoCompositing>
@end

@implementation AVCoreImageFilterCustomVideoCompositor {
    CIContext *_context;
}

- (NSDictionary<NSString *, id> *)sourcePixelBufferAttributes
{
    return @{(id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA)};
}
- (NSDictionary<NSString *, id> *)requiredPixelBufferAttributesForRenderContext { return self.sourcePixelBufferAttributes; }
- (void)renderContextChanged:(AVVideoCompositionRenderContext *)newRenderContext { (void)newRenderContext; }

- (void)startVideoCompositionRequest:(AVAsynchronousVideoCompositionRequest *)request
{
    AVCoreImageFilterVideoCompositionInstruction *instruction = (AVCoreImageFilterVideoCompositionInstruction *)request.videoCompositionInstruction;
    CVPixelBufferRef frame = [request sourceFrameByTrackID:request.sourceTrackIDs.firstObject.intValue];
    if (![instruction isKindOfClass:AVCoreImageFilterVideoCompositionInstruction.class]) {
        [request finishWithError:AVFError(AVErrorInvalidVideoComposition, nil)];
        return;
    }
    if (!_context)
        _context = [CIContext contextWithOptions:nil];
    CGSize size = request.renderContext.size;
    CIImage *image;
    if (frame) {
        /* the track's transform is from the top left corner, Core Image's coordinates from the bottom left */
        CGAffineTransform t = instruction.finchTransform;
        CGFloat height = CVPixelBufferGetHeight(frame);
        image = [CIImage imageWithCVPixelBuffer:frame];
        if (!CGAffineTransformIsIdentity(t)) {
            CGAffineTransform flipIn = CGAffineTransformMake(1, 0, 0, -1, 0, height), flipOut = CGAffineTransformMake(1, 0, 0, -1, 0, size.height);
            image = [image imageByApplyingTransform:CGAffineTransformConcat(CGAffineTransformConcat(flipIn, t), flipOut)];
        }
    } else {
        image = [[CIImage imageWithColor:[CIColor colorWithRed:0 green:0 blue:0 alpha:1]]
            imageByCroppingToRect:CGRectMake(0, 0, size.width, size.height)];
    }
    instruction.finchHandler([[AVAsynchronousCIImageFilteringRequest alloc] initWithFinchRequest:request image:image context:_context]);
}

@end

static AVMutableVideoComposition *
filtering_composition(AVAsset *asset, AVFFilterHandler handler)
{
    AVMutableVideoComposition *composition = [AVMutableVideoComposition videoComposition];
    AVAssetTrack *track = nil;
    for (AVAssetTrack *t in [asset tracksWithMediaType:AVMediaTypeVideo])
        if (t.enabled) {
            track = t;
            break;
        }
    CGSize size = track ? track.naturalSize : CGSizeZero;
    CGAffineTransform transform = track ? track.preferredTransform : CGAffineTransformIdentity;
    CGRect bounds = CGRectApplyAffineTransform(CGRectMake(0, 0, size.width, size.height), transform);
    transform = CGAffineTransformConcat(transform, CGAffineTransformMakeTranslation(-bounds.origin.x, -bounds.origin.y));
    AVCoreImageFilterVideoCompositionInstruction *instruction = [AVCoreImageFilterVideoCompositionInstruction new];
    instruction.finchHandler = handler;
    instruction.finchTransform = transform;
    [instruction _finchSetTimeRange:CMTimeRangeMake(kCMTimeZero, asset.duration)];
    if (track)
        [instruction _finchSetLayerInstructions:@[ [AVMutableVideoCompositionLayerInstruction videoCompositionLayerInstructionWithAssetTrack:track] ]];
    CMTime frame = AVFFrameDurationOfTrack(track);
    composition.frameDuration = CMTIME_IS_NUMERIC(frame) ? frame : CMTimeMake(1, 30);
    composition.sourceTrackIDForFrameTiming = track ? track.trackID : kCMPersistentTrackID_Invalid;
    composition.renderSize = bounds.size;
    composition.customVideoCompositorClass = AVCoreImageFilterCustomVideoCompositor.class;
    composition.instructions = track ? @[ instruction ] : @[];
    return composition;
}

@implementation AVVideoComposition (AVVideoCompositionFiltering)

+ (AVVideoComposition *)videoCompositionWithAsset:(AVAsset *)asset
                     applyingCIFiltersWithHandler:(void (^)(AVAsynchronousCIImageFilteringRequest *))applier
{
    return [filtering_composition(asset, applier) copy];
}

+ (void)videoCompositionWithAsset:(AVAsset *)asset
     applyingCIFiltersWithHandler:(void (^)(AVAsynchronousCIImageFilteringRequest *))applier
                completionHandler:(void (^)(AVVideoComposition *, NSError *))completionHandler
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        completionHandler([filtering_composition(asset, applier) copy], nil);
    });
}

@end

@implementation AVMutableVideoComposition (AVMutableVideoCompositionFiltering)

+ (AVMutableVideoComposition *)videoCompositionWithAsset:(AVAsset *)asset
                            applyingCIFiltersWithHandler:(void (^)(AVAsynchronousCIImageFilteringRequest *))applier
{
    return filtering_composition(asset, applier);
}

+ (void)videoCompositionWithAsset:(AVAsset *)asset
     applyingCIFiltersWithHandler:(void (^)(AVAsynchronousCIImageFilteringRequest *))applier
                completionHandler:(void (^)(AVMutableVideoComposition *, NSError *))completionHandler
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        completionHandler(filtering_composition(asset, applier), nil);
    });
}

@end

#pragma mark - Composing

/* Where a time is between the ends of a ramp: 0 before it (or where there is none), 1 after it. */
static double
progress(CMTime time, CMTimeRange range)
{
    if (!CMTIMERANGE_IS_VALID(range) || !CMTIME_IS_NUMERIC(range.start) || CMTimeCompare(time, range.start) <= 0)
        return 0;
    if (!CMTIME_IS_NUMERIC(range.duration) || range.duration.value <= 0)
        return 0;
    return MIN(1, CMTimeGetSeconds(CMTimeSubtract(time, range.start)) / CMTimeGetSeconds(range.duration));
}

static CGFloat mix(CGFloat a, CGFloat b, double p) { return a + (b - a) * p; }

/* A transform between two: its scale, shear, rotation and translation each part of the way. */
static CGAffineTransform
mix_transforms(CGAffineTransform a, CGAffineTransform b, double p)
{
    if (p <= 0 || CGAffineTransformEqualToTransform(a, b))
        return a;
    if (p >= 1)
        return b;
    double part[2][4];
    CGAffineTransform m[2] = {a, b};
    for (int i = 0; i < 2; i++) {
        double x = hypot(m[i].a, m[i].b), determinant = m[i].a * m[i].d - m[i].b * m[i].c;
        if (x < 1e-9)       /* (nothing to turn: entry by entry) */
            return CGAffineTransformMake(mix(a.a, b.a, p), mix(a.b, b.b, p), mix(a.c, b.c, p), mix(a.d, b.d, p), mix(a.tx, b.tx, p),
                                         mix(a.ty, b.ty, p));
        part[i][0] = x;
        part[i][1] = determinant / x;
        part[i][2] = (m[i].a * m[i].c + m[i].b * m[i].d) / x;
        part[i][3] = atan2(m[i].b, m[i].a);
    }
    double turn = remainder(part[1][3] - part[0][3], 2 * M_PI);
    double sx = mix(part[0][0], part[1][0], p), sy = mix(part[0][1], part[1][1], p), shear = mix(part[0][2], part[1][2], p);
    double angle = part[0][3] + turn * p, c = cos(angle), s = sin(angle);
    return CGAffineTransformMake(sx * c, sx * s, shear * c - sy * s, shear * s + sy * c, mix(a.tx, b.tx, p), mix(a.ty, b.ty, p));
}

static CGAffineTransform
transform_at(AVVideoCompositionLayerInstruction *layer, CMTime time)
{
    CGAffineTransform a, b;
    CMTimeRange range;
    NSValue *start, *end;
    if (![layer _finchRampOfKind:0 atTime:time start:&start end:&end range:&range])
        return CGAffineTransformIdentity;
    [start getValue:&a];
    [end getValue:&b];
    return mix_transforms(a, b, progress(time, range));
}

static double
opacity_at(AVVideoCompositionLayerInstruction *layer, CMTime time)
{
    CMTimeRange range;
    NSValue *start, *end;
    if (![layer _finchRampOfKind:1 atTime:time start:&start end:&end range:&range])
        return 1;
    return MAX(0, MIN(1, mix([(NSNumber *)start doubleValue], [(NSNumber *)end doubleValue], progress(time, range))));
}

static CGRect
crop_at(AVVideoCompositionLayerInstruction *layer, CMTime time)
{
    CGRect a, b;
    CMTimeRange range;
    NSValue *start, *end;
    if (![layer _finchRampOfKind:2 atTime:time start:&start end:&end range:&range])
        return CGRectInfinite;
    [start getValue:&a];
    [end getValue:&b];
    double p = progress(time, range);
    if (CGRectIsInfinite(a) || CGRectIsInfinite(b))
        return p < 1 ? a : b;
    return CGRectMake(mix(a.origin.x, b.origin.x, p), mix(a.origin.y, b.origin.y, p), mix(a.size.width, b.size.width, p),
                      mix(a.size.height, b.size.height, p));
}

@implementation AVFCompositor {
    AVVideoComposition *_composition;
    NSArray<AVAssetTrack *> *_tracks;
    NSMutableDictionary<NSNumber *, AVFVideoTimeline *> *_timelines;
    NSDictionary *_sourceAttributes;
    id<AVVideoCompositing> _custom;
    AVVideoCompositionRenderContext *_context;
    NSMutableDictionary<NSNumber *, NSArray *> *_samples;
}

- (instancetype)initWithComposition:(AVVideoComposition *)composition tracks:(NSArray<AVAssetTrack *> *)tracks
{
    if ((self = [super init])) {
        _composition = composition;
        _tracks = [tracks copy];
        _timelines = [NSMutableDictionary dictionary];
        _sourceAttributes = @{(id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA)};
        Class custom = composition.customVideoCompositorClass;
        if (custom) {
            _custom = [[custom alloc] init];
            _sourceAttributes = _custom.sourcePixelBufferAttributes ?: _sourceAttributes;
        }
    }
    return self;
}

- (id<AVVideoCompositing>)customCompositor { return _custom; }

- (CGSize)size
{
    CGSize size = _composition.renderSize;
    float scale = _composition.renderScale;
    return CGSizeMake(round(size.width * scale), round(size.height * scale));
}

- (AVAssetTrack *)track:(CMPersistentTrackID)trackID
{
    for (AVAssetTrack *t in _tracks)
        if (t.trackID == trackID)
            return t;
    return nil;
}

- (CVPixelBufferRef)copySource:(CMPersistentTrackID)trackID at:(CMTime)time error:(NSError **)error CF_RETURNS_RETAINED
{
    AVFVideoTimeline *timeline = _timelines[@(trackID)];
    if ([_composition.animationTool finchIsTrack:trackID])
        return [_composition.animationTool copyFinchLayersAt:time around:NULL size:_composition.renderSize scale:_composition.renderScale];
    if (!timeline) {
        AVAssetTrack *track = [self track:trackID];
        if (!track)
            return NULL;
        timeline = _timelines[@(trackID)] = [[AVFVideoTimeline alloc] initWithTrack:track attributes:_sourceAttributes];
    }
    return [timeline copyPictureAtTime:time shown:NULL error:error];
}

/* The samples at a time of the tracks that a composition and its instruction both name; none for others. */
- (NSDictionary<NSNumber *, id> *)samplesFor:(id<AVVideoCompositionInstruction>)instruction at:(CMTime)time
{
    if (![instruction respondsToSelector:@selector(requiredSourceSampleDataTrackIDs)])
        return nil;
    NSMutableDictionary *samples = [NSMutableDictionary dictionary];
    for (NSNumber *trackID in instruction.requiredSourceSampleDataTrackIDs) {
        if (![_composition.sourceSampleDataTrackIDs containsObject:trackID])
            continue;
        NSArray *all = _samples[trackID];
        if (!all) {
            NSMutableArray *read = [NSMutableArray array];
            AVAsset *asset = _tracks.firstObject.asset;
            AVAssetTrack *track = [asset trackWithTrackID:trackID.intValue];
            AVAssetReader *reader = track ? [AVAssetReader assetReaderWithAsset:asset error:NULL] : nil;
            AVAssetReaderTrackOutput *output = reader ? [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track outputSettings:nil] : nil;
            if (output && [reader canAddOutput:output]) {
                [reader addOutput:output];
                CMSampleBufferRef sample;
                for ([reader startReading]; (sample = [output copyNextSampleBuffer]); CFRelease(sample))
                    if (CMSampleBufferGetNumSamples(sample))
                        [read addObject:(__bridge id)sample];
            }
            if (!_samples)
                _samples = [NSMutableDictionary dictionary];
            _samples[trackID] = all = read;
        }
        samples[trackID] = NSNull.null;
        for (id sample in all) {
            CMSampleBufferRef s = (__bridge CMSampleBufferRef)sample;
            if (CMTimeRangeContainsTime(CMTimeRangeMake(CMSampleBufferGetPresentationTimeStamp(s), CMSampleBufferGetDuration(s)), time))
                samples[trackID] = sample;
        }
    }
    return samples;
}

- (CVPixelBufferRef)copyCustomFrameAtTime:(CMTime)time instruction:(id<AVVideoCompositionInstruction>)instruction error:(NSError **)error CF_RETURNS_RETAINED
{
    if (!_context) {
        _context = [[AVVideoCompositionRenderContext alloc] initWithFinchComposition:_composition
                                                                         attributes:_custom.requiredPixelBufferAttributesForRenderContext];
        [_custom renderContextChanged:_context];
    }
    CMPersistentTrackID through = instruction.passthroughTrackID;
    if (through != kCMPersistentTrackID_Invalid && [self track:through] && ![instruction isKindOfClass:AVVideoCompositionInstruction.class])
        return [self copySource:through at:time error:error];
    NSArray<NSNumber *> *wanted = (NSArray *)instruction.requiredSourceTrackIDs ?: [_tracks valueForKey:@"trackID"];
    NSMutableDictionary *frames = [NSMutableDictionary dictionary];
    NSMutableArray<NSNumber *> *ids = [NSMutableArray array];
    for (NSNumber *value in wanted) {
        CMPersistentTrackID trackID = 0;
        if ([value isKindOfClass:NSNumber.class])
            trackID = value.intValue;
        else
            [value getValue:&trackID];
        NSError *failure = nil;
        CVPixelBufferRef frame = [self copySource:trackID at:time error:&failure];
        if (failure) {
            *error = failure;
            return NULL;
        }
        [ids addObject:@(trackID)];
        if (frame)
            frames[@(trackID)] = (__bridge_transfer id)frame;
    }
    AVAsynchronousVideoCompositionRequest *request =
        [[AVAsynchronousVideoCompositionRequest alloc] initWithFinchContext:_context time:time instruction:instruction trackIDs:ids frames:frames
                                                                         samples:[self samplesFor:instruction at:time]];
    [_custom startVideoCompositionRequest:request];
    CVPixelBufferRef answer = [request _finchCopyAnswer:error];
    if (!answer && !*error)
        *error = AVFError(AVErrorOperationCancelled, nil);
    return answer;
}

- (CVPixelBufferRef)copyFrameAtTime:(CMTime)time error:(NSError **)outError
{
    CVPixelBufferRef frame = [self copyComposedAtTime:time error:outError];
    AVVideoCompositionCoreAnimationTool *tool = _composition.animationTool;
    if (!frame || !tool)
        return frame;
    CVPixelBufferRef out = [tool copyFinchLayersAt:time around:frame size:_composition.renderSize scale:_composition.renderScale];
    CVPixelBufferRelease(frame);
    if (!out && outError)
        *outError = AVFError(AVErrorOutOfMemory, nil);
    return out;
}

- (CVPixelBufferRef)copyComposedAtTime:(CMTime)time error:(NSError **)outError CF_RETURNS_RETAINED
{
    NSError *failure = nil;
    id<AVVideoCompositionInstruction> instruction = nil;
    if (outError)
        *outError = nil;
    for (id<AVVideoCompositionInstruction> i in _composition.instructions)
        if (CMTimeRangeContainsTime(i.timeRange, time)) {
            instruction = i;
            break;
        }
    if (!instruction) {
        if (outError)
            *outError = AVFError(AVErrorInvalidVideoComposition, nil);
        return NULL;
    }
    if (_custom) {
        CVPixelBufferRef frame = [self copyCustomFrameAtTime:time instruction:instruction error:&failure];
        if (outError)
            *outError = failure;
        return frame;
    }
    AVVideoCompositionInstruction *plain = (AVVideoCompositionInstruction *)instruction;
    NSArray<AVVideoCompositionLayerInstruction *> *layers = [plain respondsToSelector:@selector(layerInstructions)] ? plain.layerInstructions : @[];
    CGSize size = self.size;
    size_t width = (size_t)size.width, height = (size_t)size.height;
    CVPixelBufferRef out = NULL;
    NSDictionary *attributes = @{(id)kCVPixelBufferIOSurfacePropertiesKey : @{}};
    if (CVPixelBufferCreate(NULL, width, height, kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef)attributes, &out) != kCVReturnSuccess) {
        if (outError)
            *outError = AVFError(AVErrorOutOfMemory, nil);
        return NULL;
    }
    CVPixelBufferLockBaseAddress(out, 0);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(CVPixelBufferGetBaseAddress(out), width, height, 8, CVPixelBufferGetBytesPerRow(out), space,
                                           (uint32_t)kCGImageAlphaPremultipliedFirst | (uint32_t)kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(space);
    CGContextSetRGBFillColor(c, 0, 0, 0, 1);
    CGContextFillRect(c, CGRectMake(0, 0, width, height));
    if ([plain respondsToSelector:@selector(backgroundColor)] && plain.backgroundColor) {
        CGContextSetFillColorWithColor(c, plain.backgroundColor);
        CGContextFillRect(c, CGRectMake(0, 0, width, height));
    }
    /* from the top left, in the composition's own size */
    CGContextTranslateCTM(c, 0, height);
    CGContextScaleCTM(c, _composition.renderScale, -_composition.renderScale);
    CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
    BOOL tagged = NO;
    for (AVVideoCompositionLayerInstruction *layer in layers.reverseObjectEnumerator) {
        double opacity = opacity_at(layer, time);
        CGAffineTransform transform = transform_at(layer, time);
        CGRect crop = crop_at(layer, time);
        AVAssetTrack *track = [self track:layer.trackID];
        BOOL drawn = [_composition.animationTool finchIsTrack:layer.trackID];
        if ((!track && !drawn) || opacity <= 0 || CGRectIsEmpty(crop) || fabs(transform.a * transform.d - transform.b * transform.c) < 1e-9)
            continue;
        CVPixelBufferRef frame = [self copySource:layer.trackID at:time error:&failure];
        if (failure)
            break;
        if (!frame)
            continue;
        CGSize natural = drawn ? _composition.renderSize : track.naturalSize;
        if (natural.width <= 0 || natural.height <= 0)
            natural = CGSizeMake(CVPixelBufferGetWidth(frame), CVPixelBufferGetHeight(frame));
        CGImageRef image = AVFCopyImageOfPixelBuffer(frame);
        CGContextSaveGState(c);
        CGContextConcatCTM(c, transform);
        if (!CGRectIsInfinite(crop))
            CGContextClipToRect(c, crop);
        CGContextSetAlpha(c, opacity);
        CGContextTranslateCTM(c, 0, natural.height);
        CGContextScaleCTM(c, 1, -1);
        CGContextDrawImage(c, CGRectMake(0, 0, natural.width, natural.height), image);
        CGContextRestoreGState(c);
        CGImageRelease(image);
        if (!tagged && !drawn) {      /* the pixels are RGB as the source's colours have them */
            CVBufferPropagateAttachments(frame, out);
            CVBufferRemoveAttachment(out, kCVImageBufferChromaLocationTopFieldKey);
            CVBufferRemoveAttachment(out, kCVImageBufferChromaLocationBottomFieldKey);
            CVBufferRemoveAttachment(out, kCVImageBufferCleanApertureKey);
            CVBufferRemoveAttachment(out, kCVImageBufferPixelAspectRatioKey);
            tagged = YES;
        }
        CVPixelBufferRelease(frame);
    }
    CGContextRelease(c);
    CVPixelBufferUnlockBaseAddress(out, 0);
    if (failure) {
        CVPixelBufferRelease(out);
        if (outError)
            *outError = failure;
        return NULL;
    }
    if (_composition.colorPrimaries)
        CVBufferSetAttachment(out, kCVImageBufferColorPrimariesKey, (__bridge CFStringRef)_composition.colorPrimaries, kCVAttachmentMode_ShouldPropagate);
    if (_composition.colorTransferFunction)
        CVBufferSetAttachment(out, kCVImageBufferTransferFunctionKey, (__bridge CFStringRef)_composition.colorTransferFunction, kCVAttachmentMode_ShouldPropagate);
    if (_composition.colorYCbCrMatrix)
        CVBufferSetAttachment(out, kCVImageBufferYCbCrMatrixKey, (__bridge CFStringRef)_composition.colorYCbCrMatrix, kCVAttachmentMode_ShouldPropagate);
    return out;
}

@end
