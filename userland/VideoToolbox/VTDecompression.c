/* SPDX-License-Identifier: MIT OR Apache-2.0 */
#include "VTInternal.h"
#include <dav1d/dav1d.h>
#include <vpx/vpx_decoder.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

static Boolean
requires_hardware(CFDictionaryRef specification)
{
    CFTypeRef value = specification ? CFDictionaryGetValue(specification, kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder) : NULL;
    return value == kCFBooleanTrue;
}

static CFDictionaryRef
pixel_buffer_attributes(CFDictionaryRef input, int32_t width, int32_t height)
{
    CFMutableDictionaryRef attributes = input ? CFDictionaryCreateMutableCopy(NULL, 0, input) :
        CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    if (!attributes)
        return NULL;
    CFNumberRef w = CFNumberCreate(NULL, kCFNumberSInt32Type, &width);
    CFNumberRef h = CFNumberCreate(NULL, kCFNumberSInt32Type, &height);
    OSType format = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
    CFTypeRef existingFormat = CFDictionaryGetValue(attributes, kCVPixelBufferPixelFormatTypeKey);
    if (existingFormat && CFGetTypeID(existingFormat) == CFNumberGetTypeID())
        CFNumberGetValue(existingFormat, kCFNumberSInt32Type, &format);
    CFNumberRef f = CFNumberCreate(NULL, kCFNumberSInt32Type, &format);
    if (w && h && f) {
        CFDictionarySetValue(attributes, kCVPixelBufferWidthKey, w);
        CFDictionarySetValue(attributes, kCVPixelBufferHeightKey, h);
        CFDictionarySetValue(attributes, kCVPixelBufferPixelFormatTypeKey, f);
    }
    if (w) CFRelease(w);
    if (h) CFRelease(h);
    if (f) CFRelease(f);
    return attributes;
}

static void
destroy_decoder(struct OpaqueVTDecompressionSession *session)
{
    if (session->codec) {
        if (session->codecType == kCMVideoCodecType_H264)
            _VTH264DecoderDestroy(session->codec);
        else if (session->codecType == VTCodecTypeVP8 || session->codecType == kCMVideoCodecType_VP9)
            _VTVpxDecoderDestroy(session->codec);
        else if (session->codecType == kCMVideoCodecType_AV1)
            _VTDav1dDecoderDestroy(session->codec);
        else if (session->codecType == kCMVideoCodecType_HEVC)
            _VTHEVCDecoderDestroy(session->codec);
        session->codec = NULL;
    }
}

void
_VTDecompressionSessionFinalize(VTSessionBase *base)
{
    struct OpaqueVTDecompressionSession *session = (struct OpaqueVTDecompressionSession *)base;
    destroy_decoder(session);
    if (session->formatDescription) CFRelease(session->formatDescription);
    if (session->outputAttributes) CFRelease(session->outputAttributes);
    if (session->pixelBufferPool) CFRelease(session->pixelBufferPool);
    _VTSessionBaseFinalize(base);
}

