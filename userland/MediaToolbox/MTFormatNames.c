/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The names of media types and of what they are coded as, in English. One without a name
 * goes by its four characters.
 */
#include <MediaToolbox/MediaToolbox.h>

static const struct { CMMediaType type; FourCharCode subtype; const char *name; } names[] = {
    {'vide', 0, "Video"}, {'soun', 0, "Sound"}, {'muxx', 0, "Muxed"}, {'text', 0, "Text"}, {'clcp', 0, "Closed Caption"},
    {'sbtl', 0, "Subtitle"}, {'tmcd', 0, "Timecode"}, {'meta', 0, "Metadata"},
    {'vide', 'rle ', "Animation"},
    {'vide', 'cvid', "Cinepak"},
    {'vide', 'jpeg', "Photo - JPEG"},
    {'vide', 'dmb1', "Motion JPEG OpenDML"},
    {'vide', 'SVQ1', "Sorenson Video"},
    {'vide', 'SVQ3', "Sorenson Video 3"},
    {'vide', 'h263', "H.263"},
    {'vide', 'avc1', "H.264"},
    {'vide', 'hvc1', "HEVC"},
    {'vide', 'muxa', "HEVC with Alpha"},
    {'vide', 'dvh1', "Dolby Vision HEVC"},
    {'vide', 'mp4v', "MPEG-4 Video"},
    {'vide', 'mp2v', "MPEG-2 Video"},
    {'vide', 'mp1v', "MPEG-1 Video"},
    {'vide', 'dvc ', "DV/DVCPRO - NTSC"},
    {'vide', 'dvcp', "DVC - PAL"},
    {'vide', 'dvpp', "DVCPRO - PAL"},
    {'vide', 'dv5n', "DVCPRO50 - NTSC"},
    {'vide', 'dv5p', "DVCPRO50 - PAL"},
    {'vide', 'dvhp', "DVCPRO HD (720p60)"},
    {'vide', 'dvhq', "DVCPRO HD (720p50)"},
    {'vide', 'dvh6', "DVCPRO HD (1080i60)"},
    {'vide', 'dvh5', "DVCPRO HD (1080i50)"},
    {'vide', 'dvh3', "DVCPRO HD (1080p30)"},
    {'vide', 'dvh2', "DVCPRO HD (1080p25)"},
    {'vide', 'ap4x', "Apple ProRes 4444 XQ"},
    {'vide', 'ap4h', "Apple ProRes 4444"},
    {'vide', 'apch', "Apple ProRes 422 HQ"},
    {'vide', 'apcn', "Apple ProRes 422"},
    {'vide', 'apcs', "Apple ProRes 422 LT"},
    {'vide', 'apco', "Apple ProRes 422 Proxy"},
    {'vide', 'aprn', "Apple ProRes RAW"},
    {'vide', 'aprh', "Apple ProRes RAW HQ"},
    {'text', 'text', "QuickTime Text"},
    {'text', 'tx3g', "3GPP Text"},
    {'sbtl', 'tx3g', "Subtitle"},
    {'clcp', 'c608', "CEA 608"},
    {'clcp', 'c708', "CEA 708"},
    {'clcp', 'atcc', "ATSC/52 part-4"},
    {'tmcd', 'tmcd', "Timecode"},
    {'meta', 'mebx', "Timed Metadata"},
    {'soun', 'paac', "MPEG-4 AAC"},
    {'soun', 'aaac', "Audible"},
    {'vide', 32, "Uncompressed 32-bit ARGB"},
    {'vide', 'BGRA', "Uncompressed 32-bit BGRA"},
    {'vide', 24, "Uncompressed 24-bit RGB"},
    {'vide', 16, "Uncompressed 16-bit RGB 555 (Big Endian)"},
    {'vide', 'B565', "Uncompressed 16-bit RGB 565 (Big Endian)"},
    {'vide', 'L555', "Uncompressed 16-bit RGB 555 (Little Endian)"},
    {'vide', 'L565', "Uncompressed 16-bit RGB 565 (Little Endian)"},
    {'vide', '5551', "Uncompressed 16-bit RGB 5551 (Little Endian)"},
    {'vide', '2vuy', "Component Y'CbCr 8-bit 4:2:2 ordered Cb Y'0 Cr Y'1"},
    {'vide', 'yuvs', "Component Y'CbCr 8-bit 4:2:2 ordered Y'0 Cb Y'1 Cr"},
    {'vide', 'v308', "Component Y'CbCr 8-bit 4:4:4"},
    {'vide', 'v408', "Component Y'CbCrA 8-bit 4:4:4:4 ordered Cb Y' Cr A"},
    {'vide', 'v216', "Component Y'CbCr 10,12,14,16-bit 4:2:2"},
    {'vide', 'v210', "Component Y'CbCr 10-bit 4:2:2"},
    {'vide', 'v410', "Component Y'CbCr 10-bit 4:4:4"},
    {'soun', 'lpcm', "Linear PCM"},
    {'soun', 'ac-3', "Dolby Digital"},
    {'soun', 'cac3', "IMA4"},
    {'soun', 'ima4', "IMA 4:1"},
    {'soun', 'aac ', "MPEG-4 AAC"},
    {'soun', 'celp', "MPEG-4 CELP"},
    {'soun', 'hvxc', "HVXC"},
    {'soun', 'twvq', "TwinVQ"},
    {'soun', 'MAC3', "MACE 3:1"},
    {'soun', 'MAC6', "MACE 6:1"},
    {'soun', 'ulaw', "μ-Law 2:1"},
    {'soun', 'alaw', "A-Law 2:1"},
    {'soun', 'QDMC', "QDesign"},
    {'soun', 'QDM2', "QDesign Music 2"},
    {'soun', 'Qclp', "Qualcomm PureVoice™"},
    {'soun', '.mp1', "MPEG Layer 1"},
    {'soun', '.mp2', "MPEG Layer 2"},
    {'soun', '.mp3', "MPEG Layer 3"},
    {'soun', 'alac', "Apple Lossless"},
    {'soun', 'aach', "MPEG-4 HE AAC"},
    {'soun', 'aacl', "MPEG-4 AAC Low Delay"},
    {'soun', 'aace', "MPEG-4 AAC Enhanced Low Delay"},
    {'soun', 'aacf', "MPEG-4 AAC Enhanced Low Delay with SBR"},
    {'soun', 'aacg', "MPEG-4 AAC Enhanced Low Delay V2"},
    {'soun', 'aacp', "MPEG-4 HE AAC V2"},
    {'soun', 'aacs', "MPEG Surround"},
    {'soun', 'usac', "xHE-AAC"},
    {'soun', 'samr', "AMR Narrowband"},
    {'soun', 'sawb', "AMR Wideband"},
    {'soun', 'AUDB', "Audible"},
    {'soun', 'ilbc', "iLBC"},
    {'soun', 0x6D730011, "DVI ADPCM"},
    {'soun', 0x6D730031, "MS-GSM 6.10"},
    {'soun', 'ec-3', "Dolby Digital Plus"},
    {'soun', 'flac', "FLAC"},
    {'soun', 'opus', "Opus"},
    {'soun', 'apac', "APAC"},
};

static CFStringRef
copy_name(CMMediaType type, FourCharCode subtype, FourCharCode code)
{
    if (!code)
        return NULL;
    for (size_t i = 0; i < sizeof names / sizeof names[0]; i++)
        if (names[i].type == type && names[i].subtype == subtype)
            return CFStringCreateWithCString(NULL, names[i].name, kCFStringEncodingUTF8);
    const UInt8 characters[4] = {(UInt8)(code >> 24), (UInt8)(code >> 16), (UInt8)(code >> 8), (UInt8)code};
    return CFStringCreateWithBytes(NULL, characters, 4, kCFStringEncodingMacRoman, false);
}

CFStringRef
MTCopyLocalizedNameForMediaType(CMMediaType mediaType)
{
    return copy_name(mediaType, 0, mediaType);
}

CFStringRef
MTCopyLocalizedNameForMediaSubType(CMMediaType mediaType, FourCharCode mediaSubType)
{
    return copy_name(mediaType, mediaSubType, mediaSubType);
}
