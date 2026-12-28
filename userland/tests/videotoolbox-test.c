/* SPDX-License-Identifier: MIT OR Apache-2.0 */
#include <VideoToolbox/VideoToolbox.h>
#include <CoreMedia/CoreMedia.h>
#include <CoreVideo/CoreVideo.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "videotoolbox-bframes.h"

#define FRAME_COUNT 4
#define FRAME_WIDTH 64
#define FRAME_HEIGHT 48

typedef struct {
    pthread_mutex_t lock;
    pthread_cond_t changed;
    CMSampleBufferRef samples[FRAME_COUNT];
    size_t count;
    OSStatus callbackError;
} EncodeOutput;

typedef struct {
    uint64_t red, green, blue, pixels;
    size_t frames;
    OSStatus error;
} DecodeStats;

static void
encode_output(void *refCon, void *sourceFrameRefCon, OSStatus status, VTEncodeInfoFlags flags,
              CMSampleBufferRef sampleBuffer)
{
    (void)flags;
    EncodeOutput *output = refCon;
    uintptr_t index = (uintptr_t)sourceFrameRefCon;
    pthread_mutex_lock(&output->lock);
    if (status != noErr) {
        output->callbackError = status;
    } else if (sampleBuffer && index > 0 && index <= FRAME_COUNT && !output->samples[index - 1]) {
        output->samples[index - 1] = (CMSampleBufferRef)CFRetain(sampleBuffer);
        output->count++;
    } else if (!sampleBuffer || index == 0 || index > FRAME_COUNT) {
        output->callbackError = kVTVideoEncoderMalfunctionErr;
    }
    pthread_cond_broadcast(&output->changed);
    pthread_mutex_unlock(&output->lock);
}

static Boolean
wait_for_encoded_frames(EncodeOutput *output)
{
    struct timespec deadline;
    clock_gettime(CLOCK_REALTIME, &deadline);
    deadline.tv_sec += 10;
    pthread_mutex_lock(&output->lock);
    while (output->count < FRAME_COUNT && output->callbackError == noErr) {
        int result = pthread_cond_timedwait(&output->changed, &output->lock, &deadline);
        if (result != 0)
            break;
    }
    Boolean complete = output->count == FRAME_COUNT && output->callbackError == noErr;
    pthread_mutex_unlock(&output->lock);
    return complete;
}

static void
decode_output(void *refCon, void *sourceFrameRefCon, OSStatus status, VTDecodeInfoFlags flags,
              CVImageBufferRef imageBuffer, CMTime pts, CMTime duration)
{
    (void)sourceFrameRefCon;
    (void)flags;
    (void)pts;
    (void)duration;
    DecodeStats *stats = refCon;
    if (status != noErr || !imageBuffer) {
        stats->error = status == noErr ? kVTVideoDecoderMalfunctionErr : status;
        return;
    }
    CVPixelBufferRef buffer = (CVPixelBufferRef)imageBuffer;
    if (CVPixelBufferGetPixelFormatType(buffer) != kCVPixelFormatType_32BGRA ||
        CVPixelBufferLockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) {
        stats->error = kVTVideoDecoderUnsupportedDataFormatErr;
        return;
    }
    const uint8_t *base = CVPixelBufferGetBaseAddress(buffer);
    size_t width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer);
    size_t rowBytes = CVPixelBufferGetBytesPerRow(buffer);
    if (!base) {
        stats->error = kVTVideoDecoderMalfunctionErr;
    } else {
        for (size_t y = 0; y < height; y++) {
            const uint8_t *row = base + y * rowBytes;
            for (size_t x = 0; x < width; x++) {
                const uint8_t *pixel = row + 4 * x;
                stats->blue += pixel[0];
                stats->green += pixel[1];
                stats->red += pixel[2];
                stats->pixels++;
            }
        }
        stats->frames++;
    }
    CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
}

