/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Frame processors: scaling, interpolation, optical flow, motion blur and noise filters. The
 * frames and parameters are values and work; the processors are models that run on the Neural
 * Engine or the GPU, and Finch has none, so every configuration says that it isn't
 * supported, and can't be made where a program is told so with nil.
 */
#import <Foundation/Foundation.h>
#import <VideoToolbox/VideoToolbox.h>

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static NSError *
processor_error(VTFrameProcessorError code, NSString *description)
{
    return [NSError errorWithDomain:VTFrameProcessorErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey : description}];
}

@implementation VTFrameProcessor
- (instancetype)init { return [super init]; }
- (BOOL)startSessionWithConfiguration:(id<VTFrameProcessorConfiguration>)configuration error:(NSError **)error
{
    if (error)
        *error = processor_error(VTFrameProcessorInitializationFailed, @"This processor is not supported on this system.");
    return NO;
}
static NSError *
not_started(void)
{
    return processor_error(VTFrameProcessorSessionNotStarted, @"The frame processor's session has not started.");
}
- (BOOL)processWithParameters:(id<VTFrameProcessorParameters>)parameters error:(NSError **)error
{
    if (error)
        *error = not_started();
    return NO;
}
- (void)processWithParameters:(id<VTFrameProcessorParameters>)parameters
            completionHandler:(void (^)(id<VTFrameProcessorParameters>, NSError *))completionHandler
{
    completionHandler(parameters, not_started());
}
- (void)processWithParameters:(id<VTFrameProcessorParameters>)parameters
           frameOutputHandler:(void (^)(id<VTFrameProcessorParameters>, CMTime, BOOL, NSError *))frameOutputHandler
{
    frameOutputHandler(parameters, kCMTimeInvalid, YES, not_started());
}
- (void)processWithCommandBuffer:(id<MTLCommandBuffer>)commandBuffer parameters:(id<VTFrameProcessorParameters>)parameters {}
- (void)endSession {}
@end

/* --- frames --- */

@implementation VTFrameProcessorFrame
@synthesize buffer = _buffer, presentationTimeStamp = _presentationTimeStamp;
- (instancetype)initWithBuffer:(CVPixelBufferRef)buffer presentationTimeStamp:(CMTime)presentationTimeStamp
{
    if (!buffer)
        return nil;
    if ((self = [super init])) {
        _buffer = CVPixelBufferRetain(buffer);
        _presentationTimeStamp = presentationTimeStamp;
    }
    return self;
}
- (void)dealloc { CVPixelBufferRelease(_buffer); }
@end

@implementation VTFrameProcessorOpticalFlow
@synthesize forwardFlow = _forwardFlow, backwardFlow = _backwardFlow;
- (instancetype)initWithForwardFlow:(CVPixelBufferRef)forwardFlow backwardFlow:(CVPixelBufferRef)backwardFlow
{
    if (!forwardFlow || !backwardFlow)
        return nil;
    if ((self = [super init])) {
        _forwardFlow = CVPixelBufferRetain(forwardFlow);
        _backwardFlow = CVPixelBufferRetain(backwardFlow);
    }
    return self;
}
- (void)dealloc
{
    CVPixelBufferRelease(_forwardFlow);
    CVPixelBufferRelease(_backwardFlow);
}
@end

/* --- configurations --- */

#define UNSUPPORTED                                                         \
    +(BOOL)isSupported { return NO; }                                       \
    -(NSArray<NSNumber *> *)frameSupportedPixelFormats { return @[]; }      \
    -(NSDictionary<NSString *, id> *)sourcePixelBufferAttributes { return @{}; } \
    -(NSDictionary<NSString *, id> *)destinationPixelBufferAttributes { return @{}; }

#define REVISIONS(Type)                                                     \
    +(NSIndexSet *)supportedRevisions { return [NSIndexSet indexSet]; }     \
    +(Type)defaultRevision { return (Type)1; }

#define NO_DIMENSIONS                                                       \
    +(CMVideoDimensions)maximumDimensions { return (CMVideoDimensions){0, 0}; } \
    +(CMVideoDimensions)minimumDimensions { return (CMVideoDimensions){0, 0}; }

@implementation VTFrameRateConversionConfiguration
UNSUPPORTED
REVISIONS(VTFrameRateConversionConfigurationRevision)
+ (Boolean)processorSupported { return false; }
- (instancetype)initWithFrameWidth:(NSInteger)frameWidth
                       frameHeight:(NSInteger)frameHeight
                usePrecomputedFlow:(BOOL)usePrecomputedFlow
             qualityPrioritization:(VTFrameRateConversionConfigurationQualityPrioritization)qualityPrioritization
                          revision:(VTFrameRateConversionConfigurationRevision)revision
{
    return nil;
}
@end

