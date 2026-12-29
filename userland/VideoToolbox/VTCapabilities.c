/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What the decoders do, by codec: profiles, levels, chroma and depths, in Apple's dictionaries.
 * WebKit's MediaCapabilities asks these. Finch's decoders are all software, and the answers are
 * theirs, not those a Mac's hardware would give: the level up to which video plays without a break
 * is what an M4 with other work to do kept up with (docs/design/MEDIA.md). As on macOS there is no
 * dictionary for a codec without a decoder, nor for VP9, which macOS has one for only by name.
 */
#include "VTInternal.h"

/* (Not in the public headers.) */
#define EXPORT extern __attribute__((visibility("default")))
EXPORT const CFStringRef kVTDecoderCapability_ChromaSubsampling, kVTDecoderCapability_CodecSupportDict,
    kVTDecoderCapability_ColorDepth, kVTDecoderCapability_IsHDRAllowedOnDevice,
    kVTDecoderCodecCapability_PerProfileSupport, kVTDecoderCodecCapability_SupportedProfiles,
    kVTDecoderProfileCapability_IsHardwareAccelerated, kVTDecoderProfileCapability_MaxDecodeLevel,
    kVTDecoderProfileCapability_MaxHDRPlaybackLevel, kVTDecoderProfileCapability_MaxPlaybackLevel,
    kVTDolbyVisionDecoderCapability_IsHardwareAccelerated, kVTDolbyVisionDecoderCapability_SupportedLevels,
    kVTDolbyVisionDecoderCapability_SupportedProfiles, kVTHEVCDecoderCapability_PerProfileSupport,
    kVTHEVCDecoderCapability_SupportedProfiles, kVTHEVCDecoderProfileCapability_IsHardwareAccelerated,
    kVTHEVCDecoderProfileCapability_MaxDecodeLevel, kVTHEVCDecoderProfileCapability_MaxPlaybackLevel;

const CFStringRef kVTDecoderCapability_ChromaSubsampling = CFSTR("VTChromaSubsampling");
const CFStringRef kVTDecoderCapability_CodecSupportDict = CFSTR("VTCodecSupportDict");
const CFStringRef kVTDecoderCapability_ColorDepth = CFSTR("VTColorDepth");
const CFStringRef kVTDecoderCapability_IsHDRAllowedOnDevice = CFSTR("VTIsHDRAllowedOnDevice");
const CFStringRef kVTDecoderCodecCapability_PerProfileSupport = CFSTR("VTPerProfileSupport");
const CFStringRef kVTDecoderCodecCapability_SupportedProfiles = CFSTR("VTSupportedProfiles");
const CFStringRef kVTDecoderProfileCapability_IsHardwareAccelerated = CFSTR("VTIsHardwareAccelerated");
const CFStringRef kVTDecoderProfileCapability_MaxDecodeLevel = CFSTR("VTMaxDecodeLevel");
const CFStringRef kVTDecoderProfileCapability_MaxHDRPlaybackLevel = CFSTR("VTMaxHDRPlaybackLevel");
const CFStringRef kVTDecoderProfileCapability_MaxPlaybackLevel = CFSTR("VTMaxPlaybackLevel");
const CFStringRef kVTDolbyVisionDecoderCapability_IsHardwareAccelerated = CFSTR("VTDoViIsHardwareAccelerated");
const CFStringRef kVTDolbyVisionDecoderCapability_SupportedLevels = CFSTR("VTDoViSupportedLevels");
const CFStringRef kVTDolbyVisionDecoderCapability_SupportedProfiles = CFSTR("VTDoViSupportedProfiles");
const CFStringRef kVTHEVCDecoderCapability_PerProfileSupport = CFSTR("VTPerProfileSupport");
const CFStringRef kVTHEVCDecoderCapability_SupportedProfiles = CFSTR("VTSupportedProfiles");
const CFStringRef kVTHEVCDecoderProfileCapability_IsHardwareAccelerated = CFSTR("VTIsHardwareAccelerated");
const CFStringRef kVTHEVCDecoderProfileCapability_MaxDecodeLevel = CFSTR("VTMaxDecodeLevel");
const CFStringRef kVTHEVCDecoderProfileCapability_MaxPlaybackLevel = CFSTR("VTMaxPlaybackLevel");

EXPORT CFDictionaryRef VTCopyAV1DecoderCapabilitiesDictionary(void);
EXPORT CFDictionaryRef VTCopyHEVCDecoderCapabilitiesDictionary(void);
EXPORT CFDictionaryRef VTCopyVP9DecoderCapabilitiesDictionary(void);
EXPORT CFDictionaryRef VTCopyDecoderCapabilitiesDictionaryForCodecTypes(CFArrayRef codecTypes);

/* The levels are the codecs' own numbers: AV1's seq_level_idx, HEVC's level times 30, H.264's times 10. */
typedef struct {
    int profile, decode, playback, hdr; /* hdr 0: none is said */
} Profile;

static const Profile av1Profiles[] = {{0, 19, 12, 9}};                             /* any size; 4K at 30, HDR 1080p at 60 */
static const Profile hevcProfiles[] = {{1, 153, 120, 0}, {2, 153, 120, 0}, {3, 153, 120, 0}}; /* 4K; 1080p at 30 */
static const Profile h264Profiles[] = {{66, 52, 42, 0}, {77, 52, 42, 0}, {100, 52, 42, 0}}; /* 4K; 1080p at 60 */

