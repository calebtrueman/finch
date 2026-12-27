/* SPDX-License-Identifier: MIT OR Apache-2.0 */
#ifndef FINCH_VIDEOTOOLBOX_INTERNAL_H
#define FINCH_VIDEOTOOLBOX_INTERNAL_H

#include <VideoToolbox/VideoToolbox.h>
#include <CoreVideo/CoreVideo.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#ifndef __cplusplus
#include <stdatomic.h>
#endif

#define VTCodecTypeVP8 ((CMVideoCodecType)0x76703038u) /* 'vp08' */

typedef struct {
    uintptr_t isa;
#ifdef __cplusplus
    uint64_t info;
#else
    _Atomic(uint64_t) info;
#endif
} VTCFRuntimeBase;

typedef struct {
    CFIndex version;
    const char *className;
    void (*init)(CFTypeRef);
    CFTypeRef (*copy)(CFAllocatorRef, CFTypeRef);
    void (*finalize)(CFTypeRef);
    Boolean (*equal)(CFTypeRef, CFTypeRef);
    CFHashCode (*hash)(CFTypeRef);
    CFStringRef (*copyFormattingDesc)(CFTypeRef, CFDictionaryRef);
    CFStringRef (*copyDebugDesc)(CFTypeRef);
    void (*reclaim)(CFTypeRef);
    uint32_t (*refcount)(intptr_t, CFTypeRef);
    uintptr_t requiredAlignment;
} VTCFRuntimeClass;

extern CFTypeID _CFRuntimeRegisterClass(const VTCFRuntimeClass *cls);
extern CFTypeRef _CFRuntimeCreateInstance(CFAllocatorRef allocator, CFTypeID typeID, CFIndex extraBytes, unsigned char *category);

typedef enum {
    VTKindPixelTransfer,
    VTKindPixelRotation,
    VTKindDecompression,
    VTKindCompression
} VTKind;

typedef struct {
    VTCFRuntimeBase base;
    VTKind kind;
    pthread_mutex_t lock;
    Boolean lockInitialized;
    Boolean invalidated;
    CFMutableDictionaryRef properties;
    CFDictionaryRef supportedProperties;
} VTSessionBase;

struct OpaqueVTPixelTransferSession {
    VTSessionBase session;
};

struct OpaqueVTPixelRotationSession {
    VTSessionBase session;
};

struct OpaqueVTDecompressionSession {
    VTSessionBase session;
    CMVideoFormatDescriptionRef formatDescription;
    CMVideoCodecType codecType;
    int32_t width, height;
    CFDictionaryRef outputAttributes;
    CVPixelBufferPoolRef pixelBufferPool;
    VTDecompressionOutputCallbackRecord callback;
    VTDecompressionOutputMultiImageCallback multiImageCallback;
    void *multiImageRefCon;
    void *codec;
    Boolean h264HeadersSent;
};

struct OpaqueVTCompressionSession {
    VTSessionBase session;
    int32_t width, height;
    CMVideoCodecType codecType;
    VTCompressionOutputCallback callback;
    void *callbackRefCon;
    void *codec;
    CVPixelBufferPoolRef pixelBufferPool;
    CMVideoFormatDescriptionRef formatDescription;
    CMTime lastPresentationTime;
    Boolean hasPresentationTime;
    int32_t frameRate;
    int32_t bitrate;
    int32_t keyFrameInterval;
    CFStringRef profile;
    int64_t nextTimestamp;
    Boolean inPass;
};

/* A multi-image encode by an encoder of single images. */
enum { kVTMultiImageNotSupportedErr = -12782 };

CFTypeID _VTTypeID(VTKind kind);
CFTypeRef _VTCreateSession(CFAllocatorRef allocator, VTKind kind, size_t size);
VTSessionBase *_VTGetSession(CFTypeRef object);
CFDictionaryRef _VTCreateSupportedProperties(VTKind kind, CMVideoCodecType codecType);
OSStatus _VTSetSessionProperty(VTSessionBase *session, CFStringRef key, CFTypeRef value);
CFTypeRef _VTCopySessionProperty(VTSessionBase *session, CFStringRef key);
void _VTSessionPropertyChanged(VTSessionBase *session, CFStringRef key, CFTypeRef value);
void _VTSessionBaseFinalize(VTSessionBase *session);
void _VTCompressionSessionFinalize(VTSessionBase *session);
void _VTDecompressionSessionFinalize(VTSessionBase *session);
OSStatus _VTCompressionPropertyChanged(struct OpaqueVTCompressionSession *session, CFStringRef key, CFTypeRef value);
Boolean _VTIsCFBoolean(CFTypeRef value);
Boolean _VTIsCFNumber(CFTypeRef value);
Boolean _VTIsCFString(CFTypeRef value);

