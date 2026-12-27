/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * libFontParser, Finch's: a font's protection (embedding) information, and taking web fonts apart.
 * Finch reports every font as installable (no restrictions).
 *
 * FPFontCreateFontsFromData() reads a TrueType or OpenType file, a collection of them or a WOFF file (a
 * font with its tables compressed); each font it finds gives its name and its bytes as a file of its own.
 * WOFF 2 isn't read.
 */
#include <CoreFoundation/CoreFoundation.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <zlib.h>

typedef const struct FPFont *FPFontRef;

/* Fonts live as long as their array (its callbacks count them). */
struct FPFont {
    _Atomic(int) count;
    CFDataRef sfnt;
};

uint32_t FPFontGetProtectionInfo(const void *parserFont);
CFArrayRef FPFontCreateFontsFromData(CFDataRef data);
CFArrayRef FPFontCreateMemorySafeFontsFromData(CFDataRef data);
CFStringRef FPFontCopyPostScriptName(FPFontRef font);
CFDataRef FPFontCopySFNTData(FPFontRef font);

uint32_t FPFontGetProtectionInfo(const void *parserFont) { return 0; }

static uint32_t u16(const uint8_t *p) { return (uint32_t)p[0] << 8 | p[1]; }
static uint32_t u32(const uint8_t *p) { return u16(p) << 16 | u16(p + 2); }
static void put16(uint8_t *p, uint32_t v) { p[0] = (uint8_t)(v >> 8), p[1] = (uint8_t)v; }
static void put32(uint8_t *p, uint32_t v) { put16(p, v >> 16), put16(p + 2, v); }

struct Table {
    uint32_t tag, checksum;
    size_t offset, stored, size; /* (stored is less than size when it's compressed) */
};

#define MAX_FONT ((size_t)256 << 20)

/* A file of these tables, in their order. */
static CFDataRef
make_sfnt(const uint8_t *file, uint32_t flavor, const struct Table *tables, uint32_t n)
{
    size_t size = 12 + 16 * (size_t)n, at = size;
    for (uint32_t i = 0; i < n; i++) {
        size += (tables[i].size + 3) & ~(size_t)3;
        if (size > MAX_FONT)
            return NULL;
    }
    CFMutableDataRef out = CFDataCreateMutable(NULL, 0);
    CFDataSetLength(out, (CFIndex)size);
    uint8_t *p = CFDataGetMutableBytePtr(out);
    uint32_t power = 0;
    while ((2u << power) <= n)
        power++;
    put32(p, flavor);
    put16(p + 4, n);
    put16(p + 6, 16u << power);
    put16(p + 8, power);
    put16(p + 10, 16 * n - (16u << power));
    for (uint32_t i = 0; i < n; i++) {
        const struct Table *t = &tables[i];
        uint8_t *e = p + 12 + 16 * i;
        put32(e, t->tag);
        put32(e + 4, t->checksum);
        put32(e + 8, (uint32_t)at);
        put32(e + 12, (uint32_t)t->size);
        uLongf got = t->size;
        if (t->stored == t->size)
            memcpy(p + at, file + t->offset, t->size);
        else if (uncompress(p + at, &got, file + t->offset, t->stored) != Z_OK || got != t->size) {
            CFRelease(out);
            return NULL;
        }
        at += (t->size + 3) & ~(size_t)3;
    }
    return out;
}

/* The tables of the font whose directory is at `at`; the count, or 0 if it isn't sound. */
static uint32_t
read_tables(const uint8_t *file, size_t length, size_t at, struct Table **out)
{
    if (at > length || length - at < 12)
        return 0;
    uint32_t flavor = u32(file + at), n = u16(file + at + 4);
    if ((flavor != 0x00010000 && flavor != 'OTTO' && flavor != 'true' && flavor != 'typ1') || !n || length - at - 12 < 16 * (size_t)n)
        return 0;
    struct Table *t = calloc(n, sizeof *t);
    for (uint32_t i = 0; i < n; i++) {
        const uint8_t *e = file + at + 12 + 16 * i;
        t[i] = (struct Table){u32(e), u32(e + 4), u32(e + 8), u32(e + 12), u32(e + 12)};
        if (t[i].offset > length || length - t[i].offset < t[i].size) {
            free(t);
            return 0;
        }
    }
    *out = t;
    return n;
}

