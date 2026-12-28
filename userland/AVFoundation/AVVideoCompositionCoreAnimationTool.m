/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Core Animation layers in a video composition: a tree that the composed frames show in, or one that is a track of its
 * own. Layers are drawn as they show at the frame's time, from the bottom left corner. And what a composition says of
 * spatial video.
 */
#import "AVFTimeline.h"
#import <QuartzCore/QuartzCore.h>

extern void FinchCALayerDraw(CALayer *layer, CGContextRef cg, CFTimeInterval time);
extern void FinchCALayerSetOffline(CALayer *root, BOOL flag);

@implementation AVVideoCompositionCoreAnimationTool {
    NSArray<CALayer *> *_finchVideoLayers;
    CALayer *_finchRoot, *_finchStage; /* the stage is as large as the frame, with the root in it */
    CMPersistentTrackID _finchTrackID;
}

+ (instancetype)videoCompositionCoreAnimationToolWithAdditionalLayer:(CALayer *)layer asTrackID:(CMPersistentTrackID)trackID
{
    AVVideoCompositionCoreAnimationTool *tool = [self new];
    [tool _finchSetRoot:layer];
    tool->_finchTrackID = trackID;
    return tool;
}

+ (instancetype)videoCompositionCoreAnimationToolWithPostProcessingAsVideoLayer:(CALayer *)videoLayer inLayer:(CALayer *)animationLayer
{
    return [self videoCompositionCoreAnimationToolWithPostProcessingAsVideoLayers:@[ videoLayer ] inLayer:animationLayer];
}

+ (instancetype)videoCompositionCoreAnimationToolWithPostProcessingAsVideoLayers:(NSArray<CALayer *> *)videoLayers inLayer:(CALayer *)animationLayer
{
    AVVideoCompositionCoreAnimationTool *tool = [self new];
    tool->_finchVideoLayers = [videoLayers copy] ?: @[];
    [tool _finchSetRoot:animationLayer];
    return tool;
}

- (void)_finchSetRoot:(CALayer *)root
{
    if (!root)
        return;
    _finchRoot = root;
    _finchStage = [CALayer layer];
    FinchCALayerSetOffline(_finchStage, YES);
    [_finchStage addSublayer:root];
}

- (void)dealloc
{
    if (!_finchStage)
        return;
    if (_finchRoot.superlayer == _finchStage)
        [_finchRoot removeFromSuperlayer];
    FinchCALayerSetOffline(_finchStage, NO);
}

- (BOOL)finchIsTrack:(CMPersistentTrackID)trackID { return !_finchVideoLayers && _finchRoot && trackID == _finchTrackID; }

- (CVPixelBufferRef)copyFinchLayersAt:(CMTime)time around:(CVPixelBufferRef)frame size:(CGSize)size scale:(CGFloat)scale CF_RETURNS_RETAINED
{
    if (frame && !_finchVideoLayers)
        return CVPixelBufferRetain(frame);
    size_t width = (size_t)round(size.width * scale), height = (size_t)round(size.height * scale);
    CVPixelBufferRef out = NULL;
    NSDictionary *attributes = @{(id)kCVPixelBufferIOSurfacePropertiesKey : @{}};
    if (CVPixelBufferCreate(NULL, width, height, kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef)attributes, &out) != kCVReturnSuccess)
        return NULL;
    CVPixelBufferLockBaseAddress(out, 0);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(CVPixelBufferGetBaseAddress(out), width, height, 8, CVPixelBufferGetBytesPerRow(out), space,
                                           (uint32_t)kCGImageAlphaPremultipliedFirst | (uint32_t)kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(space);
    CGContextClearRect(c, CGRectMake(0, 0, width, height));
    CGContextScaleCTM(c, scale, scale);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (frame) {
        CGImageRef image = AVFCopyImageOfPixelBuffer(frame);
        /* (a layer shows the colours that the frame says it has) */
        CFDictionaryRef said = CVBufferCopyAttachments(frame, kCVAttachmentMode_ShouldPropagate);
        CGColorSpaceRef its = said ? CVImageBufferCreateColorSpaceFromAttachments(said) : NULL;
        CGImageRef right = its ? CGImageCreateCopyWithColorSpace(image, its) : NULL;
        if (right) {
            CGImageRelease(image);
            image = right;
        }
        CGColorSpaceRelease(its);
        if (said)
            CFRelease(said);
        for (CALayer *layer in _finchVideoLayers)
            layer.contents = (__bridge id)image;
        CGImageRelease(image);
    }
    _finchStage.bounds = CGRectMake(0, 0, size.width, size.height);
    [CATransaction commit];
    /* (0 is no time to Core Animation) */
    if (_finchStage)
        FinchCALayerDraw(_finchStage, c, MAX(CMTimeGetSeconds(time), 1e-9));
    CGContextRelease(c);
    CVPixelBufferUnlockBaseAddress(out, 0);
    if (frame)
        CVBufferPropagateAttachments(frame, out);
    return out;
}

@end

@implementation AVSpatialVideoConfiguration
@synthesize cameraCalibrationDataLensCollection = _lenses, horizontalFieldOfView = _field, cameraSystemBaseline = _baseline,
            disparityAdjustment = _disparity;

- (instancetype)init { return [super init]; }

- (instancetype)initWithFormatDescription:(CMFormatDescriptionRef)formatDescription
{
    if ((self = [self init]) && formatDescription) {
        NSDictionary *extensions = (__bridge NSDictionary *)CMFormatDescriptionGetExtensions(formatDescription);
        _lenses = [extensions[(id)kCMFormatDescriptionExtension_CameraCalibrationDataLensCollection] copy];
        _field = [extensions[(id)kCMFormatDescriptionExtension_HorizontalFieldOfView] copy];
        _baseline = [extensions[(id)kCMFormatDescriptionExtension_StereoCameraBaseline] copy];
        _disparity = [extensions[(id)kCMFormatDescriptionExtension_HorizontalDisparityAdjustment] copy];
    }
    return self;
}

@end