OSStatus
VTDecompressionSessionCreate(CFAllocatorRef allocator, CMVideoFormatDescriptionRef formatDescription,
                             CFDictionaryRef decoderSpecification, CFDictionaryRef destinationImageBufferAttributes,
                             const VTDecompressionOutputCallbackRecord *outputCallback,
                             VTDecompressionSessionRef *sessionOut)
{
    if (!sessionOut)
        return kVTParameterErr;
    *sessionOut = NULL;
    if (!formatDescription)
        return kVTParameterErr;
    if (requires_hardware(decoderSpecification))
        return kVTVideoDecoderNotAvailableNowErr;
    CMVideoCodecType codecType = CMFormatDescriptionGetMediaSubType(formatDescription);
    CMVideoDimensions dimensions = CMVideoFormatDescriptionGetDimensions(formatDescription);
    if (dimensions.width <= 0 || dimensions.height <= 0)
        return kVTParameterErr;
    struct OpaqueVTDecompressionSession *session = (struct OpaqueVTDecompressionSession *)
        _VTCreateSession(allocator, VTKindDecompression, sizeof(struct OpaqueVTDecompressionSession));
    if (!session)
        return kVTAllocationFailedErr;
    session->codecType = codecType;
    session->width = dimensions.width;
    session->height = dimensions.height;
    session->formatDescription = CFRetain(formatDescription);
    if (outputCallback)
        session->callback = *outputCallback;
    if (destinationImageBufferAttributes)
        session->outputAttributes = CFRetain(destinationImageBufferAttributes);
    CFDictionaryRef attributes = pixel_buffer_attributes(destinationImageBufferAttributes, session->width, session->height);
    if (attributes) {
        CVReturn result = CVPixelBufferPoolCreate(allocator, NULL, attributes, &session->pixelBufferPool);
        CFRelease(attributes);
        if (result != kCVReturnSuccess) {
            CFRelease(session);
            return kVTAllocationFailedErr;
        }
    }
    if (codecType == kCMVideoCodecType_H264)
        session->codec = _VTH264DecoderCreate();
    else if (codecType == VTCodecTypeVP8 || codecType == kCMVideoCodecType_VP9)
        session->codec = _VTVpxDecoderCreate(codecType, 1);
    else if (codecType == kCMVideoCodecType_AV1)
        session->codec = _VTDav1dDecoderCreate(1);
    else if (codecType == kCMVideoCodecType_HEVC && _VTHEVCDecoderAvailable()) {
        OSStatus status = _VTHEVCDecoderCreate(formatDescription, &session->codec);
        if (status != noErr) {
            CFRelease(session);
            return status;
        }
    } else {
        CFRelease(session);
        return kVTCouldNotFindVideoDecoderErr;
    }
    if (!session->codec) {
        CFRelease(session);
        return kVTCouldNotCreateInstanceErr;
    }
    *sessionOut = session;
    return noErr;
}

void
VTDecompressionSessionInvalidate(VTDecompressionSessionRef sessionRef)
{
    VTSessionBase *base = _VTGetSession(sessionRef);
    if (!base || base->kind != VTKindDecompression) return;
    struct OpaqueVTDecompressionSession *session = (struct OpaqueVTDecompressionSession *)base;
    pthread_mutex_lock(&base->lock);
    if (!base->invalidated) {
        base->invalidated = true;
        destroy_decoder(session);
    }
    pthread_mutex_unlock(&base->lock);
}

Boolean
VTDecompressionSessionCanAcceptFormatDescription(VTDecompressionSessionRef sessionRef, CMVideoFormatDescriptionRef formatDescription)
{
    VTSessionBase *base = _VTGetSession(sessionRef);
    if (!base || base->kind != VTKindDecompression || !formatDescription)
        return false;
    struct OpaqueVTDecompressionSession *session = (struct OpaqueVTDecompressionSession *)base;
    CMVideoDimensions dimensions = CMVideoFormatDescriptionGetDimensions(formatDescription);
    return !base->invalidated && CMFormatDescriptionGetMediaSubType(formatDescription) == session->codecType &&
        dimensions.width == session->width && dimensions.height == session->height;
}

/* Whether data is NAL units with a length of so many bytes in front of each. A length can look like
 * a start code (00 00 01 05 is 261 bytes), so this is asked first. */
static Boolean
has_nal_lengths(const uint8_t *data, size_t length, int lengthSize)
{
    size_t cursor = 0;
    while (cursor + (size_t)lengthSize <= length) {
        size_t nal = 0;
        for (int i = 0; i < lengthSize; i++) nal = (nal << 8) | data[cursor++];
        if (!nal || nal > length - cursor) return false;
        cursor += nal;
    }
    return length && cursor == length;
}

static Boolean
has_start_code(const uint8_t *data, size_t length)
{
    return length >= 3 && data[0] == 0 && data[1] == 0 && (data[2] == 1 || (length >= 4 && data[2] == 0 && data[3] == 1));
}

static Boolean
append_h264_parameter_sets(struct OpaqueVTDecompressionSession *session, uint8_t **bytes, size_t *length, size_t *capacity)
{
    size_t parameterSetCount = 0;
    int nalLengthSize = 0;
    OSStatus status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(session->formatDescription, 0, NULL, NULL,
                                                                           &parameterSetCount, &nalLengthSize);
    if (status != noErr || parameterSetCount == 0)
        return false;
    for (size_t i = 0; i < parameterSetCount; i++) {
        const uint8_t *parameterSet = NULL;
        size_t parameterSetSize = 0;
        status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(session->formatDescription, i, &parameterSet,
                                                                     &parameterSetSize, NULL, NULL);
        if (status != noErr || !parameterSet || !parameterSetSize)
            return false;
        if (*length + 4 + parameterSetSize > *capacity) {
            size_t need = *length + 4 + parameterSetSize;
            size_t next = *capacity ? *capacity : 64;
            while (next < need) next *= 2;
            uint8_t *larger = realloc(*bytes, next);
            if (!larger) return false;
            *bytes = larger; *capacity = next;
        }
        (*bytes)[(*length)++] = 0; (*bytes)[(*length)++] = 0; (*bytes)[(*length)++] = 0; (*bytes)[(*length)++] = 1;
        memcpy(*bytes + *length, parameterSet, parameterSetSize);
        *length += parameterSetSize;
    }
    (void)nalLengthSize;
    return true;
}

