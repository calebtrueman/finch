/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* HEVC, decoded by a module a system need not have (userland/HEVC). */
#include "VTInternal.h"
#include "FinchHEVCClient.h"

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
        return kVTCodecExtensionNotFoundErr;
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

/* Whether decoding can start with these NAL units: one of a random access picture (H.265 7.4.2.2, types 16 to 21) is there. */
Boolean
_VTHEVCStartsHere(CMVideoFormatDescriptionRef format, const uint8_t *bytes, size_t length)
{
    int lengthSize = 4;
    CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, 0, NULL, NULL, NULL, &lengthSize);
    for (size_t at = 0; lengthSize > 0 && at + (size_t)lengthSize < length;) {
        size_t size = 0;
        for (int i = 0; i < lengthSize; i++) size = size << 8 | bytes[at++];
        uint8_t type = bytes[at] >> 1 & 63;
        if (type >= 16 && type <= 21) return true;
        if (!size || size > length - at) return false;
        at += size;
    }
    return false;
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
    const void *planes[3] = {picture.plane[0], picture.chroma ? picture.plane[1] : NULL, picture.chroma ? picture.plane[2] : NULL};
    OSStatus status = _VTDecodedFrameSet(frame, picture.width, picture.height, picture.depth, planes, picture.stride, picture.full_range != 0);
    frame->monochrome = false;
    return status;
}
