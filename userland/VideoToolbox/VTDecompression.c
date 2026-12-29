/* SPDX-License-Identifier: MIT OR Apache-2.0 */
#include "VTInternal.h"
#include <dav1d/dav1d.h>
#include <vpx/vpx_decoder.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static Boolean
requires_hardware(CFDictionaryRef specification)
{
    CFTypeRef value = specification ? CFDictionaryGetValue(specification, kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder) : NULL;
    return value == kCFBooleanTrue;
}

static int32_t
wanted_size(CFDictionaryRef attributes, CFStringRef key, int32_t otherwise)
{
    CFTypeRef value = attributes ? CFDictionaryGetValue(attributes, key) : NULL;
    int32_t size = 0;
    return _VTIsCFNumber(value) && CFNumberGetValue(value, kCFNumberSInt32Type, &size) && size > 0 ? size : otherwise;
}

/* A codec's configuration record in a format description ("vpcC", "av1C"), or NULL. */
static CFDataRef
configuration_record(CMVideoFormatDescriptionRef format, CFStringRef name)
{
    CFTypeRef atoms = CMFormatDescriptionGetExtension(format, kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms);
    CFTypeRef record = atoms && CFGetTypeID(atoms) == CFDictionaryGetTypeID() ? CFDictionaryGetValue(atoms, name) : NULL;
    if (record && CFGetTypeID(record) == CFArrayGetTypeID())
        record = CFArrayGetCount(record) ? CFArrayGetValueAtIndex(record, 0) : NULL;
    return record && CFGetTypeID(record) == CFDataGetTypeID() ? record : NULL;
}

/* VP9 and AV1 are decoded in 4:2:0 or, AV1, luma alone, with 8 or 10 bits: what macOS's decoders do. */
OSStatus
_VTPictureKindOfFormat(CMVideoFormatDescriptionRef format, VTPictureKind *kind)
{
    CMVideoCodecType codec = CMFormatDescriptionGetMediaSubType(format);
    CFTypeRef bits = CMFormatDescriptionGetExtension(format, kCMFormatDescriptionExtension_BitsPerComponent);
    *kind = (VTPictureKind){.bits = 8, .chroma = 1};
    kind->fullRange = CMFormatDescriptionGetExtension(format, kCMFormatDescriptionExtension_FullRangeVideo) == kCFBooleanTrue;
    if (codec == kCMVideoCodecType_VP9) {
        CFDataRef record = configuration_record(format, CFSTR("vpcC"));
        if (!record || CFDataGetLength(record) < 8)
            return kVTCodecExtensionNotFoundErr;
        /* (as on macOS the profile tells whether it's 4:2:0; a record that contradicts it makes a session no sample suits) */
        uint8_t profile = CFDataGetBytePtr(record)[4], shape = CFDataGetBytePtr(record)[6];
        kind->bits = shape >> 4;
        kind->fullRange = shape & 1;
        kind->chroma = (shape >> 1 & 7) > 1 ? shape >> 1 & 7 : 1;
        if (profile & 1 || kind->chroma > 3)
            return kVTVideoDecoderUnsupportedDataFormatErr;
        if (kind->bits != 8 && kind->bits != 10)
            return kVTVideoDecoderMalfunctionErr;
    } else if (codec == kCMVideoCodecType_AV1) {
        CFDataRef record = configuration_record(format, CFSTR("av1C"));
        if (!record || CFDataGetLength(record) < 4)
            return kVTCodecExtensionNotFoundErr;
        uint8_t profile = CFDataGetBytePtr(record)[1] >> 5, shape = CFDataGetBytePtr(record)[2];
        kind->bits = shape & 0x40 ? (shape & 0x20 && profile == 2 ? 12 : 10) : 8;
        kind->monochrome = shape >> 4 & 1;
        if ((shape & 0x0c) != 0x0c)
            return kVTVideoDecoderUnsupportedDataFormatErr;
    } else if (codec == kCMVideoCodecType_HEVC && _VTIsCFNumber(bits))
        CFNumberGetValue(bits, kCFNumberIntType, &kind->bits);
    return kind->bits > 10 ? kVTVideoDecoderMalfunctionErr : noErr;
}