static OSStatus
h264_annex_b(struct OpaqueVTDecompressionSession *session, const uint8_t *source, size_t sourceLength,
             uint8_t **bytesOut, size_t *lengthOut)
{
    size_t capacity = sourceLength + 256, length = 0;
    uint8_t *bytes = malloc(capacity);
    if (!bytes) return kVTAllocationFailedErr;
    int nalLengthSize = 0;
    OSStatus result = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(session->formatDescription, 0, NULL, NULL, NULL, &nalLengthSize);
    if (result != noErr || nalLengthSize == 0 || nalLengthSize > 4) { free(bytes); return kVTVideoDecoderBadDataErr; }
    if (has_nal_lengths(source, sourceLength, nalLengthSize) || !has_start_code(source, sourceLength)) {
        size_t cursor = 0;
        while (cursor + nalLengthSize <= sourceLength) {
            size_t nalLength = 0;
            for (size_t i = 0; i < (size_t)nalLengthSize; i++) nalLength = (nalLength << 8) | source[cursor++];
            if (!nalLength || nalLength > sourceLength - cursor) { free(bytes); return kVTVideoDecoderBadDataErr; }
            if (length + 4 + nalLength > capacity) {
                size_t next = capacity;
                while (next < length + 4 + nalLength) next *= 2;
                uint8_t *larger = realloc(bytes, next);
                if (!larger) { free(bytes); return kVTAllocationFailedErr; }
                bytes = larger; capacity = next;
            }
            bytes[length++] = 0; bytes[length++] = 0; bytes[length++] = 0; bytes[length++] = 1;
            memcpy(bytes + length, source + cursor, nalLength);
            length += nalLength; cursor += nalLength;
        }
        if (cursor != sourceLength) { free(bytes); return kVTVideoDecoderBadDataErr; }
    } else {
        memcpy(bytes, source, sourceLength);
        length = sourceLength;
    }
    if (!session->h264HeadersSent) {
        uint8_t *withSets = NULL;
        size_t withSetsCapacity = length + 256, withSetsLength = 0;
        withSets = malloc(withSetsCapacity);
        if (!withSets) { free(bytes); return kVTAllocationFailedErr; }
        if (!append_h264_parameter_sets(session, &withSets, &withSetsLength, &withSetsCapacity)) {
            free(withSets); free(bytes); return kVTVideoDecoderBadDataErr;
        }
        if (withSetsLength + length > withSetsCapacity) {
            uint8_t *larger = realloc(withSets, withSetsLength + length);
            if (!larger) { free(withSets); free(bytes); return kVTAllocationFailedErr; }
            withSets = larger;
        }
        memcpy(withSets + withSetsLength, bytes, length);
        withSetsLength += length;
        free(bytes);
        bytes = withSets;
        length = withSetsLength;
    }
    *bytesOut = bytes;
    *lengthOut = length;
    return noErr;
}

static int32_t
wanted_size(CFDictionaryRef attributes, CFStringRef key, int32_t otherwise)
{
    CFTypeRef value = attributes ? CFDictionaryGetValue(attributes, key) : NULL;
    int32_t size = 0;
    return _VTIsCFNumber(value) && CFNumberGetValue(value, kCFNumberSInt32Type, &size) && size > 0 ? size : otherwise;
}