@implementation VTLowLatencyFrameInterpolationConfiguration
UNSUPPORTED
- (instancetype)initWithFrameWidth:(NSInteger)frameWidth
                       frameHeight:(NSInteger)frameHeight
        numberOfInterpolatedFrames:(NSInteger)numberOfInterpolatedFrames
{
    return nil;
}
- (instancetype)initWithFrameWidth:(NSInteger)frameWidth frameHeight:(NSInteger)frameHeight spatialScaleFactor:(NSInteger)spatialScaleFactor
{
    return nil;
}
@end

/* (The one configuration whose initializer may not fail.) */
@implementation VTLowLatencySuperResolutionScalerConfiguration
UNSUPPORTED
NO_DIMENSIONS
@synthesize frameWidth = _frameWidth, frameHeight = _frameHeight, scaleFactor = _scaleFactor;
- (instancetype)initWithFrameWidth:(NSInteger)frameWidth frameHeight:(NSInteger)frameHeight scaleFactor:(float)scaleFactor
{
    if ((self = [super init])) {
        _frameWidth = frameWidth;
        _frameHeight = frameHeight;
        _scaleFactor = scaleFactor;
    }
    return self;
}
+ (NSArray<NSNumber *> *)supportedScaleFactorsForFrameWidth:(NSInteger)frameWidth frameHeight:(NSInteger)frameHeight { return @[]; }
@end

@implementation VTMotionBlurConfiguration
UNSUPPORTED
REVISIONS(VTMotionBlurConfigurationRevision)
+ (Boolean)processorSupported { return false; }
- (instancetype)initWithFrameWidth:(NSInteger)frameWidth
                       frameHeight:(NSInteger)frameHeight
                usePrecomputedFlow:(BOOL)usePrecomputedFlow
             qualityPrioritization:(VTMotionBlurConfigurationQualityPrioritization)qualityPrioritization
                          revision:(VTMotionBlurConfigurationRevision)revision
{
    return nil;
}
@end

@implementation VTOpticalFlowConfiguration
UNSUPPORTED
REVISIONS(VTOpticalFlowConfigurationRevision)
+ (Boolean)processorSupported { return false; }
- (instancetype)initWithFrameWidth:(NSInteger)frameWidth
                       frameHeight:(NSInteger)frameHeight
             qualityPrioritization:(VTOpticalFlowConfigurationQualityPrioritization)qualityPrioritization
                          revision:(VTOpticalFlowConfigurationRevision)revision
{
    return nil;
}
@end

@implementation VTSuperResolutionScalerConfiguration
UNSUPPORTED
REVISIONS(VTSuperResolutionScalerConfigurationRevision)
+ (NSArray<NSNumber *> *)supportedScaleFactors { return @[]; }
- (instancetype)initWithFrameWidth:(NSInteger)frameWidth
                       frameHeight:(NSInteger)frameHeight
                       scaleFactor:(NSInteger)scaleFactor
                         inputType:(VTSuperResolutionScalerConfigurationInputType)inputType
                usePrecomputedFlow:(BOOL)usePrecomputedFlow
             qualityPrioritization:(VTSuperResolutionScalerConfigurationQualityPrioritization)qualityPrioritization
                          revision:(VTSuperResolutionScalerConfigurationRevision)revision
{
    return nil;
}
- (void)downloadConfigurationModelWithCompletionHandler:(void (^)(NSError *))completionHandler
{
    completionHandler(processor_error(VTFrameProcessorAssetDownloadFailed, @"The model could not be downloaded."));
}
@end

@implementation VTTemporalNoiseFilterConfiguration
UNSUPPORTED
NO_DIMENSIONS
+ (NSArray<NSNumber *> *)supportedSourcePixelFormats { return @[]; }
- (instancetype)initWithFrameWidth:(NSInteger)frameWidth frameHeight:(NSInteger)frameHeight sourcePixelFormat:(OSType)sourcePixelFormat
{
    return nil;
}
@end

/* --- parameters --- */

@implementation VTFrameRateConversionParameters
- (instancetype)initWithSourceFrame:(VTFrameProcessorFrame *)sourceFrame
                          nextFrame:(VTFrameProcessorFrame *)nextFrame
                        opticalFlow:(VTFrameProcessorOpticalFlow *)opticalFlow
                 interpolationPhase:(NSArray<NSNumber *> *)interpolationPhase
                     submissionMode:(VTFrameRateConversionParametersSubmissionMode)submissionMode
                  destinationFrames:(NSArray<VTFrameProcessorFrame *> *)destinationFrames
{
    if (!sourceFrame || !nextFrame || !destinationFrames.count || interpolationPhase.count != destinationFrames.count)
        return nil;
    if ((self = [super init])) {
        _sourceFrame = sourceFrame;
        _nextFrame = nextFrame;
        _opticalFlow = opticalFlow;
        _interpolationPhase = [interpolationPhase copy];
        _submissionMode = submissionMode;
        _destinationFrames = [destinationFrames copy];
    }
    return self;
}
@end