static CVPixelBufferRef
make_frame(size_t frameIndex)
{
    CVPixelBufferRef buffer = NULL;
    if (CVPixelBufferCreate(NULL, FRAME_WIDTH, FRAME_HEIGHT, kCVPixelFormatType_32BGRA, NULL, &buffer) != kCVReturnSuccess)
        return NULL;
    if (CVPixelBufferLockBaseAddress(buffer, 0) != kCVReturnSuccess) {
        CFRelease(buffer);
        return NULL;
    }
    uint8_t *base = CVPixelBufferGetBaseAddress(buffer);
    size_t rowBytes = CVPixelBufferGetBytesPerRow(buffer);
    if (!base) {
        CVPixelBufferUnlockBaseAddress(buffer, 0);
        CFRelease(buffer);
        return NULL;
    }
    for (size_t y = 0; y < FRAME_HEIGHT; y++) {
        uint8_t *row = base + y * rowBytes;
        for (size_t x = 0; x < FRAME_WIDTH; x++) {
            uint8_t *pixel = row + 4 * x;
            uint8_t shade = (uint8_t)(48 + frameIndex * 20 + x / 2 + y / 2);
            pixel[0] = shade;
            pixel[1] = shade;
            pixel[2] = shade;
            pixel[3] = 255;
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, 0);
    return buffer;
}

static Boolean
fill_solid(CVPixelBufferRef buffer, const uint8_t color[4])
{
    if (CVPixelBufferLockBaseAddress(buffer, 0) != kCVReturnSuccess)
        return false;
    uint8_t *base = CVPixelBufferGetBaseAddress(buffer);
    size_t width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer);
    size_t rowBytes = CVPixelBufferGetBytesPerRow(buffer);
    Boolean good = base != NULL;
    for (size_t y = 0; good && y < height; y++) {
        uint8_t *row = base + y * rowBytes;
        for (size_t x = 0; x < width; x++)
            for (size_t c = 0; c < 4; c++) row[4 * x + c] = color[c];
    }
    CVPixelBufferUnlockBaseAddress(buffer, 0);
    return good;
}