typedef struct {
    int32_t width, height;
    size_t size;
    uint8_t *data;
    size_t yStride, uStride, vStride;
    int bitsPerComponent;
} VTDecodedFrame;

#ifdef __cplusplus
extern "C" {
#endif
void *_VTH264EncoderCreate(int width, int height, int frameRate, int bitrate, CFStringRef profile);
void _VTH264EncoderDestroy(void *codec);
OSStatus _VTH264EncoderSetBitrate(void *codec, int32_t bitrate);
OSStatus _VTH264EncoderSetFrameRate(void *codec, int32_t frameRate);
OSStatus _VTH264EncoderSetKeyFrameInterval(void *codec, int32_t interval);
OSStatus _VTH264EncoderSetProfile(void *codec, CFStringRef profile);
OSStatus _VTH264EncoderForceKeyFrame(void *codec);
OSStatus _VTH264EncoderEncode(void *codec, const uint8_t *y, const uint8_t *u, const uint8_t *v,
                              size_t yStride, size_t uStride, size_t vStride, int64_t timestamp,
                              uint8_t **bytes, size_t *length, Boolean *keyFrame);
void *_VTH264DecoderCreate(void);
void _VTH264DecoderDestroy(void *codec);
OSStatus _VTH264DecoderDecode(void *codec, const uint8_t *bytes, size_t length, VTDecodedFrame *frame);
#ifdef __cplusplus
}
#endif

void *_VTVpxDecoderCreate(CMVideoCodecType codecType, int threads);
void _VTVpxDecoderDestroy(void *codec);
OSStatus _VTVpxDecoderDecode(void *codec, const uint8_t *bytes, size_t length, VTDecodedFrame *frame);
void *_VTDav1dDecoderCreate(int threads);
void _VTDav1dDecoderDestroy(void *codec);
OSStatus _VTDav1dDecoderDecode(void *codec, const uint8_t *bytes, size_t length, VTDecodedFrame *frame);
Boolean _VTHEVCDecoderAvailable(void);
OSStatus _VTHEVCDecoderCreate(CMVideoFormatDescriptionRef format, void **codecOut);
void _VTHEVCDecoderDestroy(void *codec);
OSStatus _VTHEVCDecoderDecode(void *codec, const uint8_t *bytes, size_t length, VTDecodedFrame *frame);
void _VTDecodedFrameFree(VTDecodedFrame *frame);

OSStatus _VTCreatePixelBufferFromDecodedFrame(VTDecodedFrame *frame, CMVideoFormatDescriptionRef format, CFDictionaryRef attributes,
                                              CVPixelBufferRef *bufferOut);

/* The Y'CbCr matrix an image buffer's or a format's YCbCrMatrix names: its red and blue weights. */
typedef struct { double red, blue; } VTMatrix;
VTMatrix _VTMatrixNamed(CFTypeRef name, VTMatrix otherwise);
/* Fixed-point (16 bits) factors to R'G'B' for luma and chroma of a range. */
typedef struct { int32_t offset, y, rv, gu, gv, bu; } VTToRGB;
VTToRGB _VTToRGBMake(VTMatrix matrix, Boolean fullRange);

static inline uint8_t
_VTClampByte(int32_t value)
{
    return (uint8_t)(value < 0 ? 0 : value > 255 ? 255 : value);
}

static inline void
_VTConvertToRGB(const VTToRGB *f, int y, int u, int v, uint8_t *r, uint8_t *g, uint8_t *b)
{
    int32_t luma = (y - f->offset) * f->y + 32768;
    u -= 128; v -= 128;
    *r = _VTClampByte((luma + v * f->rv) >> 16);
    *g = _VTClampByte((luma - u * f->gu - v * f->gv) >> 16);
    *b = _VTClampByte((luma + u * f->bu) >> 16);
}

#endif