/* Colours as the format says; without that by the picture's size, as macOS does: SD is NTSC's or PAL's, the rest 709. */
static void
tag_colors(CVPixelBufferRef buffer, CMVideoFormatDescriptionRef format, int32_t width, int32_t height, VTMatrix *matrixOut)
{
    CFStringRef primaries = NULL, transfer = NULL, matrix = NULL;
    if (format) {
        primaries = CMFormatDescriptionGetExtension(format, kCMFormatDescriptionExtension_ColorPrimaries);
        transfer = CMFormatDescriptionGetExtension(format, kCMFormatDescriptionExtension_TransferFunction);
        matrix = CMFormatDescriptionGetExtension(format, kCMFormatDescriptionExtension_YCbCrMatrix);
    }
    Boolean ntsc = width <= 704 && height <= 486, pal = !ntsc && width <= 704 && height <= 576;
    if (!primaries) primaries = ntsc ? kCVImageBufferColorPrimaries_SMPTE_C : pal ? kCVImageBufferColorPrimaries_EBU_3213 : kCVImageBufferColorPrimaries_ITU_R_709_2;
    if (!transfer) transfer = kCVImageBufferTransferFunction_ITU_R_709_2;
    if (!matrix) matrix = ntsc || pal ? kCVImageBufferYCbCrMatrix_ITU_R_601_4 : kCVImageBufferYCbCrMatrix_ITU_R_709_2;
    if (buffer) {
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, primaries, kCVAttachmentMode_ShouldPropagate);
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, transfer, kCVAttachmentMode_ShouldPropagate);
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, matrix, kCVAttachmentMode_ShouldPropagate);
        CFTypeRef location = format ? CMFormatDescriptionGetExtension(format, kCMFormatDescriptionExtension_ChromaLocationTopField) : NULL;
        if (location) CVBufferSetAttachment(buffer, kCVImageBufferChromaLocationTopFieldKey, location, kCVAttachmentMode_ShouldPropagate);
    }
    *matrixOut = _VTMatrixNamed(matrix, _VTMatrixNamed(kCVImageBufferYCbCrMatrix_ITU_R_709_2, (VTMatrix){0}));
}

static CFDictionaryRef
without_size(CFDictionaryRef attributes)
{
    CFMutableDictionaryRef copy = CFDictionaryCreateMutableCopy(NULL, 0, attributes);
    if (copy) {
        CFDictionaryRemoveValue(copy, kCVPixelBufferWidthKey);
        CFDictionaryRemoveValue(copy, kCVPixelBufferHeightKey);
    }
    return copy;
}