static Boolean
matches_solid(CVPixelBufferRef buffer, const uint8_t color[4])
{
    if (CVPixelBufferLockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess)
        return false;
    const uint8_t *base = CVPixelBufferGetBaseAddress(buffer);
    size_t width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer);
    size_t rowBytes = CVPixelBufferGetBytesPerRow(buffer);
    Boolean matches = base != NULL;
    for (size_t y = 0; matches && y < height; y++) {
        const uint8_t *row = base + y * rowBytes;
        for (size_t x = 0; x < width; x++) {
            for (size_t c = 0; c < 4; c++) {
                if (row[4 * x + c] != color[c]) {
                    matches = false;
                    break;
                }
            }
            if (!matches) break;
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
    return matches;
}

static Boolean
pixel_transfer_test(void)
{
    const uint8_t color[4] = {31, 79, 143, 255};
    CVPixelBufferRef source = NULL, destination = NULL;
    VTPixelTransferSessionRef session = NULL;
    Boolean okay = CVPixelBufferCreate(NULL, 2, 2, kCVPixelFormatType_32BGRA, NULL, &source) == kCVReturnSuccess &&
        CVPixelBufferCreate(NULL, 4, 4, kCVPixelFormatType_32BGRA, NULL, &destination) == kCVReturnSuccess &&
        source && destination && fill_solid(source, color) &&
        VTPixelTransferSessionCreate(NULL, &session) == noErr && session &&
        VTPixelTransferSessionTransferImage(session, source, destination) == noErr &&
        matches_solid(destination, color);
    if (session) CFRelease(session);
    if (source) CFRelease(source);
    if (destination) CFRelease(destination);
    return okay;
}

static Boolean
pixel_rotation_test(void)
{
    const uint8_t colors[4][4] = {
        {0, 0, 255, 255}, {0, 255, 0, 255},
        {255, 0, 0, 255}, {255, 255, 255, 255}
    };
    CVPixelBufferRef source = NULL, destination = NULL;
    VTPixelRotationSessionRef session = NULL;
    Boolean okay = CVPixelBufferCreate(NULL, 2, 2, kCVPixelFormatType_32BGRA, NULL, &source) == kCVReturnSuccess &&
        CVPixelBufferCreate(NULL, 2, 2, kCVPixelFormatType_32BGRA, NULL, &destination) == kCVReturnSuccess &&
        source && destination && VTPixelRotationSessionCreate(NULL, &session) == noErr && session;
    if (okay) {
        okay = CVPixelBufferLockBaseAddress(source, 0) == kCVReturnSuccess;
        if (okay) {
            uint8_t *base = CVPixelBufferGetBaseAddress(source);
            size_t rowBytes = CVPixelBufferGetBytesPerRow(source);
            if (!base) {
                okay = false;
            } else {
                for (size_t i = 0; i < 4; i++)
                    memcpy(base + (i / 2) * rowBytes + (i % 2) * 4, colors[i], 4);
            }
            CVPixelBufferUnlockBaseAddress(source, 0);
        }
    }
    if (okay)
        okay = VTSessionSetProperty((VTSessionRef)session, kVTPixelRotationPropertyKey_Rotation, kVTRotation_180) == noErr &&
            VTPixelRotationSessionRotateImage(session, source, destination) == noErr;
    if (okay) {
        okay = CVPixelBufferLockBaseAddress(destination, kCVPixelBufferLock_ReadOnly) == kCVReturnSuccess;
        if (okay) {
            const uint8_t *base = CVPixelBufferGetBaseAddress(destination);
            size_t rowBytes = CVPixelBufferGetBytesPerRow(destination);
            if (!base) {
                okay = false;
            } else {
                for (size_t i = 0; i < 4; i++) {
                    if (memcmp(base + (i / 2) * rowBytes + (i % 2) * 4, colors[3 - i], 4) != 0) {
                        okay = false;
                        break;
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(destination, kCVPixelBufferLock_ReadOnly);
        }
    }
    if (session) CFRelease(session);
    if (source) CFRelease(source);
    if (destination) CFRelease(destination);
    return okay;
}

static Boolean
property_query_test(void)
{
    CFArrayRef encoders = NULL;
    CFStringRef encoderID = NULL;
    CFDictionaryRef properties = NULL;
    OSStatus listStatus = VTCopyVideoEncoderList(NULL, &encoders);
    OSStatus propertyStatus = VTCopySupportedPropertyDictionaryForEncoder(FRAME_WIDTH, FRAME_HEIGHT,
        kCMVideoCodecType_H264, NULL, &encoderID, &properties);
    Boolean okay = listStatus == noErr && encoders && CFArrayGetCount(encoders) > 0 &&
        propertyStatus == noErr && encoderID && properties &&
        CFDictionaryContainsKey(properties, kVTCompressionPropertyKey_AverageBitRate);
    if (encoders) CFRelease(encoders);
    if (encoderID) CFRelease(encoderID);
    if (properties) CFRelease(properties);
    return okay;
}

static Boolean
encode_and_decode_test(DecodeStats *stats, Boolean *sessionPropertyOkay)
{
    *sessionPropertyOkay = false;
    EncodeOutput output = {0};
    pthread_mutex_init(&output.lock, NULL);
    pthread_cond_init(&output.changed, NULL);
    DecodeStats result = {0};
    VTCompressionSessionRef encoder = NULL;
    VTDecompressionSessionRef decoder = NULL;
    CFNumberRef bitrate = NULL;
    CFTypeRef copiedBitrate = NULL;
    const char *failedAt = "compression session create";
    OSStatus status = VTCompressionSessionCreate(NULL, FRAME_WIDTH, FRAME_HEIGHT, kCMVideoCodecType_H264,
        NULL, NULL, NULL, encode_output, &output, &encoder);
    if (status != noErr || !encoder)
        goto fail;
    int32_t bitrateValue = 300000;
    bitrate = CFNumberCreate(NULL, kCFNumberSInt32Type, &bitrateValue);
    failedAt = "set average bitrate";
    if (!bitrate)
        goto fail;
    status = VTSessionSetProperty((VTSessionRef)encoder, kVTCompressionPropertyKey_AverageBitRate, bitrate);
    if (status != noErr)
        goto fail;
    failedAt = "read average bitrate";
    status = VTSessionCopyProperty((VTSessionRef)encoder, kVTCompressionPropertyKey_AverageBitRate, NULL, &copiedBitrate);
    int32_t copiedBitrateValue = 0;
    Boolean copiedBitrateOkay = status == noErr && copiedBitrate &&
        CFGetTypeID(copiedBitrate) == CFNumberGetTypeID() &&
        CFNumberGetValue((CFNumberRef)copiedBitrate, kCFNumberSInt32Type, &copiedBitrateValue) &&
        copiedBitrateValue == bitrateValue;
    if (copiedBitrate) {
        CFRelease(copiedBitrate);
        copiedBitrate = NULL;
    }
    if (!copiedBitrateOkay) {
        if (status == noErr) status = kVTPropertyNotSupportedErr;
        goto fail;
    }
    *sessionPropertyOkay = true;
    failedAt = "prepare encoder";
    status = VTCompressionSessionPrepareToEncodeFrames(encoder);
    if (status != noErr)
        goto fail;
    for (size_t i = 0; i < FRAME_COUNT; i++) {
        CVPixelBufferRef frame = make_frame(i);
        failedAt = "create input frame";
        if (!frame) {
            status = kVTAllocationFailedErr;
            goto fail;
        }
        VTEncodeInfoFlags flags = 0;
        failedAt = "encode input frame";
        status = VTCompressionSessionEncodeFrame(encoder, frame, CMTimeMake((int64_t)i, 30), CMTimeMake(1, 30),
            NULL, (void *)(uintptr_t)(i + 1), &flags);
        CFRelease(frame);
        if (status != noErr)
            goto fail;
    }
    failedAt = "finish encoded frames";
    status = VTCompressionSessionCompleteFrames(encoder, kCMTimeInvalid);
    if (status != noErr || !wait_for_encoded_frames(&output)) {
        if (status == noErr) status = output.callbackError ? output.callbackError : kVTVideoEncoderMalfunctionErr;
        goto fail;
    }
    VTDecompressionOutputCallbackRecord callback = {decode_output, &result};
    CFMutableDictionaryRef attributes = CFDictionaryCreateMutable(NULL, 0,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    int32_t pixelFormat = kCVPixelFormatType_32BGRA;
    CFNumberRef formatValue = CFNumberCreate(NULL, kCFNumberSInt32Type, &pixelFormat);
    if (!attributes || !formatValue) {
        failedAt = "make decoder attributes";
        status = kVTAllocationFailedErr;
        if (attributes) CFRelease(attributes);
        if (formatValue) CFRelease(formatValue);
        goto fail;
    }
    CFDictionarySetValue(attributes, kCVPixelBufferPixelFormatTypeKey, formatValue);
    CFRelease(formatValue);
    failedAt = "decompression session create";
    status = VTDecompressionSessionCreate(NULL,
        CMSampleBufferGetFormatDescription(output.samples[0]), NULL, attributes, &callback, &decoder);
    CFRelease(attributes);
    if (status != noErr || !decoder)
        goto fail;
    for (size_t i = 0; i < FRAME_COUNT; i++) {
        VTDecodeInfoFlags flags = 0;
        failedAt = "decode compressed frame";
        status = VTDecompressionSessionDecodeFrame(decoder, output.samples[i], 0, NULL, &flags);
        if (status != noErr || result.error != noErr)
            goto fail;
    }
    failedAt = "finish decoded frames";
    status = VTDecompressionSessionWaitForAsynchronousFrames(decoder);
    if (status != noErr || result.error != noErr || result.frames != FRAME_COUNT || !result.pixels) {
        if (status == noErr) status = result.error ? result.error : kVTVideoDecoderMalfunctionErr;
        goto fail;
    }
    *stats = result;
    for (size_t i = 0; i < 2; i++) {
        CFArrayRef all = CMSampleBufferGetSampleAttachmentsArray(output.samples[i], false);
        CFDictionaryRef attachments = all ? CFArrayGetValueAtIndex(all, 0) : NULL;
        printf("sample %zu: depends on others %d, not sync %d\n", i,
               attachments && CFDictionaryGetValue(attachments, kCMSampleAttachmentKey_DependsOnOthers) == kCFBooleanTrue,
               attachments && CFDictionaryGetValue(attachments, kCMSampleAttachmentKey_NotSync) == kCFBooleanTrue);
    }
    if (decoder) CFRelease(decoder);
    if (encoder) CFRelease(encoder);
    if (bitrate) CFRelease(bitrate);
    if (copiedBitrate) CFRelease(copiedBitrate);
    for (size_t i = 0; i < FRAME_COUNT; i++) if (output.samples[i]) CFRelease(output.samples[i]);
    pthread_cond_destroy(&output.changed);
    pthread_mutex_destroy(&output.lock);
    return true;

fail:
    fprintf(stderr, "VideoToolbox test: %s failed (status %d, encoder callback %d, decoded %zu frames, decoder callback %d)\n",
        failedAt, status, output.callbackError, result.frames, result.error);
    if (decoder) CFRelease(decoder);
    if (encoder) CFRelease(encoder);
    if (bitrate) CFRelease(bitrate);
    if (copiedBitrate) CFRelease(copiedBitrate);
    for (size_t i = 0; i < FRAME_COUNT; i++) if (output.samples[i]) CFRelease(output.samples[i]);
    pthread_cond_destroy(&output.changed);
    pthread_mutex_destroy(&output.lock);
    return false;
}

/* A picture of videotoolbox-bframes.h: its luma. */
static uint8_t
shade(int i, int x, int y)
{
    int left = (i * 5) % 144;
    return x >= left && x < left + 16 && y >= 40 && y < 56 ? 235 : (uint8_t)(40 + x / 2 + i * 3 + y / 4);
}

typedef struct { int calls, inOrder, right; } BFrames;

static void
b_frame_output(void *refCon, void *frame, OSStatus status, VTDecodeInfoFlags flags, CVImageBufferRef image, CMTime pts, CMTime duration)
{
    (void)flags; (void)duration;
    BFrames *result = refCon;
    size_t at = (size_t)(uintptr_t)frame;
    if (status == noErr && result->calls++ == (int)at && pts.value == kBFrames[at].index)
        result->inOrder++;
    if (status != noErr || !image)
        return;
    CVPixelBufferLockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
    const uint8_t *base = CVPixelBufferGetBaseAddressOfPlane(image, 0);
    size_t stride = CVPixelBufferGetBytesPerRowOfPlane(image, 0);
    long off = 0;
    for (int y = 0; y < 96; y++)
        for (int x = 0; x < 160; x++)
            off += abs(base[(size_t)y * stride + (size_t)x] - shade(kBFrames[at].index, x, y));
    CVPixelBufferUnlockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
    if (off < 160 * 96 * 4) result->right++;
    else printf("frame %zu is off by %ld\n", at, off / (160 * 96));
}

/* A stream with B-frames: a picture for each frame in decoding order, with the frame's own time. Without colours in the
 * format they are SD's, by the size; and a session scales to the size asked for. */
static void
b_frame_test(void)
{
    CFDataRef avcC = CFDataCreate(NULL, kBFramesAvcC, sizeof(kBFramesAvcC));
    CFStringRef name = CFSTR("avcC"), atoms = kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms;
    CFDictionaryRef atom = CFDictionaryCreate(NULL, (const void **)&name, (const void **)&avcC, 1,
                                              &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFDictionaryRef extensions = CFDictionaryCreate(NULL, (const void **)&atoms, (const void **)&atom, 1,
                                                    &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CMVideoFormatDescriptionRef format = NULL;
    CMVideoFormatDescriptionCreate(NULL, kCMVideoCodecType_H264, 160, 96, extensions, &format);
    int32_t type = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, half = 80;
    CFNumberRef typeNumber = CFNumberCreate(NULL, kCFNumberSInt32Type, &type), halfNumber = CFNumberCreate(NULL, kCFNumberSInt32Type, &half);
    for (int small = 0; small < 2; small++) {
        const void *keys[] = {kCVPixelBufferPixelFormatTypeKey, kCVPixelBufferWidthKey}, *values[] = {typeNumber, halfNumber};
        CFDictionaryRef attributes = CFDictionaryCreate(NULL, keys, values, small ? 2 : 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        BFrames result = {0};
        VTDecompressionOutputCallbackRecord callback = {b_frame_output, &result};
        VTDecompressionSessionRef session = NULL;
        OSStatus status = VTDecompressionSessionCreate(NULL, format, NULL, attributes, small ? NULL : &callback, &session);
        size_t offset = 0, count = sizeof(kBFrames) / sizeof(kBFrames[0]);
        for (size_t i = 0; status == noErr && i < (small ? 1 : count); i++) {
            CMBlockBufferRef block = NULL;
            CMSampleBufferRef sample = NULL;
            CMSampleTimingInfo timing = {kCMTimeInvalid, CMTimeMake(kBFrames[i].index, 30), kCMTimeInvalid};
            CMBlockBufferCreateWithMemoryBlock(NULL, (void *)(kBFramesData + offset), kBFrames[i].length, kCFAllocatorNull, NULL, 0,
                                               kBFrames[i].length, 0, &block);
            CMSampleBufferCreateReady(NULL, block, format, 1, 1, &timing, 1, &kBFrames[i].length, &sample);
            if (small)
                status = VTDecompressionSessionDecodeFrameWithOutputHandler(session, sample, 0, NULL,
                    ^(OSStatus error, VTDecodeInfoFlags flags, CVImageBufferRef image, CMTime pts, CMTime duration) {
                        (void)flags; (void)pts; (void)duration;
                        if (error != noErr || !image) { printf("no small picture\n"); return; }
                        CFTypeRef primaries = CVBufferCopyAttachment(image, kCVImageBufferColorPrimariesKey, NULL),
                                  matrix = CVBufferCopyAttachment(image, kCVImageBufferYCbCrMatrixKey, NULL);
                        printf("small %zux%zu, SMPTE C %d, 601 %d\n", CVPixelBufferGetWidth(image), CVPixelBufferGetHeight(image),
                               primaries && CFEqual(primaries, kCVImageBufferColorPrimaries_SMPTE_C),
                               matrix && CFEqual(matrix, kCVImageBufferYCbCrMatrix_ITU_R_601_4));
                        if (primaries) CFRelease(primaries);
                        if (matrix) CFRelease(matrix);
                    });
            else
                status = VTDecompressionSessionDecodeFrame(session, sample, 0, (void *)(uintptr_t)i, NULL);
            CFRelease(sample);
            CFRelease(block);
            offset += kBFrames[i].length;
        }
        if (session) {
            VTDecompressionSessionWaitForAsynchronousFrames(session);
            CFRelease(session);
        }
        CFRelease(attributes);
        if (!small)
            printf("B-frames: status %d, %d of %zu frames, %d with their own times, %d right\n", status, result.calls, count, result.inOrder, result.right);
    }
    CFRelease(typeNumber); CFRelease(halfNumber);
    CFRelease(format); CFRelease(extensions); CFRelease(atom); CFRelease(avcC);
}

/* The matrix R'G'B' and Y'CbCr go through: the source's, 709 without one (in memory). */
static void
matrix_test(void)
{
    const CFStringRef matrices[] = {NULL, kCVImageBufferYCbCrMatrix_ITU_R_709_2, kCVImageBufferYCbCrMatrix_ITU_R_601_4};
    static const uint8_t expected[3][3] = {{147, 75, 60}, {147, 75, 60}, {128, 83, 65}}, back[3][3] = {{41, 200, 31}, {41, 200, 31}, {40, 199, 30}};
    for (int i = 0; i < 3; i++) {
        CVPixelBufferRef rgb = NULL, yuv = NULL, again = NULL;
        CVPixelBufferCreate(NULL, 32, 32, kCVPixelFormatType_32BGRA, NULL, &rgb);
        CVPixelBufferCreate(NULL, 32, 32, kCVPixelFormatType_32BGRA, NULL, &again);
        CVPixelBufferCreate(NULL, 32, 32, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, NULL, &yuv);
        CVPixelBufferLockBaseAddress(rgb, 0);
        uint8_t *p = CVPixelBufferGetBaseAddress(rgb);
        size_t stride = CVPixelBufferGetBytesPerRow(rgb);
        for (size_t y = 0; y < 32; y++)
            for (size_t x = 0; x < 32; x++)
                memcpy(p + y * stride + x * 4, (uint8_t[]){40, 200, 30, 255}, 4);
        CVPixelBufferUnlockBaseAddress(rgb, 0);
        if (matrices[i]) CVBufferSetAttachment(rgb, kCVImageBufferYCbCrMatrixKey, matrices[i], kCVAttachmentMode_ShouldPropagate);
        VTPixelTransferSessionRef session = NULL;
        VTPixelTransferSessionCreate(NULL, &session);
        OSStatus to = VTPixelTransferSessionTransferImage(session, rgb, yuv);
        CVPixelBufferLockBaseAddress(yuv, kCVPixelBufferLock_ReadOnly);
        const uint8_t *luma = CVPixelBufferGetBaseAddressOfPlane(yuv, 0), *chroma = CVPixelBufferGetBaseAddressOfPlane(yuv, 1);
        Boolean near = abs(luma[0] - expected[i][0]) < 3 && abs(chroma[0] - expected[i][1]) < 3 && abs(chroma[1] - expected[i][2]) < 3;
        CVPixelBufferUnlockBaseAddress(yuv, kCVPixelBufferLock_ReadOnly);
        CFTypeRef tag = CVBufferCopyAttachment(yuv, kCVImageBufferYCbCrMatrixKey, NULL);
        Boolean tagged = tag && CFEqual(tag, matrices[i] ? matrices[i] : kCVImageBufferYCbCrMatrix_ITU_R_709_2);
        if (tag) CFRelease(tag);
        if (!i) CVBufferRemoveAttachment(yuv, kCVImageBufferYCbCrMatrixKey);
        OSStatus from = VTPixelTransferSessionTransferImage(session, yuv, again);
        CVPixelBufferLockBaseAddress(again, kCVPixelBufferLock_ReadOnly);
        p = CVPixelBufferGetBaseAddress(again);
        Boolean returned = abs(p[0] - back[i][0]) < 3 && abs(p[1] - back[i][1]) < 3 && abs(p[2] - back[i][2]) < 3;
        CVPixelBufferUnlockBaseAddress(again, kCVPixelBufferLock_ReadOnly);
        printf("matrix %d: status %d %d, Y'CbCr %d, tagged %d, back %d\n", i, to, from, near, tagged, returned);
        CFRelease(session); CFRelease(rgb); CFRelease(yuv); CFRelease(again);
    }
}

static void
print_mean(const char *name, uint64_t sum, uint64_t pixels)
{
    uint64_t hundredths = pixels ? (sum * 100 + pixels / 2) / pixels : 0;
    printf(" %s=%llu.%02llu", name, (unsigned long long)(hundredths / 100),
           (unsigned long long)(hundredths % 100));
}

/* What a picture's colours are taken for when nothing says (WebKit asks). */
OSStatus VTGetDefaultColorAttributesWithHints(OSType, CFStringRef, size_t, size_t, CFStringRef *, CFStringRef *, CFStringRef *);

static void
default_colours_test(void)
{
    const struct { OSType codec; CFStringRef space; size_t width, height; } cases[] = {
        {'avc1', NULL, 0, 0}, {'avc1', NULL, 160, 0}, {'avc1', NULL, 704, 576}, {'avc1', NULL, 705, 576}, {'avc1', NULL, 704, 577},
        {'avc1', NULL, 1920, 1080}, {'jpeg', NULL, 1920, 1080}, {'JPEG', kCGColorSpaceDisplayP3, 1920, 1080},
        {'hvc1', kCGColorSpaceSRGB, 160, 96}, {'hvc1', kCGColorSpaceDisplayP3, 1920, 1080}, {'hvc1', kCGColorSpaceDisplayP3_PQ, 1920, 1080},
        {'hvc1', kCGColorSpaceDisplayP3_HLG, 1920, 1080}, {'hvc1', kCGColorSpaceITUR_709, 160, 96}, {'hvc1', kCGColorSpaceITUR_2020, 160, 96},
        {'hvc1', kCGColorSpaceITUR_2100_PQ, 160, 96}, {'hvc1', kCGColorSpaceITUR_2100_HLG, 160, 96}, {'hvc1', kCGColorSpaceLinearSRGB, 160, 96},
    };
    for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        CFStringRef out[3] = {0};
        char text[3][64] = {{0}};
        OSStatus status = VTGetDefaultColorAttributesWithHints(cases[i].codec, cases[i].space, cases[i].width, cases[i].height, &out[0], &out[1], &out[2]);
        for (int k = 0; k < 3; k++)
            if (out[k]) CFStringGetCString(out[k], text[k], sizeof text[k], kCFStringEncodingUTF8);
        printf("default colours %zu: %d %s %s %s\n", i, (int)status, text[0], text[1], text[2]);
    }
}

int
main(void)
{
    Dl_info image = {0};
    dladdr((void *)VTCompressionSessionCreate, &image);
    printf("loaded from %s\n", image.dli_fname ? image.dli_fname : "unknown");

    Boolean propertiesOkay = property_query_test();
    Boolean transferOkay = pixel_transfer_test();
    Boolean rotationOkay = pixel_rotation_test();
    DecodeStats stats = {0};
    Boolean sessionPropertyOkay = false;
    Boolean codecOkay = encode_and_decode_test(&stats, &sessionPropertyOkay);
    b_frame_test();
    matrix_test();
    default_colours_test();
    printf("encoder property queries %d\n", propertiesOkay);
    printf("session property readback %d\n", sessionPropertyOkay);
    printf("pixel transfer exact %d\n", transferOkay);
    printf("pixel rotation exact %d\n", rotationOkay);
    printf("H.264 encode and decode %d\n", codecOkay);
    if (codecOkay) {
        printf("decoded frames %zu pixels %llu\n", stats.frames, (unsigned long long)stats.pixels);
        printf("decoded RGB means");
        print_mean("r", stats.red, stats.pixels);
        print_mean("g", stats.green, stats.pixels);
        print_mean("b", stats.blue, stats.pixels);
        putchar('\n');
    }
    return propertiesOkay && sessionPropertyOkay && transferOkay && rotationOkay && codecOkay ? 0 : 1;
}