/* The pixel format wanted: the decoder's own unless another is asked for; of several, the decoder's own if it is there. */
OSType
_VTOutputFormat(CFDictionaryRef attributes, VTPictureKind kind)
{
    Boolean deep = kind.bits > 8;
    OSType own = kind.monochrome ? (deep ? kCVPixelFormatType_OneComponent10 : kCVPixelFormatType_OneComponent8) :
                 deep ? (kind.fullRange ? VTPixelFormatPacked10Full : VTPixelFormatPacked10Video) :
                 kind.fullRange ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
    CFTypeRef wanted = attributes ? CFDictionaryGetValue(attributes, kCVPixelBufferPixelFormatTypeKey) : NULL;
    OSType format = own;
    if (_VTIsCFNumber(wanted))
        CFNumberGetValue(wanted, kCFNumberSInt32Type, &format);
    else if (wanted && CFGetTypeID(wanted) == CFArrayGetTypeID()) {
        OSType best = 0;
        int most = -1;
        for (CFIndex i = 0; i < CFArrayGetCount(wanted); i++) {
            OSType one = 0;
            CFTypeRef value = CFArrayGetValueAtIndex(wanted, i);
            if (!_VTIsCFNumber(value) || !CFNumberGetValue(value, kCFNumberSInt32Type, &one) || !_VTPlanesWrite(one))
                continue;
            int points = one == own ? 8 : 4 * (_VTIsDeepFormat(one) == deep) + 2 * _VTPlanesRead(one) + (_VTIsFullRangeFormat(one) == kind.fullRange);
            if (points > most)
                most = points, best = one;
        }
        if (best) format = best;
    }
    return format;
}