OSStatus
_VTCreatePixelBufferFromDecodedFrame(VTDecodedFrame *frame, CMVideoFormatDescriptionRef formatDescription, CFDictionaryRef inputAttributes,
                                     CVPixelBufferRef *bufferOut)
{
    /* A session that was asked for another size scales. */
    int32_t wantWidth = wanted_size(inputAttributes, kCVPixelBufferWidthKey, frame ? frame->width : 0);
    int32_t wantHeight = wanted_size(inputAttributes, kCVPixelBufferHeightKey, frame ? frame->height : 0);
    if (frame && bufferOut && (wantWidth != frame->width || wantHeight != frame->height)) {
        *bufferOut = NULL;
        CFDictionaryRef attributes = without_size(inputAttributes);
        CVPixelBufferRef whole = NULL, scaled = NULL;
        VTPixelTransferSessionRef transfer = NULL;
        OSStatus status = attributes ? _VTCreatePixelBufferFromDecodedFrame(frame, formatDescription, attributes, &whole) : kVTAllocationFailedErr;
        if (status == noErr && CVPixelBufferCreate(NULL, (size_t)wantWidth, (size_t)wantHeight, CVPixelBufferGetPixelFormatType(whole),
                                                   attributes, &scaled) != kCVReturnSuccess)
            status = kVTAllocationFailedErr;
        if (status == noErr) status = VTPixelTransferSessionCreate(NULL, &transfer);
        if (status == noErr) status = VTPixelTransferSessionTransferImage(transfer, whole, scaled);
        if (transfer) CFRelease(transfer);
        if (attributes) CFRelease(attributes);
        if (whole) CFRelease(whole);
        if (status == noErr) *bufferOut = scaled;
        else if (scaled) CFRelease(scaled);
        return status;
    }
    if (!frame || !frame->data || !frame->width || !frame->height || !bufferOut)
        return kVTVideoDecoderBadDataErr;
    *bufferOut = NULL;
    OSType format = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
    CFTypeRef value = inputAttributes ? CFDictionaryGetValue(inputAttributes, kCVPixelBufferPixelFormatTypeKey) : NULL;
    if (value && CFGetTypeID(value) == CFNumberGetTypeID())
        CFNumberGetValue(value, kCFNumberSInt32Type, &format);
    if (format != kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange && format != kCVPixelFormatType_420YpCbCr8BiPlanarFullRange &&
        format != kCVPixelFormatType_420YpCbCr8Planar && format != kCVPixelFormatType_32BGRA &&
        format != kCVPixelFormatType_32ARGB && format != kCVPixelFormatType_32RGBA)
        return kVTVideoDecoderUnsupportedDataFormatErr;
    CVPixelBufferRef buffer = NULL;
    CVReturn result = CVPixelBufferCreate(NULL, (size_t)frame->width, (size_t)frame->height, format, inputAttributes, &buffer);
    if (result != kCVReturnSuccess || !buffer)
        return kVTAllocationFailedErr;
    if (CVPixelBufferLockBaseAddress(buffer, 0) != kCVReturnSuccess) {
        CFRelease(buffer);
        return kVTVideoDecoderMalfunctionErr;
    }
    VTMatrix matrix;
    tag_colors(buffer, formatDescription, frame->width, frame->height, &matrix);
    VTToRGB toRGB = _VTToRGBMake(matrix, formatDescription &&
        CMFormatDescriptionGetExtension(formatDescription, kCMFormatDescriptionExtension_FullRangeVideo) == kCFBooleanTrue);
    size_t width = (size_t)frame->width, height = (size_t)frame->height;
    size_t chromaWidth = (width + 1) / 2, chromaHeight = (height + 1) / 2;
    size_t ySize = frame->yStride * height, chromaSize = frame->uStride * chromaHeight;
    if (format == kCVPixelFormatType_420YpCbCr8Planar) {
        if (CVPixelBufferGetPlaneCount(buffer) < 3) result = kCVReturnInvalidPixelFormat;
        else {
            for (size_t y = 0; y < height; y++) memcpy((uint8_t *)CVPixelBufferGetBaseAddressOfPlane(buffer, 0) + y * CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), frame->data + y * frame->yStride, width);
            for (size_t y = 0; y < chromaHeight; y++) {
                memcpy((uint8_t *)CVPixelBufferGetBaseAddressOfPlane(buffer, 1) + y * CVPixelBufferGetBytesPerRowOfPlane(buffer, 1), frame->data + ySize + y * frame->uStride, chromaWidth);
                memcpy((uint8_t *)CVPixelBufferGetBaseAddressOfPlane(buffer, 2) + y * CVPixelBufferGetBytesPerRowOfPlane(buffer, 2), frame->data + ySize + chromaSize + y * frame->vStride, chromaWidth);
            }
        }
    } else if (format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) {
        if (CVPixelBufferGetPlaneCount(buffer) < 2) result = kCVReturnInvalidPixelFormat;
        else {
            for (size_t y = 0; y < height; y++) memcpy((uint8_t *)CVPixelBufferGetBaseAddressOfPlane(buffer, 0) + y * CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), frame->data + y * frame->yStride, width);
            for (size_t y = 0; y < chromaHeight; y++) {
                uint8_t *uv = (uint8_t *)CVPixelBufferGetBaseAddressOfPlane(buffer, 1) + y * CVPixelBufferGetBytesPerRowOfPlane(buffer, 1);
                for (size_t x = 0; x < chromaWidth; x++) {
                    uv[2 * x] = frame->data[ySize + y * frame->uStride + x];
                    uv[2 * x + 1] = frame->data[ySize + chromaSize + y * frame->vStride + x];
                }
            }
        }
    } else {
        uint8_t *base = CVPixelBufferGetBaseAddress(buffer);
        size_t rowBytes = CVPixelBufferGetBytesPerRow(buffer);
        if (!base) result = kCVReturnInvalidArgument;
        else for (size_t y = 0; y < height; y++) for (size_t x = 0; x < width; x++) {
            uint8_t r, g, b;
            _VTConvertToRGB(&toRGB, frame->data[y * frame->yStride + x], frame->data[ySize + (y / 2) * frame->uStride + x / 2],
                            frame->data[ySize + chromaSize + (y / 2) * frame->vStride + x / 2], &r, &g, &b);
            uint8_t *pixel = base + y * rowBytes + 4 * x;
            if (format == kCVPixelFormatType_32BGRA) { pixel[0] = b; pixel[1] = g; pixel[2] = r; pixel[3] = 255; }
            else if (format == kCVPixelFormatType_32ARGB) { pixel[0] = 255; pixel[1] = r; pixel[2] = g; pixel[3] = b; }
            else { pixel[0] = r; pixel[1] = g; pixel[2] = b; pixel[3] = 255; }
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, 0);
    if (result != kCVReturnSuccess) {
        CFRelease(buffer);
        return kVTVideoDecoderMalfunctionErr;
    }
    *bufferOut = buffer;
    return noErr;
}

