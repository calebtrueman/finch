/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Finch CoreText internals: CF runtime registration (as in CoreGraphics),
 * the font representation shared by fonts, descriptors and layout, and
 * font-file table access.
 */
#ifndef CT_INTERNAL_H
#define CT_INTERNAL_H

#include <CoreFoundation/CoreFoundation.h>
#include <CoreText/CoreText.h>
#include <string>
#include <vector>

#define CT_PRIVATE __attribute__((visibility("hidden")))

extern "C" {
typedef struct {
    uintptr_t cfisa;
    uint64_t cfinfoa;
} CTRuntimeBase;

typedef struct {
    CFIndex version;
    const char *className;
    void (*init)(CFTypeRef cf);
    CFTypeRef (*copy)(CFAllocatorRef allocator, CFTypeRef cf);
    void (*finalize)(CFTypeRef cf);
    Boolean (*equal)(CFTypeRef cf1, CFTypeRef cf2);
    CFHashCode (*hash)(CFTypeRef cf);
    CFStringRef (*copyFormattingDesc)(CFTypeRef cf, CFDictionaryRef formatOptions);
    CFStringRef (*copyDebugDesc)(CFTypeRef cf);
    void (*reclaim)(CFTypeRef cf);
    uint32_t (*refcount)(intptr_t op, CFTypeRef cf);
    uintptr_t requiredAlignment;
} CTRuntimeClass;

CFTypeID _CFRuntimeRegisterClass(const CTRuntimeClass *cls);
CFTypeRef _CFRuntimeCreateInstance(CFAllocatorRef allocator, CFTypeID typeID, CFIndex extraBytes, unsigned char *category);

/* Finch CoreGraphics' accessor for a CGFont's file data and variation coordinates. */
CFDataRef CGFontFinchCopyData(CGFontRef f, CFIndex *axisCount, double *coords, CFIndex maxCoords);
/* The heights a font reports in place of its own (FinchFonts.h), or NULL. */
void CGFontFinchSetHeights(CGFontRef f, const struct FinchFontHeights *heights);
const struct FinchFontHeights *CGFontFinchGetHeights(CGFontRef f);
/* And its CGContextShowGlyphsAtPositions that also draws colour glyphs (emoji), as Apple's CoreText does. */
void CGContextFinchShowGlyphsWithColor(CGContextRef c, const CGGlyph *glyphs, const CGPoint *positions, size_t count);
}

CT_PRIVATE CFTypeID CTTypeRegister(const CTRuntimeClass *cls, CFTypeID *slot);
/* A zeroed instance whose struct starts with a CTRuntimeBase. */
CT_PRIVATE void *CTTypeCreateInstance(CFTypeID type, size_t size);

#pragma mark - Fonts

struct __CTFont {
    CTRuntimeBase base;
    CGFontRef cg;
    CFDataRef data;
    const uint8_t *bytes;
    size_t length;
    void *face;        /* FT_Face, unscaled */
    void *hb;          /* hb_font_t at units-per-em scale */
    int upem;
    CGFloat size;
    const struct FinchFontHeights *heights; /* in place of its own, or NULL */
    int tracking, digit_tracking, fixed_tracking; /* the system font's at this size, in its units: after text, digits, digits of one width */
    const std::vector<uint16_t> *digits;          /* the glyphs of those digits: ten of each; NULL: no tracking */
    double line; /* a text style's font: how tall a line is, in ems, which its leading makes up; else 0 */
    CGAffineTransform matrix;
    CTFontDescriptorRef descriptor;
    std::vector<double> *coords;
    CFArrayRef cascade;                /* the fallback list its attributes gave (descriptors), or NULL */
    std::vector<CTFontRef> *fallbacks; /* fonts made for text it lacks: the list's, then the system's */
    void *features;                    /* std::vector<hb_feature_t>: what its feature settings turn on and off, or NULL */
};

/* Attributes the SDK's headers don't declare (CTConstants.c). */
extern "C" const CFStringRef kCTFontPostScriptNameAttribute, kCTFontCSSWeightAttribute, kCTFontCSSWidthAttribute,
    kCTFontReferenceURLAttribute, kCTFontUserInstalledAttribute, kCTFontFallbackOptionAttribute;

/* The font a descriptor stands for, when it was made from one (its data may have no name another
   font doesn't have): kept through copies until they name another. */
