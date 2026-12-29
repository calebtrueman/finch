/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * A layer that shows video. Its AVSampleBufferVideoRenderer (AVSampleBufferVideoRenderer.m) holds what is enqueued, on
 * either of them, and decodes it; the layer puts up each picture when it is due.
 */
#import "AVFInternal.h"
#import <AVFoundation/AVSampleBufferDisplayLayer.h>
#import "AVFVideoRendering.h"
#import <AVFoundation/AVAnimation.h>
#import <CoreVideo/CoreVideo.h>
#import <QuartzCore/QuartzCore.h>

/* (the SDK says so in a category, of which the class itself would know nothing) */
@interface AVSampleBufferDisplayLayer () <AVQueuedSampleBufferRendering>
@end

@implementation AVSampleBufferDisplayLayer {
    AVSampleBufferVideoRenderer *_finchRenderer;
    CMTimebaseRef _finchControlTimebase;
    AVLayerVideoGravity _finchVideoGravity;
    BOOL _finchReadyForDisplay;
    BOOL _finchPreventsCapture;
    BOOL _finchPreventsSleep;
}

- (instancetype)init
{
    if ((self = [super init])) {
        _finchVideoGravity = AVLayerVideoGravityResizeAspect;
        _finchRenderer = [AVSampleBufferVideoRenderer new];
        [_finchRenderer _finchSetLayer:self];
        self.contentsGravity = kCAGravityResizeAspect;
    }
    return self;
}

- (void)dealloc
{
    if (_finchControlTimebase)
        CFRelease(_finchControlTimebase);
}

- (AVSampleBufferVideoRenderer *)sampleBufferRenderer { return _finchRenderer; }

- (CMTimebaseRef)controlTimebase { return _finchControlTimebase; }

- (void)setControlTimebase:(CMTimebaseRef)timebase
{
    if (timebase == _finchControlTimebase)
        return;
    if (timebase)
        CFRetain(timebase);
    if (_finchControlTimebase)
        CFRelease(_finchControlTimebase);
    _finchControlTimebase = timebase;
}

- (AVLayerVideoGravity)videoGravity { return _finchVideoGravity; }

- (void)setVideoGravity:(AVLayerVideoGravity)gravity
{
    if (!gravity)
        return;
    _finchVideoGravity = [gravity copy];
    if ([gravity isEqualToString:AVLayerVideoGravityResizeAspect])
        self.contentsGravity = kCAGravityResizeAspect;
    else if ([gravity isEqualToString:AVLayerVideoGravityResizeAspectFill])
        self.contentsGravity = kCAGravityResizeAspectFill;
    else if ([gravity isEqualToString:AVLayerVideoGravityResize])
        self.contentsGravity = kCAGravityResize;
}

- (BOOL)isReadyForDisplay { return _finchReadyForDisplay; }
- (CMTimebaseRef)timebase { return _finchRenderer.timebase; }
- (AVQueuedSampleBufferRenderingStatus)status { return _finchRenderer.status; }
- (NSError *)error { return _finchRenderer.error; }
- (BOOL)isReadyForMoreMediaData { return _finchRenderer.readyForMoreMediaData; }
- (BOOL)hasSufficientMediaDataForReliablePlaybackStart { return _finchRenderer.hasSufficientMediaDataForReliablePlaybackStart; }
- (BOOL)requiresFlushToResumeDecoding { return _finchRenderer.requiresFlushToResumeDecoding; }
- (CVPixelBufferRef)copyDisplayedPixelBuffer { return [_finchRenderer copyDisplayedPixelBuffer]; }
- (AVVideoPerformanceMetrics *)videoPerformanceMetrics { return [_finchRenderer videoPerformanceMetrics]; }
- (void)_finchSetRenderSynchronizer:(AVSampleBufferRenderSynchronizer *)synchronizer { [_finchRenderer _finchSetRenderSynchronizer:synchronizer]; }