@implementation VTLowLatencyFrameInterpolationParameters
- (instancetype)initWithSourceFrame:(VTFrameProcessorFrame *)sourceFrame
                      previousFrame:(VTFrameProcessorFrame *)previousFrame
                 interpolationPhase:(NSArray<NSNumber *> *)interpolationPhase
                  destinationFrames:(NSArray<VTFrameProcessorFrame *> *)destinationFrames
{
    if (!sourceFrame || !previousFrame)
        return nil;
    if ((self = [super init])) {
        _sourceFrame = sourceFrame;
        _previousFrame = previousFrame;
        _interpolationPhase = [interpolationPhase copy];
        _destinationFrames = [destinationFrames copy];
    }
    return self;
}
@end

@implementation VTLowLatencySuperResolutionScalerParameters
- (instancetype)initWithSourceFrame:(VTFrameProcessorFrame *)sourceFrame destinationFrame:(VTFrameProcessorFrame *)destinationFrame
{
    if ((self = [super init])) {
        _sourceFrame = sourceFrame;
        _destinationFrame = destinationFrame;
    }
    return self;
}
@end

@implementation VTMotionBlurParameters
- (instancetype)initWithSourceFrame:(VTFrameProcessorFrame *)sourceFrame
                          nextFrame:(VTFrameProcessorFrame *)nextFrame
                      previousFrame:(VTFrameProcessorFrame *)previousFrame
                    nextOpticalFlow:(VTFrameProcessorOpticalFlow *)nextOpticalFlow
                previousOpticalFlow:(VTFrameProcessorOpticalFlow *)previousOpticalFlow
                 motionBlurStrength:(NSInteger)motionBlurStrength
                     submissionMode:(VTMotionBlurParametersSubmissionMode)submissionMode
                   destinationFrame:(VTFrameProcessorFrame *)destinationFrame
{
    if (!sourceFrame || !destinationFrame)
        return nil;
    if ((self = [super init])) {
        _sourceFrame = sourceFrame;
        _nextFrame = nextFrame;
        _previousFrame = previousFrame;
        _nextOpticalFlow = nextOpticalFlow;
        _previousOpticalFlow = previousOpticalFlow;
        _motionBlurStrength = motionBlurStrength;
        _submissionMode = submissionMode;
        _destinationFrame = destinationFrame;
    }
    return self;
}
@end

@implementation VTOpticalFlowParameters
- (instancetype)initWithSourceFrame:(VTFrameProcessorFrame *)sourceFrame
                          nextFrame:(VTFrameProcessorFrame *)nextFrame
                     submissionMode:(VTOpticalFlowParametersSubmissionMode)submissionMode
             destinationOpticalFlow:(VTFrameProcessorOpticalFlow *)destinationOpticalFlow
{
    if (!sourceFrame || !nextFrame)
        return nil;
    if ((self = [super init])) {
        _sourceFrame = sourceFrame;
        _nextFrame = nextFrame;
        _submissionMode = submissionMode;
        _destinationOpticalFlow = destinationOpticalFlow;
    }
    return self;
}
@end

@implementation VTSuperResolutionScalerParameters
- (instancetype)initWithSourceFrame:(VTFrameProcessorFrame *)sourceFrame
                      previousFrame:(VTFrameProcessorFrame *)previousFrame
                previousOutputFrame:(VTFrameProcessorFrame *)previousOutputFrame
                        opticalFlow:(VTFrameProcessorOpticalFlow *)opticalFlow
                     submissionMode:(VTSuperResolutionScalerParametersSubmissionMode)submissionMode
                   destinationFrame:(VTFrameProcessorFrame *)destinationFrame
{
    if (!sourceFrame || !destinationFrame)
        return nil;
    if ((self = [super init])) {
        _sourceFrame = sourceFrame;
        _previousFrame = previousFrame;
        _previousOutputFrame = previousOutputFrame;
        _opticalFlow = opticalFlow;
        _submissionMode = submissionMode;
        _destinationFrame = destinationFrame;
    }
    return self;
}
@end

@implementation VTTemporalNoiseFilterParameters
- (instancetype)initWithSourceFrame:(VTFrameProcessorFrame *)sourceFrame
                         nextFrames:(NSArray<VTFrameProcessorFrame *> *)nextFrames
                     previousFrames:(NSArray<VTFrameProcessorFrame *> *)previousFrames
                   destinationFrame:(VTFrameProcessorFrame *)destinationFrame
                     filterStrength:(float)filterStrength
                   hasDiscontinuity:(Boolean)hasDiscontinuity
{
    if (!sourceFrame || !destinationFrame)
        return nil;
    if ((self = [super init])) {
        _sourceFrame = sourceFrame;
        _nextFrames = [nextFrames copy];
        _previousFrames = [previousFrames copy];
        _destinationFrame = destinationFrame;
        _filterStrength = filterStrength;
        _hasDiscontinuity = hasDiscontinuity;
    }
    return self;
}
@end