CT_PRIVATE CTFontDescriptorRef CTFontDescriptorCreateWithGraphicsFont(CGFontRef font, CFDictionaryRef attributes);
CT_PRIVATE CGFontRef CTFontDescriptorGetGraphicsFont(CTFontDescriptorRef d);
CT_PRIVATE uint32_t CTFontDescriptorGetStoredOptions(CTFontDescriptorRef d);
/* Glyphs' advances in the font's units, with the system font's tracking. */
CT_PRIVATE void CTFontGetUnitAdvances(CTFontRef font, const CGGlyph glyphs[], size_t count, int advances[]);
/* A font as its descriptor asks, which doesn't keep the descriptor. */
CT_PRIVATE CTFontRef CTFontCreateFromDescriptor(CTFontDescriptorRef d, CGFloat size, const CGAffineTransform *matrix);
CT_PRIVATE CTFontRef CTFontCreateFromGraphicsFont(CGFontRef cg, CGFloat size, const CGAffineTransform *matrix);

/* For a text style's usage attribute (CTPrivate.cpp), else 0 and NULL: how tall its lines are, in ems, and its font. */
CT_PRIVATE double CTTextStyleLine(CFStringRef usage);
CT_PRIVATE CFStringRef CTTextStyleCopyFontName(CFStringRef usage);
CT_PRIVATE void CTFontSetLine(CTFontRef f, double line);

/* Feature settings (kCTFontFeatureSettingsAttribute) for HarfBuzz (CTFontFeatures.cpp). */
CT_PRIVATE void *CTFontFeaturesCreate(CFTypeRef settings);
CT_PRIVATE void CTFontFeaturesDestroy(void *features);
CT_PRIVATE bool CTFontFeaturesEqual(const void *a, const void *b);

/* A table of the font's file (face 0), or NULL. */
CT_PRIVATE const uint8_t *CTFontTable(CTFontRef f, uint32_t tag, size_t *length);
/* A name-table string (Windows Unicode first, then Mac Roman). */
CT_PRIVATE CFStringRef CTFontNameString(CTFontRef f, uint16_t nameID);
/* The font with this PostScript, full or family name, if installed or registered in this process. */
CT_PRIVATE CGFontRef CTFontRegistryCopyGraphicsFont(CFStringRef name);
CT_PRIVATE void CTFontRegistryAddGraphicsFont(CGFontRef font);
/* The same face where it stands for another font than its name's: with the heights (FinchFonts.h) of the
   Apple font `asked`. Releases `font`. */
CT_PRIVATE CGFontRef CTFontRegistryFaceAs(CGFontRef font, const char *asked);
/* Another face of the family, as the same Apple font `like` stands for, if it does. Releases `font`. */
CT_PRIVATE CGFontRef CTFontRegistryFaceLike(CGFontRef font, CGFontRef like);
/* The name that finds a font again: its own, or that of the Apple font it stands for. */
CT_PRIVATE std::string CTFontRegistryFindingName(CGFontRef font);
/* That name, for UIFoundation and AppKit; and the one `face` goes by in the family `font` stands for. */
extern "C" __attribute__((visibility("default"))) CFStringRef CTFontFinchCopyFindingName(CTFontRef font);
extern "C" __attribute__((visibility("default"))) CFStringRef CTFontFinchCopyFaceName(CTFontRef font, CFStringRef face);
/* Whether lines give a font a fifth of its height more above: Helvetica, Times, Courier and Palatino, what was found
   for those names, and a few old ones. For UIFoundation too. */
extern "C" __attribute__((visibility("default"))) bool CTFontFinchIsSetSolid(CTFontRef font);
/* Whether a font is an installed one the registry loaded, not one the program made or registered itself. */
CT_PRIVATE bool CTFontRegistryIsInstalledFont(CGFontRef font);
/* The file a registered font came from, and the file of a font by PostScript name. */
CT_PRIVATE void CTFontRegistrySetURL(CGFontRef font, CFURLRef url);
CT_PRIVATE CFURLRef CTFontRegistryCopyURL(CFStringRef postscriptName);
/* CTFontCreateForString for one character as readers see it; `whole` tells whether the font has all of it. */
CT_PRIVATE CTFontRef CTFontCreateForCluster(CTFontRef current, CFStringRef string, CFRange range, bool *whole);
/* Lock around FreeType calls on a face. */
CT_PRIVATE void CTFontLockFace(CTFontRef f);
CT_PRIVATE void CTFontUnlockFace(CTFontRef f);

static inline uint16_t
ct_be16(const uint8_t *p)
{
    return (uint16_t)(p[0] << 8 | p[1]);
}

static inline uint32_t
ct_be32(const uint8_t *p)
{
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}

#endif
