/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What an AV1 configuration record ('av1C', AV1 in ISOBMFF 2.3) says of the pictures: their depth and
 * where chroma is sited from the record itself, colours and range from the sequence header in it
 * (AV1 5.5). vpcC, VP9's, is only kept: macOS reads nothing out of it.
 */
#include "CMAV1Configuration.h"
#include <CoreVideo/CoreVideo.h>

typedef struct { const UInt8 *bytes; size_t bits, at; bool over; } Bits;

static uint32_t
take(Bits *b, unsigned n)
{
    uint32_t v = 0;
    while (n--) {
        if (b->at >= b->bits) {
            b->over = true;
            return 0;
        }
        v = v << 1 | (b->bytes[b->at / 8] >> (7 - b->at % 8) & 1);
        b->at++;
    }
    return v;
}

static void
skip(Bits *b, unsigned n)
{
    if (n > b->bits - b->at)
        b->over = true;
    else
        b->at += n;
}

/* uvlc(): as many bits again as there are zeros first. */
static void
skip_uvlc(Bits *b)
{
    unsigned zeros = 0;
    while (!b->over && !take(b, 1))
        zeros++;
    if (zeros < 32)
        skip(b, zeros);
}

typedef struct { bool described, full; uint32_t primaries, transfer, matrix; } Colors;

/* sequence_header_obu() as far as color_config()'s range. */
static void
read_sequence_header(const UInt8 *bytes, size_t length, Colors *out)
{
    Bits b = {.bytes = bytes, .bits = length * 8};
    uint32_t profile = take(&b, 3);
    take(&b, 1);
    bool reduced = take(&b, 1), decoder_model = false;
    unsigned delay_bits = 0;
    if (reduced)
        take(&b, 5);
    else {
        if (take(&b, 1)) {
            skip(&b, 64);
            if (take(&b, 1))
                skip_uvlc(&b);
            if ((decoder_model = take(&b, 1))) {
                delay_bits = take(&b, 5) + 1;
                skip(&b, 32 + 5 + 5);
            }
        }
        bool initial_delays = take(&b, 1);
        uint32_t points = take(&b, 5) + 1;
        for (uint32_t i = 0; i < points && !b.over; i++) {
            take(&b, 12);
            if (take(&b, 5) > 7)
                take(&b, 1);
            if (decoder_model && take(&b, 1))
                skip(&b, 2 * delay_bits + 1);
            if (initial_delays && take(&b, 1))
                take(&b, 4);
        }
    }
    unsigned width_bits = take(&b, 4) + 1, height_bits = take(&b, 4) + 1;
    skip(&b, width_bits + height_bits);
    if (!reduced && take(&b, 1))
        skip(&b, 4 + 3);
    take(&b, 3);
    if (!reduced) {
        take(&b, 4);
        bool order_hint = take(&b, 1);
        if (order_hint)
            take(&b, 2);
        bool choose_tools = take(&b, 1);
        uint32_t tools = choose_tools ? 2 : take(&b, 1);
        if (tools && !take(&b, 1))
            take(&b, 1);
        if (order_hint)
            take(&b, 3);
    }
    take(&b, 3);
    bool high = take(&b, 1);
    if (profile == 2 && high)
        take(&b, 1);
    bool mono = profile != 1 && take(&b, 1);
    if ((out->described = take(&b, 1))) {
        out->primaries = take(&b, 8);
        out->transfer = take(&b, 8);
        out->matrix = take(&b, 8);
    }
    /* (sRGB's combination has no range bit: it is full) */
    bool srgb = !mono && out->described && out->primaries == 1 && out->transfer == 13 && out->matrix == 0;
    out->full = srgb || take(&b, 1);
}

/* The record's first OBU, if that is a sequence header, as macOS has it; one cut short goes on as zeros. */
static bool
first_sequence_header(const UInt8 *p, size_t length, Colors *out)
{
    const UInt8 *end = p + length;
    if (p == end || (*p >> 3 & 15) != 1)
        return false;
    UInt8 header = *p++;
    if (header & 4 && p < end)
        p++;
    size_t size = 0;
    if (header & 2)
        for (unsigned shift = 0; p < end && shift <= 28; shift += 7) {
            size |= (size_t)(*p & 127) << shift;
            if (!(*p++ & 128))
                break;
        }
    else
        size = (size_t)(end - p);
    if (size > (size_t)(end - p))
        size = (size_t)(end - p);
    read_sequence_header(p, size, out);
    return true;
}

static void
set_if_absent(CFMutableDictionaryRef ext, CFStringRef key, CFTypeRef value)
{
    if (value && !CFDictionaryContainsKey(ext, key))
        CFDictionarySetValue(ext, key, value);
}

void
_CMAddAV1ConfigurationExtensions(CFTypeRef record, CFMutableDictionaryRef ext)
{
    /* (several: the first) */
    if (record && CFGetTypeID(record) == CFArrayGetTypeID() && CFArrayGetCount(record))
        record = CFArrayGetValueAtIndex(record, 0);
    if (!record || CFGetTypeID(record) != CFDataGetTypeID() || CFDataGetLength(record) < 4)
        return;
    const UInt8 *r = CFDataGetBytePtr(record);
    size_t length = (size_t)CFDataGetLength(record);
    int one = 1;
    CFNumberRef fields = CFNumberCreate(NULL, kCFNumberIntType, &one);
    set_if_absent(ext, kCMFormatDescriptionExtension_FieldCount, fields);
    CFRelease(fields);
    /* (halved in width alone, or cosited with the luma, is "Top" to macOS) */
    bool halfWidth = r[2] & 8, halfHeight = r[2] & 4;
    CFStringRef location = !halfWidth ? kCMFormatDescriptionChromaLocation_Center :
                           !halfHeight || (r[2] & 3) == 2 ? kCMFormatDescriptionChromaLocation_Top : kCMFormatDescriptionChromaLocation_Left;
    set_if_absent(ext, kCMFormatDescriptionExtension_ChromaLocationTopField, location);
    set_if_absent(ext, kCMFormatDescriptionExtension_ChromaLocationBottomField, location);
    if (r[0] != 0x81)
        return;
    int depth = r[2] & 0x40 ? (r[2] & 0x20 ? 12 : 10) : 8;
    CFNumberRef bits = CFNumberCreate(NULL, kCFNumberIntType, &depth);
    set_if_absent(ext, kCMFormatDescriptionExtension_BitsPerComponent, bits);
    CFRelease(bits);
    Colors c = {0};
    if (!first_sequence_header(r + 4, length - 4, &c))
        return;
    if (c.described) {
        set_if_absent(ext, kCMFormatDescriptionExtension_ColorPrimaries, CVColorPrimariesGetStringForIntegerCodePoint((int)c.primaries));
        set_if_absent(ext, kCMFormatDescriptionExtension_TransferFunction, CVTransferFunctionGetStringForIntegerCodePoint((int)c.transfer));
        set_if_absent(ext, kCMFormatDescriptionExtension_YCbCrMatrix, CVYCbCrMatrixGetStringForIntegerCodePoint((int)c.matrix));
    }
    set_if_absent(ext, kCMFormatDescriptionExtension_FullRangeVideo, c.full ? kCFBooleanTrue : kCFBooleanFalse);
}