/* (the renderer says when these change) */
+ (BOOL)automaticallyNotifiesObserversForKey:(NSString *)key
{
    return [key isEqualToString:@"status"] || [key isEqualToString:@"error"] ? NO : [super automaticallyNotifiesObserversForKey:key];
}
- (BOOL)outputObscuredDueToInsufficientExternalProtection { return NO; }
- (BOOL)preventsCapture { return _finchPreventsCapture; }
- (void)setPreventsCapture:(BOOL)value { _finchPreventsCapture = value; }
- (BOOL)preventsDisplaySleepDuringVideoPlayback { return _finchPreventsSleep; }
- (void)setPreventsDisplaySleepDuringVideoPlayback:(BOOL)value { _finchPreventsSleep = value; }

- (CGImageRef)_finchCopyImageFromPixelBuffer:(CVPixelBufferRef)pixelBuffer
{
    OSType pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer);
    CGBitmapInfo bitmapInfo;
    if (pixelFormat == kCVPixelFormatType_32BGRA)
        bitmapInfo = kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst;
    else if (pixelFormat == kCVPixelFormatType_32ARGB)
        bitmapInfo = kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedFirst;
    else
        return NULL;

    if (CVPixelBufferLockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess)
        return NULL;
    size_t width = CVPixelBufferGetWidth(pixelBuffer);
    size_t height = CVPixelBufferGetHeight(pixelBuffer);
    size_t rowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer);
    size_t length = rowBytes * height;
    void *base = CVPixelBufferGetBaseAddress(pixelBuffer);
    CFDataRef bytes = base ? CFDataCreate(kCFAllocatorDefault, base, (CFIndex)length) : NULL;
    CVPixelBufferUnlockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly);
    if (!bytes)
        return NULL;

    CGDataProviderRef provider = CGDataProviderCreateWithCFData(bytes);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGImageRef image = provider && colorSpace ? CGImageCreate(width, height, 8, 32, rowBytes, colorSpace, bitmapInfo, provider, NULL, false, kCGRenderingIntentDefault) : NULL;
    if (colorSpace) CGColorSpaceRelease(colorSpace);
    if (provider) CGDataProviderRelease(provider);
    CFRelease(bytes);
    return image;
}

- (BOOL)_finchShow:(CVPixelBufferRef)pixels
{
    OSType format = CVPixelBufferGetPixelFormatType(pixels);
    if (CVPixelBufferGetIOSurface(pixels) &&
        (format == kCVPixelFormatType_32BGRA || format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
         format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)) {
        /* (shown from the buffer itself, here or in another process) */
        self.contents = (__bridge id)pixels;
    } else {
        CGImageRef image = [self _finchCopyImageFromPixelBuffer:pixels];
        if (!image)
            return NO;
        self.contents = (__bridge id)image;
        CGImageRelease(image);
    }
    [self _finchSetReady:YES];
    return YES;
}

- (void)_finchShowNothing
{
    self.contents = nil;
    [self _finchSetReady:NO];
}

- (void)_finchSetReady:(BOOL)ready
{
    if (ready == _finchReadyForDisplay)
        return;
    _finchReadyForDisplay = ready;
    [[NSNotificationCenter defaultCenter] postNotificationName:AVSampleBufferDisplayLayerReadyForDisplayDidChangeNotification object:self];
}

- (void)enqueueSampleBuffer:(CMSampleBufferRef)sampleBuffer { [_finchRenderer enqueueSampleBuffer:sampleBuffer]; }
- (void)flush { [_finchRenderer flush]; }
- (void)flushAndRemoveImage { [_finchRenderer flushWithRemovalOfDisplayedImage:YES completionHandler:nil]; }
- (void)requestMediaDataWhenReadyOnQueue:(dispatch_queue_t)queue usingBlock:(void (^)(void))block { [_finchRenderer requestMediaDataWhenReadyOnQueue:queue usingBlock:block]; }
- (void)stopRequestingMediaData { [_finchRenderer stopRequestingMediaData]; }

@end
