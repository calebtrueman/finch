/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The sessions Finch has nothing to do the work of: motion estimation (the video encoder's
 * hardware), Dolby Vision metadata, and RAW processing (by media extensions, which Finch
 * doesn't load). None can be created, as on a Mac without the means, so the functions that
 * take one only see what isn't one.
 *
 * And images of pixel buffers, which Finch does make.
 */
#include "VTInternal.h"
#include <CoreGraphics/CoreGraphics.h>

#define SESSION_TYPE(Session)                                                                              \
    static const VTCFRuntimeClass Session##Class = {0, #Session, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 0}; \
    CFTypeID Session##GetTypeID(void)                                                                      \
    {                                                                                                      \
        static CFTypeID type;                                                                              \
        static dispatch_once_t once;                                                                       \
        dispatch_once(&once, ^{ type = _CFRuntimeRegisterClass(&Session##Class); });                       \
        return type;                                                                                       \
    }

SESSION_TYPE(VTMotionEstimationSession)
SESSION_TYPE(VTHDRPerFrameMetadataGenerationSession)
SESSION_TYPE(VTRAWProcessingSession)

/* --- motion estimation --- */

OSStatus
VTMotionEstimationSessionCreate(CFAllocatorRef allocator, CFDictionaryRef options, uint32_t width, uint32_t height,
                                VTMotionEstimationSessionRef *sessionOut)
{
    (void)allocator; (void)options;
    if (!sessionOut)
        return kVTParameterErr;
    *sessionOut = NULL;
    return width && height ? kVTCouldNotCreateInstanceErr : kVTParameterErr;
}

OSStatus
VTMotionEstimationSessionCopySourcePixelBufferAttributes(VTMotionEstimationSessionRef session, CFDictionaryRef *attributesOut)
{
    (void)session;
    if (attributesOut) *attributesOut = NULL;
    return kVTParameterErr;
}

void
VTMotionEstimationSessionInvalidate(VTMotionEstimationSessionRef session)
{
    (void)session;
}

OSStatus
VTMotionEstimationSessionEstimateMotionVectors(VTMotionEstimationSessionRef session, CVPixelBufferRef referenceImage,
                                               CVPixelBufferRef currentImage, VTMotionEstimationFrameFlags flags,
                                               CFDictionaryRef additionalFrameOptions, VTMotionEstimationOutputHandler outputHandler)
{
    (void)session; (void)referenceImage; (void)currentImage; (void)flags; (void)additionalFrameOptions; (void)outputHandler;
    return kVTParameterErr;
}

OSStatus
VTMotionEstimationSessionCompleteFrames(VTMotionEstimationSessionRef session)
{
    (void)session;
    return kVTParameterErr;
}

/* --- Dolby Vision's metadata --- */

OSStatus
VTHDRPerFrameMetadataGenerationSessionCreate(CFAllocatorRef allocator, float framesPerSecond, CFDictionaryRef options,
                                             VTHDRPerFrameMetadataGenerationSessionRef *sessionOut)
{
    (void)allocator; (void)options;
    if (!sessionOut)
        return kVTParameterErr;
    *sessionOut = NULL;
    return framesPerSecond > 0 ? kVTCouldNotCreateInstanceErr : kVTParameterErr;
}

OSStatus
VTHDRPerFrameMetadataGenerationSessionAttachMetadata(VTHDRPerFrameMetadataGenerationSessionRef session, CVPixelBufferRef pixelBuffer,
                                                     Boolean sceneChange)
{
    (void)session; (void)pixelBuffer; (void)sceneChange;
    return kVTParameterErr;
}

/* --- RAW processing --- */

OSStatus
VTRAWProcessingSessionCreate(CFAllocatorRef allocator, CMVideoFormatDescriptionRef formatDescription, CFDictionaryRef outputPixelBufferAttributes,
                             CFDictionaryRef options, VTRAWProcessingSessionRef *sessionOut)
{
    (void)allocator; (void)outputPixelBufferAttributes; (void)options;
    if (!sessionOut)
        return kVTParameterErr;
    *sessionOut = NULL;
    return formatDescription ? kVTCouldNotCreateInstanceErr : kVTParameterErr;
}

void
VTRAWProcessingSessionInvalidate(VTRAWProcessingSessionRef session)
{
    (void)session;
}

OSStatus
VTRAWProcessingSessionSetParameterChangedHandler(VTRAWProcessingSessionRef session, VTRAWProcessingParameterChangeHandler handler)
{
    (void)session; (void)handler;
    return kVTParameterErr;
}

OSStatus
VTRAWProcessingSessionSetParameterChangedHander(VTRAWProcessingSessionRef session, VTRAWProcessingParameterChangeHandler handler)
{
    return VTRAWProcessingSessionSetParameterChangedHandler(session, handler);
}

OSStatus
VTRAWProcessingSessionProcessFrame(VTRAWProcessingSessionRef session, CVPixelBufferRef input, CFDictionaryRef frameOptions,
                                   VTRAWProcessingOutputHandler outputHandler)
{
    (void)session; (void)input; (void)frameOptions; (void)outputHandler;
    return kVTParameterErr;
}

OSStatus
VTRAWProcessingSessionCompleteFrames(VTRAWProcessingSessionRef session)
{
    (void)session;
    return kVTParameterErr;
}

OSStatus
VTRAWProcessingSessionCopyProcessingParameters(VTRAWProcessingSessionRef session, CFArrayRef *parametersOut)
{
    (void)session;
    if (parametersOut) *parametersOut = NULL;
    return kVTParameterErr;
}

OSStatus
VTRAWProcessingSessionSetProcessingParameters(VTRAWProcessingSessionRef session, CFDictionaryRef parameters)
{
    (void)session; (void)parameters;
    return kVTParameterErr;
}

/* --- images --- */

static void
release_data(void *info, const void *data, size_t size)
{
    (void)info; (void)data; (void)size;
    CVPixelBufferUnlockBaseAddress((CVPixelBufferRef)info, kCVPixelBufferLock_ReadOnly);
    CFRelease(info);
}

/* BGRA and ARGB buffers' own bytes, and others' converted to BGRA, in the buffer's colour space or sRGB. */
OSStatus
VTCreateCGImageFromCVPixelBuffer(CVPixelBufferRef pixelBuffer, CFDictionaryRef options, CGImageRef *imageOut)
{
    (void)options;
    if (!pixelBuffer || !imageOut)
        return kVTParameterErr;
    *imageOut = NULL;
    OSType format = CVPixelBufferGetPixelFormatType(pixelBuffer);
    size_t width = CVPixelBufferGetWidth(pixelBuffer), height = CVPixelBufferGetHeight(pixelBuffer);
    CVPixelBufferRef source = NULL;
    CGBitmapInfo info = (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little;
    if (format == kCVPixelFormatType_32BGRA || format == kCVPixelFormatType_32ARGB) {
        source = (CVPixelBufferRef)CFRetain(pixelBuffer);
        if (format == kCVPixelFormatType_32ARGB)
            info = (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Big;
    } else {
        info = (CGBitmapInfo)kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little;
        VTPixelTransferSessionRef transfer = NULL;
        OSStatus status = VTPixelTransferSessionCreate(NULL, &transfer);
        if (status == noErr && CVPixelBufferCreate(NULL, width, height, kCVPixelFormatType_32BGRA, NULL, &source) != kCVReturnSuccess)
            status = kVTAllocationFailedErr;
        if (status == noErr)
            status = VTPixelTransferSessionTransferImage(transfer, pixelBuffer, source);
        if (transfer) CFRelease(transfer);
        if (status != noErr) {
            if (source) CFRelease(source);
            return kVTParameterErr;
        }
    }
    CFTypeRef attached = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferCGColorSpaceKey, NULL);
    CGColorSpaceRef space = attached && CFGetTypeID(attached) == CGColorSpaceGetTypeID() ? (CGColorSpaceRef)CFRetain(attached) :
                                                                                         CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (attached) CFRelease(attached);
    CVPixelBufferLockBaseAddress(source, kCVPixelBufferLock_ReadOnly);
    size_t rowBytes = CVPixelBufferGetBytesPerRow(source);
    CGDataProviderRef provider = CGDataProviderCreateWithData(source, CVPixelBufferGetBaseAddress(source), rowBytes * height, release_data);
    if (provider) {
        *imageOut = CGImageCreate(width, height, 8, 32, rowBytes, space, info, provider, NULL, false, kCGRenderingIntentDefault);
        CGDataProviderRelease(provider);
    } else {
        release_data(source, NULL, 0);
    }
    CGColorSpaceRelease(space);
    return *imageOut ? noErr : kVTAllocationFailedErr;
}
