/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * AudioToolbox's audio files, Finch's: WAVE, AIFF, AIFC, CAF and NeXT/Sun files read and
 * written (and the compressed kinds, AudioFileCompressed.c), through a path or the caller's callbacks. Files are written as Apple's
 * writes them, so the bytes match: the header, a filler chunk ("FLLR", or CAF's "free")
 * so the audio data starts at 4096, then the data, its sizes put in the header as it
 * grows and when the file is closed.
 */
#include "AudioCodecs.h"
#include "AudioFileInternal.h"

/* --- the formats each file type takes --- */

static bool
pcm(const AudioStreamBasicDescription *a)
{
    return a->mFormatID == kAudioFormatLinearPCM;
}

static bool
big_endian(const AudioStreamBasicDescription *a)
{
    return (a->mFormatFlags & kAudioFormatFlagIsBigEndian) != 0;
}

static bool
is_float(const AudioStreamBasicDescription *a)
{
    return (a->mFormatFlags & kAudioFormatFlagIsFloat) != 0;
}

/* Whether the type can hold the format (as Apple's decides for the formats Finch writes). */
static bool
type_takes(AudioFileTypeID type, const AudioStreamBasicDescription *a)
{
    bool law = a->mFormatID == kAudioFormatULaw || a->mFormatID == kAudioFormatALaw;
    if (!pcm(a) && !law)
        return compressed_type_takes(type, a);
    switch (type) {
    case kAudioFileWAVEType:
    case kAudioFileRF64Type:
        return law || (pcm(a) && !big_endian(a) && !(a->mFormatFlags & kAudioFormatFlagIsNonInterleaved) &&
                       (a->mBitsPerChannel != 8 || !(a->mFormatFlags & kAudioFormatFlagIsSignedInteger)));
    case kAudioFileAIFFType:
        return pcm(a) && !is_float(a) && (big_endian(a) || a->mBitsPerChannel <= 8) && (a->mFormatFlags & kAudioFormatFlagIsSignedInteger);
    case kAudioFileAIFCType:
        return law || (pcm(a) && !(a->mFormatFlags & kAudioFormatFlagIsNonInterleaved) &&
                       (big_endian(a) || a->mBitsPerChannel <= 8));
    case kAudioFileCAFType:
        return !(a->mFormatFlags & kAudioFormatFlagIsNonInterleaved) && (!pcm(a) || is_float(a) || a->mFormatFlags & kAudioFormatFlagIsSignedInteger);
    case kAudioFileNextType:
        return law || (pcm(a) && (big_endian(a) || a->mBitsPerChannel <= 8) && (a->mFormatFlags & kAudioFormatFlagIsSignedInteger || is_float(a)));
    }
    return false;
}

/* --- WAVE --- */

static uint32_t
wave_tag(const AudioStreamBasicDescription *a)
{
    if (a->mFormatID == kAudioFormatULaw)
        return 7;
    if (a->mFormatID == kAudioFormatALaw)
        return 6;
    return is_float(a) ? 3 : 1;
}

/* A WAVE file's channel mask has these speakers, a bit each. Core Audio's own bitmaps have Ls and
   Rs where the mask has the rear pair, which is what most layouts with four or more mean. */
static const AudioChannelLabel wave_speakers[18] = {
    kAudioChannelLabel_Left,          kAudioChannelLabel_Right,              kAudioChannelLabel_Center,
    kAudioChannelLabel_LFEScreen,     kAudioChannelLabel_RearSurroundLeft,   kAudioChannelLabel_RearSurroundRight,
    kAudioChannelLabel_LeftCenter,    kAudioChannelLabel_RightCenter,        kAudioChannelLabel_CenterSurround,
    kAudioChannelLabel_LeftSurround,  kAudioChannelLabel_RightSurround,      kAudioChannelLabel_TopCenterSurround,
    kAudioChannelLabel_VerticalHeightLeft, kAudioChannelLabel_VerticalHeightCenter, kAudioChannelLabel_VerticalHeightRight,
    kAudioChannelLabel_TopBackLeft,   kAudioChannelLabel_TopBackCenter,      kAudioChannelLabel_TopBackRight};
enum { RearPair = 0x30, SidePair = 0x600, MiddleSpeakers = 0xfc0 };

/* The layouts a mask stands for by itself. */
static const struct {
    uint32_t mask;
    AudioChannelLayoutTag tag;
} wave_layouts[] = {
    {0x4, kAudioChannelLayoutTag_Mono},          {0x3, kAudioChannelLayoutTag_Stereo},       {0x7, kAudioChannelLayoutTag_MPEG_3_0_A},
    {0x107, kAudioChannelLayoutTag_MPEG_4_0_A},  {0x607, kAudioChannelLayoutTag_MPEG_5_0_A}, {0x60f, kAudioChannelLayoutTag_MPEG_5_1_A},
    {0x103, kAudioChannelLayoutTag_ITU_2_1},     {0x603, kAudioChannelLayoutTag_ITU_2_2},    {0xb, kAudioChannelLayoutTag_DVD_4},
    {0x10b, kAudioChannelLayoutTag_DVD_5},       {0x60b, kAudioChannelLayoutTag_DVD_6},      {0xf, kAudioChannelLayoutTag_DVD_10},
    {0x10f, kAudioChannelLayoutTag_DVD_11},      {0x33, kAudioChannelLayoutTag_WAVE_4_0_B},  {0x37, kAudioChannelLayoutTag_WAVE_5_0_B},
    {0x3f, kAudioChannelLayoutTag_WAVE_5_1_B},   {0x70f, kAudioChannelLayoutTag_WAVE_6_1},   {0x63f, kAudioChannelLayoutTag_WAVE_7_1},
};

/* The mask for a layout, as Apple's decides it. */
static OSStatus
wave_mask(const AudioChannelLayout *l, UInt32 channels, uint32_t *mask)
{
    UInt32 n = 0, bitmap = 0, size = sizeof bitmap;
    AudioChannelLayoutTag tag = l->mChannelLayoutTag;
    *mask = 0;
    if (tag == kAudioChannelLayoutTag_UseChannelDescriptions) {
        if (l->mNumberChannelDescriptions != channels)
            return kAudio_ParamError;
        for (UInt32 i = 0; i < l->mNumberChannelDescriptions; i++) {
            while (n < 18 && wave_speakers[n] != l->mChannelDescriptions[i].mChannelLabel)
                n++; /* (in the mask's order) */
            if (n == 18)
                return '!fmt';
            *mask |= 1u << n++;
        }
        return noErr;
    }
    if (tag == kAudioChannelLayoutTag_UseChannelBitmap) {
        bitmap = l->mChannelBitmap;
        if ((UInt32)__builtin_popcount(bitmap) != channels)
            return kAudio_ParamError;
    } else {
        if (AudioChannelLayoutTag_GetNumberOfChannels(tag) != channels)
            return kAudio_ParamError;
        for (size_t i = 0; i < sizeof wave_layouts / sizeof *wave_layouts; i++)
            if (tag == wave_layouts[i].tag) {
                *mask = wave_layouts[i].mask;
                return noErr;
            }
        if (AudioFormatGetProperty(kAudioFormatProperty_BitmapForLayoutTag, sizeof tag, &tag, &size, &bitmap))
            return kAudioFileUnsupportedDataFormatError;
    }
    *mask = (bitmap & RearPair) && !(bitmap & MiddleSpeakers) ? (bitmap & ~(uint32_t)RearPair) | SidePair : bitmap;
    return noErr;
}

enum { DS64Size = 28 };

static void
wave_header(AudioFileID f, Buf *o)
{
    const AudioStreamBasicDescription *a = &f->format;
    bool extensible = f->layout != NULL;
    uint32_t mask = 0;
    put(o, "RIFF", 4);
    put_le32(o, 0);
    put(o, "WAVE", 4);
    if (f->type == kAudioFileRF64Type) { /* (room for the sizes, should they need 64 bits) */
        put(o, "JUNK", 4);
        put_le32(o, DS64Size);
        put_zeros(o, DS64Size);
    }
    put(o, "fmt ", 4);
    put_le32(o, extensible ? 40 : 16);
    put_le16(o, extensible ? 0xfffe : wave_tag(a));
    put_le16(o, a->mChannelsPerFrame);
    put_le32(o, (uint32_t)a->mSampleRate);
    put_le32(o, (uint32_t)(a->mSampleRate * a->mBytesPerFrame));
    put_le16(o, a->mBytesPerFrame);
    put_le16(o, a->mBitsPerChannel);
    if (extensible) {
        put_le16(o, 22);
        put_le16(o, a->mBitsPerChannel);
        wave_mask(f->layout, a->mChannelsPerFrame, &mask);
        put_le32(o, mask);
        /* (the subformat: the format tag in the GUID xxxxxxxx-0000-0010-8000-00aa00389b71) */
        put_le32(o, wave_tag(a));
        static const UInt8 guid[12] = {0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71};
        put(o, guid, 12);
    }
    /* (the filler, so the data starts at the next 4096) */
    size_t data = (o->n + 16 + FINCH_AUDIO_FILE_ALIGN - 1) / FINCH_AUDIO_FILE_ALIGN * FINCH_AUDIO_FILE_ALIGN;
    if (!f->unaligned) {
        put(o, "FLLR", 4);
        put_le32(o, (uint32_t)(data - o->n - 12));
        put_zeros(o, data - o->n - 8);
    }
    put(o, "data", 4);
    f->headerDataSizeAt = (SInt64)o->n;
    put_le32(o, 0);
    f->dataOffset = (SInt64)o->n;
}

static void
wave_sizes(AudioFileID f)
{
    Buf o = {0};
    uint64_t whole = (uint64_t)(f->dataOffset + f->dataSize - 8);
    if (f->type == kAudioFileRF64Type && whole > UINT32_MAX) {
        put(&o, "RF64", 4);
        put_le32(&o, UINT32_MAX);
        put(&o, "WAVEds64", 8);
        put_le32(&o, DS64Size);
        uint64_t sizes[3] = {whole, (uint64_t)f->dataSize, (uint64_t)f->dataSize / (f->format.mBytesPerFrame ? f->format.mBytesPerFrame : 1)};
        for (int i = 0; i < 3; i++) {
            put_le32(&o, (uint32_t)sizes[i]);
            put_le32(&o, (uint32_t)(sizes[i] >> 32));
        }
        put_le32(&o, 0);
        raw_write(f, 0, (UInt32)o.n, o.b);
        o.n = 0;
        put_le32(&o, UINT32_MAX);
        raw_write(f, f->headerDataSizeAt, 4, o.b);
        free(o.b);
        return;
    }
    put_le32(&o, (uint32_t)whole);
    raw_write(f, 4, 4, o.b);
    o.n = 0;
    put_le32(&o, (uint32_t)f->dataSize);
    raw_write(f, f->headerDataSizeAt, 4, o.b);
    free(o.b);
}

/* A WAVE channel mask as a layout, as Apple's reads it: the one it stands for, or a bitmap, or
   the channels described where a bitmap has them in another order. */
bool
layout_from_mask(AudioFileID f, uint32_t mask)
{
    UInt32 n = 0, channels = f->format.mChannelsPerFrame;
    uint32_t used = 0;
    AudioChannelLabel *labels = calloc(channels ? channels : 1, sizeof *labels);
    for (int bit = 0; bit < 18 && n < channels; bit++)
        if (mask & (1u << bit)) {
            labels[n++] = wave_speakers[bit];
            used |= 1u << bit;
        }
    if (!n) {
        free(labels);
        return !(mask >> 18);
    }
    AudioChannelLayoutTag tag = kAudioChannelLayoutTag_UseChannelDescriptions;
    for (size_t i = 0; n == channels && i < sizeof wave_layouts / sizeof *wave_layouts; i++)
        if (wave_layouts[i].mask == used)
            tag = wave_layouts[i].tag;
    if (!tag && n == channels && !(used & RearPair) && !(used & SidePair && used & 0x1c0)) /* (the side pair comes first in a bitmap) */
        tag = kAudioChannelLayoutTag_UseChannelBitmap;
    f->layoutSize = tag ? sizeof(AudioChannelLayout) : (UInt32)(offsetof(AudioChannelLayout, mChannelDescriptions) + sizeof(AudioChannelDescription) * channels);
    f->layout = calloc(1, f->layoutSize);
    f->layout->mChannelLayoutTag = tag;
    if (tag == kAudioChannelLayoutTag_UseChannelBitmap)
        f->layout->mChannelBitmap = (used & ~(uint32_t)SidePair) | (used & SidePair) >> 5;
    if (!tag) {
        f->layout->mNumberChannelDescriptions = channels;
        for (UInt32 i = 0; i < channels; i++)
            f->layout->mChannelDescriptions[i].mChannelLabel = labels[i];
    }
    free(labels);
    return true;
}

static OSStatus
wave_parse(AudioFileID f)
{
    UInt8 h[12];
    if (!read_exact(f, 0, 12, h) || (memcmp(h, "RIFF", 4) && memcmp(h, "RF64", 4)) || memcmp(h + 8, "WAVE", 4))
        return kAudioFileInvalidFileError;
    bool rf64 = !memcmp(h, "RF64", 4);
    SInt64 size = raw_size(f), at = 12, dataSize64 = -1;
    bool haveFormat = false, haveData = false;
    while (at + 8 <= size) {
        UInt8 c[8];
        if (!read_exact(f, at, 8, c))
            break;
        uint32_t len = le32(c + 4);
        if (!memcmp(c, "ds64", 4) && len >= 16) {
            UInt8 d[16];
            if (read_exact(f, at + 8, 16, d))
                dataSize64 = (SInt64)((uint64_t)le32(d + 8) | (uint64_t)le32(d + 12) << 32);
        } else if (!memcmp(c, "fmt ", 4) && len >= 16) {
            UInt8 fm[40] = {0};
            if (!read_exact(f, at + 8, len < 40 ? len : 40, fm))
                return kAudioFileInvalidFileError;
            uint32_t tag = le16(fm);
            AudioStreamBasicDescription *a = &f->format;
            memset(a, 0, sizeof *a);
            a->mChannelsPerFrame = le16(fm + 2);
            a->mSampleRate = le32(fm + 4);
            a->mBytesPerFrame = le16(fm + 12);
            a->mBitsPerChannel = le16(fm + 14);
            if (tag == 0xfffe && len >= 40) {
                tag = le32(fm + 24);
                uint32_t valid = le16(fm + 18), mask = le32(fm + 20);
                if (valid && valid < a->mBitsPerChannel) {
                    a->mFormatFlags |= kAudioFormatFlagIsAlignedHigh;
                    a->mBitsPerChannel = valid;
                }
                if (mask && !layout_from_mask(f, mask))
                    return kAudioFileUnsupportedDataFormatError;
            }
            a->mFramesPerPacket = 1;
            a->mBytesPerPacket = a->mBytesPerFrame;
            switch (tag) {
            case 1:
                a->mFormatID = kAudioFormatLinearPCM;
                a->mFormatFlags |= (a->mBitsPerChannel > 8 ? kAudioFormatFlagIsSignedInteger : 0);
                break;
            case 3:
                a->mFormatID = kAudioFormatLinearPCM;
                a->mFormatFlags |= kAudioFormatFlagIsFloat;
                break;
            case 6: a->mFormatID = kAudioFormatALaw; break;
            case 7: a->mFormatID = kAudioFormatULaw; break;
            default: return kAudioFileUnsupportedDataFormatError;
            }
            if (a->mFormatID == kAudioFormatLinearPCM && a->mBytesPerFrame == a->mChannelsPerFrame * ((a->mBitsPerChannel + 7) / 8) &&
                !(a->mFormatFlags & kAudioFormatFlagIsAlignedHigh))
                a->mFormatFlags |= kAudioFormatFlagIsPacked;
            haveFormat = true;
        } else if (!memcmp(c, "data", 4)) {
            f->dataOffset = at + 8;
            f->dataSize = rf64 && len == 0xffffffff && dataSize64 >= 0 ? dataSize64 : len;
            if (f->dataOffset + f->dataSize > size)
                f->dataSize = size - f->dataOffset;
            f->headerDataSizeAt = at + 4;
            haveData = true;
        }
        else if (!memcmp(c, "id3 ", 4) || !memcmp(c, "ID3 ", 4))
            FinchReadID3Tag(f, at + 8, len);
        else if (!memcmp(c, "LIST", 4))
            FinchReadTextChunk(f, c, at + 8, len);
        SInt64 body = !memcmp(c, "data", 4) ? f->dataSize : len; /* (which may be longer than 32 bits say) */
        at += 8 + body + (body & 1);
        if (haveData && haveFormat && at > size)
            break;
    }
    f->soundless = haveFormat && !haveData && !f->writable;
    return haveFormat && (haveData || f->soundless) ? noErr : kAudioFileInvalidFileError;
}

/* --- AIFF and AIFC --- */

static uint32_t
aifc_compression(const AudioStreamBasicDescription *a)
{
    if (a->mFormatID == kAudioFormatULaw)
        return 'ulaw';
    if (a->mFormatID == kAudioFormatALaw)
        return 'alaw';
    if (a->mFormatID == kAudioFormatAppleIMA4)
        return 'ima4';
    if (is_float(a))
        return a->mBitsPerChannel == 64 ? 'fl64' : 'fl32';
    if (a->mBitsPerChannel <= 8)
        return a->mFormatFlags & kAudioFormatFlagIsSignedInteger ? 'NONE' : 'raw ';
    if (a->mBitsPerChannel == 24 || a->mBitsPerChannel == 32)
        return a->mBitsPerChannel == 24 ? 'in24' : 'in32';
    return big_endian(a) ? 'twos' : 'sowt';
}

/* The compression's name: the format's own, up to its channels and rate. */
static CFStringRef
aifc_name(const AudioStreamBasicDescription *a)
{
    CFStringRef name = NULL;
    UInt32 size = sizeof name;
    if (a->mFormatID == kAudioFormatULaw || a->mFormatID == kAudioFormatALaw)
        return a->mFormatID == kAudioFormatULaw ? CFSTR("\u03bc-Law 2:1") : CFSTR("A-Law 2:1");
    if (AudioFormatGetProperty(kAudioFormatProperty_FormatName, sizeof *a, a, &size, &name) || !name)
        return CFSTR("");
    CFStringRef tail = CFStringCreateWithFormat(NULL, NULL, CFSTR(", %u channels"), (unsigned)a->mChannelsPerFrame);
    CFRange at = CFStringFind(name, tail, 0);
    CFRelease(tail);
    if (at.location == kCFNotFound)
        return name;
    CFStringRef cut = CFStringCreateWithSubstring(NULL, name, CFRangeMake(0, at.location));
    CFRelease(name);
    return cut;
}

/* A layout as files keep it: as long as it was given, with room for descriptions or without. */
static uint32_t
layout_bytes(AudioFileID f)
{
    return 12 + 20 * ((f->layoutSize - (uint32_t)offsetof(AudioChannelLayout, mChannelDescriptions)) / sizeof(AudioChannelDescription));
}

static void
put_layout(AudioFileID f, Buf *o)
{
    put_be32(o, f->layout->mChannelLayoutTag);
    put_be32(o, f->layout->mChannelBitmap);
    put_be32(o, f->layout->mNumberChannelDescriptions);
    for (UInt32 i = 0; i < (layout_bytes(f) - 12) / 20; i++) {
        const AudioChannelDescription *d = &f->layout->mChannelDescriptions[i];
        uint32_t at[3];
        memcpy(at, d->mCoordinates, 12);
        put_be32(o, d->mChannelLabel);
        put_be32(o, d->mChannelFlags);
        for (int k = 0; k < 3; k++)
            put_be32(o, at[k]);
    }
}

static void
parse_layout(AudioFileID f, SInt64 at, SInt64 length)
{
    UInt8 *d = length < 1 << 20 ? malloc((size_t)length) : NULL;
    if (d && !f->layout && read_exact(f, at, (UInt32)length, d)) {
        UInt32 n = be32(d + 8), room = (UInt32)(length - 12) / 20;
        if (n > room)
            n = room;
        f->layoutSize = (UInt32)(offsetof(AudioChannelLayout, mChannelDescriptions) + sizeof(AudioChannelDescription) * (n ? n : length > 12));
        f->layout = calloc(1, f->layoutSize < sizeof(AudioChannelLayout) ? sizeof(AudioChannelLayout) : f->layoutSize);
        f->layout->mChannelLayoutTag = be32(d);
        f->layout->mChannelBitmap = be32(d + 4);
        f->layout->mNumberChannelDescriptions = n;
        for (UInt32 i = 0; i < n; i++) {
            const UInt8 *p = d + 12 + 20 * i;
            f->layout->mChannelDescriptions[i].mChannelLabel = be32(p);
            f->layout->mChannelDescriptions[i].mChannelFlags = be32(p + 4);
            for (int k = 0; k < 3; k++) {
                uint32_t bits = be32(p + 8 + 4 * k);
                memcpy(&f->layout->mChannelDescriptions[i].mCoordinates[k], &bits, 4);
            }
        }
    }
    free(d);
}

static void
aiff_header(AudioFileID f, Buf *o)
{
    const AudioStreamBasicDescription *a = &f->format;
    bool aifc = f->type == kAudioFileAIFCType;
    put(o, "FORM", 4);
    put_be32(o, 0);
    put(o, aifc ? "AIFC" : "AIFF", 4);
    if (aifc) {
        put(o, "FVER", 4);
        put_be32(o, 4);
        put_be32(o, 0xA2805140);
    }
    char name[256] = {0};
    if (aifc) {
        CFStringRef n = aifc_name(a);
        CFStringGetCString(n, name, sizeof name, kCFStringEncodingUTF8);
        CFRelease(n);
    }
    size_t nameLength = strlen(name), pstring = 1 + nameLength + ((1 + nameLength) & 1);
    put(o, "COMM", 4);
    put_be32(o, (uint32_t)(18 + (aifc ? 4 + pstring : 0)));
    put_be16(o, a->mChannelsPerFrame);
    put_be32(o, 0);
    put_be16(o, a->mBitsPerChannel);
    put_extended(o, a->mSampleRate);
    if (aifc) {
        put_be32(o, aifc_compression(a));
        UInt8 len = (UInt8)nameLength;
        put(o, &len, 1);
        put(o, name, nameLength);
        if ((1 + nameLength) & 1)
            put_zeros(o, 1);
    }
    if (f->layout) {
        put(o, "CHAN", 4);
        put_be32(o, layout_bytes(f));
        put_layout(f, o);
    }
    size_t data = (o->n + 8 + 16 + FINCH_AUDIO_FILE_ALIGN - 1) / FINCH_AUDIO_FILE_ALIGN * FINCH_AUDIO_FILE_ALIGN;
    if (!f->unaligned) {
        put(o, "FLLR", 4);
        put_be32(o, (uint32_t)(data - o->n - 4 - 16));
        put_zeros(o, data - o->n - 16);
    }
    put(o, "SSND", 4);
    f->headerDataSizeAt = (SInt64)o->n;
    put_be32(o, 8);
    put_be32(o, 0);
    put_be32(o, 0);
    f->dataOffset = (SInt64)o->n;
}

static void
aiff_sizes(AudioFileID f)
{
    Buf o = {0};
    put_be32(&o, (uint32_t)(f->dataOffset + f->dataSize - 8));
    raw_write(f, 4, 4, o.b);
    o.n = 0;
    put_be32(&o, (uint32_t)(f->dataSize + 8));
    raw_write(f, f->headerDataSizeAt, 4, o.b);
    o.n = 0;
    /* (packets, for a format whose packets are several frames) */
    put_be32(&o, f->format.mBytesPerPacket ? (uint32_t)(f->dataSize / f->format.mBytesPerPacket) : 0);
    /* (COMM's frame count: after the channel count, its chunk just after FORM's, or FVER's) */
    raw_write(f, f->type == kAudioFileAIFCType ? 12 + 12 + 8 + 2 : 12 + 8 + 2, 4, o.b);
    if (f->dataSize & 1) /* (chunks are of whole words) */
        raw_write(f, f->dataOffset + f->dataSize, 1, "");
    free(o.b);
}

static OSStatus
aiff_parse(AudioFileID f)
{
    UInt8 h[12];
    if (!read_exact(f, 0, 12, h) || memcmp(h, "FORM", 4) || (memcmp(h + 8, "AIFF", 4) && memcmp(h + 8, "AIFC", 4)))
        return kAudioFileInvalidFileError;
    bool aifc = !memcmp(h + 8, "AIFC", 4);
    SInt64 size = raw_size(f), at = 12;
    bool haveFormat = false, haveData = false;
    while (at + 8 <= size) {
        UInt8 c[8];
        if (!read_exact(f, at, 8, c))
            break;
        uint32_t len = be32(c + 4);
        if (!memcmp(c, "COMM", 4) && len >= 18) {
            UInt8 cm[24] = {0};
            if (!read_exact(f, at + 8, len < 22 ? len : 22, cm))
                return kAudioFileInvalidFileError;
            AudioStreamBasicDescription *a = &f->format;
            memset(a, 0, sizeof *a);
            a->mChannelsPerFrame = be16(cm);
            a->mBitsPerChannel = be16(cm + 6);
            a->mSampleRate = get_extended(cm + 8);
            uint32_t comp = aifc && len >= 22 ? be32(cm + 18) : 'NONE';
            a->mFormatID = kAudioFormatLinearPCM;
            a->mFramesPerPacket = 1;
            UInt32 bytes = (a->mBitsPerChannel + 7) / 8;
            switch (comp) {
            case 'NONE':
            case 'twos':
                a->mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked | kAudioFormatFlagIsBigEndian;
                break;
            case 'in24':
            case 'in32':
                a->mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked | kAudioFormatFlagIsBigEndian;
                bytes = comp == 'in24' ? 3 : 4, a->mBitsPerChannel = bytes * 8;
                break;
            case 'sowt': a->mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked; break;
            case 'raw ': a->mFormatFlags = kAudioFormatFlagIsPacked | kAudioFormatFlagIsBigEndian; break;
            case 'fl32':
            case 'FL32':
                a->mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsBigEndian;
                a->mBitsPerChannel = 32, bytes = 4;
                break;
            case 'fl64':
            case 'FL64':
                a->mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsBigEndian;
                a->mBitsPerChannel = 64, bytes = 8;
                break;
            case 'ulaw':
            case 'ULAW': a->mFormatID = kAudioFormatULaw, a->mFormatFlags = 0, a->mBitsPerChannel = 8, bytes = 1; break;
            case 'alaw':
            case 'ALAW': a->mFormatID = kAudioFormatALaw, a->mFormatFlags = 0, a->mBitsPerChannel = 8, bytes = 1; break;
            case 'ima4':
                a->mFormatID = kAudioFormatAppleIMA4, a->mBitsPerChannel = 0;
                a->mFramesPerPacket = 64, bytes = 34;
                break;
            default: return kAudioFileUnsupportedDataFormatError;
            }
            a->mBytesPerPacket = bytes * a->mChannelsPerFrame;
            a->mBytesPerFrame = a->mFramesPerPacket == 1 ? a->mBytesPerPacket : 0;
            haveFormat = true;
        } else if (!memcmp(c, "CHAN", 4) && len >= 12) {
            parse_layout(f, at + 8, len);
        } else if (!memcmp(c, "SSND", 4) && len >= 8) {
            UInt8 s[8];
            if (!read_exact(f, at + 8, 8, s))
                return kAudioFileInvalidFileError;
            f->dataOffset = at + 16 + be32(s);
            f->dataSize = len - 8 - be32(s);
            if (f->dataOffset + f->dataSize > size)
                f->dataSize = size - f->dataOffset;
            f->headerDataSizeAt = at + 4;
            haveData = true;
        } else if (!memcmp(c, "ID3 ", 4)) {
            FinchReadID3Tag(f, at + 8, len);
        } else if (!memcmp(c, "NAME", 4) || !memcmp(c, "AUTH", 4) || !memcmp(c, "ANNO", 4) || !memcmp(c, "(c) ", 4)) {
            FinchReadTextChunk(f, c, at + 8, len);
        }
        at += 8 + (SInt64)len + (len & 1);
    }
    f->soundless = haveFormat && !haveData && !f->writable;
    return haveFormat && (haveData || f->soundless) ? noErr : kAudioFileInvalidFileError;
}

/* --- CAF --- */

/* Whether the file's packets are coded, but all of one size: IMA 4:1's. */
static bool
coded_alike(AudioFileID f)
{
    return f->format.mBytesPerPacket && f->format.mFramesPerPacket > 1;
}

static uint32_t
caf_flags(const AudioStreamBasicDescription *a)
{
    if (!pcm(a))
        return a->mFormatFlags;
    /* (CAF's own: float, little-endian) */
    return (is_float(a) ? 1 : 0) | (big_endian(a) ? 0 : 2);
}

static void
caf_header(AudioFileID f, Buf *o)
{
    const AudioStreamBasicDescription *a = &f->format;
    if (!a->mBytesPerPacket) {
        caf_compressed_header(f, o);
        return;
    }
    put(o, "caff", 4);
    put_be16(o, 1);
    put_be16(o, 0);
    put(o, "desc", 4);
    put_be64(o, 32);
    put_be_double(o, a->mSampleRate);
    put_be32(o, a->mFormatID);
    put_be32(o, caf_flags(a));
    put_be32(o, a->mBytesPerPacket);
    put_be32(o, a->mFramesPerPacket);
    put_be32(o, a->mChannelsPerFrame);
    put_be32(o, a->mBitsPerChannel);
    if (f->layout) {
        put(o, "chan", 4);
        put_be64(o, layout_bytes(f));
        put_layout(f, o);
    }
    if (f->cookie) {
        put(o, "kuki", 4);
        put_be64(o, (uint64_t)CFDataGetLength(f->cookie));
        put(o, CFDataGetBytePtr(f->cookie), (size_t)CFDataGetLength(f->cookie));
    }
    FinchPutInfoChunk(f, o);
    size_t data = (o->n + 12 + 16 + FINCH_AUDIO_FILE_ALIGN - 1) / FINCH_AUDIO_FILE_ALIGN * FINCH_AUDIO_FILE_ALIGN;
    if (!f->unaligned) {
        put(o, "free", 4);
        put_be64(o, (uint64_t)(data - o->n - 8 - 16));
        put_zeros(o, data - o->n - 16);
    }
    put(o, "data", 4);
    f->headerDataSizeAt = (SInt64)o->n;
    put_be64(o, UINT64_MAX); /* (up to the file's end, until there is some) */
    put_be32(o, 0);
    f->dataOffset = (SInt64)o->n;
}

static void
caf_sizes(AudioFileID f)
{
    if (!f->format.mBytesPerPacket || (coded_alike(f) && f->havePacketInfo)) {
        caf_compressed_sizes(f);
        return;
    }
    if (!f->dataSize)
        return;
    Buf o = {0};
    put_be64(&o, (uint64_t)(f->dataSize + 4));
    put_be32(&o, 1);
    raw_write(f, f->headerDataSizeAt, f->packetsWritten ? 12 : 8, o.b); /* (one edit, if it was by packets) */
    free(o.b);
}

static OSStatus
caf_parse(AudioFileID f)
{
    UInt8 h[8];
    if (!read_exact(f, 0, 8, h) || memcmp(h, "caff", 4))
        return kAudioFileInvalidFileError;
    SInt64 size = raw_size(f), at = 8;
    bool haveFormat = false, haveData = false;
    while (at + 12 <= size) {
        UInt8 c[12];
        if (!read_exact(f, at, 12, c))
            break;
        int64_t len = (int64_t)be64(c + 4);
        SInt64 body = at + 12;
        if (!memcmp(c, "desc", 4) && len >= 32) {
            UInt8 d[32];
            if (!read_exact(f, body, 32, d))
                return kAudioFileInvalidFileError;
            AudioStreamBasicDescription *a = &f->format;
            a->mSampleRate = get_be_double(d);
            a->mFormatID = be32(d + 8);
            uint32_t flags = be32(d + 12);
            a->mBytesPerPacket = be32(d + 16);
            a->mFramesPerPacket = be32(d + 20);
            a->mChannelsPerFrame = be32(d + 24);
            a->mBitsPerChannel = be32(d + 28);
            if (pcm(a)) {
                a->mFormatFlags = ((flags & 1) ? kAudioFormatFlagIsFloat : kAudioFormatFlagIsSignedInteger) | ((flags & 2) ? 0 : kAudioFormatFlagIsBigEndian);
                if (a->mBytesPerPacket == a->mChannelsPerFrame * ((a->mBitsPerChannel + 7) / 8))
                    a->mFormatFlags |= kAudioFormatFlagIsPacked;
                a->mBytesPerFrame = a->mBytesPerPacket;
            } else {
                a->mFormatFlags = flags;
                a->mBytesPerFrame = a->mFramesPerPacket == 1 ? a->mBytesPerPacket : 0;
            }
            haveFormat = true;
        } else if (!memcmp(c, "chan", 4) && len >= 12) {
            parse_layout(f, body, len);
        } else if (!memcmp(c, "kuki", 4) && len > 0) {
            UInt8 *d = malloc((size_t)len);
            if (read_exact(f, body, (UInt32)len, d))
                f->cookie = CFDataCreate(NULL, d, (CFIndex)len);
            free(d);
        } else if (!memcmp(c, "info", 4) && len > 4 && len < 1 << 20 && !f->info) {
            char *d = calloc(1, (size_t)len + 1);
            if (read_exact(f, body, (UInt32)len, d)) { /* (a count, then keys and values, each ended by a zero) */
                f->info = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
                const char *p = d + 4, *end = d + len;
                for (UInt32 n = be32((UInt8 *)d); n && p < end; n--) {
                    CFStringRef key = CFStringCreateWithCString(NULL, p, kCFStringEncodingUTF8);
                    p += strlen(p) + 1;
                    CFStringRef value = p < end ? CFStringCreateWithCString(NULL, p, kCFStringEncodingUTF8) : NULL;
                    if (value)
                        p += strlen(p) + 1;
                    if (key && value)
                        CFDictionarySetValue(f->info, key, value);
                    if (key)
                        CFRelease(key);
                    if (value)
                        CFRelease(value);
                }
            }
            free(d);
        } else if (!memcmp(c, "pakt", 4) && len >= 24) {
            UInt8 *d = malloc((size_t)len);
            if (read_exact(f, body, (UInt32)len, d)) {
                int64_t n = (int64_t)be64(d);
                if (n < 0 || n > (len - 24) * 1024)
                    n = 0;
                f->havePacketInfo = true;
                f->packetInfo.mNumberValidFrames = (SInt64)be64(d + 8);
                f->packetInfo.mPrimingFrames = (SInt32)be32(d + 16);
                f->packetInfo.mRemainderFrames = (SInt32)be32(d + 20);
                /* (each packet's size, and frames when they vary, as variable-length integers) */
                f->packets = calloc((size_t)(n ? n : 1), sizeof *f->packets);
                f->packetCount = f->packetCapacity = n;
                const UInt8 *p = d + 24, *end = d + len;
                SInt64 offset = 0;
                for (int64_t i = 0; i < n && p < end; i++) {
                    uint64_t v[2] = {0, 0};
                    for (int k = 0; k < ((f->format.mBytesPerPacket == 0 && f->format.mFramesPerPacket == 0) ? 2 : 1); k++)
                        if (k == 0 ? f->format.mBytesPerPacket == 0 : true)
                            while (p < end) {
                                v[k] = v[k] << 7 | (*p & 0x7f);
                                if (!(*p++ & 0x80))
                                    break;
                            }
                    f->packets[i].mStartOffset = offset;
                    f->packets[i].mDataByteSize = (UInt32)(f->format.mBytesPerPacket ? f->format.mBytesPerPacket : v[0]);
                    f->packets[i].mVariableFramesInPacket = (UInt32)(f->format.mFramesPerPacket ? 0 : v[f->format.mBytesPerPacket ? 0 : 1]);
                    if (f->packets[i].mDataByteSize > f->maxPacketSize)
                        f->maxPacketSize = f->packets[i].mDataByteSize;
                    offset += f->packets[i].mDataByteSize;
                }
            }
            free(d);
        } else if (!memcmp(c, "data", 4)) {
            f->dataOffset = body + 4;
            f->dataSize = len == -1 ? size - f->dataOffset : len - 4;
            f->headerDataSizeAt = at + 4;
            haveData = true;
            if (len == -1)
                break;
        }
        if (len < 0)
            break;
        at = body + len;
    }
    return haveFormat && haveData ? noErr : kAudioFileInvalidFileError;
}

/* --- NeXT/Sun --- */

static uint32_t
next_encoding(const AudioStreamBasicDescription *a)
{
    if (a->mFormatID == kAudioFormatULaw)
        return 1;
    if (a->mFormatID == kAudioFormatALaw)
        return 27;
    if (is_float(a))
        return a->mBitsPerChannel == 64 ? 7 : 6;
    switch (a->mBitsPerChannel) {
    case 8: return 2;
    case 16: return 3;
    case 24: return 4;
    default: return 5;
    }
}

static void
next_header(AudioFileID f, Buf *o)
{
    const AudioStreamBasicDescription *a = &f->format;
    put(o, ".snd", 4);
    put_be32(o, 28);
    f->headerDataSizeAt = (SInt64)o->n;
    put_be32(o, 0);
    put_be32(o, next_encoding(a));
    put_be32(o, (uint32_t)a->mSampleRate);
    put_be32(o, a->mChannelsPerFrame);
    put_be32(o, 0);
    f->dataOffset = (SInt64)o->n;
}

static void
next_sizes(AudioFileID f)
{
    Buf o = {0};
    put_be32(&o, (uint32_t)f->dataSize);
    raw_write(f, f->headerDataSizeAt, 4, o.b);
    free(o.b);
}

static OSStatus
next_parse(AudioFileID f)
{
    UInt8 h[24];
    if (!read_exact(f, 0, 24, h) || memcmp(h, ".snd", 4))
        return kAudioFileInvalidFileError;
    AudioStreamBasicDescription *a = &f->format;
    memset(a, 0, sizeof *a);
    f->dataOffset = be32(h + 4);
    uint32_t size = be32(h + 8), enc = be32(h + 12);
    a->mSampleRate = be32(h + 16);
    a->mChannelsPerFrame = be32(h + 20);
    a->mFormatID = kAudioFormatLinearPCM;
    a->mFramesPerPacket = 1;
    UInt32 bytes;
    switch (enc) {
    case 1: a->mFormatID = kAudioFormatULaw, a->mBitsPerChannel = 8, bytes = 1, a->mFormatFlags = kAudioFormatFlagIsBigEndian | kAudioFormatFlagIsPacked; break;
    case 27: a->mFormatID = kAudioFormatALaw, a->mBitsPerChannel = 8, bytes = 1, a->mFormatFlags = kAudioFormatFlagIsBigEndian | kAudioFormatFlagIsPacked; break;
    case 2: a->mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, a->mBitsPerChannel = 8, bytes = 1; break;
    case 3:
    case 4:
    case 5:
        bytes = enc - 1;
        a->mBitsPerChannel = bytes * 8;
        a->mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked | kAudioFormatFlagIsBigEndian;
        break;
    case 6:
    case 7:
        bytes = enc == 6 ? 4 : 8;
        a->mBitsPerChannel = bytes * 8;
        a->mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsBigEndian;
        break;
    default: return kAudioFileUnsupportedDataFormatError;
    }
    a->mBytesPerFrame = a->mBytesPerPacket = bytes * a->mChannelsPerFrame;
    SInt64 total = raw_size(f);
    f->dataSize = size == 0xffffffff || f->dataOffset + size > total ? total - f->dataOffset : size;
    f->headerDataSizeAt = 8;
    return noErr;
}

/* --- the handlers --- */

typedef struct {
    AudioFileTypeID type;
    OSStatus (*parse)(AudioFileID);
    void (*header)(AudioFileID, Buf *);
    void (*sizes)(AudioFileID);
} Handler;

static const Handler handlers[] = {
    {kAudioFileWAVEType, wave_parse, wave_header, wave_sizes}, {kAudioFileAIFFType, aiff_parse, aiff_header, aiff_sizes},
    {kAudioFileAIFCType, aiff_parse, aiff_header, aiff_sizes}, {kAudioFileCAFType, caf_parse, caf_header, caf_sizes},
    {kAudioFileRF64Type, wave_parse, wave_header, wave_sizes}, {kAudioFileNextType, next_parse, next_header, next_sizes},
    {kAudioFileM4AType, mpeg4_parse, mpeg4_header, mpeg4_sizes}, {kAudioFileMPEG4Type, mpeg4_parse, mpeg4_header, mpeg4_sizes},
    {kAudioFileM4BType, mpeg4_parse, mpeg4_header, mpeg4_sizes}, {kAudioFile3GPType, mpeg4_parse, mpeg4_header, mpeg4_sizes},
    {kAudioFile3GP2Type, mpeg4_parse, mpeg4_header, mpeg4_sizes}, {kAudioFileAAC_ADTSType, adts_parse, adts_header, framed_sizes},
    {kAudioFileFLACType, flac_parse, flac_header, flac_sizes}, {kAudioFileMP3Type, mpeg_parse, NULL, NULL},
    {kAudioFileMP2Type, mpeg_parse, NULL, NULL}, {kAudioFileMP1Type, mpeg_parse, NULL, NULL},
    {kFinchAudioFileOggType, ogg_parse, NULL, NULL},
};

static const Handler *
handler_for(AudioFileTypeID type)
{
    for (size_t i = 0; i < sizeof handlers / sizeof handlers[0]; i++)
        if (handlers[i].type == type)
            return &handlers[i];
    return NULL;
}

static void
update_sizes(AudioFileID f)
{
    const Handler *h = handler_for(f->type);
    if (h && h->sizes && f->writable)
        h->sizes(f);
    f->dirty = false;
}

/* --- opening and creating --- */

static AudioFileID
new_file(void)
{
    AudioFileID f = calloc(1, sizeof *f);
    f->fd = -1;
    return f;
}

static void
dispose(AudioFileID f)
{
    if (f->fd >= 0)
        close(f->fd);
    ogg_dispose(f);
    free(f->layout);
    free(f->packets);
    if (f->cookie)
        CFRelease(f->cookie);
    if (f->info)
        CFRelease(f->info);
    if (f->encoder)
        CFRelease(f->encoder);
    if (f->artwork)
        CFRelease(f->artwork);
    free(f);
}

/* Which type a file's first bytes say it is. */
static AudioFileTypeID
sniff(AudioFileID f)
{
    UInt8 h[12] = {0};
    UInt32 got = 0;
    raw_read(f, 0, 12, h, &got);
    if (got >= 12 && (!memcmp(h, "RIFF", 4) || !memcmp(h, "RF64", 4)) && !memcmp(h + 8, "WAVE", 4))
        return !memcmp(h, "RF64", 4) ? kAudioFileRF64Type : kAudioFileWAVEType;
    if (got >= 12 && !memcmp(h, "FORM", 4))
        return !memcmp(h + 8, "AIFC", 4) ? kAudioFileAIFCType : kAudioFileAIFFType;
    if (got >= 4 && !memcmp(h, "caff", 4))
        return kAudioFileCAFType;
    if (got >= 4 && !memcmp(h, ".snd", 4))
        return kAudioFileNextType;
    return compressed_sniff(f);
}

static OSStatus
open_parsed(AudioFileID f, AudioFileTypeID hint)
{
    AudioFileTypeID type = sniff(f);
    if (!type)
        return !raw_size(f) ? kAudioFileUnspecifiedError : hint && hint != kAudioFileWAVEType && hint != kAudioFileCAFType ? kAudioFileInvalidFileError
                                                                                                                          : kAudioFileUnsupportedFileTypeError;
    f->type = type == kAudioFileRF64Type ? kAudioFileWAVEType : type;
    const Handler *h = handler_for(f->type);
    OSStatus e = h->parse(f);
    if (type == kAudioFileRF64Type)
        f->type = kAudioFileRF64Type;
    return e;
}

static OSStatus
start_writing(AudioFileID f, AudioFileTypeID type, const AudioStreamBasicDescription *format)
{
    const Handler *h = handler_for(type);
    if (!h || !h->header)
        return kAudioFileUnsupportedFileTypeError;
    if (!format || !type_takes(type, format))
        return kAudioFileUnsupportedDataFormatError;
    f->type = type;
    f->format = *format;
    if (!pcm(format) && !format->mFramesPerPacket) {
        UInt32 size = sizeof f->format;
        AudioFormatGetProperty(kAudioFormatProperty_FormatInfo, 0, NULL, &size, &f->format);
    }
    f->writable = f->creating = true;
    raw_truncate(f, 0);
    Buf o = {0};
    h->header(f, &o);
    OSStatus e = raw_write(f, 0, (UInt32)o.n, o.b);
    free(o.b);
    f->dataSize = 0;
    if (!e)
        update_sizes(f);
    return e;
}

/* Rewrites the header (after a layout or cookie is set before any data). */
static OSStatus
rewrite_header(AudioFileID f)
{
    const Handler *h = handler_for(f->type);
    if (!h || !h->header || f->dataSize)
        return kAudioFileOperationNotSupportedError;
    Buf o = {0};
    h->header(f, &o);
    raw_truncate(f, 0);
    OSStatus e = raw_write(f, 0, (UInt32)o.n, o.b);
    free(o.b);
    update_sizes(f);
    return e;
}

static int
open_path(CFURLRef url, int flags)
{
    char path[PATH_MAX];
    if (!url || !CFURLGetFileSystemRepresentation(url, true, (UInt8 *)path, sizeof path))
        return -1;
    return open(path, flags | O_CLOEXEC, 0644);
}

OSStatus
AudioFileCreateWithURL(CFURLRef inFileRef, AudioFileTypeID inFileType, const AudioStreamBasicDescription *inFormat, AudioFileFlags inFlags,
                       AudioFileID *outAudioFile)
{
    if (!inFileRef || !inFormat || !outAudioFile)
        return kAudio_ParamError;
    *outAudioFile = NULL;
    if (!handler_for(inFileType))
        return kAudioFileUnsupportedFileTypeError;
    if (!type_takes(inFileType, inFormat))
        return kAudioFileUnsupportedDataFormatError;
    int fd = open_path(inFileRef, O_RDWR | O_CREAT | ((inFlags & kAudioFileFlags_EraseFile) ? O_TRUNC : O_EXCL));
    if (fd < 0)
        return errno == EEXIST ? kAudioFilePermissionsError : kAudioFilePermissionsError;
    AudioFileID f = new_file();
    f->fd = fd;
    f->unaligned = inFlags & kAudioFileFlags_DontPageAlignAudioData;
    OSStatus e = start_writing(f, inFileType, inFormat);
    if (e) {
        dispose(f);
        return e;
    }
    *outAudioFile = f;
    return noErr;
}

OSStatus
AudioFileCreate(const FSRef *inParentRef, CFStringRef inFileName, AudioFileTypeID inFileType,
    const AudioStreamBasicDescription *inFormat, AudioFileFlags inFlags, FSRef *outNewFileRef,
    AudioFileID *outAudioFile)
{
    if (!inParentRef || !inFileName || !inFormat || !outNewFileRef || !outAudioFile)
        return kAudio_ParamError;
    *outAudioFile = NULL;
    CFURLRef parent = CFURLCreateFromFSRef(NULL, inParentRef);
    if (!parent)
        return kAudioFileInvalidFileError;
    CFURLRef file = CFURLCreateCopyAppendingPathComponent(NULL, parent, inFileName, false);
    CFRelease(parent);
    if (!file)
        return kAudioFileInvalidFileError;
    OSStatus status = AudioFileCreateWithURL(file, inFileType, inFormat, inFlags, outAudioFile);
    if (!status && !CFURLGetFSRef(file, outNewFileRef)) {
        AudioFileClose(*outAudioFile);
        *outAudioFile = NULL;
        status = kAudioFileInvalidFileError;
    }
    CFRelease(file);
    return status;
}

OSStatus
AudioFileOpenURL(CFURLRef inFileRef, AudioFilePermissions inPermissions, AudioFileTypeID inFileTypeHint, AudioFileID *outAudioFile)
{
    if (!inFileRef || !outAudioFile)
        return kAudio_ParamError;
    *outAudioFile = NULL;
    int flags = inPermissions == kAudioFileReadPermission ? O_RDONLY : inPermissions == kAudioFileWritePermission ? O_RDWR : O_RDWR;
    int fd = open_path(inFileRef, flags);
    if (fd < 0)
        return errno == ENOENT ? kAudioFileUnspecifiedError : kAudioFilePermissionsError;
    AudioFileID f = new_file();
    f->fd = fd;
    f->writable = inPermissions != kAudioFileReadPermission;
    OSStatus e = open_parsed(f, inFileTypeHint);
    if (e) {
        dispose(f);
        return e;
    }
    *outAudioFile = f;
    return noErr;
}

OSStatus
AudioFileInitialize(const FSRef *inFileRef, AudioFileTypeID inFileType,
    const AudioStreamBasicDescription *inFormat, AudioFileFlags inFlags, AudioFileID *outAudioFile)
{
    if (!inFileRef || !inFormat || !outAudioFile)
        return kAudio_ParamError;
    *outAudioFile = NULL;
    CFURLRef url = CFURLCreateFromFSRef(NULL, inFileRef);
    if (!url)
        return kAudioFileInvalidFileError;
    OSStatus status = AudioFileCreateWithURL(url, inFileType, inFormat,
        inFlags | kAudioFileFlags_EraseFile, outAudioFile);
    CFRelease(url);
    return status;
}

OSStatus
AudioFileOpen(const FSRef *inFileRef, AudioFilePermissions inPermissions, AudioFileTypeID inFileTypeHint,
    AudioFileID *outAudioFile)
{
    if (!inFileRef || !outAudioFile)
        return kAudio_ParamError;
    *outAudioFile = NULL;
    CFURLRef url = CFURLCreateFromFSRef(NULL, inFileRef);
    if (!url)
        return kAudioFileInvalidFileError;
    OSStatus status = AudioFileOpenURL(url, inPermissions, inFileTypeHint, outAudioFile);
    CFRelease(url);
    return status;
}

OSStatus
AudioFileInitializeWithCallbacks(void *inClientData, AudioFile_ReadProc inReadFunc, AudioFile_WriteProc inWriteFunc,
                                 AudioFile_GetSizeProc inGetSizeFunc, AudioFile_SetSizeProc inSetSizeFunc, AudioFileTypeID inFileType,
                                 const AudioStreamBasicDescription *inFormat, AudioFileFlags inFlags, AudioFileID *outAudioFile)
{
    if (!inReadFunc || !inWriteFunc || !inGetSizeFunc || !inSetSizeFunc || !outAudioFile)
        return kAudio_ParamError;
    AudioFileID f = new_file();
    f->client = inClientData, f->read = inReadFunc, f->write = inWriteFunc, f->getSize = inGetSizeFunc, f->setSize = inSetSizeFunc;
    OSStatus e = start_writing(f, inFileType, inFormat);
    if (e) {
        dispose(f);
        *outAudioFile = NULL;
        return e;
    }
    *outAudioFile = f;
    return noErr;
}

OSStatus
AudioFileOpenWithCallbacks(void *inClientData, AudioFile_ReadProc inReadFunc, AudioFile_WriteProc inWriteFunc, AudioFile_GetSizeProc inGetSizeFunc,
                           AudioFile_SetSizeProc inSetSizeFunc, AudioFileTypeID inFileTypeHint, AudioFileID *outAudioFile)
{
    if (!inReadFunc || !inGetSizeFunc || !outAudioFile)
        return kAudio_ParamError;
    AudioFileID f = new_file();
    f->client = inClientData, f->read = inReadFunc, f->write = inWriteFunc, f->getSize = inGetSizeFunc, f->setSize = inSetSizeFunc;
    f->writable = inWriteFunc != NULL;
    OSStatus e = open_parsed(f, inFileTypeHint);
    if (e) {
        dispose(f);
        *outAudioFile = NULL;
        return e;
    }
    *outAudioFile = f;
    return noErr;
}

struct OpaqueAudioFileStreamID {
    void *client;
    AudioFileStream_PropertyListenerProc propertyListener;
    AudioFileStream_PacketsProc packetsListener;
    AudioFileTypeID typeHint;
    CFMutableDataRef bytes;
    AudioFileID file;
    SInt64 deliveredBytes;
    SInt64 deliveredPackets; /* (of formats whose packets vary) */
    bool notified, finished, unreadable;
};

static OSStatus
stream_read(void *client, SInt64 position, UInt32 request, void *buffer, UInt32 *actual)
{
    struct OpaqueAudioFileStreamID *stream = client;
    if (!stream || !actual || position < 0)
        return kAudio_ParamError;
    CFIndex length = CFDataGetLength(stream->bytes);
    *actual = 0;
    if (position >= length)
        return noErr;
    UInt32 count = (UInt32)fmin((double)request, (double)(length - position));
    memcpy(buffer, CFDataGetBytePtr(stream->bytes) + position, count);
    *actual = count;
    return noErr;
}

bool
is_partial(AudioFileID f)
{
    return f->read == stream_read && !((struct OpaqueAudioFileStreamID *)f->client)->finished;
}

/* Whether an MPEG-4 file has its audio before the tables that tell its packets. */
static bool
stream_audio_first(struct OpaqueAudioFileStreamID *stream)
{
    const UInt8 *p = CFDataGetBytePtr(stream->bytes);
    size_t n = (size_t)CFDataGetLength(stream->bytes), at = 0;
    if (n < 8 || memcmp(p + 4, "ftyp", 4))
        return false;
    while (at + 8 <= n) {
        uint32_t size = be32(p + at);
        if (!memcmp(p + at + 4, "moov", 4))
            return false;
        if (!memcmp(p + at + 4, "mdat", 4))
            return true;
        if (size < 8)
            return false;
        at += size;
    }
    return false;
}

static SInt64
stream_size(void *client)
{
    struct OpaqueAudioFileStreamID *stream = client;
    return stream ? CFDataGetLength(stream->bytes) : 0;
}

static OSStatus
stream_parse_open(struct OpaqueAudioFileStreamID *stream, bool flush)
{
    if (stream->file)
        return noErr;
    if (stream_audio_first(stream)) {
        stream->unreadable = true;
        return kAudioFileStreamError_NotOptimized;
    }
    if (!flush && CFDataGetLength(stream->bytes) < 12)
        return kAudioFileStreamError_DataUnavailable;
    AudioFileID file = NULL;
    OSStatus status = AudioFileOpenWithCallbacks(stream, stream_read, NULL, stream_size, NULL,
        stream->typeHint, &file);
    if (!status && file->soundless) { /* (its sound is still to come) */
        AudioFileClose(file);
        status = kAudioFileInvalidFileError;
    }
    if (!status) {
        stream->file = file;
        return noErr;
    }
    if (status == kAudioFileUnsupportedFileTypeError)
        return kAudioFileStreamError_UnsupportedFileType;
    if (status == kAudioFileUnsupportedDataFormatError)
        return kAudioFileStreamError_UnsupportedDataFormat;
    if (status == kAudioFileInvalidFileError || status == kAudioFileUnspecifiedError)
        return flush ? kAudioFileStreamError_InvalidFile : kAudioFileStreamError_DataUnavailable;
    return status;
}

static void
stream_notify_property(struct OpaqueAudioFileStreamID *stream, AudioFileStreamPropertyID property)
{
    if (stream->propertyListener) {
        AudioFileStreamPropertyFlags flags = kAudioFileStreamPropertyFlag_PropertyIsCached;
        stream->propertyListener(stream->client, stream, property, &flags);
    }
}

/* An Ogg file's packets, those that end in the same page together. */
static OSStatus
stream_deliver_ogg(struct OpaqueAudioFileStreamID *stream, SInt64 size)
{
    AudioFileID f = stream->file;
    ogg_scan(f, size);
    for (UInt32 n; (n = ogg_packets_together(f, stream->deliveredPackets)); stream->deliveredPackets += n) {
        const AudioStreamPacketDescription *p = f->packets + stream->deliveredPackets;
        SInt64 start = p[0].mStartOffset;
        UInt32 bytes = (UInt32)(p[n - 1].mStartOffset + p[n - 1].mDataByteSize - start), got = 0;
        AudioStreamPacketDescription *described = malloc(n * sizeof *described);
        UInt8 *data = malloc(bytes ? bytes : 1);
        OSStatus e = described && data ? ogg_read(f, start, bytes, data, &got) : kAudio_MemFullError;
        for (UInt32 i = 0; !e && i < n; i++) {
            described[i] = p[i];
            described[i].mStartOffset -= start;
        }
        if (!e)
            stream->packetsListener(stream->client, bytes, n, data, described);
        free(described);
        free(data);
        if (e)
            return e;
    }
    return noErr;
}

/* The packets that have come whole, those next to one another together. */
static OSStatus
stream_deliver_varying(struct OpaqueAudioFileStreamID *stream)
{
    AudioFileID f = stream->file;
    SInt64 size = CFDataGetLength(stream->bytes);
    if (f->ogg)
        return stream_deliver_ogg(stream, size);
    if (f->framed || f->type == kAudioFileFLACType)
        scan_packets(f, size, stream->finished);
    while (stream->deliveredPackets < f->packetCount) {
        const AudioStreamPacketDescription *p = f->packets + stream->deliveredPackets;
        AudioStreamPacketDescription described[64];
        UInt32 n = 0;
        SInt64 start = p[0].mStartOffset - f->headerSize, end = start; /* (from a framed packet's header) */
        for (; n < 64 && stream->deliveredPackets + n < f->packetCount; n++) {
            if ((n && !f->framed && p[n].mStartOffset != end) || f->dataOffset + p[n].mStartOffset + p[n].mDataByteSize > size)
                break;
            end = p[n].mStartOffset + p[n].mDataByteSize;
            described[n] = p[n];
            described[n].mStartOffset -= start;
        }
        if (!n)
            break;
        stream->deliveredPackets += n;
        stream->packetsListener(stream->client, (UInt32)(end - start), n, CFDataGetBytePtr(stream->bytes) + f->dataOffset + start, described);
    }
    return noErr;
}

static OSStatus
stream_deliver_packets(struct OpaqueAudioFileStreamID *stream)
{
    if (!stream->file || !stream->packetsListener)
        return noErr;
    if (!stream->file->format.mBytesPerPacket)
        return stream_deliver_varying(stream);
    SInt64 offset = 0;
    UInt32 size = sizeof(offset);
    OSStatus status = AudioFileGetProperty(stream->file, kAudioFilePropertyDataOffset, &size, &offset);
    if (status)
        return status;
    AudioStreamBasicDescription format = {0};
    size = sizeof(format);
    status = AudioFileGetProperty(stream->file, kAudioFilePropertyDataFormat, &size, &format);
    if (status)
        return status;
    if (format.mBytesPerPacket == 0 || offset < 0)
        return noErr;
    SInt64 available = (SInt64)CFDataGetLength(stream->bytes) - offset;
    if (available <= stream->deliveredBytes)
        return noErr;
    UInt64 packetCount = (UInt64)(available / format.mBytesPerPacket);
    UInt64 deliveredPackets = (UInt64)(stream->deliveredBytes / format.mBytesPerPacket);
    if (packetCount <= deliveredPackets)
        return noErr;
    UInt64 packetStart = deliveredPackets * format.mBytesPerPacket;
    UInt64 byteCount = (packetCount - deliveredPackets) * format.mBytesPerPacket;
    if (byteCount > UINT32_MAX)
        byteCount = UINT32_MAX - (UINT32_MAX % format.mBytesPerPacket);
    if (!byteCount)
        return noErr;
    const UInt8 *data = CFDataGetBytePtr(stream->bytes) + offset + packetStart;
    stream->packetsListener(stream->client, (UInt32)byteCount,
        (UInt32)(byteCount / format.mBytesPerPacket), data, NULL);
    stream->deliveredBytes = (SInt64)(packetStart + byteCount);
    return noErr;
}

OSStatus
AudioFileStreamOpen(void *client, AudioFileStream_PropertyListenerProc propertyListener,
    AudioFileStream_PacketsProc packetsListener, AudioFileTypeID fileTypeHint,
    AudioFileStreamID *out)
{
    if (!out)
        return kAudio_ParamError;
    *out = NULL;
    struct OpaqueAudioFileStreamID *stream = calloc(1, sizeof(*stream));
    if (!stream)
        return kAudioFileStreamError_UnspecifiedError;
    stream->bytes = CFDataCreateMutable(NULL, 0);
    if (!stream->bytes) {
        free(stream);
        return kAudioFileStreamError_UnspecifiedError;
    }
    stream->client = client;
    stream->propertyListener = propertyListener;
    stream->packetsListener = packetsListener;
    stream->typeHint = fileTypeHint;
    *out = stream;
    return noErr;
}

OSStatus
AudioFileStreamParseBytes(AudioFileStreamID stream, UInt32 byteSize, const void *data,
    AudioFileStreamParseFlags flags)
{
    if (!stream || (byteSize && !data) || (!byteSize && data) ||
        (flags & ~kAudioFileStreamParseFlag_Discontinuity))
        return kAudio_ParamError;
    if (stream->finished)
        return kAudioFileStreamError_IllegalOperation;
    if (flags & kAudioFileStreamParseFlag_Discontinuity) {
        /* (packets that have headers can be found again from anywhere) */
        if (!stream->file || !stream->file->framed)
            return kAudioFileStreamError_DiscontinuityCantRecover;
        stream->file->scanned = CFDataGetLength(stream->bytes);
    }
    if (!byteSize)
        stream->finished = true;
    else
        CFDataAppendBytes(stream->bytes, data, byteSize);
    if (stream->unreadable)
        return noErr;
    OSStatus status = stream_parse_open(stream, stream->finished);
    if (status == kAudioFileStreamError_DataUnavailable || (status == kAudioFileStreamError_UnsupportedFileType && !stream->finished &&
                                                             CFDataGetLength(stream->bytes) < 8192))
        return noErr; /* (more may tell) */
    if (status)
        return status;
    if (!stream->notified) {
        static const AudioFileStreamPropertyID properties[] = {
            kAudioFileStreamProperty_ReadyToProducePackets,
            kAudioFileStreamProperty_FileFormat,
            kAudioFileStreamProperty_DataFormat,
            kAudioFileStreamProperty_AudioDataByteCount,
            kAudioFileStreamProperty_MaximumPacketSize,
            kAudioFileStreamProperty_DataOffset
        };
        static const AudioFileStreamPropertyID adts[] = {'ffmt', 'mgic', 'flst', 'dfmt', 'doff', 'redy', 0}, mpeg[] = {'pnfo', 'ffmt', 'dfmt', 'doff', 'redy', 0},
            mpeg4[] = {'ffmt', 'dfmt', 'mgic', 'flst', 'bcnt', 'pcnt', 'psze', 'doff', 'pnfo', 'redy', 0},
            caf[] = {'ffmt', 'dfmt', 'mgic', 'cmap', 'pnfo', 'psze', 'bcnt', 'doff', 'redy', 0}, flac[] = {'ffmt', 'dfmt', 'pcnt', 'mgic', 'doff', 'cmap', 'psze', 'redy', 0},
            ogg[] = {'ffmt', 'dfmt', 'mgic', 'flst', 'cmap', 'doff', 'redy', 0}, oggFLAC[] = {'ffmt', 'dfmt', 'mgic', 'flst', 'cmap', 'doff', 'pcnt', 'pnfo', 'redy', 0};
        AudioFileTypeID type = stream->file->type;
        if (!stream->file->format.mBytesPerPacket) {
            const AudioFileStreamPropertyID *list = type == kAudioFileAAC_ADTSType ? adts : is_mpeg4_type(type) ? mpeg4 : type == kAudioFileCAFType ? caf
                                                    : type == kAudioFileFLACType ? flac
                                                    : stream->file->ogg ? (stream->file->format.mFramesPerPacket ? oggFLAC : ogg) : stream->file->havePacketInfo ? mpeg : mpeg + 1;
            for (; *list; list++)
                if (*list != 'flst' || stream->file->format.mFormatID == kAudioFormatMPEG4AAC || stream->file->ogg)
                    stream_notify_property(stream, *list);
        } else {
            for (size_t i = 0; i < sizeof(properties) / sizeof(properties[0]); i++)
                stream_notify_property(stream, properties[i]);
        }
        stream->notified = true;
    }
    return stream_deliver_packets(stream);
}

static OSStatus
stream_map_property(AudioFileStreamPropertyID property, AudioFilePropertyID *mapped)
{
    switch (property) {
    case kAudioFileStreamProperty_FileFormat: *mapped = kAudioFilePropertyFileFormat; return noErr;
    case kAudioFileStreamProperty_DataFormat: *mapped = kAudioFilePropertyDataFormat; return noErr;
    case kAudioFileStreamProperty_MagicCookieData: *mapped = kAudioFilePropertyMagicCookieData; return noErr;
    case kAudioFileStreamProperty_AudioDataByteCount: *mapped = kAudioFilePropertyAudioDataByteCount; return noErr;
    case kAudioFileStreamProperty_AudioDataPacketCount: *mapped = kAudioFilePropertyAudioDataPacketCount; return noErr;
    case kAudioFileStreamProperty_MaximumPacketSize: *mapped = kAudioFilePropertyMaximumPacketSize; return noErr;
    case kAudioFileStreamProperty_DataOffset: *mapped = kAudioFilePropertyDataOffset; return noErr;
    case kAudioFileStreamProperty_ChannelLayout: *mapped = kAudioFilePropertyChannelLayout; return noErr;
    case kAudioFileStreamProperty_PacketSizeUpperBound: *mapped = kAudioFilePropertyPacketSizeUpperBound; return noErr;
    case kAudioFileStreamProperty_BitRate: *mapped = kAudioFilePropertyBitRate; return noErr;
    case kAudioFileStreamProperty_FormatList: *mapped = kAudioFilePropertyFormatList; return noErr;
    case kAudioFileStreamProperty_PacketTableInfo: *mapped = kAudioFilePropertyPacketTableInfo; return noErr;
    default: return kAudioFileStreamError_UnsupportedProperty;
    }
}

/* What only the whole of a file of framed packets would tell. */
static bool
stream_unknown(struct OpaqueAudioFileStreamID *stream, AudioFileStreamPropertyID property)
{
    AudioFileID f = stream->file;
    bool flac = f->type == kAudioFileFLACType || (f->ogg && f->format.mFramesPerPacket);
    if (f->ogg && !flac && property == kAudioFileStreamProperty_PacketTableInfo)
        return true;
    return (f->framed || flac || f->ogg) && (property == kAudioFileStreamProperty_AudioDataByteCount ||
                                              (property == kAudioFileStreamProperty_AudioDataPacketCount && !flac));
}

OSStatus
AudioFileStreamGetPropertyInfo(AudioFileStreamID stream, AudioFileStreamPropertyID property,
    UInt32 *outSize, Boolean *outWritable)
{
    if (!stream)
        return kAudio_ParamError;
    if (property == kAudioFileStreamProperty_ReadyToProducePackets) {
        if (outSize) *outSize = sizeof(UInt32);
        if (outWritable) *outWritable = false;
        return noErr;
    }
    if (!stream->file)
        return kAudioFileStreamError_DataUnavailable;
    AudioFilePropertyID mapped = 0;
    OSStatus status = stream_map_property(property, &mapped);
    if (!status && stream_unknown(stream, property))
        status = kAudioFileStreamError_ValueUnknown;
    if (status)
        return status;
    UInt32 writable = 0;
    status = AudioFileGetPropertyInfo(stream->file, mapped, outSize, outWritable ? &writable : NULL);
    if (outWritable)
        *outWritable = writable != 0;
    return status;
}

OSStatus
AudioFileStreamGetProperty(AudioFileStreamID stream, AudioFileStreamPropertyID property,
    UInt32 *ioSize, void *outData)
{
    if (!stream || !ioSize)
        return kAudio_ParamError;
    if (property == kAudioFileStreamProperty_ReadyToProducePackets) {
        if (!outData || *ioSize < sizeof(UInt32)) {
            *ioSize = sizeof(UInt32);
            return kAudioFileStreamError_BadPropertySize;
        }
        *(UInt32 *)outData = stream->file ? 1 : 0;
        *ioSize = sizeof(UInt32);
        return noErr;
    }
    if (!stream->file)
        return kAudioFileStreamError_DataUnavailable;
    AudioFilePropertyID mapped = 0;
    OSStatus status = stream_map_property(property, &mapped);
    if (!status && stream_unknown(stream, property))
        status = kAudioFileStreamError_ValueUnknown;
    return status ? status : AudioFileGetProperty(stream->file, mapped, ioSize, outData);
}

OSStatus
AudioFileStreamSetProperty(AudioFileStreamID stream, AudioFileStreamPropertyID property,
    UInt32 size, const void *data)
{
    if (!stream || (size && !data))
        return kAudio_ParamError;
    return kAudioFileStreamError_IllegalOperation;
}

OSStatus
AudioFileStreamSeek(AudioFileStreamID stream, SInt64 packetOffset, SInt64 *outByteOffset,
    AudioFileStreamSeekFlags *ioFlags)
{
    if (!stream || !outByteOffset || !ioFlags || packetOffset < 0)
        return kAudio_ParamError;
    if (!stream->file)
        return kAudioFileStreamError_DataUnavailable;
    AudioStreamBasicDescription format = {0};
    UInt32 size = sizeof(format);
    OSStatus status = AudioFileGetProperty(stream->file, kAudioFilePropertyDataFormat, &size, &format);
    if (status)
        return status;
    if (!format.mBytesPerPacket) {
        AudioFileID f = stream->file;
        if (!f->packetCount)
            return kAudioFileStreamError_InvalidPacketOffset;
        SInt64 end = packet_byte(f, f->packetCount);
        if (f->ogg) { /* (only guessed, by how big packets are) */
            *ioFlags = kAudioFileStreamSeekFlag_OffsetIsEstimated;
            *outByteOffset = (SInt64)((Float64)end / (Float64)f->packetCount * (Float64)packetOffset);
            return noErr;
        }
        *ioFlags = packetOffset < f->packetCount ? 0 : kAudioFileStreamSeekFlag_OffsetIsEstimated;
        *outByteOffset = packetOffset < f->packetCount ? f->packets[packetOffset].mStartOffset - f->headerSize
                                                      : end + (packetOffset - f->packetCount) * end / f->packetCount;
        return noErr;
    }
    UInt64 offset = (UInt64)packetOffset * format.mBytesPerPacket;
    if (offset > INT64_MAX)
        return kAudioFileStreamError_InvalidPacketOffset;
    *outByteOffset = (SInt64)offset;
    *ioFlags = 0;
    return noErr;
}

OSStatus
AudioFileStreamClose(AudioFileStreamID stream)
{
    if (!stream)
        return kAudio_ParamError;
    if (stream->file)
        AudioFileClose(stream->file);
    CFRelease(stream->bytes);
    free(stream);
    return noErr;
}

OSStatus
AudioFileClose(AudioFileID inAudioFile)
{
    if (!inAudioFile)
        return kAudio_ParamError;
    if (inAudioFile->writable && inAudioFile->dirty)
        update_sizes(inAudioFile);
    dispose(inAudioFile);
    return noErr;
}

OSStatus
AudioFileOptimize(AudioFileID inAudioFile)
{
    if (!inAudioFile)
        return kAudio_ParamError;
    if (inAudioFile->writable)
        update_sizes(inAudioFile);
    return noErr;
}

/* --- data --- */

OSStatus
AudioFileReadBytes(AudioFileID inAudioFile, Boolean inUseCache, SInt64 inStartingByte, UInt32 *ioNumBytes, void *outBuffer)
{
    if (!inAudioFile || !ioNumBytes || !outBuffer)
        return kAudio_ParamError;
    if (inStartingByte < 0)
        return kAudioFileInvalidPacketOffsetError;
    if (inStartingByte >= inAudioFile->dataSize) {
        *ioNumBytes = 0;
        return kAudioFileEndOfFileError;
    }
    UInt32 want = *ioNumBytes;
    if ((SInt64)want > inAudioFile->dataSize - inStartingByte)
        want = (UInt32)(inAudioFile->dataSize - inStartingByte);
    UInt32 asked = *ioNumBytes, got = 0;
    OSStatus e = inAudioFile->ogg ? ogg_read(inAudioFile, inStartingByte, want, outBuffer, &got)
                                  : raw_read(inAudioFile, inAudioFile->dataOffset + inStartingByte, want, outBuffer, &got);
    *ioNumBytes = got;
    if (e)
        return e;
    return got < asked ? kAudioFileEndOfFileError : noErr;
}

OSStatus
AudioFileWriteBytes(AudioFileID inAudioFile, Boolean inUseCache, SInt64 inStartingByte, UInt32 *ioNumBytes, const void *inBuffer)
{
    if (!inAudioFile || !ioNumBytes || !inBuffer)
        return kAudio_ParamError;
    if (!inAudioFile->writable)
        return kAudioFilePermissionsError;
    if (inStartingByte < 0) /* (past the end leaves a gap) */
        return kAudioFileInvalidPacketOffsetError;
    OSStatus e = raw_write(inAudioFile, inAudioFile->dataOffset + inStartingByte, *ioNumBytes, inBuffer);
    if (e) {
        *ioNumBytes = 0;
        return e;
    }
    if (inStartingByte + *ioNumBytes > inAudioFile->dataSize)
        inAudioFile->dataSize = inStartingByte + *ioNumBytes;
    /* (the header's sizes are put in when the file is closed or optimized, as Apple's are) */
    inAudioFile->dirty = true;
    return noErr;
}

static UInt32
constant_packet_size(AudioFileID f)
{
    return f->format.mBytesPerPacket;
}

static SInt64
packet_count(AudioFileID f)
{
    UInt32 b = constant_packet_size(f);
    return b ? f->dataSize / b : f->packetCount;
}

OSStatus
AudioFileReadPacketData(AudioFileID inAudioFile, Boolean inUseCache, UInt32 *ioNumBytes, AudioStreamPacketDescription *outPacketDescriptions,
                        SInt64 inStartingPacket, UInt32 *ioNumPackets, void *outBuffer)
{
    if (!inAudioFile || !ioNumPackets || !ioNumBytes)
        return kAudio_ParamError;
    AudioFileID f = inAudioFile;
    SInt64 total = packet_count(f);
    if (inStartingPacket < 0)
        return kAudioFileInvalidPacketOffsetError;
    if (inStartingPacket >= total) {
        *ioNumPackets = 0, *ioNumBytes = 0;
        return noErr;
    }
    UInt32 want = *ioNumPackets;
    if (inStartingPacket + want > total)
        want = (UInt32)(total - inStartingPacket);
    UInt32 b = constant_packet_size(f);
    SInt64 start;
    UInt32 bytes = 0, n = 0;
    if (!b) {
        *ioNumPackets = want;
        return read_varying_packets(f, inStartingPacket, ioNumPackets, ioNumBytes, outPacketDescriptions, outBuffer);
    }
    n = *ioNumBytes / b < want ? *ioNumBytes / b : want;
    start = inStartingPacket * b;
    bytes = n * b;
    if (outBuffer && bytes) {
        UInt32 got = bytes;
        OSStatus e = AudioFileReadBytes(f, inUseCache, start, &got, outBuffer);
        if (e && e != kAudioFileEndOfFileError)
            return e;
    }
    *ioNumPackets = n, *ioNumBytes = bytes;
    return noErr;
}

/* Where packets whose sizes vary are in the file, for AVFoundation; the caller frees them. NULL when all are of one size.
   (An Ogg file's packets needn't be in one piece: theirs are places among the bytes AudioFileReadBytes gives.) */
AudioStreamPacketDescription *FinchAudioFileCopyPackets(AudioFileID f, SInt64 *count);

AudioStreamPacketDescription *
FinchAudioFileCopyPackets(AudioFileID f, SInt64 *count)
{
    *count = f ? packet_count(f) : 0;
    if (!f || f->format.mBytesPerPacket || !f->packetCount)
        return NULL;
    AudioStreamPacketDescription *all = malloc((size_t)f->packetCount * sizeof *all);
    if (!all)
        return NULL;
    for (SInt64 i = 0; i < f->packetCount; i++) {
        all[i] = f->packets[i];
        if (!f->ogg)
            all[i].mStartOffset += f->dataOffset;
    }
    return all;
}

OSStatus
AudioFileReadPackets(AudioFileID inAudioFile, Boolean inUseCache, UInt32 *outNumBytes, AudioStreamPacketDescription *outPacketDescriptions,
                     SInt64 inStartingPacket, UInt32 *ioNumPackets, void *outBuffer)
{
    if (!inAudioFile || !ioNumPackets)
        return kAudio_ParamError;
    /* (the caller's buffer is taken to hold the packets asked for, at their largest) */
    UInt32 b = constant_packet_size(inAudioFile);
    UInt32 room = (b ? b : (inAudioFile->maxPacketSize ? inAudioFile->maxPacketSize : 1) + inAudioFile->headerSize) * *ioNumPackets;
    OSStatus e = AudioFileReadPacketData(inAudioFile, inUseCache, &room, outPacketDescriptions, inStartingPacket, ioNumPackets, outBuffer);
    if (outNumBytes)
        *outNumBytes = room;
    return e;
}

OSStatus
AudioFileWritePackets(AudioFileID inAudioFile, Boolean inUseCache, UInt32 inNumBytes, const AudioStreamPacketDescription *inPacketDescriptions,
                      SInt64 inStartingPacket, UInt32 *ioNumPackets, const void *inBuffer)
{
    if (!inAudioFile || !ioNumPackets || !inBuffer)
        return kAudio_ParamError;
    AudioFileID f = inAudioFile;
    UInt32 b = constant_packet_size(f);
    if (!b)
        return write_varying_packets(f, inNumBytes, inPacketDescriptions, inStartingPacket, ioNumPackets, inBuffer);
    UInt32 bytes = *ioNumPackets * b;
    if (bytes > inNumBytes)
        bytes = inNumBytes / b * b;
    f->packetsWritten = true;
    OSStatus e = AudioFileWriteBytes(f, inUseCache, inStartingPacket * b, &bytes, inBuffer);
    *ioNumPackets = e ? 0 : bytes / b;
    return e;
}

/* --- user data (not kept in the files Finch writes yet) --- */

OSStatus
AudioFileCountUserData(AudioFileID inAudioFile, UInt32 inUserDataID, UInt32 *outNumberItems)
{
    if (!inAudioFile || !outNumberItems)
        return kAudio_ParamError;
    *outNumberItems = 0;
    return noErr;
}

OSStatus
AudioFileGetUserDataSize(AudioFileID inAudioFile, UInt32 inUserDataID, UInt32 inIndex, UInt32 *outUserDataSize)
{
    return inAudioFile ? kAudioFileInvalidChunkError : kAudio_ParamError;
}

OSStatus
AudioFileGetUserDataSize64(AudioFileID inAudioFile, UInt32 inUserDataID, UInt32 inIndex, UInt64 *outUserDataSize)
{
    return inAudioFile ? kAudioFileInvalidChunkError : kAudio_ParamError;
}

OSStatus
AudioFileGetUserData(AudioFileID inAudioFile, UInt32 inUserDataID, UInt32 inIndex, UInt32 *ioUserDataSize, void *outUserData)
{
    return inAudioFile ? kAudioFileInvalidChunkError : kAudio_ParamError;
}

OSStatus
AudioFileGetUserDataAtOffset(AudioFileID inAudioFile, UInt32 inUserDataID, UInt32 inIndex, SInt64 inOffset, UInt32 *ioUserDataSize, void *outUserData)
{
    return inAudioFile ? kAudioFileInvalidChunkError : kAudio_ParamError;
}

OSStatus
AudioFileSetUserData(AudioFileID inAudioFile, UInt32 inUserDataID, UInt32 inIndex, UInt32 inUserDataSize, const void *inUserData)
{
    return inAudioFile ? kAudioFileOperationNotSupportedError : kAudio_ParamError;
}

OSStatus
AudioFileRemoveUserData(AudioFileID inAudioFile, UInt32 inUserDataID, UInt32 inIndex)
{
    return inAudioFile ? kAudioFileInvalidChunkError : kAudio_ParamError;
}

/* --- properties --- */

static OSStatus
give(void *out, UInt32 *size, const void *value, UInt32 valueSize)
{
    if (out) {
        if (*size < valueSize)
            return kAudioFileBadPropertySizeError;
        memcpy(out, value, valueSize);
    }
    *size = valueSize;
    return noErr;
}

/* How many decimals, of three, a duration needs: Apple's leaves zeros at the end off. */
static int
decimals(Float64 seconds)
{
    long long thousandths = llround(seconds * 1000);
    return thousandths % 10 ? 3 : thousandths % 100 ? 2 : thousandths % 1000 ? 1 : 0;
}

static OSStatus
property(AudioFileID f, AudioFilePropertyID p, UInt32 *size, void *out, UInt32 *writable)
{
    if (writable)
        *writable = 0;
    switch (p) {
    case kAudioFilePropertyFileFormat:
        return give(out, size, &f->type, sizeof f->type);
    case kAudioFilePropertyDataFormat:
        if (writable)
            *writable = (f->writable && !f->dataSize) || f->ogg; /* (so macOS says) */
        return give(out, size, &f->format, sizeof f->format);
    case kAudioFilePropertyAudioDataByteCount: {
        if (writable)
            *writable = f->ogg != NULL;
        UInt64 v = (UInt64)f->dataSize;
        return give(out, size, &v, sizeof v);
    }
    case kAudioFilePropertyAudioDataPacketCount: {
        if (writable)
            *writable = f->ogg != NULL;
        UInt64 v = (UInt64)packet_count(f);
        if ((f->type == kAudioFileFLACType || f->ogg) && f->format.mFramesPerPacket && is_partial(f)) /* (the stream's start says) */
            v = ((UInt64)f->packetInfo.mNumberValidFrames + f->format.mFramesPerPacket - 1) / f->format.mFramesPerPacket;
        return give(out, size, &v, sizeof v);
    }
    case kAudioFilePropertyMaximumPacketSize:
    case kAudioFilePropertyPacketSizeUpperBound: {
        UInt32 v = f->format.mBytesPerPacket ? f->format.mBytesPerPacket : f->maxPacketSize;
        if (p == kAudioFilePropertyPacketSizeUpperBound && f->packetUpperBound)
            v = f->packetUpperBound;
        return give(out, size, &v, sizeof v);
    }
    case kAudioFilePropertyDataOffset: {
        SInt64 v = f->ogg && is_partial(f) ? ogg_first_page(f) : f->dataOffset;
        return give(out, size, &v, sizeof v);
    }
    case kAudioFilePropertyIsOptimized: {
        UInt32 v = 1;
        return give(out, size, &v, sizeof v);
    }
    case kAudioFilePropertyDeferSizeUpdates: {
        UInt32 v = f->deferSizes;
        if (writable)
            *writable = 1;
        return give(out, size, &v, sizeof v);
    }
    case kAudioFilePropertyMagicCookieData:
        if (writable)
            *writable = f->writable && f->type == kAudioFileCAFType;
        if (!f->cookie)
            return kAudioFileUnsupportedPropertyError;
        return give(out, size, CFDataGetBytePtr(f->cookie), (UInt32)CFDataGetLength(f->cookie));
    case kAudioFilePropertyChannelLayout:
        if (writable)
            *writable = f->writable && f->type != kAudioFileNextType;
        if (!f->layout && !out)
            *size = 0;
        if (!f->layout) /* (what Apple's answers for a file without one) */
            return !out ? kAudioFileBadPropertySizeError : f->type == kAudioFileNextType ? kAudioFileUnsupportedPropertyError : kAudioFileInvalidChunkError;
        return give(out, size, f->layout, f->layoutSize);
    case kAudioFilePropertyPacketTableInfo:
        if (f->type == kAudioFileCAFType && f->format.mBytesPerPacket && !f->havePacketInfo) {
            AudioFilePacketTableInfo all = {packet_count(f) * f->format.mFramesPerPacket, 0, 0};
            return give(out, size, &all, sizeof all);
        }
        if ((f->format.mBytesPerPacket && f->type != kAudioFileCAFType) || f->type == kAudioFileAAC_ADTSType)
            return kAudioFileUnsupportedPropertyError;
        if (f->framed && !f->havePacketInfo)
            return kAudioFileInvalidChunkError;
        return give(out, size, &f->packetInfo, sizeof f->packetInfo);
    case kAudioFilePropertyEstimatedDuration: {
        Float64 frames = f->format.mBytesPerPacket ? (Float64)(f->dataSize / f->format.mBytesPerPacket) * f->format.mFramesPerPacket
                                                   : (Float64)total_frames(f);
        if (f->havePacketInfo && !f->framed)
            frames = (Float64)f->packetInfo.mNumberValidFrames;
        Float64 v = f->ogg ? ogg_duration(f) : f->format.mSampleRate > 0 ? frames / f->format.mSampleRate : 0;
        return give(out, size, &v, sizeof v);
    }
    case kAudioFilePropertyBitRate: {
        UInt32 v = f->format.mFramesPerPacket ? (UInt32)(f->format.mSampleRate * f->format.mBytesPerPacket * 8 / f->format.mFramesPerPacket) : 0;
        SInt64 frames = f->format.mBytesPerPacket ? 0 : f->packetCount * f->format.mFramesPerPacket;
        if (frames > 0)
            v = f->bitRate ? f->bitRate : (UInt32)((Float64)f->dataSize * 8 * f->format.mSampleRate / (Float64)frames);
        if (f->ogg)
            v = ogg_duration(f) > 0 ? (UInt32)((Float64)f->dataSize * 8 / ogg_duration(f)) : 0;
        return give(out, size, &v, sizeof v);
    }
    case kAudioFilePropertySourceBitDepth: {
        SInt32 v = (SInt32)f->format.mBitsPerChannel;
        if (is_float(&f->format))
            v = -v;
        if (f->ogg && !out) { /* (macOS tells its size, but has none) */
            *size = sizeof v;
            return noErr;
        }
        if (f->framed || f->ogg || (coded_alike(f) && f->type == kAudioFileAIFCType))
            return kAudioFileUnsupportedPropertyError;
        if (f->format.mFormatID == kAudioFormatAppleLossless || f->format.mFormatID == kAudioFormatFLAC) {
            static const SInt32 depths[5] = {0, 16, 20, 24, 32};
            v = f->format.mFormatFlags < 5 ? depths[f->format.mFormatFlags] : 0;
        }
        return give(out, size, &v, sizeof v);
    }
    case kAudioFilePropertyFormatList: {
        AudioFormatListItem all[3];
        UInt32 count = f->format.mFormatID == kAudioFormatMPEG4AAC && f->cookie
                           ? FinchAACListFormats(CFDataGetBytePtr(f->cookie), (UInt32)CFDataGetLength(f->cookie), all) : 0;
        if (count) {
            /* (room for more than there are is asked for, as by Apple's) */
            if (!out) {
                *size = 6 * sizeof *all;
                return noErr;
            }
            return give(out, size, all, count * (UInt32)sizeof *all);
        }
        AudioFormatListItem item = {f->format, f->layout ? f->layout->mChannelLayoutTag
                                               : coded_alike(f) ? (kAudioChannelLayoutTag_Unknown | f->format.mChannelsPerFrame)
                                               : f->format.mChannelsPerFrame == 1 ? kAudioChannelLayoutTag_Mono
                                               : f->format.mChannelsPerFrame == 2 ? kAudioChannelLayoutTag_Stereo
                                                                                  : (kAudioChannelLayoutTag_Unknown | f->format.mChannelsPerFrame)};
        return give(out, size, &item, sizeof item);
    }
    case kAudioFilePropertyInfoDictionary: {
        if (writable)
            *writable = f->type == kAudioFileCAFType;
        if (!out) {
            *size = sizeof(CFDictionaryRef);
            return noErr;
        }
        if (*size < sizeof(CFDictionaryRef))
            return kAudioFileBadPropertySizeError;
        CFMutableDictionaryRef d = f->info ? CFDictionaryCreateMutableCopy(NULL, 0, f->info)
                                           : CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        Float64 seconds = 0;
        UInt32 s = sizeof seconds;
        property(f, kAudioFilePropertyEstimatedDuration, &s, &seconds, NULL);
        CFStringRef dur = CFStringCreateWithFormat(NULL, NULL, CFSTR("%.*f"), decimals(seconds), seconds);
        CFDictionarySetValue(d, CFSTR(kAFInfoDictionary_ApproximateDurationInSeconds), dur);
        CFRelease(dur);
        if (f->encoder)
            CFDictionarySetValue(d, CFSTR(kAFInfoDictionary_SourceEncoder), f->encoder);
        *(CFDictionaryRef *)out = d;
        *size = sizeof(CFDictionaryRef);
        return noErr;
    }
    case kAudioFilePropertyID3Tag: {
        if (f->type != kAudioFileMP3Type)
            return kAudioFileUnsupportedPropertyError;
        if (!out) {
            *size = f->tagSize;
            return noErr;
        }
        if (!f->tagSize)
            return kAudioFileUnspecifiedError;
        if (*size < f->tagSize)
            return kAudioFileBadPropertySizeError;
        *size = f->tagSize;
        return read_exact(f, f->tagOffset, f->tagSize, out) ? noErr : kAudioFileUnspecifiedError;
    }
    case kAudioFilePropertyID3TagOffset:
        if (f->type != kAudioFileMP3Type && f->type != kAudioFileFLACType && f->type != kAudioFileWAVEType && f->type != kAudioFileAIFFType && f->type != kAudioFileAIFCType)
            return kAudioFileUnsupportedPropertyError;
        if (out && f->type != kAudioFileMP3Type && !f->tagged)
            return kAudioFileUnsupportedPropertyError;
        return give(out, size, &f->tagOffset, sizeof f->tagOffset);
    case kAudioFilePropertyAlbumArtwork:
        if (!is_mpeg4_type(f->type) && f->type != kAudioFileFLACType)
            return kAudioFileUnsupportedPropertyError;
        if (out && *size < sizeof f->artwork)
            return kAudioFileBadPropertySizeError;
        if (out && !f->artwork && f->type != kAudioFileFLACType)
            return kAudioFileInvalidChunkError;
        if (out && f->artwork)
            CFRetain(f->artwork);
        return give(out, size, &f->artwork, sizeof f->artwork);
    case kAudioFilePropertyDataFormatName: {
        if (!out) {
            *size = sizeof(CFStringRef);
            return noErr;
        }
        CFStringRef n = NULL;
        UInt32 s = sizeof n;
        OSStatus e = AudioFormatGetProperty(kAudioFormatProperty_FormatName, sizeof f->format, &f->format, &s, &n);
        if (e)
            return e;
        *(CFStringRef *)out = n;
        *size = sizeof n;
        return noErr;
    }
    case kAudioFilePropertyChunkIDs: {
        UInt32 ids[4], n = 0;
        switch (f->type) {
        case kAudioFileWAVEType: ids[n++] = 'fmt ', ids[n++] = 'data'; break;
        case kAudioFileAIFFType:
        case kAudioFileAIFCType: ids[n++] = 'COMM', ids[n++] = 'SSND'; break;
        case kAudioFileCAFType:
            if (!f->format.mBytesPerPacket) {
                static const UInt32 all[6] = {'chan', 'data', 'desc', 'free', 'kuki', 'pakt'};
                return give(out, size, all, sizeof all);
            }
            ids[n++] = 'desc', ids[n++] = 'data';
            break;
        default: return kAudioFileUnsupportedPropertyError;
        }
        return give(out, size, ids, n * 4);
    }
    }
    return kAudioFileUnsupportedPropertyError;
}

OSStatus
AudioFileGetPropertyInfo(AudioFileID inAudioFile, AudioFilePropertyID inPropertyID, UInt32 *outDataSize, UInt32 *isWritable)
{
    if (!inAudioFile)
        return kAudio_ParamError;
    UInt32 size = 0;
    OSStatus e = property(inAudioFile, inPropertyID, &size, NULL, isWritable);
    if (outDataSize)
        *outDataSize = size;
    return e;
}

OSStatus
AudioFileGetProperty(AudioFileID inAudioFile, AudioFilePropertyID inPropertyID, UInt32 *ioDataSize, void *outPropertyData)
{
    if (!inAudioFile || !ioDataSize || !outPropertyData)
        return kAudio_ParamError;
    switch (inPropertyID) {
    case kAudioFilePropertyPacketToFrame:
    case kAudioFilePropertyFrameToPacket:
    case kAudioFilePropertyPacketToByte:
    case kAudioFilePropertyByteToPacket: {
        UInt32 fpp = inAudioFile->format.mFramesPerPacket ? inAudioFile->format.mFramesPerPacket : 1, bpp = inAudioFile->format.mBytesPerPacket;
        if (inPropertyID == kAudioFilePropertyPacketToFrame || inPropertyID == kAudioFilePropertyFrameToPacket) {
            if (*ioDataSize < sizeof(AudioFramePacketTranslation))
                return kAudioFileBadPropertySizeError;
            AudioFramePacketTranslation *t = outPropertyData;
            if (inAudioFile->ogg && !inAudioFile->format.mFramesPerPacket) { /* (each packet's own) */
                SInt64 start = 0;
                if (inPropertyID == kAudioFilePropertyPacketToFrame) {
                    if (t->mPacket > inAudioFile->packetCount)
                        return kAudioFileEndOfFileError;
                    t->mFrame = varying_frame(inAudioFile, t->mPacket);
                } else if (varying_packet(inAudioFile, t->mFrame, &t->mPacket, &start)) {
                    t->mFrameOffsetInPacket = (UInt32)(t->mFrame - start);
                } else {
                    return kAudioFileInvalidPacketOffsetError;
                }
                return noErr;
            }
            if (inPropertyID == kAudioFilePropertyPacketToFrame)
                t->mFrame = t->mPacket * fpp;
            else {
                t->mPacket = t->mFrame / fpp;
                t->mFrameOffsetInPacket = (UInt32)(t->mFrame % fpp);
            }
            return noErr;
        }
        if (*ioDataSize < sizeof(AudioBytePacketTranslation))
            return kAudioFileBadPropertySizeError;
        AudioBytePacketTranslation *t = outPropertyData;
        if (!bpp) {
            /* (an MPEG-4 file's packets are found through its tables, not by where they are) */
            if (is_mpeg4_type(inAudioFile->type))
                return kAudioFileInvalidPacketOffsetError;
            t->mFlags = 0;
            if (inPropertyID == kAudioFilePropertyPacketToByte) {
                if (t->mPacket < 0 || t->mPacket > inAudioFile->packetCount)
                    return kAudioFileInvalidPacketOffsetError;
                t->mByte = packet_byte(inAudioFile, t->mPacket) + t->mByteOffsetInPacket;
                return noErr;
            }
            if (t->mByte < 0 || !inAudioFile->packetCount)
                return kAudioFileInvalidPacketOffsetError;
            SInt64 low = 0, high = inAudioFile->packetCount;
            while (low + 1 < high) {
                SInt64 middle = (low + high) / 2;
                if (packet_byte(inAudioFile, middle) <= t->mByte)
                    low = middle;
                else
                    high = middle;
            }
            t->mPacket = low;
            t->mByteOffsetInPacket = (UInt32)(t->mByte > packet_byte(inAudioFile, low) ? t->mByte - packet_byte(inAudioFile, low) : 0);
            return noErr;
        }
        if (inPropertyID == kAudioFilePropertyPacketToByte) {
            t->mByte = t->mPacket * bpp;
            t->mFlags = 0;
        } else {
            t->mPacket = t->mByte / bpp;
            t->mByteOffsetInPacket = (UInt32)(t->mByte % bpp);
            t->mFlags = 0;
        }
        return noErr;
    }
    }
    return property(inAudioFile, inPropertyID, ioDataSize, outPropertyData, NULL);
}

OSStatus
AudioFileSetProperty(AudioFileID inAudioFile, AudioFilePropertyID inPropertyID, UInt32 inDataSize, const void *inPropertyData)
{
    if (!inAudioFile || !inPropertyData)
        return kAudio_ParamError;
    AudioFileID f = inAudioFile;
    switch (inPropertyID) {
    case kAudioFilePropertyDeferSizeUpdates:
        if (inDataSize < 4)
            return kAudioFileBadPropertySizeError;
        f->deferSizes = *(const UInt32 *)inPropertyData != 0;
        if (!f->deferSizes && f->dirty)
            update_sizes(f);
        return noErr;
    case kAudioFilePropertyChannelLayout: {
        if (!f->writable)
            return kAudioFilePermissionsError;
        if (inDataSize < offsetof(AudioChannelLayout, mChannelDescriptions))
            return f->type == kAudioFileWAVEType || f->type == kAudioFileRF64Type ? '!spc' : kAudioFileBadPropertySizeError;
        if (f->type == kAudioFileNextType)
            return kAudioFileUnsupportedPropertyError;
        if (f->type == kAudioFileWAVEType || f->type == kAudioFileRF64Type) {
            uint32_t mask;
            OSStatus e = wave_mask(inPropertyData, f->format.mChannelsPerFrame, &mask);
            if (e)
                return e;
        }
        free(f->layout);
        f->layout = malloc(inDataSize < sizeof(AudioChannelLayout) ? sizeof(AudioChannelLayout) : inDataSize);
        memset(f->layout, 0, sizeof(AudioChannelLayout));
        memcpy(f->layout, inPropertyData, inDataSize);
        f->layoutSize = inDataSize;
        if (!f->format.mBytesPerPacket) {
            f->dirty = true;
            return noErr;
        }
        return f->dataSize ? noErr : rewrite_header(f);
    }
    case kAudioFilePropertyMagicCookieData:
        if (!f->writable)
            return kAudioFilePermissionsError;
        if (f->cookie)
            CFRelease(f->cookie);
        f->cookie = CFDataCreate(NULL, inPropertyData, inDataSize);
        if (!f->format.mBytesPerPacket) {
            f->dirty = true; /* (written with the packet table, at the end) */
            return noErr;
        }
        return f->dataSize ? noErr : rewrite_header(f);
    case kAudioFilePropertyInfoDictionary:
    case kAudioFilePropertyAlbumArtwork: {
        const bool info = inPropertyID == kAudioFilePropertyInfoDictionary;
        if (!is_mpeg4_type(f->type) && (f->type != kAudioFileCAFType || !info))
            return kAudioFileUnsupportedPropertyError;
        if (inDataSize < sizeof(CFTypeRef))
            return kAudioFileBadPropertySizeError;
        CFTypeRef given = *(const CFTypeRef *)inPropertyData;
        if (!given || CFGetTypeID(given) != (info ? CFDictionaryGetTypeID() : CFDataGetTypeID()))
            return kAudio_ParamError;
        if (!f->writable)
            return kAudioFilePermissionsError;
        if (f->type != kAudioFileCAFType && !f->creating)
            return kAudioFileOperationNotSupportedError;
        if (info) {
            if (f->info)
                CFRelease(f->info);
            f->info = CFDictionaryCreateMutableCopy(NULL, 0, given);
        } else {
            if (f->artwork)
                CFRelease(f->artwork);
            f->artwork = CFDataCreateCopy(NULL, given);
        }
        if (f->creating && !f->format.mBytesPerPacket) {
            f->dirty = true; /* (written at the end) */
            return noErr;
        }
        return f->dataSize || !f->creating ? FinchRewriteInfoChunk(f) : rewrite_header(f);
    }
    case kAudioFilePropertyPacketTableInfo:
        if ((f->format.mBytesPerPacket && !(coded_alike(f) && f->type == kAudioFileCAFType)) || f->framed)
            return kAudioFileUnsupportedPropertyError;
        if (!f->writable)
            return kAudioFilePermissionsError;
        if (inDataSize < sizeof f->packetInfo)
            return kAudioFileBadPropertySizeError;
        memcpy(&f->packetInfo, inPropertyData, sizeof f->packetInfo);
        f->havePacketInfo = f->dirty = true;
        return noErr;
    case kAudioFilePropertyDataFormat:
        if (!f->writable || f->dataSize)
            return kAudioFileOperationNotSupportedError;
        if (inDataSize < sizeof(AudioStreamBasicDescription))
            return kAudioFileBadPropertySizeError;
        if (!type_takes(f->type, inPropertyData))
            return kAudioFileUnsupportedDataFormatError;
        f->format = *(const AudioStreamBasicDescription *)inPropertyData;
        return rewrite_header(f);
    }
    return kAudioFileUnsupportedPropertyError;
}

struct FileTypeInfo {
    AudioFileTypeID type;
    const char *name;
    const char *const *extensions;
    size_t extensionCount;
    const char *types[3], *mimes[9]; /* uniform types and MIME types */
    OSType codes[6];                 /* the classic Mac's file types */
};

static const char *const wave_extensions[] = {"wav"};
static const char *const aiff_extensions[] = {"aiff", "aif"};
static const char *const aifc_extensions[] = {"aifc", "aiff", "aif"};
static const char *const caf_extensions[] = {"caf", "caff"};
static const char *const next_extensions[] = {"snd", "au"};

static const char *const m4a_extensions[] = {"m4a", "m4r"};
static const char *const m4b_extensions[] = {"m4b"};
static const char *const mp4_extensions[] = {"mp4", "mpg4"};
static const char *const gpp_extensions[] = {"3gp", "3gpp"};
static const char *const gpp2_extensions[] = {"3g2", "3gp2"};
static const char *const adts_extensions[] = {"aac", "adts"};
static const char *const flac_extensions[] = {"flac"};
static const char *const ogg_extensions[] = {"opus", "ogg", "oga"};
static const char *const mp1_extensions[] = {"mp1", "mpeg", "mpa", "m1a", "m2a"};
static const char *const mp2_extensions[] = {"mp2", "mpeg", "mpa", "m1a", "m2a"};
static const char *const mp3_extensions[] = {"mp3", "mpeg", "mpa", "m1a", "m2a"};

static const struct FileTypeInfo file_types[] = {
    {kAudioFileM4AType, "Apple MPEG-4 Audio", m4a_extensions, 2,
     {"public.mpeg-4-audio", "com.apple.m4a-audio", "com.apple.mpeg-4-ringtone"},
     {"audio/x-m4a", "audio/x-m4r"},
     {'M4A '}},
    {kAudioFileM4BType, "Apple MPEG-4 AudioBooks", m4b_extensions, 1,
     {"public.mpeg-4-audiobooks"},
     {"audio/x-m4b"},
     {'M4B '}},
    {kAudioFileMPEG4Type, "MPEG-4 Audio", mp4_extensions, 2,
     {"public.mpeg-4"},
     {"audio/mp4"},
     {'mpg4'}},
    {kAudioFile3GPType, "3GP Audio", gpp_extensions, 2,
     {"public.3gpp"},
     {"audio/3gpp"},
     {'3gpp'}},
    {kAudioFile3GP2Type, "3GPP-2 Audio", gpp2_extensions, 2,
     {"public.3gpp2"},
     {"audio/3gpp2"},
     {'3gp2'}},
    {kAudioFileAAC_ADTSType, "AAC ADTS", adts_extensions, 2,
     {"public.aac-audio"},
     {"audio/aac", "audio/x-aac"},
     {'aac '}},
    {kAudioFileFLACType, "FLAC", flac_extensions, 1,
     {"org.xiph.flac"},
     {"audio/flac"},
     {'flac'}},
    {kFinchAudioFileOggType, "Ogg", ogg_extensions, 3,
     {"org.xiph.ogg-audio"},
     {"audio/ogg"},
     {'OggA', 'OggS'}},
    {kAudioFileMP1Type, "MPEG Layer 1", mp1_extensions, 5,
     {"public.mp1"},
     {"audio/mpeg", "audio/x-mpeg", "audio/mpg", "audio/x-mpg", "audio/mpa"},
     {'Mp1 ', 'MPG1'}},
    {kAudioFileMP2Type, "MPEG Layer 2", mp2_extensions, 5,
     {"public.mp2"},
     {"audio/mpeg", "audio/x-mpeg", "audio/mpg", "audio/x-mpg", "audio/mpa"},
     {'Mp2 ', 'MPG2'}},
    {kAudioFileMP3Type, "MPEG Layer 3", mp3_extensions, 5,
     {"public.mp3"},
     {"audio/mp3", "audio/x-mp3", "audio/x-mpeg3", "audio/x-mpeg", "audio/mpeg", "audio/mpeg3", "audio/mpg", "audio/x-mpg", "audio/mpa"},
     {'Mp3 ', 'MPG3', 'mp3!', 'MP3!', 'mpg3', 'MP3 '}},
    {kAudioFileAIFFType, "AIFF", aiff_extensions, sizeof aiff_extensions / sizeof aiff_extensions[0],
     {"public.aiff-audio"},
     {"audio/aiff", "audio/x-aiff"},
     {'AIFF'}},
    {kAudioFileAIFCType, "AIFC", aifc_extensions, sizeof aifc_extensions / sizeof aifc_extensions[0],
     {"public.aifc-audio"},
     {"audio/aiff", "audio/x-aiff"},
     {'AIFC'}},
    {kAudioFileWAVEType, "WAVE", wave_extensions, sizeof wave_extensions / sizeof wave_extensions[0],
     {"com.microsoft.waveform-audio"},
     {"audio/wav", "audio/wave", "audio/x-wav", "audio/vnd.wave"},
     {'WAVE', '.WAV', 'RIFF'}},
    {kAudioFileCAFType, "CAF", caf_extensions, sizeof caf_extensions / sizeof caf_extensions[0],
     {"com.apple.coreaudio-format"},
     {"audio/x-caf"},
     {0}},
    {kAudioFileNextType, "NeXT/Sun", next_extensions, sizeof next_extensions / sizeof next_extensions[0],
     {"public.au-audio", "public.ulaw-audio"},
     {"audio/basic", "audio/au", "audio/snd"},
     {'NxTs', 'NeXT', 'NxTS'}},
};

static const AudioFileTypeID supported_file_types[] = {
    kAudioFileWAVEType, kAudioFileAIFFType, kAudioFileAIFCType, kAudioFileCAFType, kAudioFileNextType, kAudioFile3GP2Type,
    kAudioFile3GPType, kAudioFileAAC_ADTSType, kAudioFileFLACType, kAudioFileM4AType, kAudioFileM4BType, kAudioFileMPEG4Type,
    kAudioFileMP1Type, kAudioFileMP2Type, kAudioFileMP3Type, kFinchAudioFileOggType
};
enum { ReadOnlyTypes = 4 }; /* (the last ones) */

static const struct FileTypeInfo *
file_type_info(AudioFileTypeID type)
{
    for (size_t i = 0; i < sizeof file_types / sizeof file_types[0]; i++)
        if (file_types[i].type == type)
            return &file_types[i];
    return NULL;
}

static OSStatus
global_type_specifier(UInt32 specifierSize, const void *specifier, AudioFileTypeID *type)
{
    if (!specifier || specifierSize != sizeof(*type))
        return kAudio_ParamError;
    memcpy(type, specifier, sizeof(*type));
    return file_type_info(*type) ? noErr : kAudioFileUnsupportedFileTypeError;
}

enum { Extensions, UniformTypes, MIMETypes };

/* The names of one kind a type of file goes by; the count. */
static size_t
type_names(const struct FileTypeInfo *info, int kind, const char *const **names)
{
    size_t n = 0, most = kind == UniformTypes ? sizeof info->types / sizeof *info->types : sizeof info->mimes / sizeof *info->mimes;
    *names = kind == Extensions ? info->extensions : kind == UniformTypes ? info->types : info->mimes;
    if (kind == Extensions)
        return info->extensionCount;
    while (n < most && (*names)[n])
        n++;
    return n;
}

/* The names of one kind, of a type or of all of them. */
static CFArrayRef
copy_names(const struct FileTypeInfo *info, int kind)
{
    CFMutableArrayRef all = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    for (size_t t = 0; t < sizeof file_types / sizeof file_types[0]; t++) {
        const char *const *names;
        if (info && info != &file_types[t])
            continue;
        size_t n = type_names(&file_types[t], kind, &names);
        for (size_t i = 0; i < n; i++) {
            CFStringRef name = CFStringCreateWithCString(NULL, names[i], kCFStringEncodingUTF8);
            if (!CFArrayContainsValue(all, CFRangeMake(0, CFArrayGetCount(all)), name))
                CFArrayAppendValue(all, name);
            CFRelease(name);
        }
    }
    return all;
}

/* The formats a type of file holds, among those there is something here to do with. */
static UInt32
type_formats(AudioFileTypeID type, UInt32 ids[24])
{
    static const UInt32 usual[] = {kAudioFormatLinearPCM, kAudioFormatULaw, kAudioFormatALaw, kAudioFormatAppleIMA4};
    static const UInt32 sorted[] = {kAudioFormatMPEGLayer1, kAudioFormatMPEGLayer2, kAudioFormatMPEGLayer3, kAudioFormatMPEG4AAC,
        kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2, kAudioFormatAppleLossless, kAudioFormatALaw, kAudioFormatFLAC,
        kAudioFormatAppleIMA4, kAudioFormatLinearPCM, kAudioFormatOpus, kAudioFormatULaw, kFinchAudioFormatVorbis};
    bool plain = type == kAudioFileWAVEType || type == kAudioFileAIFFType || type == kAudioFileAIFCType || type == kAudioFileNextType;
    UInt32 n = 0;
    if (type == kFinchAudioFileOggType) {
        ids[0] = kAudioFormatOpus, ids[1] = kAudioFormatFLAC, ids[2] = kFinchAudioFormatVorbis;
        return 3;
    }
    for (size_t i = 0; i < (plain ? sizeof usual : sizeof sorted) / 4; i++) {
        UInt32 id = plain ? usual[i] : sorted[i];
        AudioStreamBasicDescription a = {.mFormatID = id};
        bool law = id == kAudioFormatULaw || id == kAudioFormatALaw, holds;
        if (type == kAudioFileMP1Type || type == kAudioFileMP2Type || type == kAudioFileMP3Type)
            holds = id == (type == kAudioFileMP1Type ? kAudioFormatMPEGLayer1 : type == kAudioFileMP2Type ? kAudioFormatMPEGLayer2 : kAudioFormatMPEGLayer3);
        else if (type == kAudioFileCAFType)
            holds = true;
        else if (id == kAudioFormatLinearPCM || law)
            holds = plain && (!law || type != kAudioFileAIFFType);
        else
            holds = compressed_type_takes(type, &a);
        if (holds)
            ids[n++] = id;
    }
    return n;
}

/* The descriptions of a format in a type of file, what may vary left at 0. */
static UInt32
type_descriptions(AudioFileTypeID type, UInt32 id, AudioStreamBasicDescription list[16])
{
    enum { Big = kAudioFormatFlagIsBigEndian, Whole = kAudioFormatFlagIsSignedInteger, Real = kAudioFormatFlagIsFloat, Packed = kAudioFormatFlagIsPacked };
    UInt32 ids[24], count = type_formats(type, ids), n = 0;
    bool held = false, framed = type == kAudioFileAAC_ADTSType;
    for (UInt32 i = 0; i < count; i++)
        held |= ids[i] == id;
    if (!held)
        return 0;
    if (id != kAudioFormatLinearPCM) {
        AudioStreamBasicDescription a = {.mFormatID = id};
        if ((id == kAudioFormatULaw || id == kAudioFormatALaw) && type != kAudioFileCAFType)
            a.mFramesPerPacket = 1, a.mBitsPerChannel = 8;
        else if (id == kAudioFormatAppleIMA4 && type != kAudioFileCAFType)
            a.mFramesPerPacket = 64;
        else if (framed)
            a.mFramesPerPacket = 1024, a.mChannelsPerFrame = 1;
        else if (type == kAudioFileFLACType || (type == kFinchAudioFileOggType && id == kAudioFormatFLAC))
            a.mFramesPerPacket = 4608;
        else if (type == kFinchAudioFileOggType && id == kAudioFormatOpus)
            a.mSampleRate = 8000, a.mFramesPerPacket = 20, a.mChannelsPerFrame = 1;
        list[0] = a;
        return 1;
    }
#define ADD(flags, bits) list[n++] = (AudioStreamBasicDescription){0, id, flags, 0, 1, 0, 0, bits, 0}
    if (type == kAudioFileWAVEType)
        ADD(Packed, 8);
    for (int order = 0; order < 2; order++) {
        UInt32 big = order ? 0 : Big;
        if (big ? type == kAudioFileWAVEType : type != kAudioFileWAVEType && type != kAudioFileCAFType)
            continue;
        if (big)
            ADD(Big | Whole | Packed, 8);
        for (UInt32 bits = 16; bits <= 32; bits += 8)
            ADD(big | Whole | Packed, bits);
        if (type != kAudioFileAIFFType) {
            ADD(big | Real | Packed, 32);
            ADD(big | Real | Packed, 64);
        }
    }
    if (type == kAudioFileAIFCType)
        ADD(Big | Packed, 8);
#undef ADD
    return n;
}

/* The types that go by a name; or by a classic file type. */
static UInt32
types_named(int kind, CFStringRef name, OSType code, AudioFileTypeID types[24])
{
    static const AudioFileTypeID sorted[] = {kAudioFile3GP2Type, kAudioFile3GPType, kAudioFileAIFCType, kAudioFileAIFFType,
        kAudioFileMP1Type, kAudioFileMP2Type, kAudioFileMP3Type, kAudioFileNextType, kFinchAudioFileOggType, kAudioFileWAVEType, kAudioFileAAC_ADTSType,
        kAudioFileCAFType, kAudioFileFLACType, kAudioFileM4AType, kAudioFileM4BType, kAudioFileMPEG4Type};
    UInt32 count = 0;
    char wanted[256] = "";
    if (name)
        CFStringGetCString(name, wanted, sizeof wanted, kCFStringEncodingUTF8);
    for (size_t i = 0; i < sizeof sorted / sizeof *sorted; i++) {
        const struct FileTypeInfo *info = file_type_info(sorted[i]);
        const char *const *names;
        size_t n = name ? type_names(info, kind, &names) : sizeof info->codes / sizeof *info->codes;
        for (size_t k = 0; k < n; k++)
            if (name ? !strcmp(names[k], wanted) : code && info->codes[k] == code) {
                types[count++] = sorted[i];
                break;
            }
    }
    return count;
}

/* A global property's value: bytes, or an object to hand over. */
static OSStatus
global_info(AudioFilePropertyID p, UInt32 specifierSize, const void *specifier, void *value, UInt32 *size, CFTypeRef *object)
{
    AudioFileTypeID type = 0;
    OSStatus status;
    *object = NULL;
    switch (p) {
    case kAudioFileGlobalInfo_ReadableTypes:
    case kAudioFileGlobalInfo_WritableTypes:
    case kAudioFileGlobalInfo_AllExtensions:
    case kAudioFileGlobalInfo_AllUTIs:
    case kAudioFileGlobalInfo_AllMIMETypes:
    case kAudioFileGlobalInfo_AllHFSTypeCodes:
        if (specifierSize || specifier)
            return kAudio_ParamError;
        break;
    case kAudioFileGlobalInfo_FileTypeName:
    case kAudioFileGlobalInfo_AvailableFormatIDs:
    case kAudioFileGlobalInfo_ExtensionsForType:
    case kAudioFileGlobalInfo_UTIsForType:
    case kAudioFileGlobalInfo_MIMETypesForType:
    case kAudioFileGlobalInfo_HFSTypeCodesForType:
        if ((status = global_type_specifier(specifierSize, specifier, &type)))
            return status;
        break;
    case kAudioFileGlobalInfo_AvailableStreamDescriptionsForFormat:
        if (!specifier || specifierSize != sizeof(AudioFileTypeAndFormatID))
            return kAudio_ParamError;
        break;
    case kAudioFileGlobalInfo_TypesForExtension:
    case kAudioFileGlobalInfo_TypesForUTI:
    case kAudioFileGlobalInfo_TypesForMIMEType:
        if (!specifier || specifierSize != sizeof(CFStringRef) || !*(const CFStringRef *)specifier)
            return kAudio_ParamError;
        break;
    case kAudioFileGlobalInfo_TypesForHFSTypeCode:
        if (!specifier || specifierSize != sizeof(OSType))
            return kAudio_ParamError;
        break;
    default: return kAudioFileUnsupportedPropertyError;
    }
    const struct FileTypeInfo *info = type ? file_type_info(type) : NULL;
    *size = sizeof(CFTypeRef);
    switch (p) {
    case kAudioFileGlobalInfo_ReadableTypes:
    case kAudioFileGlobalInfo_WritableTypes:
        *size = sizeof supported_file_types - (p == kAudioFileGlobalInfo_WritableTypes ? ReadOnlyTypes * sizeof(AudioFileTypeID) : 0);
        memcpy(value, supported_file_types, *size);
        break;
    case kAudioFileGlobalInfo_FileTypeName: *object = CFStringCreateWithCString(NULL, info->name, kCFStringEncodingUTF8); break;
    case kAudioFileGlobalInfo_AllExtensions:
    case kAudioFileGlobalInfo_ExtensionsForType: *object = copy_names(info, Extensions); break;
    case kAudioFileGlobalInfo_AllUTIs:
    case kAudioFileGlobalInfo_UTIsForType: *object = copy_names(info, UniformTypes); break;
    case kAudioFileGlobalInfo_AllMIMETypes:
    case kAudioFileGlobalInfo_MIMETypesForType: *object = copy_names(info, MIMETypes); break;
    case kAudioFileGlobalInfo_AllHFSTypeCodes:
    case kAudioFileGlobalInfo_HFSTypeCodesForType: {
        OSType *codes = value;
        UInt32 n = 0;
        for (size_t t = 0; t < sizeof file_types / sizeof file_types[0]; t++)
            for (size_t i = 0; i < 6 && file_types[t].codes[i] && (!info || info == &file_types[t]); i++) {
                UInt32 k = 0;
                while (k < n && codes[k] != file_types[t].codes[i])
                    k++;
                if (k == n)
                    codes[n++] = file_types[t].codes[i];
            }
        *size = n * sizeof *codes;
        break;
    }
    case kAudioFileGlobalInfo_AvailableFormatIDs: *size = type_formats(type, value) * (UInt32)sizeof(UInt32); break;
    case kAudioFileGlobalInfo_AvailableStreamDescriptionsForFormat: {
        const AudioFileTypeAndFormatID *asked = specifier;
        if (!file_type_info(asked->mFileType))
            return kAudioFileUnsupportedFileTypeError;
        UInt32 n = type_descriptions(asked->mFileType, asked->mFormatID, value);
        /* (no PCM in MPEG-4 audio, but that's no error) */
        if (!n && !(asked->mFormatID == kAudioFormatLinearPCM && is_mpeg4_type(asked->mFileType) && asked->mFileType != kAudioFileMPEG4Type))
            return kAudioFileUnsupportedDataFormatError;
        *size = n * (UInt32)sizeof(AudioStreamBasicDescription);
        break;
    }
    case kAudioFileGlobalInfo_TypesForHFSTypeCode: *size = types_named(0, NULL, *(const OSType *)specifier, value) * (UInt32)sizeof(AudioFileTypeID); break;
    default:
        *size = types_named(p == kAudioFileGlobalInfo_TypesForExtension ? Extensions : p == kAudioFileGlobalInfo_TypesForUTI ? UniformTypes : MIMETypes,
                            *(const CFStringRef *)specifier, 0, value) * (UInt32)sizeof(AudioFileTypeID);
        break;
    }
    return noErr;
}

OSStatus
AudioFileGetGlobalInfoSize(AudioFilePropertyID inPropertyID, UInt32 inSpecifierSize, void *inSpecifier, UInt32 *outDataSize)
{
    UInt8 value[1024];
    CFTypeRef object;
    if (!outDataSize)
        return kAudio_ParamError;
    OSStatus status = global_info(inPropertyID, inSpecifierSize, inSpecifier, value, outDataSize, &object);
    if (object)
        CFRelease(object);
    return status;
}

OSStatus
AudioFileGetGlobalInfo(AudioFilePropertyID inPropertyID, UInt32 inSpecifierSize, void *inSpecifier, UInt32 *ioDataSize, void *outPropertyData)
{
    UInt8 value[1024];
    CFTypeRef object;
    UInt32 size = 0;
    if (!ioDataSize || !outPropertyData)
        return kAudio_ParamError;
    OSStatus status = global_info(inPropertyID, inSpecifierSize, inSpecifier, value, &size, &object);
    if (status)
        return status;
    if (*ioDataSize < size) {
        if (object)
            CFRelease(object);
        return kAudioFileBadPropertySizeError;
    }
    memcpy(outPropertyData, object ? (const void *)&object : value, size);
    *ioDataSize = size;
    return noErr;
}