/* A decoded frame, or why there is none, to the frame's handler or the session's callback. */
static void
deliver(struct OpaqueVTDecompressionSession *session, void *sourceFrameRefCon, VTDecompressionMultiImageCapableOutputHandler handler,
        OSStatus status, VTDecodeInfoFlags flags, CVImageBufferRef image, CMSampleBufferRef sample)
{
    CMTime time = CMSampleBufferGetPresentationTimeStamp(sample), duration = CMSampleBufferGetDuration(sample);
    if (handler)
        handler(status, flags, image, NULL, time, duration);
    else if (status != noErr && session->multiImageCallback)
        session->multiImageCallback(session->multiImageRefCon, sourceFrameRefCon, status, flags, NULL, time, duration);
    else if (session->callback.decompressionOutputCallback)
        session->callback.decompressionOutputCallback(session->callback.decompressionOutputRefCon, sourceFrameRefCon, status, flags, image,
                                                      time, duration);
}

/* A session has a callback for its frames, or each frame a handler of its own. */
static OSStatus
decode_frame(VTDecompressionSessionRef sessionRef, CMSampleBufferRef sampleBuffer, VTDecodeFrameFlags decodeFlags, void *sourceFrameRefCon,
             VTDecodeInfoFlags *infoFlagsOut, VTDecompressionMultiImageCapableOutputHandler handler)
{
    VTSessionBase *base = _VTGetSession(sessionRef);
    if (!base || base->kind != VTKindDecompression || !sampleBuffer)
        return kVTParameterErr;
    struct OpaqueVTDecompressionSession *session = (struct OpaqueVTDecompressionSession *)base;
    if (handler ? session->callback.decompressionOutputCallback != NULL :
                  !session->callback.decompressionOutputCallback && !session->multiImageCallback)
        return kVTParameterErr;
    if (CMSampleBufferGetNumSamples(sampleBuffer) != 1)
        return kVTVideoDecoderBadDataErr;
    if (infoFlagsOut) *infoFlagsOut = 0;
    pthread_mutex_lock(&base->lock);
    if (base->invalidated || !session->codec) {
        pthread_mutex_unlock(&base->lock);
        return kVTInvalidSessionErr;
    }
    CMBlockBufferRef block = CMSampleBufferGetDataBuffer(sampleBuffer);
    size_t length = block ? CMBlockBufferGetDataLength(block) : 0;
    if (!length || !CMSampleBufferDataIsReady(sampleBuffer)) {
        pthread_mutex_unlock(&base->lock);
        return kVTVideoDecoderBadDataErr;
    }
    uint8_t *copied = NULL;
    char *dataPointer = NULL;
    size_t lengthAtOffset = 0, totalLength = 0;
    OSStatus status = CMBlockBufferGetDataPointer(block, 0, &lengthAtOffset, &totalLength, &dataPointer);
    const uint8_t *bytes = (const uint8_t *)dataPointer;
    if (status != noErr || !bytes || totalLength < length || lengthAtOffset < length) {
        copied = malloc(length);
        if (!copied) { pthread_mutex_unlock(&base->lock); return kVTAllocationFailedErr; }
        if (CMBlockBufferCopyDataBytes(block, 0, length, copied) != noErr) {
            free(copied); pthread_mutex_unlock(&base->lock); return kVTVideoDecoderBadDataErr;
        }
        bytes = copied;
    }
    uint8_t *annexB = NULL;
    size_t inputLength = length;
    if (session->codecType == kCMVideoCodecType_H264) {
        status = h264_annex_b(session, bytes, length, &annexB, &inputLength);
        if (status != noErr) {
            free(copied); pthread_mutex_unlock(&base->lock); return status;
        }
        bytes = annexB;
    }
    VTDecodedFrame frame = {0};
    if (session->codecType == kCMVideoCodecType_H264)
        status = _VTH264DecoderDecode(session->codec, bytes, inputLength, &frame);
    else if (session->codecType == VTCodecTypeVP8 || session->codecType == kCMVideoCodecType_VP9)
        status = _VTVpxDecoderDecode(session->codec, bytes, inputLength, &frame);
    else if (session->codecType == kCMVideoCodecType_HEVC)
        status = _VTHEVCDecoderDecode(session->codec, bytes, inputLength, &frame);
    else
        status = _VTDav1dDecoderDecode(session->codec, bytes, inputLength, &frame);
    if (session->codecType == kCMVideoCodecType_H264 && status == noErr)
        session->h264HeadersSent = true;
    free(annexB); free(copied);
    pthread_mutex_unlock(&base->lock);
    if (status != noErr) {
        _VTDecodedFrameFree(&frame);
        return status;
    }
    if (frame.data && (frame.width != session->width || frame.height != session->height)) {
        _VTDecodedFrameFree(&frame);
        return kVTVideoDecoderUnsupportedDataFormatErr;
    }
    if ((decodeFlags & kVTDecodeFrame_DoNotOutputFrame) || !frame.data) {
        deliver(session, sourceFrameRefCon, handler, noErr, 0, NULL, sampleBuffer);
        _VTDecodedFrameFree(&frame);
        return noErr;
    }
    CVPixelBufferRef output = NULL;
    status = _VTCreatePixelBufferFromDecodedFrame(&frame, session->formatDescription, session->outputAttributes, &output);
    _VTDecodedFrameFree(&frame);
    if (status != noErr) {
        deliver(session, sourceFrameRefCon, handler, status, 0, NULL, sampleBuffer);
        return noErr;
    }
    if (infoFlagsOut) *infoFlagsOut = kVTDecodeInfo_ImageBufferModifiable;
    deliver(session, sourceFrameRefCon, handler, noErr, kVTDecodeInfo_ImageBufferModifiable, output, sampleBuffer);
    CFRelease(output);
    return noErr;
}