static CFMutableDictionaryRef
new_dictionary(void)
{
    return CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
}

static void
set_number(CFMutableDictionaryRef d, CFStringRef key, int value)
{
    CFNumberRef number = CFNumberCreate(NULL, kCFNumberIntType, &value);
    CFDictionarySetValue(d, key, number);
    CFRelease(number);
}

static CFDictionaryRef CF_RETURNS_RETAINED
copy_codec(const Profile *profiles, size_t count, bool av1)
{
    CFMutableDictionaryRef codec = new_dictionary(), each = new_dictionary();
    CFMutableArrayRef list = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    for (size_t i = 0; i < count; i++) {
        const Profile *p = &profiles[i];
        CFMutableDictionaryRef d = new_dictionary();
        CFDictionarySetValue(d, kVTDecoderProfileCapability_IsHardwareAccelerated, kCFBooleanFalse);
        set_number(d, kVTDecoderProfileCapability_MaxDecodeLevel, p->decode);
        set_number(d, kVTDecoderProfileCapability_MaxPlaybackLevel, p->playback);
        if (p->hdr)
            set_number(d, kVTDecoderProfileCapability_MaxHDRPlaybackLevel, p->hdr);
        if (av1) {
            /* (whether chroma is halved across, whether down, and whether there is none) */
            CFStringRef chroma[] = {CFSTR("110"), CFSTR("111")}, depths[] = {CFSTR("08"), CFSTR("10")};
            CFArrayRef a = CFArrayCreate(NULL, (const void **)chroma, 2, &kCFTypeArrayCallBacks), b = CFArrayCreate(NULL, (const void **)depths, 2, &kCFTypeArrayCallBacks);
            CFDictionarySetValue(d, kVTDecoderCapability_ChromaSubsampling, a);
            CFDictionarySetValue(d, kVTDecoderCapability_ColorDepth, b);
            CFRelease(a);
            CFRelease(b);
        }
        CFNumberRef number = CFNumberCreate(NULL, kCFNumberIntType, &p->profile);
        CFStringRef name = CFStringCreateWithFormat(NULL, NULL, CFSTR("%d"), p->profile);
        CFArrayAppendValue(list, number);
        CFDictionarySetValue(each, name, d);
        CFRelease(number);
        CFRelease(name);
        CFRelease(d);
    }
    CFDictionarySetValue(codec, kVTDecoderCodecCapability_SupportedProfiles, list);
    CFDictionarySetValue(codec, kVTDecoderCodecCapability_PerProfileSupport, each);
    CFRelease(list);
    CFRelease(each);
    return codec;
}

#define COPY_CODEC(profiles, av1) copy_codec(profiles, sizeof(profiles) / sizeof(*(profiles)), av1)

CFDictionaryRef
VTCopyAV1DecoderCapabilitiesDictionary(void)
{
    return COPY_CODEC(av1Profiles, true);
}

/* (No Dolby Vision, so nothing is said of it.) */
CFDictionaryRef
VTCopyHEVCDecoderCapabilitiesDictionary(void)
{
    return _VTHEVCDecoderAvailable() ? COPY_CODEC(hevcProfiles, false) : NULL;
}

CFDictionaryRef
VTCopyVP9DecoderCapabilitiesDictionary(void)
{
    return NULL;
}

/* The codecs' dictionaries under their codes, without those that can't be decoded. */
CFDictionaryRef
VTCopyDecoderCapabilitiesDictionaryForCodecTypes(CFArrayRef codecTypes)
{
    CFMutableDictionaryRef all = new_dictionary(), codecs = new_dictionary();
    for (CFIndex i = 0; codecTypes && i < CFArrayGetCount(codecTypes); i++) {
        CFTypeRef value = CFArrayGetValueAtIndex(codecTypes, i);
        int64_t type = 0;
        if (!_VTIsCFNumber(value) || !CFNumberGetValue(value, kCFNumberSInt64Type, &type))
            continue;
        CFDictionaryRef codec = type == kCMVideoCodecType_AV1 ? VTCopyAV1DecoderCapabilitiesDictionary() :
                                type == kCMVideoCodecType_HEVC ? VTCopyHEVCDecoderCapabilitiesDictionary() :
                                type == kCMVideoCodecType_H264 ? COPY_CODEC(h264Profiles, false) : NULL;
        if (!codec)
            continue;
        UInt8 code[4] = {(UInt8)(type >> 24), (UInt8)(type >> 16), (UInt8)(type >> 8), (UInt8)type};
        CFStringRef name = CFStringCreateWithBytes(NULL, code, sizeof code, kCFStringEncodingASCII, false);
        CFDictionarySetValue(codecs, name, codec);
        CFRelease(name);
        CFRelease(codec);
    }
    CFDictionarySetValue(all, kVTDecoderCapability_CodecSupportDict, codecs);
    CFDictionarySetValue(all, kVTDecoderCapability_IsHDRAllowedOnDevice, kCFBooleanFalse); /* (HDR is decoded, and shown in the screen's own range) */
    CFRelease(codecs);
    return all;
}
