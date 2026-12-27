/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* HEVC, decoded by a module a system need not have (userland/HEVC). */
#include "VTInternal.h"
#include "FinchHEVCClient.h"
#include <stdlib.h>
#include <string.h>

Boolean
_VTHEVCDecoderAvailable(void)
{
    return finch_hevc() != NULL;
}

/* The decoder for a format description's 'hvcC' atom. */
OSStatus
_VTHEVCDecoderCreate(CMVideoFormatDescriptionRef format, void **codecOut)
{
    *codecOut = NULL;
    CFTypeRef atoms = CMFormatDescriptionGetExtension(format, kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms);
    CFTypeRef config = atoms && CFGetTypeID(atoms) == CFDictionaryGetTypeID() ? CFDictionaryGetValue(atoms, CFSTR("hvcC")) : NULL;
    if (config && CFGetTypeID(config) == CFArrayGetTypeID())
        config = CFArrayGetCount(config) ? CFArrayGetValueAtIndex(config, 0) : NULL;
    if (!config || CFGetTypeID(config) != CFDataGetTypeID())
        return kVTVideoDecoderBadDataErr;
    CMVideoDimensions size = CMVideoFormatDescriptionGetDimensions(format);
    FinchHEVCDecoder *decoder;
    switch (finch_hevc()->create(CFDataGetBytePtr(config), (size_t)CFDataGetLength(config), (uint32_t)size.width,
                                 (uint32_t)size.height, false, &decoder)) {
    case kFinchHEVCOK:
        *codecOut = decoder;
        return noErr;
    case kFinchHEVCUnsupported:
        return kVTVideoDecoderUnsupportedDataFormatErr;
    case kFinchHEVCNoMemory:
        return kVTAllocationFailedErr;
    default:
        return kVTVideoDecoderBadDataErr;
    }
}

void
_VTHEVCDecoderDestroy(void *codec)
{
    if (codec)
        finch_hevc()->destroy(codec);
}

/* In 8 bits and the video range, as the session's buffers are. */
static void
copy_plane(uint8_t *to, const FinchHEVCPicture *picture, int plane, size_t width, size_t height)
{
    const unsigned top = picture->depth == 8 ? 255 : 1023, range = plane ? 224 : 219;
    for (size_t y = 0; y < height; y++, to += width) {
        const uint8_t *from = (const uint8_t *)picture->plane[plane] + y * picture->stride[plane];
        if (picture->depth == 8 && !picture->full_range) {
            memcpy(to, from, width);
            continue;
        }
        const uint16_t *wide = (const uint16_t *)from;
        for (size_t x = 0; x < width; x++) {
            unsigned v = picture->depth == 8 ? from[x] : wide[x];
            to[x] = (uint8_t)(picture->full_range ? 16 + (v * range + top / 2) / top : (v + 2) >> 2 > 255 ? 255 : (v + 2) >> 2);
        }
    }
}

/* Pictures come in decoding order, as macOS gives them unless asked for reordering. */
OSStatus
_VTHEVCDecoderDecode(void *codec, const uint8_t *bytes, size_t length, VTDecodedFrame *frame)
{
    FinchHEVCPicture picture;
    if (finch_hevc()->decode(codec, bytes, length, &picture) != kFinchHEVCOK)
        return kVTVideoDecoderBadDataErr;
    if (picture.chroma > 1)
        return kVTVideoDecoderUnsupportedDataFormatErr;
    size_t width = picture.width, height = picture.height;
    size_t chromaWidth = (width + 1) / 2, chromaHeight = (height + 1) / 2, chromaSize = chromaWidth * chromaHeight;
    uint8_t *data = malloc(width * height + 2 * chromaSize);
    if (!data)
        return kVTAllocationFailedErr;
    copy_plane(data, &picture, 0, width, height);
    if (picture.chroma) {
        copy_plane(data + width * height, &picture, 1, chromaWidth, chromaHeight);
        copy_plane(data + width * height + chromaSize, &picture, 2, chromaWidth, chromaHeight);
    } else {
        memset(data + width * height, 128, 2 * chromaSize);
    }
    _VTDecodedFrameFree(frame);
    *frame = (VTDecodedFrame){
        .width = (int32_t)width, .height = (int32_t)height, .size = width * height + 2 * chromaSize, .data = data,
        .yStride = width, .uStride = chromaWidth, .vStride = chromaWidth, .bitsPerComponent = picture.depth,
    };
    return noErr;
}