OSStatus
VTDecompressionSessionDecodeFrame(VTDecompressionSessionRef session, CMSampleBufferRef sampleBuffer, VTDecodeFrameFlags decodeFlags,
                                  void *sourceFrameRefCon, VTDecodeInfoFlags *infoFlagsOut)
{
    return decode_frame(session, sampleBuffer, decodeFlags, sourceFrameRefCon, infoFlagsOut, NULL);
}

/* (The options are for RAW and layered decoders.) */
OSStatus
VTDecompressionSessionDecodeFrameWithOptions(VTDecompressionSessionRef session, CMSampleBufferRef sampleBuffer, VTDecodeFrameFlags decodeFlags,
                                             CFDictionaryRef frameOptions, void *sourceFrameRefCon, VTDecodeInfoFlags *infoFlagsOut)
{
    (void)frameOptions;
    return decode_frame(session, sampleBuffer, decodeFlags, sourceFrameRefCon, infoFlagsOut, NULL);
}

OSStatus
VTDecompressionSessionDecodeFrameWithMultiImageCapableOutputHandler(VTDecompressionSessionRef session, CMSampleBufferRef sampleBuffer,
                                                                    VTDecodeFrameFlags decodeFlags, VTDecodeInfoFlags *infoFlagsOut,
                                                                    VTDecompressionMultiImageCapableOutputHandler handler)
{
    return handler ? decode_frame(session, sampleBuffer, decodeFlags, NULL, infoFlagsOut, handler) : kVTParameterErr;
}

OSStatus
VTDecompressionSessionDecodeFrameWithOutputHandler(VTDecompressionSessionRef session, CMSampleBufferRef sampleBuffer,
                                                   VTDecodeFrameFlags decodeFlags, VTDecodeInfoFlags *infoFlagsOut,
                                                   VTDecompressionOutputHandler handler)
{
    if (!handler)
        return kVTParameterErr;
    return decode_frame(session, sampleBuffer, decodeFlags, NULL, infoFlagsOut,
                        ^(OSStatus status, VTDecodeInfoFlags flags, CVImageBufferRef image, CMTaggedBufferGroupRef group, CMTime time,
                          CMTime duration) {
                          (void)group;
                          handler(status, flags, image, time, duration);
                        });
}