static uint32_t
read_woff_tables(const uint8_t *file, size_t length, struct Table **out)
{
    if (length < 44)
        return 0;
    uint32_t n = u16(file + 12);
    if (!n || length - 44 < 20 * (size_t)n)
        return 0;
    struct Table *t = calloc(n, sizeof *t);
    for (uint32_t i = 0; i < n; i++) {
        const uint8_t *e = file + 44 + 20 * i;
        t[i] = (struct Table){u32(e), u32(e + 16), u32(e + 4), u32(e + 8), u32(e + 12)};
        if (t[i].offset > length || length - t[i].offset < t[i].stored || t[i].stored > t[i].size) {
            free(t);
            return 0;
        }
    }
    *out = t;
    return n;
}

static const void *
font_retain(CFAllocatorRef allocator, const void *font)
{
    atomic_fetch_add(&((struct FPFont *)font)->count, 1);
    return font;
}

static void
font_release(CFAllocatorRef allocator, const void *font)
{
    if (atomic_fetch_sub(&((struct FPFont *)font)->count, 1) != 1)
        return;
    CFRelease(((struct FPFont *)font)->sfnt);
    free((void *)font);
}

static void
add_font(CFMutableArrayRef fonts, CFDataRef sfnt)
{
    if (!sfnt)
        return;
    struct FPFont *f = calloc(1, sizeof *f);
    f->sfnt = sfnt;
    CFArrayAppendValue(fonts, f);
}

CFArrayRef
FPFontCreateFontsFromData(CFDataRef data)
{
    static const CFArrayCallBacks callbacks = {0, font_retain, font_release, NULL, NULL};
    CFMutableArrayRef fonts = CFArrayCreateMutable(NULL, 0, &callbacks);
    const uint8_t *file = data ? CFDataGetBytePtr(data) : NULL;
    size_t length = data ? (size_t)CFDataGetLength(data) : 0;
    struct Table *t = NULL;
    uint32_t n;
    if (length < 12)
        return fonts;
    if (u32(file) == 'wOFF') {
        if ((n = read_woff_tables(file, length, &t)))
            add_font(fonts, make_sfnt(file, u32(file + 4), t, n));
        free(t);
    } else if (u32(file) == 'ttcf') {
        uint32_t count = u32(file + 8);
        for (uint32_t i = 0; i < count && 16 + 4 * (size_t)i <= length; i++, t = NULL) {
            size_t at = u32(file + 12 + 4 * i);
            if ((n = read_tables(file, length, at, &t)))
                add_font(fonts, make_sfnt(file, u32(file + at), t, n));
            free(t);
        }
    } else if (read_tables(file, length, 0, &t)) {
        add_font(fonts, CFDataCreateCopy(NULL, data));
        free(t);
    }
    return fonts;
}

/* (Finch has one parser, FreeType, for every font.) */
CFArrayRef FPFontCreateMemorySafeFontsFromData(CFDataRef data) { return FPFontCreateFontsFromData(data); }

/* The name table's name 6: from its Windows or Unicode entry, or a Macintosh one. */
CFStringRef
FPFontCopyPostScriptName(FPFontRef font)
{
    if (!font)
        return NULL;
    const uint8_t *file = CFDataGetBytePtr(font->sfnt);
    size_t length = (size_t)CFDataGetLength(font->sfnt);
    struct Table *t = NULL;
    uint32_t n = read_tables(file, length, 0, &t);
    CFStringRef name = NULL;
    for (uint32_t i = 0; i < n; i++) {
        if (t[i].tag != 'name' || t[i].size < 6)
            continue;
        const uint8_t *p = file + t[i].offset;
        uint32_t entries = u16(p + 2), strings = u16(p + 4);
        for (uint32_t k = 0; k < entries && 6 + 12 * (size_t)(k + 1) <= t[i].size; k++) {
            const uint8_t *e = p + 6 + 12 * k;
            uint32_t platform = u16(e), size = u16(e + 8), at = strings + u16(e + 10);
            if (u16(e + 6) != 6 || (size_t)at + size > t[i].size || (platform == 1 && name))
                continue;
            CFStringRef s = CFStringCreateWithBytes(NULL, p + at, size,
                                                    platform == 1 ? kCFStringEncodingMacRoman : kCFStringEncodingUTF16BE, false);
            if (s && name)
                CFRelease(name);
            name = s ?: name;
            if (s && platform != 1)
                break;
        }
    }
    free(t);
    return name;
}

CFDataRef FPFontCopySFNTData(FPFontRef font) { return font ? CFRetain(font->sfnt) : NULL; }