/* The pool for pictures of a kind and size, made anew when that changes. Its buffers are surfaces, as macOS's are. */
static CVPixelBufferPoolRef
output_pool(struct OpaqueVTDecompressionSession *session, VTPictureKind kind, int32_t width, int32_t height)
{
    CFDictionaryRef wanted = session->outputAttributes;
    OSType format = _VTOutputFormat(wanted, kind);
    width = wanted_size(wanted, kCVPixelBufferWidthKey, width);
    height = wanted_size(wanted, kCVPixelBufferHeightKey, height);
    if (session->pixelBufferPool && session->poolFormat == format && session->poolWidth == width && session->poolHeight == height)
        return session->pixelBufferPool;
    CFMutableDictionaryRef attributes = wanted ? CFDictionaryCreateMutableCopy(NULL, 0, wanted) :
        CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFNumberRef w = CFNumberCreate(NULL, kCFNumberSInt32Type, &width), h = CFNumberCreate(NULL, kCFNumberSInt32Type, &height);
    CFNumberRef f = CFNumberCreate(NULL, kCFNumberSInt32Type, &format);
    CFDictionaryRef surface = CFDictionaryCreate(NULL, NULL, NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(attributes, kCVPixelBufferWidthKey, w);
    CFDictionarySetValue(attributes, kCVPixelBufferHeightKey, h);
    CFDictionarySetValue(attributes, kCVPixelBufferPixelFormatTypeKey, f);
    CFDictionaryAddValue(attributes, kCVPixelBufferIOSurfacePropertiesKey, surface);
    CVPixelBufferPoolRef pool = NULL;
    if (CVPixelBufferPoolCreate(NULL, NULL, attributes, &pool) != kCVReturnSuccess)
        pool = NULL;
    CFRelease(w); CFRelease(h); CFRelease(f); CFRelease(surface); CFRelease(attributes);
    if (session->pixelBufferPool) CFRelease(session->pixelBufferPool);
    session->pixelBufferPool = pool;
    session->poolFormat = format;
    session->poolWidth = width;
    session->poolHeight = height;
    return pool;
}

/* The decoders of codecs that macOS has only for programs that ask. */
static _Atomic(uint32_t) registeredDecoders;

static uint32_t
supplemental_decoder(CMVideoCodecType codecType)
{
    return codecType == kCMVideoCodecType_VP9 ? 1 : codecType == VTCodecTypeVP8 ? 2 : 0;
}

static int
suitable_threads(struct OpaqueVTDecompressionSession *session)
{
    int cores = (int)sysconf(_SC_NPROCESSORS_ONLN), threads = session->width >= 2048 ? 8 : session->width >= 1024 ? 4 : 2;
    if (session->threadCount > 0)
        threads = session->threadCount < 16 ? session->threadCount : 16;
    return threads < cores ? threads : cores > 0 ? cores : 1;
}

static OSStatus
create_decoder(struct OpaqueVTDecompressionSession *session)
{
    session->h264HeadersSent = false;
    session->decoding = false;
    if (session->codecType == kCMVideoCodecType_H264)
        session->codec = _VTH264DecoderCreate();
    else if (session->codecType == VTCodecTypeVP8 || session->codecType == kCMVideoCodecType_VP9)
        session->codec = _VTVpxDecoderCreate(session->codecType, suitable_threads(session));
    else if (session->codecType == kCMVideoCodecType_AV1)
        session->codec = _VTDav1dDecoderCreate(suitable_threads(session));
    else
        return _VTHEVCDecoderCreate(session->formatDescription, &session->codec);
    return session->codec ? noErr : kVTCouldNotCreateInstanceErr;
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
    uint32_t supplemental = supplemental_decoder(codecType);
    if (supplemental ? !(atomic_load(&registeredDecoders) & supplemental) :
        codecType != kCMVideoCodecType_H264 && codecType != kCMVideoCodecType_AV1 &&
        (codecType != kCMVideoCodecType_HEVC || !_VTHEVCDecoderAvailable()))
        return kVTCouldNotFindVideoDecoderErr;
    VTPictureKind kind;
    OSStatus status = _VTPictureKindOfFormat(formatDescription, &kind);
    if (status != noErr)
        return status;
    struct OpaqueVTDecompressionSession *session = (struct OpaqueVTDecompressionSession *)
        _VTCreateSession(allocator, VTKindDecompression, codecType, sizeof(struct OpaqueVTDecompressionSession));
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
    if (!output_pool(session, kind, session->width, session->height))
        status = kVTAllocationFailedErr;
    if (status == noErr)
        status = create_decoder(session);
    if (status != noErr) {
        CFRelease(session);
        return status;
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

static Boolean
same_extension(CMFormatDescriptionRef a, CMFormatDescriptionRef b, CFStringRef key)
{
    CFTypeRef one = CMFormatDescriptionGetExtension(a, key), other = CMFormatDescriptionGetExtension(b, key);
    return one == other || (one && other && CFEqual(one, other));
}

/* The same codec, size, depth, range and colours; parameter sets may be others. */
static Boolean
accepts_format(struct OpaqueVTDecompressionSession *session, CMVideoFormatDescriptionRef format)
{
    CMVideoFormatDescriptionRef own = session->formatDescription;
    if (format == own)
        return true;
    if (CMFormatDescriptionGetMediaType(format) != kCMMediaType_Video || CMFormatDescriptionGetMediaSubType(format) != session->codecType)
        return false;
    CMVideoDimensions dimensions = CMVideoFormatDescriptionGetDimensions(format);
    VTPictureKind kind, ownKind;
    return dimensions.width == session->width && dimensions.height == session->height &&
        _VTPictureKindOfFormat(format, &kind) == noErr && _VTPictureKindOfFormat(own, &ownKind) == noErr &&
        kind.bits == ownKind.bits && kind.chroma == ownKind.chroma && kind.fullRange == ownKind.fullRange && kind.monochrome == ownKind.monochrome &&
        same_extension(format, own, kCMFormatDescriptionExtension_ColorPrimaries) &&
        same_extension(format, own, kCMFormatDescriptionExtension_TransferFunction) &&
        same_extension(format, own, kCMFormatDescriptionExtension_YCbCrMatrix);
}

Boolean
VTDecompressionSessionCanAcceptFormatDescription(VTDecompressionSessionRef sessionRef, CMVideoFormatDescriptionRef formatDescription)
{
    VTSessionBase *base = _VTGetSession(sessionRef);
    if (!base || base->kind != VTKindDecompression || !formatDescription)
        return false;
    return !base->invalidated && accepts_format((struct OpaqueVTDecompressionSession *)base, formatDescription);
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

static Boolean
is_said(CFTypeRef value)
{
    /* (light levels that are all zero say nothing) */
    if (!value || CFGetTypeID(value) != CFDataGetTypeID())
        return value != NULL;
    for (CFIndex i = 0; i < CFDataGetLength(value); i++)
        if (CFDataGetBytePtr(value)[i]) return true;
    return false;
}

/* Colours as the format says; when it says none, by the picture's size, as macOS does: SD is NTSC's or PAL's, the rest 709.
 * The picture's shape, sites of chroma and what it was mastered for go along. */
static void
tag_picture(CVPixelBufferRef buffer, CMVideoFormatDescriptionRef format, int32_t width, int32_t height, VTMatrix *matrixOut)
{
    const CFStringRef kept[] = {
        kCMFormatDescriptionExtension_FieldCount, kCMFormatDescriptionExtension_FieldDetail, kCMFormatDescriptionExtension_PixelAspectRatio,
        kCMFormatDescriptionExtension_CleanAperture, kCMFormatDescriptionExtension_ChromaLocationTopField,
        kCMFormatDescriptionExtension_ChromaLocationBottomField, kCMFormatDescriptionExtension_GammaLevel,
        kCMFormatDescriptionExtension_MasteringDisplayColorVolume, kCMFormatDescriptionExtension_ContentLightLevelInfo,
        kCMFormatDescriptionExtension_AmbientViewingEnvironment,
    };
    CFStringRef primaries = CMFormatDescriptionGetExtension(format, kCMFormatDescriptionExtension_ColorPrimaries);
    CFStringRef transfer = CMFormatDescriptionGetExtension(format, kCMFormatDescriptionExtension_TransferFunction);
    CFStringRef matrix = CMFormatDescriptionGetExtension(format, kCMFormatDescriptionExtension_YCbCrMatrix);
    Boolean none = !primaries && !transfer && !matrix;
    Boolean hd = (primaries && CFEqual(primaries, kCVImageBufferColorPrimaries_ITU_R_709_2)) || (matrix && CFEqual(matrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2));
    if (none || (hd && (!primaries || !transfer || !matrix))) {
        Boolean ntsc = !hd && width <= 704 && height <= 486, pal = !hd && !ntsc && width <= 704 && height <= 576;
        if (!primaries) primaries = ntsc ? kCVImageBufferColorPrimaries_SMPTE_C : pal ? kCVImageBufferColorPrimaries_EBU_3213 : kCVImageBufferColorPrimaries_ITU_R_709_2;
        if (!transfer) transfer = kCVImageBufferTransferFunction_ITU_R_709_2;
        if (!matrix) matrix = ntsc || pal ? kCVImageBufferYCbCrMatrix_ITU_R_601_4 : kCVImageBufferYCbCrMatrix_ITU_R_709_2;
        CVBufferSetAttachment(buffer, CFSTR("ColorInfoGuessedBy"), CFSTR("VideoToolbox"), kCVAttachmentMode_ShouldPropagate);
    }
    if (primaries) CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, primaries, kCVAttachmentMode_ShouldPropagate);
    if (transfer) CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, transfer, kCVAttachmentMode_ShouldPropagate);
    if (matrix) CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, matrix, kCVAttachmentMode_ShouldPropagate);
    for (size_t i = 0; i < sizeof kept / sizeof kept[0]; i++) {
        CFTypeRef value = CMFormatDescriptionGetExtension(format, kept[i]);
        if (is_said(value)) CVBufferSetAttachment(buffer, kept[i], value, kCVAttachmentMode_ShouldPropagate);
    }
    OSType pixels = CVPixelBufferGetPixelFormatType(buffer);
    if (pixels == kCVPixelFormatType_32BGRA || pixels == kCVPixelFormatType_32ARGB || pixels == kCVPixelFormatType_32RGBA)
        CVBufferSetAttachment(buffer, kCVImageBufferAlphaChannelIsOpaque, kCFBooleanTrue, kCVAttachmentMode_ShouldPropagate);
    *matrixOut = _VTMatrixNamed(matrix, _VTMatrixNamed(kCVImageBufferYCbCrMatrix_ITU_R_709_2, (VTMatrix){0}));
}

/* Eight bits to eight bits of the same range, or to R'G'B': no need to go through ten. */
static Boolean
fill_directly(const VTDecodedFrame *frame, VTMatrix matrix, CVPixelBufferRef buffer)
{
    OSType format = CVPixelBufferGetPixelFormatType(buffer);
    Boolean rgb = format == kCVPixelFormatType_32BGRA || format == kCVPixelFormatType_32ARGB || format == kCVPixelFormatType_32RGBA;
    if (frame->bitsPerComponent != 8 || _VTIsDeepFormat(format) || (!rgb && format != kCVPixelFormatType_OneComponent8 &&
                                                                    _VTIsFullRangeFormat(format) != frame->fullRange))
        return false;
    size_t width = (size_t)frame->width, height = (size_t)frame->height, chromaWidth = (width + 1) / 2, chromaHeight = (height + 1) / 2;
    const uint8_t *luma = frame->data, *cb = luma + frame->yStride * height, *cr = cb + frame->uStride * chromaHeight;
    if (rgb) {
        VTToRGB toRGB = _VTToRGBMake(matrix, frame->fullRange);
        uint8_t *base = CVPixelBufferGetBaseAddress(buffer);
        size_t rowBytes = CVPixelBufferGetBytesPerRow(buffer);
        for (size_t y = 0; base && y < height; y++) for (size_t x = 0; x < width; x++) {
            uint8_t r, g, b, *pixel = base + y * rowBytes + 4 * x;
            _VTConvertToRGB(&toRGB, luma[y * frame->yStride + x], cb[(y / 2) * frame->uStride + x / 2], cr[(y / 2) * frame->vStride + x / 2], &r, &g, &b);
            if (format == kCVPixelFormatType_32BGRA) { pixel[0] = b; pixel[1] = g; pixel[2] = r; pixel[3] = 255; }
            else if (format == kCVPixelFormatType_32ARGB) { pixel[0] = 255; pixel[1] = r; pixel[2] = g; pixel[3] = b; }
            else { pixel[0] = r; pixel[1] = g; pixel[2] = b; pixel[3] = 255; }
        }
        return base != NULL;
    }
    Boolean gray = format == kCVPixelFormatType_OneComponent8;
    uint8_t *to = gray ? CVPixelBufferGetBaseAddress(buffer) : CVPixelBufferGetBaseAddressOfPlane(buffer, 0);
    size_t stride = gray ? CVPixelBufferGetBytesPerRow(buffer) : CVPixelBufferGetBytesPerRowOfPlane(buffer, 0);
    if (!to) return false;
    for (size_t y = 0; y < height; y++) memcpy(to + y * stride, luma + y * frame->yStride, width);
    if (gray) return true;
    Boolean planar = CVPixelBufferGetPlaneCount(buffer) == 3;
    for (size_t y = 0; y < chromaHeight; y++) {
        const uint8_t *u = cb + y * frame->uStride, *v = cr + y * frame->vStride;
        uint8_t *uv = (uint8_t *)CVPixelBufferGetBaseAddressOfPlane(buffer, 1) + y * CVPixelBufferGetBytesPerRowOfPlane(buffer, 1);
        if (planar) {
            memcpy(uv, u, chromaWidth);
            memcpy((uint8_t *)CVPixelBufferGetBaseAddressOfPlane(buffer, 2) + y * CVPixelBufferGetBytesPerRowOfPlane(buffer, 2), v, chromaWidth);
        } else for (size_t x = 0; x < chromaWidth; x++) {
            uv[2 * x] = u[x];
            uv[2 * x + 1] = v[x];
        }
    }
    return true;
}

static Boolean
fill_through_planes(const VTDecodedFrame *frame, VTMatrix matrix, CVPixelBufferRef buffer)
{
    VTPlanes planes, scaled;
    size_t width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer);
    if (!_VTPlanesAllocate(&planes, (size_t)frame->width, (size_t)frame->height, frame->fullRange))
        return false;
    size_t samples = planes.width * planes.height + 2 * planes.chromaWidth * planes.chromaHeight;
    if (frame->bitsPerComponent > 8)
        memcpy(planes.y, frame->data, samples * sizeof(uint16_t));
    else for (size_t i = 0; i < samples; i++)
        planes.y[i] = (uint16_t)(frame->fullRange ? (frame->data[i] * 1023 + 127) / 255 : frame->data[i] << 2);
    Boolean same = width == planes.width && height == planes.height, good = true;
    if (!same && (good = _VTPlanesAllocate(&scaled, width, height, planes.full))) {
        _VTPlanesScale(&planes, CGRectMake(0, 0, frame->width, frame->height), &scaled, CGRectMake(0, 0, width, height));
        _VTPlanesFree(&planes);
        planes = scaled;
    }
    good = good && _VTPlanesToBuffer(&planes, matrix, buffer);
    _VTPlanesFree(&planes);
    return good;
}