OSStatus
VTDecompressionSessionDecodeFrameWithOptionsAndOutputHandler(VTDecompressionSessionRef session, CMSampleBufferRef sampleBuffer,
                                                             VTDecodeFrameFlags decodeFlags, CFDictionaryRef frameOptions,
                                                             VTDecodeInfoFlags *infoFlagsOut, VTDecompressionOutputHandler handler)
{
    (void)frameOptions;
    return VTDecompressionSessionDecodeFrameWithOutputHandler(session, sampleBuffer, decodeFlags, infoFlagsOut, handler);
}

OSStatus
VTDecompressionSessionSetMultiImageCallback(VTDecompressionSessionRef sessionRef, VTDecompressionOutputMultiImageCallback callback, void *refCon)
{
    VTSessionBase *base = _VTGetSession(sessionRef);
    if (!base || base->kind != VTKindDecompression)
        return kVTParameterErr;
    struct OpaqueVTDecompressionSession *session = (struct OpaqueVTDecompressionSession *)base;
    session->multiImageCallback = callback;
    session->multiImageRefCon = refCon;
    return noErr;
}

/* A black frame such as the session's decoded ones. */
OSStatus
VTDecompressionSessionCopyBlackPixelBuffer(VTDecompressionSessionRef sessionRef, CVPixelBufferRef *pixelBufferOut)
{
    VTSessionBase *base = _VTGetSession(sessionRef);
    if (!base || base->kind != VTKindDecompression || !pixelBufferOut)
        return kVTParameterErr;
    *pixelBufferOut = NULL;
    struct OpaqueVTDecompressionSession *session = (struct OpaqueVTDecompressionSession *)base;
    if (base->invalidated)
        return kVTInvalidSessionErr;
    size_t chroma = ((size_t)session->width + 1) / 2 * (((size_t)session->height + 1) / 2);
    size_t luma = (size_t)session->width * (size_t)session->height;
    VTDecodedFrame black = {.width = session->width, .height = session->height, .size = luma + 2 * chroma};
    black.yStride = (size_t)session->width;
    black.uStride = black.vStride = ((size_t)session->width + 1) / 2;
    black.bitsPerComponent = 8;
    black.data = malloc(black.size);
    if (!black.data)
        return kVTAllocationFailedErr;
    memset(black.data, 16, luma);
    memset(black.data + luma, 128, 2 * chroma);
    OSStatus status = _VTCreatePixelBufferFromDecodedFrame(&black, session->formatDescription, session->outputAttributes, pixelBufferOut);
    _VTDecodedFrameFree(&black);
    return status;
}

OSStatus
VTDecompressionSessionFinishDelayedFrames(VTDecompressionSessionRef sessionRef)
{
    VTSessionBase *session = _VTGetSession(sessionRef);
    return session && session->kind == VTKindDecompression && !session->invalidated ? noErr : kVTInvalidSessionErr;
}

OSStatus
VTDecompressionSessionWaitForAsynchronousFrames(VTDecompressionSessionRef sessionRef)
{
    return VTDecompressionSessionFinishDelayedFrames(sessionRef);
}

Boolean
VTIsHardwareDecodeSupported(CMVideoCodecType codecType)
{
    (void)codecType;
    return false;
}

Boolean
VTIsStereoMVHEVCDecodeSupported(void)
{
    return false;
}

void
VTRegisterSupplementalVideoDecoderIfAvailable(CMVideoCodecType codecType)
{
    (void)codecType;
    /* Finch has no downloadable or extension-provided decoders to register. */
}

OSStatus
VTCopyVideoDecoderExtensionProperties(CMFormatDescriptionRef formatDescription, CFDictionaryRef *propertiesOut)
{
    if (!formatDescription || !propertiesOut)
        return kVTParameterErr;
    *propertiesOut = NULL;
    return kVTCouldNotFindExtensionErr;
}

OSStatus
VTCopyRAWProcessorExtensionProperties(CMFormatDescriptionRef formatDescription, CFDictionaryRef *propertiesOut)
{
    return VTCopyVideoDecoderExtensionProperties(formatDescription, propertiesOut);
}

void
VTRegisterProfessionalVideoWorkflowVideoDecoders(void)
{
    /* Finch has no Media Extension decoders to register. */
}

void
VTRegisterProfessionalVideoWorkflowVideoEncoders(void)
{
    /* Finch has no Media Extension encoders to register. */
}