OSStatus
_VTFillPixelBuffer(const VTDecodedFrame *frame, CMVideoFormatDescriptionRef formatDescription, CVPixelBufferRef buffer)
{
    if (!frame->data || !_VTPlanesWrite(CVPixelBufferGetPixelFormatType(buffer)))
        return kVTPixelTransferNotSupportedErr;
    if (CVPixelBufferLockBaseAddress(buffer, 0) != kCVReturnSuccess)
        return kVTVideoDecoderMalfunctionErr;
    VTMatrix matrix;
    CVBufferRemoveAllAttachments(buffer);
    tag_picture(buffer, formatDescription, frame->width, frame->height, &matrix);
    Boolean same = CVPixelBufferGetWidth(buffer) == (size_t)frame->width && CVPixelBufferGetHeight(buffer) == (size_t)frame->height;
    Boolean good = (same && fill_directly(frame, matrix, buffer)) || fill_through_planes(frame, matrix, buffer);
    CVPixelBufferUnlockBaseAddress(buffer, 0);
    return good ? noErr : kVTVideoDecoderMalfunctionErr;
}

static OSStatus
create_output(struct OpaqueVTDecompressionSession *session, const VTDecodedFrame *frame, CVPixelBufferRef *bufferOut)
{
    *bufferOut = NULL;
    VTPictureKind kind = {.bits = frame->bitsPerComponent, .fullRange = frame->fullRange, .monochrome = frame->monochrome};
    CVPixelBufferPoolRef pool = output_pool(session, kind, frame->width, frame->height);
    CVPixelBufferRef buffer = NULL;
    if (!pool || CVPixelBufferPoolCreatePixelBuffer(NULL, pool, &buffer) != kCVReturnSuccess || !buffer)
        return kVTAllocationFailedErr;
    OSStatus status = _VTFillPixelBuffer(frame, session->formatDescription, buffer);
    if (status == noErr) *bufferOut = buffer;
    else CFRelease(buffer);
    return status;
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
    CMVideoFormatDescriptionRef format = CMSampleBufferGetFormatDescription(sampleBuffer);
    if (format && format != session->formatDescription) {
        if (!accepts_format(session, format)) {
            pthread_mutex_unlock(&base->lock);
            return kVTFormatDescriptionChangeNotSupportedErr;
        }
        if (!CFEqual(format, session->formatDescription)) {
            CFRelease(session->formatDescription);
            session->formatDescription = CFRetain(format);
            session->h264HeadersSent = false;
            if (session->codecType == kCMVideoCodecType_HEVC) {
                destroy_decoder(session);
                OSStatus created = create_decoder(session);
                if (created != noErr) {
                    pthread_mutex_unlock(&base->lock);
                    return created;
                }
            }
        }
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
    VTDecodedFrame frame = {0};
    status = noErr;
    if (session->codecType == kCMVideoCodecType_H264) {
        status = h264_annex_b(session, bytes, length, &annexB, &inputLength);
        if (status == noErr)
            status = _VTH264DecoderDecode(session->codec, annexB, inputLength, &frame);
        if (status == noErr)
            session->h264HeadersSent = true;
        frame.fullRange = CMFormatDescriptionGetExtension(session->formatDescription, kCMFormatDescriptionExtension_FullRangeVideo) == kCFBooleanTrue;
    } else if (session->codecType == VTCodecTypeVP8 || session->codecType == kCMVideoCodecType_VP9)
        status = _VTVpxDecoderDecode(session->codec, bytes, length, &frame);
    else if (session->codecType == kCMVideoCodecType_HEVC)
        status = !session->decoding && !_VTHEVCStartsHere(session->formatDescription, bytes, length) ? kVTVideoDecoderBadDataErr :
                                                                                                        _VTHEVCDecoderDecode(session->codec, bytes, length, &frame);
    else
        status = _VTDav1dDecoderDecode(session->codec, bytes, length, &frame);
    free(annexB); free(copied);
    /* (AV1's pictures may change size on the way, the others' not) */
    if (status == noErr && frame.data && session->codecType != kCMVideoCodecType_AV1 &&
        (frame.width != session->width || frame.height != session->height))
        status = kVTVideoDecoderBadDataErr;
    if (status == noErr && !frame.data && !session->decoding)
        status = kVTVideoDecoderBadDataErr;
    if (status == noErr && frame.data)
        session->decoding = true;
    else if (status != noErr) {
        /* What follows a damaged frame can't be decoded before the next key frame. */
        destroy_decoder(session);
        create_decoder(session);
    }
    CVPixelBufferRef output = NULL;
    if (status == noErr && frame.data && !(decodeFlags & kVTDecodeFrame_DoNotOutputFrame))
        status = create_output(session, &frame, &output);
    pthread_mutex_unlock(&base->lock);
    _VTDecodedFrameFree(&frame);
    deliver(session, sourceFrameRefCon, handler, status, 0, output, sampleBuffer);
    if (output) CFRelease(output);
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
    VTPictureKind kind;
    OSStatus status = _VTPictureKindOfFormat(session->formatDescription, &kind);
    if (status != noErr)
        return status;
    size_t luma = (size_t)session->width * (size_t)session->height, chromaWidth = ((size_t)session->width + 1) / 2;
    size_t chroma = chromaWidth * (((size_t)session->height + 1) / 2);
    VTDecodedFrame black = {.width = session->width, .height = session->height, .size = luma + 2 * chroma, .yStride = (size_t)session->width,
                            .uStride = chromaWidth, .vStride = chromaWidth, .bitsPerComponent = 8, .fullRange = kind.fullRange,
                            .monochrome = kind.monochrome};
    if (!(black.data = malloc(black.size)))
        return kVTAllocationFailedErr;
    memset(black.data, kind.fullRange ? 0 : 16, luma);
    memset(black.data + luma, 128, 2 * chroma);
    pthread_mutex_lock(&base->lock);
    CVPixelBufferPoolRef pool = output_pool(session, kind, session->width, session->height);
    status = pool && CVPixelBufferPoolCreatePixelBuffer(NULL, pool, pixelBufferOut) == kCVReturnSuccess ? noErr : kVTAllocationFailedErr;
    pthread_mutex_unlock(&base->lock);
    if (status == noErr && (status = _VTFillPixelBuffer(&black, session->formatDescription, *pixelBufferOut)) != noErr) {
        CFRelease(*pixelBufferOut);
        *pixelBufferOut = NULL;
    }
    _VTDecodedFrameFree(&black);
    return status;
}

/* --- properties --- */

static CFTypeRef
copy_time(CMTime time)
{
    return CMTimeCopyAsDictionary(time, NULL);
}

/* (Frames are decoded as they come in, so none is ever on the way when these are asked.) */
CFTypeRef
_VTCopyDecompressionProperty(struct OpaqueVTDecompressionSession *session, CFStringRef key)
{
    int32_t none = 0;
    if (CFEqual(key, kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder))
        return CFRetain(kCFBooleanFalse);
    if (CFEqual(key, kVTDecompressionPropertyKey_RealTime) || CFEqual(key, kVTDecompressionPropertyKey_AllowBitstreamToChangeFrameDimensions))
        return CFRetain(kCFBooleanTrue);
    if (CFEqual(key, kVTDecompressionPropertyKey_PixelBufferPoolIsShared))
        return CFRetain(kCFBooleanFalse);
    if (CFEqual(key, kVTDecompressionPropertyKey_NumberOfFramesBeingDecoded))
        return CFNumberCreate(NULL, kCFNumberSInt32Type, &none);
    if (CFEqual(key, kVTDecompressionPropertyKey_ThreadCount))
        return CFNumberCreate(NULL, kCFNumberSInt32Type, &session->threadCount);
    if (CFEqual(key, kVTDecompressionPropertyKey_MinOutputPresentationTimeStampOfFramesBeingDecoded))
        return copy_time(kCMTimeInvalid);
    if (CFEqual(key, kVTDecompressionPropertyKey_MaxOutputPresentationTimeStampOfFramesBeingDecoded))
        return copy_time(kCMTimeNegativeInfinity);
    if (CFEqual(key, kVTDecompressionPropertyKey_PixelBufferPool)) {
        pthread_mutex_lock(&session->session.lock);
        CFTypeRef pool = session->pixelBufferPool ? CFRetain(session->pixelBufferPool) : NULL;
        pthread_mutex_unlock(&session->session.lock);
        return pool;
    }
    if (CFEqual(key, kVTDecompressionPropertyKey_SupportedPixelFormatsOrderedByQuality)) {
        VTPictureKind kind;
        if (_VTPictureKindOfFormat(session->formatDescription, &kind) != noErr)
            return NULL;
        OSType format = kind.bits > 8 && !kind.monochrome ? (kind.fullRange ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange) :
                        _VTOutputFormat(NULL, kind);
        CFNumberRef number = CFNumberCreate(NULL, kCFNumberSInt32Type, &format);
        CFArrayRef formats = CFArrayCreate(NULL, (const void **)&number, 1, &kCFTypeArrayCallBacks);
        CFRelease(number);
        return formats;
    }
    return NULL;
}

/* (with the session's lock) */
OSStatus
_VTDecompressionPropertyChanged(struct OpaqueVTDecompressionSession *session, CFStringRef key, CFTypeRef value)
{
    if (!CFEqual(key, kVTDecompressionPropertyKey_ThreadCount))
        return noErr;
    int32_t count = 0;
    if (value && (!CFNumberGetValue(value, kCFNumberSInt32Type, &count) || count < 0))
        return kVTPropertyNotSupportedErr;
    session->threadCount = count;
    if (session->decoding || !session->codec)
        return noErr;   /* (from the next key frame after an error; otherwise as it is) */
    destroy_decoder(session);
    return create_decoder(session);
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
    atomic_fetch_or(&registeredDecoders, supplemental_decoder(codecType));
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
