/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * CTFont: a CGFont at a size and matrix. Metrics come from the font's tables
 * as Apple's do (hhea; post for underlines and slant), glyph outlines and
 * boxes from FreeType, and shaping (CTLine) from HarfBuzz over the same bytes.
 */
#include "CTInternal.h"
#include "CTRegistry.h"
#include "../fonts/FinchFonts.h"
#include "../fonts/FinchTracking.h"
#include <ft2build.h>
#include FT_FREETYPE_H
#include FT_OUTLINE_H
#include FT_MULTIPLE_MASTERS_H
#include FT_TRUETYPE_TABLES_H
#include <hb.h>
#include <unicode/uchar.h>
#include <unicode/utf16.h>
#include <limits.h>
#include <math.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <algorithm>
#include <map>
#include <string>

extern "C" CFArrayRef CTFontCopyVariationAxesInternal(CTFontRef font);

static pthread_mutex_t ft_lock = PTHREAD_MUTEX_INITIALIZER;
static FT_Library ft_library;

void CTFontLockFace(CTFontRef) { pthread_mutex_lock(&ft_lock); }
void CTFontUnlockFace(CTFontRef) { pthread_mutex_unlock(&ft_lock); }

#pragma mark - CF type

static void
font_finalize(CFTypeRef cf)
{
    struct __CTFont *f = (struct __CTFont *)cf;
    if (f->hb)
        hb_font_destroy((hb_font_t *)f->hb);
    if (f->face) {
        pthread_mutex_lock(&ft_lock);
        FT_Done_Face((FT_Face)f->face);
        pthread_mutex_unlock(&ft_lock);
    }
    if (f->data)
        CFRelease(f->data);
    if (f->cg)
        CFRelease(f->cg);
    if (f->descriptor)
        CFRelease(f->descriptor);
    delete f->coords;
    if (f->cascade)
        CFRelease(f->cascade);
    if (f->fallbacks)
        for (CTFontRef other : *f->fallbacks)
            if (other)
                CFRelease(other);
    delete f->fallbacks;
    CTFontFeaturesDestroy(f->features);
}

static CFStringRef
font_desc(CFTypeRef cf)
{
    CTFontRef f = (CTFontRef)cf;
    CFStringRef ps = CTFontCopyPostScriptName(f), fam = CTFontCopyFamilyName(f);
    CFStringRef d = CFStringCreateWithFormat(NULL, NULL, CFSTR("<CTFont: %p>{name = %@, size = %f, matrix = [%.1f %.1f %.1f %.1f %.1f %.1f], descriptor = <CTFontDescriptor: %p>}"),
                                             f, ps ? ps : CFSTR(""), f->size, f->matrix.a, f->matrix.b, f->matrix.c,
                                             f->matrix.d, f->matrix.tx, f->matrix.ty, f->descriptor);
    if (ps)
        CFRelease(ps);
    if (fam)
        CFRelease(fam);
    return d;
}

static Boolean
font_equal(CFTypeRef a, CFTypeRef b)
{
    CTFontRef x = (CTFontRef)a, y = (CTFontRef)b;
    return x->size == y->size && x->line == y->line && finch_font_same_heights(x->heights, y->heights) && CGAffineTransformEqualToTransform(x->matrix, y->matrix) &&
           (x->data == y->data || CFEqual(x->data, y->data)) &&
           (x->coords == y->coords || (x->coords && y->coords && *x->coords == *y->coords)) &&
           (x->cascade == y->cascade || (x->cascade && y->cascade && CFEqual(x->cascade, y->cascade))) &&
           CTFontFeaturesEqual(x->features, y->features);
}

static CFHashCode
font_hash(CFTypeRef cf)
{
    CTFontRef f = (CTFontRef)cf;
    return (CFHashCode)(f->length * 31 + (size_t)(f->size * 64));
}

static const CTRuntimeClass font_class = {
    0, "CTFont", NULL, NULL, font_finalize, font_equal, font_hash, NULL, font_desc, NULL, NULL, 0,
};
static CFTypeID font_type;

CFTypeID
CTFontGetTypeID(void)
{
    return CTTypeRegister(&font_class, &font_type);
}

#pragma mark - Tables and names

const uint8_t *
CTFontTable(CTFontRef f, uint32_t tag, size_t *length)
{
    const uint8_t *d = f->bytes;
    size_t n = f->length, base = 0;
    if (n >= 16 && ct_be32(d) == 'ttcf')
        base = ct_be32(d + 12);
    if (base + 12 > n)
        return NULL;
    uint16_t count = ct_be16(d + base + 4);
    for (uint16_t i = 0; i < count && base + 12 + 16 * (size_t)(i + 1) <= n; i++) {
        const uint8_t *rec = d + base + 12 + 16 * i;
        if (ct_be32(rec) == tag) {
            size_t off = ct_be32(rec + 8), len = ct_be32(rec + 12);
            if (off + len > n)
                return NULL;
            if (length)
                *length = len;
            return d + off;
        }
    }
    return NULL;
}

CFStringRef
CTFontNameString(CTFontRef f, uint16_t id)
{
    size_t len;
    const uint8_t *t = CTFontTable(f, 'name', &len);
    if (!t || len < 6)
        return NULL;
    /* English where the font has it: Windows US English, Unicode, Mac English (Roman), then another
       language (Helvetica.ttc lists Catalan first) */
    uint16_t count = ct_be16(t + 2), storage = ct_be16(t + 4);
    const uint8_t *best = NULL;
    uint16_t best_length = 0;
    int best_rank = -1;
    for (uint16_t i = 0; i < count && 6 + 12 * (size_t)(i + 1) <= len; i++) {
        const uint8_t *r = t + 6 + 12 * i;
        uint16_t platform = ct_be16(r), encoding = ct_be16(r + 2), language = ct_be16(r + 4), name = ct_be16(r + 6),
                 length = ct_be16(r + 8), offset = ct_be16(r + 10);
        if (name != id || (size_t)storage + offset + length > len)
            continue;
        int rank = platform == 3 ? (language == 0x0409 ? 4 : 1) : platform == 0 ? 3
                 : platform == 1 && encoding == 0 ? (language == 0 ? 2 : 0) : -1;
        if (rank > best_rank)
            best = r, best_length = length, best_rank = rank;
    }
    if (!best)
        return NULL;
    const uint8_t *s = t + storage + ct_be16(best + 10);
    return CFStringCreateWithBytes(NULL, s, best_length, ct_be16(best) == 1 ? kCFStringEncodingMacRoman : kCFStringEncodingUTF16BE,
                                   false);
}

static int16_t s16(const uint8_t *p) { return (int16_t)ct_be16(p); }

#pragma mark - Creating

/*
 * The system font's tracking: macOS sets it looser when small and tighter when large, and each of its fonts'
 * advances has that in it. Finch's face gets what makes text as wide (userland/fonts/FinchTracking.h).
 */
static int
tracking_after(const struct __CTFont *f, uint32_t glyph, int advance)
{
    if (!advance) /* a mark */
        return 0;
    for (size_t i = 0; i < f->digits->size(); i++)
        if ((*f->digits)[i] == glyph)
            return i < 10 ? f->digit_tracking : f->fixed_tracking;
    return f->tracking;
}

/* A face's digits as they are, and those of one width that it has besides. */
static const std::vector<uint16_t> *
digits_of(const char *face, hb_font_t *hb)
{
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
    static std::map<std::string, const std::vector<uint16_t> *> *known = new std::map<std::string, const std::vector<uint16_t> *>;
    pthread_mutex_lock(&lock);
    const std::vector<uint16_t> *&digits = (*known)[face];
    if (!digits) {
        std::vector<uint16_t> *found = new std::vector<uint16_t>;
        for (uint32_t fixed = 0; fixed < 2; fixed++) {
            hb_buffer_t *b = hb_buffer_create();
            hb_buffer_add_utf8(b, "0123456789", 10, 0, 10);
            hb_buffer_guess_segment_properties(b);
            hb_feature_t tnum = {HB_TAG('t', 'n', 'u', 'm'), fixed, HB_FEATURE_GLOBAL_START, HB_FEATURE_GLOBAL_END};
            hb_shape(hb, b, &tnum, 1);
            unsigned n;
            const hb_glyph_info_t *info = hb_buffer_get_glyph_infos(b, &n);
            for (unsigned i = 0; i < 10; i++)
                found->push_back(i < n ? (uint16_t)info[i].codepoint : 0);
            hb_buffer_destroy(b);
        }
        digits = found;
    }
    pthread_mutex_unlock(&lock);
    return digits;
}

static hb_position_t
tracked_advance(hb_font_t *hb, void *font, hb_codepoint_t glyph, void *)
{
    hb_position_t a = hb_font_get_glyph_h_advance(hb_font_get_parent(hb), glyph);
    return a + tracking_after((const struct __CTFont *)font, glyph, a);
}

static void
tracked_advances(hb_font_t *hb, void *font, unsigned count, const hb_codepoint_t *glyphs, unsigned glyph_stride, hb_position_t *advances,
                 unsigned advance_stride, void *)
{
    hb_font_get_glyph_h_advances(hb_font_get_parent(hb), count, glyphs, glyph_stride, advances, advance_stride);
    for (unsigned i = 0; i < count; i++) {
        hb_codepoint_t glyph = *(const hb_codepoint_t *)((const char *)glyphs + i * glyph_stride);
        hb_position_t *a = (hb_position_t *)((char *)advances + i * advance_stride);
        *a += tracking_after((const struct __CTFont *)font, glyph, *a);
    }
}

static void
track(struct __CTFont *f)
{
    if (!f->heights)
        return;
    CFStringRef name = CGFontCopyPostScriptName(f->cg);
    char face[128];
    bool named = name && CFStringGetCString(name, face, sizeof face, kCFStringEncodingUTF8);
    if (name)
        CFRelease(name);
    if (!named)
        return;
    /* (the italics between regular and bold are as the upright faces) */
    std::string upright = face;
    const struct FinchTracking *t = NULL;
    for (int pass = 0; pass < 2 && !t; pass++) {
        for (const struct FinchTracking &k : finch_tracking)
            if (upright == k.face)
                t = &k;
        size_t italic = upright.rfind("Italic");
        if (italic != std::string::npos)
            upright.erase(italic);
    }
    if (!t)
        return;
    const size_t n = sizeof finch_tracking_sizes / sizeof *finch_tracking_sizes;
    double at = std::min(std::max((double)f->size, finch_tracking_sizes[0]), finch_tracking_sizes[n - 1]);
    size_t i = 1;
    while (i < n - 1 && at > finch_tracking_sizes[i])
        i++;
    double part = (at - finch_tracking_sizes[i - 1]) / (finch_tracking_sizes[i] - finch_tracking_sizes[i - 1]);
    auto units = [&](const short *row) { return (int)lround((row[i - 1] + (row[i] - row[i - 1]) * part) * f->upem / 1e4); };
    f->tracking = units(t->text);
    f->digit_tracking = units(t->digits);
    f->fixed_tracking = units(t->fixed);
    f->digits = digits_of(face, (hb_font_t *)f->hb);
    static hb_font_funcs_t *const funcs = [] {
        hb_font_funcs_t *made = hb_font_funcs_create();
        hb_font_funcs_set_glyph_h_advance_func(made, tracked_advance, NULL, NULL);
        hb_font_funcs_set_glyph_h_advances_func(made, tracked_advances, NULL, NULL);
        hb_font_funcs_make_immutable(made);
        return made;
    }();
    hb_font_t *tracked = hb_font_create_sub_font((hb_font_t *)f->hb);
    hb_font_set_funcs(tracked, funcs, f, NULL);
    hb_font_destroy((hb_font_t *)f->hb);
    f->hb = tracked;
}

static struct __CTFont *
font_from_graphics(CGFontRef cg, CGFloat size, const CGAffineTransform *matrix)
{
    CFIndex naxes = 0;
    double coords[64];
    CFDataRef data = CGFontFinchCopyData(cg, &naxes, coords, 64);
    if (!data)
        return NULL;
    pthread_mutex_lock(&ft_lock);
    if (!ft_library && FT_Init_FreeType(&ft_library)) {
        pthread_mutex_unlock(&ft_lock);
        CFRelease(data);
        return NULL;
    }
    FT_Face face;
    FT_Error err = FT_New_Memory_Face(ft_library, CFDataGetBytePtr(data), CFDataGetLength(data), 0, &face);
    if (!err && naxes && FT_HAS_MULTIPLE_MASTERS(face)) {
        FT_Fixed fixed[64];
        for (CFIndex i = 0; i < naxes && i < 64; i++)
            fixed[i] = (FT_Fixed)lround(coords[i] * 65536);
        FT_Set_Var_Design_Coordinates(face, (FT_UInt)naxes, fixed);
    }
    pthread_mutex_unlock(&ft_lock);
    if (err) {
        CFRelease(data);
        return NULL;
    }
    struct __CTFont *f = (struct __CTFont *)CTTypeCreateInstance(CTFontGetTypeID(), sizeof(struct __CTFont));
    f->cg = (CGFontRef)CFRetain(cg);
    f->data = data;
    f->bytes = CFDataGetBytePtr(data);
    f->length = (size_t)CFDataGetLength(data);
    f->face = face;
    /* a font with only bitmaps (CBDT, sbix) has units per em in its head table, though FreeType reports 0 */
    TT_Header *head = (TT_Header *)FT_Get_Sfnt_Table(face, FT_SFNT_HEAD);
    f->upem = face->units_per_EM ? face->units_per_EM : head && head->Units_Per_EM ? head->Units_Per_EM : 1000;
    f->size = size > 0 ? size : 12;
    f->heights = CGFontFinchGetHeights(cg);
    f->matrix = matrix ? *matrix : CGAffineTransformIdentity;
    CFRetain(data);
    hb_blob_t *blob = hb_blob_create((const char *)f->bytes, (unsigned)f->length, HB_MEMORY_MODE_READONLY, (void *)data,
                                     [](void *d) { CFRelease((CFDataRef)d); });
    hb_face_t *hface = hb_face_create(blob, 0);
    hb_font_t *hb = hb_font_create(hface);
    hb_font_set_scale(hb, f->upem, f->upem);
    if (naxes) {
        float design[64];
        for (CFIndex i = 0; i < naxes && i < 64; i++)
            design[i] = (float)coords[i];
        hb_font_set_var_coords_design(hb, design, (unsigned)naxes);
        f->coords = new std::vector<double>(coords, coords + naxes);
    }
    hb_face_destroy(hface);
    hb_blob_destroy(blob);
    f->hb = hb;
    track(f);
    return f;
}

CTFontRef
CTFontCreateFromGraphicsFont(CGFontRef cg, CGFloat size, const CGAffineTransform *matrix)
{
    return font_from_graphics(cg, size, matrix);
}

/* The font's instance its attributes ask for (kCTFontVariationAttribute): `cg` itself when that changes nothing. */
static CGFontRef
copy_varied(CGFontRef cg, CFTypeRef variation)
{
    if (!variation || CFGetTypeID(variation) != CFDictionaryGetTypeID() || !CFDictionaryGetCount((CFDictionaryRef)variation))
        return (CGFontRef)CFRetain(cg);
    CFDictionaryRef have = CGFontCopyVariations(cg);
    if (!have)
        return (CGFontRef)CFRetain(cg);
    CFRelease(have);
    CGFontRef varied = CGFontCreateCopyWithVariations(cg, (CFDictionaryRef)variation);
    return varied ? varied : (CGFontRef)CFRetain(cg);
}

/* The fallback list and features of a font being made: its attributes', else those of the font it is a copy of. */
static void
take_cascade(CTFontRef f, CTFontDescriptorRef attributes, CTFontRef original)
{
    if (!f)
        return;
    struct __CTFont *font = (struct __CTFont *)f;
    CFDictionaryRef a = attributes ? CTFontDescriptorCopyAttributes(attributes) : NULL;
    CFTypeRef list = a ? CFDictionaryGetValue(a, kCTFontCascadeListAttribute) : NULL;
    if (!list && original)
        list = original->cascade;
    if (list && CFGetTypeID(list) == CFArrayGetTypeID() && !font->cascade)
        font->cascade = CFArrayCreateCopy(NULL, (CFArrayRef)list);
    CFTypeRef settings = a ? CFDictionaryGetValue(a, kCTFontFeatureSettingsAttribute) : NULL;
    if (!settings && original && original->descriptor)
        settings = CFDictionaryGetValue((CFDictionaryRef)CFAutorelease(CTFontDescriptorCopyAttributes(original->descriptor)),
                                        kCTFontFeatureSettingsAttribute);
    if (settings && !font->features)
        font->features = CTFontFeaturesCreate(settings);
    if (a)
        CFRelease(a);
}

CTFontRef
CTFontCreateWithGraphicsFont(CGFontRef graphicsFont, CGFloat size, const CGAffineTransform *matrix,
                             CTFontDescriptorRef attributes)
{
    if (!graphicsFont)
        return NULL;
    CTFontRegistryAddGraphicsFont(graphicsFont);
    CTFontRef f = font_from_graphics(graphicsFont, size, matrix);
    take_cascade(f, attributes, NULL);
    return f;
}

/* The font used when a name finds nothing: Helvetica, as Apple's (Liberation Sans on Finch). */
static CGFontRef
default_graphics_font(void)
{
    static const char *names[] = {"Helvetica", "LiberationSans", "SanGrotesque-Regular", ".AppleSystemUIFont", "Roboto-Regular"};
    for (const char *n : names) {
        CFStringRef s = CFStringCreateWithCString(NULL, n, kCFStringEncodingUTF8);
        CGFontRef f = CTFontRegistryCopyGraphicsFont(s);
        CFRelease(s);
        if (f)
            return f;
    }
    return NULL;
}

CTFontRef
CTFontCreateWithName(CFStringRef name, CGFloat size, const CGAffineTransform *matrix)
{
    CGFontRef cg = name ? CTFontRegistryCopyGraphicsFont(name) : NULL;
    if (!cg)
        cg = default_graphics_font();
    if (!cg)
        return NULL;
    CTFontRef f = font_from_graphics(cg, size, matrix);
    CFRelease(cg);
    return f;
}

CTFontRef
CTFontCreateWithNameAndOptions(CFStringRef name, CGFloat size, const CGAffineTransform *matrix, CTFontOptions options)
{
    return CTFontCreateWithName(name, size, matrix);
}

extern "C" CTFontDescriptorRef CTFontDescriptorCreateWithAttributesAndOptions(CFDictionaryRef attributes, uint32_t options);
extern "C" bool CTFontIsSystemUIFont(CTFontRef font);
extern "C" CGFloat CTFontGetWeight(CTFontRef font);
extern "C" const CFStringRef kCTFontUIFontDesignTrait, kCTFontUIFontDesignMonospaced, kCTFontUIFontDesignSerif,
    kCTFontUIFontDesignRounded;

/* The face a descriptor's traits ask for, of the font its name or family gives: its weight
 * (or the bold trait: semibold for the system font, as Apple's), its slant, and the
 * monospaced or serif design. NULL when the font already is that face. */
static CTFontRef
copy_with_descriptor_traits(CTFontRef font, CFDictionaryRef traits, CGFloat size, const CGAffineTransform *m)
{
    if (CFGetTypeID(traits) != CFDictionaryGetTypeID())
        return NULL;
    uint32_t symbolic = 0;
    CFNumberRef n = (CFNumberRef)CFDictionaryGetValue(traits, kCTFontSymbolicTrait);
    if (n)
        CFNumberGetValue(n, kCFNumberSInt32Type, &symbolic);
    CGFloat weight = 0;
    bool hasWeight = false;
    n = (CFNumberRef)CFDictionaryGetValue(traits, kCTFontWeightTrait);
    if (n && CFGetTypeID(n) == CFNumberGetTypeID())
        hasWeight = CFNumberGetValue(n, kCFNumberCGFloatType, &weight);
    CFStringRef design = (CFStringRef)CFDictionaryGetValue(traits, kCTFontUIFontDesignTrait);
    bool system = CTFontIsSystemUIFont(font);
    bool mono = (symbolic & kCTFontMonoSpaceTrait) ||
                (design && CFGetTypeID(design) == CFStringGetTypeID() && CFEqual(design, kCTFontUIFontDesignMonospaced));
    bool serif = design && CFGetTypeID(design) == CFStringGetTypeID() && CFEqual(design, kCTFontUIFontDesignSerif);
    bool rounded = design && CFGetTypeID(design) == CFStringGetTypeID() && CFEqual(design, kCTFontUIFontDesignRounded);
    CGFloat slant = 0;
    n = (CFNumberRef)CFDictionaryGetValue(traits, kCTFontSlantTrait);
    if (n && CFGetTypeID(n) == CFNumberGetTypeID())
        CFNumberGetValue(n, kCFNumberCGFloatType, &slant);
    bool italic = (symbolic & kCTFontItalicTrait) != 0 || slant > 0.01;
    if (!hasWeight && (symbolic & kCTFontBoldTrait))
        weight = system ? 0.3 : 0.4, hasWeight = true;
    if (!hasWeight && !italic && !(mono && !(CTFontGetSymbolicTraits(font) & kCTFontMonoSpaceTrait)) && !serif && !rounded)
        return NULL;
    if (!hasWeight)
        weight = CTFontGetWeight(font);

    /* the families to choose from: the font's own, or the system's monospaced or serif ones */
    std::vector<CFStringRef> families;
    if (mono && system) {
        families.push_back(CFSTR("Fragment Mono"));
        families.push_back(CFSTR("DejaVu Sans Mono"));
    } else if (serif && system) {
        families.push_back(CFSTR("Liberation Serif"));
    } else if (rounded && system && !italic) {
        families.push_back(CFSTR("Open Runde"));
    } else {
        CFStringRef own = CTFontCopyFamilyName(font);
        if (!own)
            return NULL;
        families.push_back((CFStringRef)CFAutorelease(own));
    }
    CGFontRef best = NULL;
    CGFloat bestDistance = INFINITY;
    for (CFStringRef family : families) {
        CGFloat d;
        CGFontRef cg = CTFontRegistryCopyNearestFace(family, weight, italic, &d);
        if (cg && d < bestDistance - 0.01) {
            if (best)
                CFRelease(best);
            best = cg;
            bestDistance = d;
        } else if (cg) {
            CFRelease(cg);
        }
    }
    if (!best)
        return NULL;
    if (system && (mono || serif))
        best = CTFontRegistryFaceAs(best, mono ? "SFMono-" : ".NewYork-");
    else
        best = CTFontRegistryFaceLike(best, font->cg);
    CTFontRef out = font_from_graphics(best, size > 0 ? size : CTFontGetSize(font), m);
    CFRelease(best);
    return out;
}

#define kUsage CFSTR("NSCTFontUIUsageAttribute")

CTFontRef
CTFontCreateFromDescriptor(CTFontDescriptorRef descriptor, CGFloat size, const CGAffineTransform *matrix)
{
    CFDictionaryRef a = CTFontDescriptorCopyAttributes(descriptor);
    CFTypeRef name = CFDictionaryGetValue(a, kCTFontNameAttribute);
    if (!name)
        name = CFDictionaryGetValue(a, kCTFontFamilyNameAttribute);
    CFTypeRef s = CFDictionaryGetValue(a, kCTFontSizeAttribute);
    if (size == 0 && s && CFGetTypeID(s) == CFNumberGetTypeID())
        CFNumberGetValue((CFNumberRef)s, kCFNumberCGFloatType, &size);
    CGAffineTransform m = matrix ? *matrix : CGAffineTransformIdentity;
    CFTypeRef md = CFDictionaryGetValue(a, kCTFontMatrixAttribute);
    if (!matrix && md && CFGetTypeID(md) == CFDataGetTypeID() && (size_t)CFDataGetLength((CFDataRef)md) == sizeof m)
        memcpy(&m, CFDataGetBytePtr((CFDataRef)md), sizeof m);
    /* a design with no name is one of the system font's */
    CFTypeRef traits = CFDictionaryGetValue(a, kCTFontTraitsAttribute);
    if (!name && traits && CFGetTypeID(traits) == CFDictionaryGetTypeID() &&
        CFDictionaryContainsKey((CFDictionaryRef)traits, kCTFontUIFontDesignTrait))
        name = CFSTR(".AppleSystemUIFont");
    /* so has a text style, which its face's private name may repeat */
    if (!name || (CFGetTypeID(name) == CFStringGetTypeID() && CFStringHasPrefix((CFStringRef)name, CFSTR(".AppleSystemUIFace"))))
        if (CFStringRef own = CTTextStyleCopyFontName((CFStringRef)CFDictionaryGetValue(a, kUsage)))
            name = CFAutorelease(own);
    CGFontRef cg = CTFontDescriptorGetGraphicsFont(descriptor);
    CTFontRef f = cg ? font_from_graphics(cg, size, &m)
                     : CTFontCreateWithName(name && CFGetTypeID(name) == CFStringGetTypeID() ? (CFStringRef)name : NULL, size, &m);
    CTFontRef styled = f && traits ? copy_with_descriptor_traits(f, (CFDictionaryRef)traits, size, &m) : NULL;
    if (styled) {
        CFRelease(f);
        f = styled;
    }
    CFTypeRef variation = CFDictionaryGetValue(a, kCTFontVariationAttribute);
    if (f && variation) {
        CGFontRef varied = copy_varied(f->cg, variation);
        if (varied != f->cg) {
            CFRelease(f);
            f = font_from_graphics(varied, size, &m);
        }
        CFRelease(varied);
    }
    CTFontSetLine(f, CTTextStyleLine((CFStringRef)CFDictionaryGetValue(a, kUsage)));
    CFRelease(a);
    take_cascade(f, descriptor, NULL);
    return f;
}

CTFontRef
CTFontCreateWithFontDescriptor(CTFontDescriptorRef descriptor, CGFloat size, const CGAffineTransform *matrix)
{
    CTFontRef f = descriptor ? CTFontCreateFromDescriptor(descriptor, size, matrix) : NULL;
    if (f)
        ((struct __CTFont *)f)->descriptor = (CTFontDescriptorRef)CFRetain(descriptor);
    return f;
}

CTFontRef
CTFontCreateWithFontDescriptorAndOptions(CTFontDescriptorRef d, CGFloat size, const CGAffineTransform *m, CTFontOptions o)
{
    return CTFontCreateWithFontDescriptor(d, size, m);
}

CTFontRef
CTFontCreateCopyWithAttributes(CTFontRef font, CGFloat size, const CGAffineTransform *matrix, CTFontDescriptorRef attributes)
{
    if (!font)
        return NULL;
    CFDictionaryRef a = attributes ? CTFontDescriptorCopyAttributes(attributes) : NULL;
    CFTypeRef number = a ? CFDictionaryGetValue(a, kCTFontSizeAttribute) : NULL;
    if (size <= 0 && number && CFGetTypeID(number) == CFNumberGetTypeID())
        CFNumberGetValue((CFNumberRef)number, kCFNumberCGFloatType, &size);
    if (size <= 0)
        size = font->size;
    const CGAffineTransform *m = matrix ? matrix : &font->matrix;
    CFTypeRef name = a ? CFDictionaryGetValue(a, kCTFontNameAttribute) : NULL;
    CGFontRef named = name && CFGetTypeID(name) == CFStringGetTypeID() ? CTFontRegistryCopyGraphicsFont((CFStringRef)name) : NULL;
    CTFontRef f = font_from_graphics(named ? named : font->cg, size, m);
    if (named)
        CFRelease(named);
    CFTypeRef traits = a ? CFDictionaryGetValue(a, kCTFontTraitsAttribute) : NULL;
    if (f && traits) {
        CTFontRef styled = copy_with_descriptor_traits(f, (CFDictionaryRef)traits, size, m);
        if (styled) {
            CFRelease(f);
            f = styled;
        }
    }
    CFTypeRef variation = a ? CFDictionaryGetValue(a, kCTFontVariationAttribute) : NULL;
    if (f && variation) {
        CGFontRef varied = copy_varied(f->cg, variation);
        if (varied != f->cg) {
            CFRelease(f);
            f = font_from_graphics(varied, size, m);
        }
        CFRelease(varied);
    }
    take_cascade(f, attributes, font);
    if (f && (attributes || font->descriptor)) {
        /* it keeps what the font was asked for with, and what this asks for, but for what the font found answers */
        CFDictionaryRef old = font->descriptor ? CTFontDescriptorCopyAttributes(font->descriptor) : NULL;
        CFMutableDictionaryRef all = old ? CFDictionaryCreateMutableCopy(NULL, 0, old)
                                         : CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks,
                                                                     &kCFTypeDictionaryValueCallBacks);
        if (old)
            CFRelease(old);
        if (a)
            CFDictionaryApplyFunction(
                a, [](const void *k, const void *v, void *to) { CFDictionarySetValue((CFMutableDictionaryRef)to, k, v); }, all);
        for (CFStringRef key : {kCTFontNameAttribute, kCTFontFamilyNameAttribute, kCTFontTraitsAttribute, kCTFontSizeAttribute,
                                kCTFontMatrixAttribute})
            CFDictionaryRemoveValue(all, key);
        if (CFDictionaryGetCount(all))
            ((struct __CTFont *)f)->descriptor = CTFontDescriptorCreateWithAttributesAndOptions(
                all, CTFontDescriptorGetStoredOptions(attributes) | CTFontDescriptorGetStoredOptions(font->descriptor));
        CFRelease(all);
    }
    CFTypeRef usage = a ? CFDictionaryGetValue(a, kUsage) : NULL;
    CTFontSetLine(f, usage ? CTTextStyleLine((CFStringRef)usage) : font->line);
    if (a)
        CFRelease(a);
    return f;
}

CTFontRef
CTFontCreateCopyWithFamily(CTFontRef font, CGFloat size, const CGAffineTransform *matrix, CFStringRef family)
{
    CTFontRef f = family ? CTFontCreateWithName(family, size > 0 ? size : font->size, matrix ? matrix : &font->matrix) : NULL;
    return f ? f : NULL;
}

CTFontRef
CTFontCreateWithPlatformFont(ATSFontRef platformFont, CGFloat size, const CGAffineTransform *matrix,
                             CTFontDescriptorRef attributes)
{
    return NULL;
}

CTFontRef
CTFontCreateWithQuickdrawInstance(ConstStr255Param name, int16_t identifier, uint8_t style, CGFloat size)
{
    return NULL;
}

ATSFontRef
CTFontGetPlatformFont(CTFontRef font, CTFontDescriptorRef *attributes)
{
    return 0;
}

CGFontRef
CTFontCopyGraphicsFont(CTFontRef font, CTFontDescriptorRef *attributes)
{
    if (attributes)
        *attributes = NULL;
    return font ? (CGFontRef)CFRetain(font->cg) : NULL;
}

#pragma mark - Metrics

CGFloat CTFontGetSize(CTFontRef f) { return f ? f->size : 0; }
CGAffineTransform CTFontGetMatrix(CTFontRef f) { return f ? f->matrix : CGAffineTransformIdentity; }
unsigned CTFontGetUnitsPerEm(CTFontRef f) { return f ? (unsigned)f->upem : 0; }
CFIndex CTFontGetGlyphCount(CTFontRef f) { return f ? (CFIndex)((FT_Face)f->face)->num_glyphs : 0; }
CFStringEncoding CTFontGetStringEncoding(CTFontRef f) { return kCFStringEncodingUnicode; }

static double
scale(CTFontRef f)
{
    return f->size / f->upem;
}

/* One of hhea's three heights, in points. OS/2's typographic ones don't count, whatever the font's
 * fsSelection asks for: macOS doesn't look at them. */
static CGFloat
hhea_height(CTFontRef f, size_t at)
{
    size_t len;
    const uint8_t *h = f ? CTFontTable(f, 'hhea', &len) : NULL;
    return h && len >= 10 ? s16(h + at) * scale(f) : 0;
}

CFStringRef
CTFontFinchCopyFindingName(CTFontRef f)
{
    return f ? CFStringCreateWithCString(NULL, CTFontRegistryFindingName(f->cg).c_str(), kCFStringEncodingUTF8) : NULL;
}

CFStringRef
CTFontFinchCopyFaceName(CTFontRef f, CFStringRef face)
{
    char own[256];
    const char *as = f && f->heights && face && CFStringGetCString(face, own, sizeof own, kCFStringEncodingUTF8)
                         ? finch_font_name_in_family(own, CTFontRegistryFindingName(f->cg).c_str())
                         : NULL;
    return as ? CFStringCreateWithCString(NULL, as, kCFStringEncodingUTF8) : face ? (CFStringRef)CFRetain(face) : NULL;
}

/* (a real font by its family: one that an app brought, or a Mac's) */
bool
CTFontFinchIsSetSolid(CTFontRef f)
{
    if (!f || f->heights)
        return f && f->heights->solid;
    CFStringRef family = CTFontCopyFamilyName(f);
    bool solid = false;
    for (CFStringRef old : {CFSTR("Helvetica"), CFSTR("Times"), CFSTR("Courier"), CFSTR("Palatino"), CFSTR("Hoefler Text"), CFSTR("Skia"),
                            CFSTR("STSong"), CFSTR("Sathu"), CFSTR("Silom"), CFSTR("Academy Engraved LET"), CFSTR("Party LET")})
        solid |= family && CFEqual(family, old);
    if (family)
        CFRelease(family);
    return solid;
}

/* (stand-ins report the heights of the ones they stand for: FinchFonts.h) */
CGFloat CTFontGetAscent(CTFontRef f) { return f && f->heights ? f->heights->ascent * f->size : hhea_height(f, 4); }
CGFloat CTFontGetDescent(CTFontRef f) { return f && f->heights ? f->heights->descent * f->size : 0 - hhea_height(f, 6); }
CGFloat
CTFontGetLeading(CTFontRef f)
{
    if (f && f->line && f->heights)
        return (f->line - f->heights->ascent - f->heights->descent) * f->size;
    return f && f->heights ? f->heights->leading * f->size : hhea_height(f, 8);
}

void
CTFontSetLine(CTFontRef f, double line)
{
    if (f)
        ((struct __CTFont *)f)->line = line;
}

CGFloat
CTFontGetCapHeight(CTFontRef f)
{
    return f ? CGFontGetCapHeight(f->cg) * scale(f) : 0;
}

CGFloat
CTFontGetXHeight(CTFontRef f)
{
    return f ? CGFontGetXHeight(f->cg) * scale(f) : 0;
}

CGFloat
CTFontGetUnderlinePosition(CTFontRef f)
{
    size_t len;
    const uint8_t *t = f ? CTFontTable(f, 'post', &len) : NULL;
    return t && len >= 12 ? s16(t + 8) * scale(f) : 0;
}

CGFloat
CTFontGetUnderlineThickness(CTFontRef f)
{
    size_t len;
    const uint8_t *t = f ? CTFontTable(f, 'post', &len) : NULL;
    return t && len >= 12 ? s16(t + 10) * scale(f) : 0;
}

CGFloat
CTFontGetSlantAngle(CTFontRef f)
{
    return f ? CGFontGetItalicAngle(f->cg) : 0;
}

CGRect
CTFontGetBoundingBox(CTFontRef f)
{
    if (!f)
        return CGRectZero;
    CGRect b = CGFontGetFontBBox(f->cg);
    double s = scale(f);
    CGRect r = CGRectMake(b.origin.x * s, b.origin.y * s, b.size.width * s, b.size.height * s);
    return CGAffineTransformIsIdentity(f->matrix) ? r : CGRectApplyAffineTransform(r, f->matrix);
}

#pragma mark - Names

static int
name_id(CFStringRef key)
{
    struct {
        CFStringRef const *key;
        int id;
    } map[] = {
        {&kCTFontCopyrightNameKey, 0}, {&kCTFontFamilyNameKey, 1}, {&kCTFontSubFamilyNameKey, 2},
        {&kCTFontStyleNameKey, 2}, {&kCTFontUniqueNameKey, 3}, {&kCTFontFullNameKey, 4},
        {&kCTFontVersionNameKey, 5}, {&kCTFontPostScriptNameKey, 6}, {&kCTFontTrademarkNameKey, 7},
        {&kCTFontManufacturerNameKey, 8}, {&kCTFontDesignerNameKey, 9}, {&kCTFontDescriptionNameKey, 10},
        {&kCTFontVendorURLNameKey, 11}, {&kCTFontDesignerURLNameKey, 12}, {&kCTFontLicenseNameKey, 13},
        {&kCTFontLicenseURLNameKey, 14}, {&kCTFontSampleTextNameKey, 19}, {&kCTFontPostScriptCIDNameKey, 20},
    };
    for (auto &m : map)
        if (CFEqual(key, *m.key))
            return m.id;
    return -1;
}

CFStringRef
CTFontCopyName(CTFontRef f, CFStringRef key)
{
    if (!f || !key)
        return NULL;
    int id = name_id(key);
    return id < 0 ? NULL : CTFontNameString(f, (uint16_t)id);
}

CFStringRef
CTFontCopyLocalizedName(CTFontRef f, CFStringRef key, CFStringRef *language)
{
    if (language)
        *language = NULL;
    return CTFontCopyName(f, key);
}

CFStringRef CTFontCopyPostScriptName(CTFontRef f) { return f ? CTFontNameString(f, 6) : NULL; }

CFStringRef
CTFontCopyFamilyName(CTFontRef f)
{
    if (!f)
        return NULL;
    CFStringRef typographic = CTFontNameString(f, 16);
    return typographic ? typographic : CTFontNameString(f, 1);
}

CFStringRef CTFontCopyFullName(CTFontRef f) { return f ? CTFontNameString(f, 4) : NULL; }
CFStringRef CTFontCopyDisplayName(CTFontRef f) { return CTFontCopyFullName(f); }

#pragma mark - Traits

/* A variable font's weight: the instance's 'wght' coordinate, which its OS/2 table (the
 * default instance's) doesn't give. */
static bool
variation_weight(CTFontRef f, double *weight)
{
    if (!f->coords)
        return false;
    size_t len;
    const uint8_t *fvar = CTFontTable(f, 'fvar', &len);
    if (!fvar || len < 16)
        return false;
    uint16_t offset = ct_be16(fvar + 4), count = ct_be16(fvar + 8), size = ct_be16(fvar + 10);
    for (uint16_t i = 0; i < count && i < f->coords->size(); i++) {
        size_t at = (size_t)offset + (size_t)i * size;
        if (at + 4 > len)
            break;
        if (ct_be32(fvar + at) == 'wght') {
            *weight = (*f->coords)[i];
            return true;
        }
    }
    return false;
}

CTFontSymbolicTraits
CTFontGetSymbolicTraits(CTFontRef f)
{
    if (!f)
        return 0;
    uint32_t t = 0;
    size_t len;
    const uint8_t *head = CTFontTable(f, 'head', &len);
    uint16_t mac_style = head && len >= 46 ? ct_be16(head + 44) : 0;
    size_t os2len;
    const uint8_t *os2 = CTFontTable(f, 'OS/2', &os2len);
    uint16_t sel = os2 && os2len >= 64 ? ct_be16(os2 + 62) : 0;
    if ((mac_style & 2) || (sel & 1))
        t |= kCTFontTraitItalic;
    double instance;
    if (variation_weight(f, &instance)) {
        /* (as Apple's: a semibold or heavier instance is bold) */
        if (instance >= 600)
            t |= kCTFontTraitBold;
    } else if ((mac_style & 1) || (sel & 0x20))
        t |= kCTFontTraitBold;
    else if (os2 && os2len >= 6 && ct_be16(os2 + 4) >= 600 && CTFontIsSystemUIFont(f))
        t |= kCTFontTraitBold; /* (Apple's system font: semibold and heavier faces are bold) */
    /* (the family class, from OS/2's sFamilyClass, in the stylistic class bits) */
    if (os2 && os2len >= 32) {
        uint8_t family_class = os2[30];
        if ((family_class >= 1 && family_class <= 5) || (family_class >= 7 && family_class <= 10) || family_class == 12)
            t |= (uint32_t)family_class << kCTFontClassMaskShift;
    }
    const uint8_t *post = CTFontTable(f, 'post', &len);
    if (post && len >= 16 && ct_be32(post + 12))
        t |= kCTFontTraitMonoSpace;
    if (os2 && os2len >= 8) {
        uint16_t width = ct_be16(os2 + 6);
        if (width && width < 5)
            t |= kCTFontTraitCondensed;
        if (width > 5)
            t |= kCTFontTraitExpanded;
    }
    size_t color;
    if (CTFontTable(f, 'COLR', &color) || CTFontTable(f, 'sbix', &color) || CTFontTable(f, 'CBDT', &color) ||
        CTFontTable(f, 'SVG ', &color))
        t |= kCTFontTraitColorGlyphs;
    return t;
}

/* Apple's normalised weights for the OS/2 weight classes, interpolated. */
static double
normalised_weight(int w)
{
    static const double classes[] = {100, 200, 300, 400, 500, 600, 700, 800, 900};
    static const double weights[] = {-0.8, -0.6, -0.4, 0, 0.23, 0.3, 0.4, 0.56, 0.62};
    if (w <= 100)
        return -0.8;
    if (w >= 900)
        return 0.62;
    for (int i = 0; i < 8; i++)
        if (w <= classes[i + 1])
            return weights[i] + (weights[i + 1] - weights[i]) * (w - classes[i]) / 100;
    return 0;
}

CFDictionaryRef
CTFontCopyTraits(CTFontRef f)
{
    if (!f)
        return NULL;
    size_t len;
    const uint8_t *os2 = CTFontTable(f, 'OS/2', &len);
    int weight_class = os2 && len >= 6 ? ct_be16(os2 + 4) : 400;
    double instance;
    if (variation_weight(f, &instance))
        weight_class = (int)lround(instance);
    int width_class = os2 && len >= 8 ? ct_be16(os2 + 6) : 5;
    uint32_t sym = CTFontGetSymbolicTraits(f);
    double weight = normalised_weight(weight_class);
    double width = (width_class - 5) * 0.1;
    double slant = -CTFontGetSlantAngle(f) / 180.0;
    CFNumberRef vs = CFNumberCreate(NULL, kCFNumberSInt32Type, &sym), vw = CFNumberCreate(NULL, kCFNumberDoubleType, &weight);
    CFNumberRef vd = CFNumberCreate(NULL, kCFNumberDoubleType, &width), vl = CFNumberCreate(NULL, kCFNumberDoubleType, &slant);
    const void *keys[] = {kCTFontSymbolicTrait, kCTFontWeightTrait, kCTFontWidthTrait, kCTFontSlantTrait};
    const void *vals[] = {vs, vw, vd, vl};
    CFDictionaryRef d = CFDictionaryCreate(NULL, keys, vals, 4, &kCFTypeDictionaryKeyCallBacks,
                                           &kCFTypeDictionaryValueCallBacks);
    CFRelease(vs), CFRelease(vw), CFRelease(vd), CFRelease(vl);
    return d;
}

CTFontRef
CTFontCreateCopyWithSymbolicTraits(CTFontRef font, CGFloat size, const CGAffineTransform *matrix,
                                   CTFontSymbolicTraits value, CTFontSymbolicTraits mask)
{
    if (!font)
        return NULL;
    CTFontSymbolicTraits have = CTFontGetSymbolicTraits(font);
    CTFontSymbolicTraits want = (have & ~mask) | (value & mask);
    if (want == have)
        return CTFontCreateCopyWithAttributes(font, size, matrix, NULL);
    /* the family's other faces: bold and italic among the installed fonts */
    const CTFontSymbolicTraits styles = kCTFontTraitBold | kCTFontTraitItalic;
    if ((want ^ have) & ~styles)
        return NULL;
    CFStringRef family = CTFontCopyFamilyName(font);
    CGFontRef cg = family ? CTFontRegistryCopyFamilyFace(family, want & kCTFontTraitBold, want & kCTFontTraitItalic)
                          : NULL;
    /* These replacements do not have every style. Keep real italic and bold
     * faces available when apps add emphasis to the system or SF Mono font. */
    if (!cg && family) {
        CFStringRef substitute = NULL;
        if (CFEqual(family, CFSTR("San Grotesque")) && (want & kCTFontTraitItalic))
            substitute = CFSTR("Inter");
        else if (CFEqual(family, CFSTR("Fragment Mono")) && (want & kCTFontTraitBold))
            substitute = CFSTR("DejaVu Sans Mono");
        if (substitute)
            cg = CTFontRegistryCopyFamilyFace(substitute, want & kCTFontTraitBold, want & kCTFontTraitItalic);
        if (cg && CFEqual(family, CFSTR("Fragment Mono")))
            cg = CTFontRegistryFaceAs(cg, "SFMono-");
    }
    cg = CTFontRegistryFaceLike(cg, font->cg);
    if (family)
        CFRelease(family);
    if (!cg)
        return NULL;
    CTFontRef f = font_from_graphics(cg, size > 0 ? size : font->size, matrix ? matrix : &font->matrix);
    CFRelease(cg);
    take_cascade(f, NULL, font);
    CTFontSetLine(f, font->line);
    return f;
}

#pragma mark - Glyphs

bool
CTFontGetGlyphsForCharacters(CTFontRef f, const UniChar characters[], CGGlyph glyphs[], CFIndex count)
{
    if (!f || !characters || !glyphs)
        return false;
    bool all = true;
    FT_Face face = (FT_Face)f->face;
    pthread_mutex_lock(&ft_lock);
    for (CFIndex i = 0; i < count; i++) {
        UniChar c = characters[i];
        uint32_t cp = c;
        if (CFStringIsSurrogateHighCharacter(c) && i + 1 < count && CFStringIsSurrogateLowCharacter(characters[i + 1])) {
            cp = CFStringGetLongCharacterForSurrogatePair(c, characters[i + 1]);
            glyphs[i] = (CGGlyph)FT_Get_Char_Index(face, cp);
            glyphs[i + 1] = 0;
            all &= glyphs[i] != 0;
            i++;
            continue;
        }
        glyphs[i] = (CGGlyph)FT_Get_Char_Index(face, cp);
        all &= glyphs[i] != 0;
    }
    pthread_mutex_unlock(&ft_lock);
    return all;
}

void
CTFontGetUnitAdvances(CTFontRef f, const CGGlyph glyphs[], size_t count, int advances[])
{
    CGFontGetGlyphAdvances(f->cg, glyphs, count, advances);
    if (f->digits)
        for (size_t i = 0; i < count; i++)
            advances[i] += tracking_after(f, glyphs[i], advances[i]);
}

double
CTFontGetAdvancesForGlyphs(CTFontRef f, CTFontOrientation orientation, const CGGlyph glyphs[], CGSize advances[],
                           CFIndex count)
{
    if (!f || !glyphs)
        return 0;
    std::vector<int> units((size_t)count);
    CTFontGetUnitAdvances(f, glyphs, (size_t)count, units.data());
    double total = 0, s = scale(f);
    for (CFIndex i = 0; i < count; i++) {
        double a = units[(size_t)i] * s;
        total += a;
        if (advances)
            advances[i] = orientation == kCTFontOrientationVertical ? CGSizeMake(0, f->size) : CGSizeMake(a, 0);
    }
    return orientation == kCTFontOrientationVertical ? count * f->size : total;
}

CGRect
CTFontGetBoundingRectsForGlyphs(CTFontRef f, CTFontOrientation orientation, const CGGlyph glyphs[], CGRect rects[],
                                CFIndex count)
{
    if (!f || !glyphs)
        return CGRectZero;
    std::vector<CGRect> boxes((size_t)count);
    CGFontGetGlyphBBoxes(f->cg, glyphs, (size_t)count, boxes.data());
    double s = scale(f);
    CGRect all = CGRectNull;
    for (CFIndex i = 0; i < count; i++) {
        CGRect b = boxes[(size_t)i];
        CGRect r = CGRectMake(b.origin.x * s, b.origin.y * s, b.size.width * s, b.size.height * s);
        if (!CGAffineTransformIsIdentity(f->matrix) && !CGRectIsEmpty(r))
            r = CGRectApplyAffineTransform(r, f->matrix);
        if (rects)
            rects[i] = r;
        if (!CGRectIsEmpty(r))
            all = CGRectUnion(all, r);
    }
    return CGRectIsNull(all) ? CGRectZero : all;
}

CGRect
CTFontGetOpticalBoundsForGlyphs(CTFontRef f, const CGGlyph glyphs[], CGRect rects[], CFIndex count, CFOptionFlags options)
{
    if (!f || !glyphs || count <= 0)
        return CGRectZero;
    /* as macOS: each glyph's advance by the font's ascent and descent, whatever its ink */
    std::vector<CGSize> adv((size_t)count);
    CTFontGetAdvancesForGlyphs(f, kCTFontOrientationHorizontal, glyphs, adv.data(), count);
    CGFloat ascent = CTFontGetAscent(f), descent = CTFontGetDescent(f);
    CGRect all = CGRectNull;
    for (CFIndex i = 0; i < count; i++) {
        CGRect r = CGRectMake(0, -descent, adv[(size_t)i].width, ascent + descent);
        if (rects)
            rects[i] = r;
        all = CGRectUnion(all, r);
    }
    return all;
}

void
CTFontGetVerticalTranslationsForGlyphs(CTFontRef f, const CGGlyph glyphs[], CGSize translations[], CFIndex count)
{
    std::vector<CGSize> adv((size_t)count);
    CTFontGetAdvancesForGlyphs(f, kCTFontOrientationHorizontal, glyphs, adv.data(), count);
    for (CFIndex i = 0; i < count; i++)
        translations[i] = CGSizeMake(-adv[(size_t)i].width / 2, -CTFontGetAscent(f));
}

namespace {
/* FreeType ends each contour with a line back to its start; Apple's paths let the close do that. */
struct Decompose {
    CGMutablePathRef path;
    CGAffineTransform t;
    bool open, pending;
    FT_Vector start, line;

    void flush(bool closing)
    {
        if (pending && !(closing && line.x == start.x && line.y == start.y))
            CGPathAddLineToPoint(path, &t, line.x, line.y);
        pending = false;
    }
    void close()
    {
        flush(true);
        if (open)
            CGPathCloseSubpath(path);
        open = false;
    }
};
}  // namespace

CGPathRef
CTFontCreatePathForGlyph(CTFontRef f, CGGlyph glyph, const CGAffineTransform *matrix)
{
    if (!f)
        return NULL;
    FT_Face face = (FT_Face)f->face;
    pthread_mutex_lock(&ft_lock);
    if (FT_Load_Glyph(face, glyph, FT_LOAD_NO_SCALE | FT_LOAD_NO_HINTING) ||
        face->glyph->format != FT_GLYPH_FORMAT_OUTLINE || face->glyph->outline.n_points == 0 || FT_HAS_SBIX(face)) {
        /* (nothing drawn, or a picture: no path, as macOS's) */
        pthread_mutex_unlock(&ft_lock);
        return NULL;
    }
    double s = scale(f) / 2;
    Decompose d = {};
    d.path = CGPathCreateMutable();
    d.t = CGAffineTransformConcat(CGAffineTransformMakeScale(s, s), f->matrix);
    if (matrix)
        d.t = CGAffineTransformConcat(d.t, *matrix);
    FT_Outline_Funcs funcs = {
        [](const FT_Vector *to, void *u) -> int {
            Decompose *d = (Decompose *)u;
            d->close();
            CGPathMoveToPoint(d->path, &d->t, to->x, to->y);
            d->open = true;
            d->start = *to;
            return 0;
        },
        [](const FT_Vector *to, void *u) -> int {
            Decompose *d = (Decompose *)u;
            d->flush(false);
            d->line = *to;
            d->pending = true;
            return 0;
        },
        [](const FT_Vector *c, const FT_Vector *to, void *u) -> int {
            Decompose *d = (Decompose *)u;
            d->flush(false);
            CGPathAddQuadCurveToPoint(d->path, &d->t, c->x, c->y, to->x, to->y);
            return 0;
        },
        [](const FT_Vector *c1, const FT_Vector *c2, const FT_Vector *to, void *u) -> int {
            Decompose *d = (Decompose *)u;
            d->flush(false);
            CGPathAddCurveToPoint(d->path, &d->t, c1->x, c1->y, c2->x, c2->y, to->x, to->y);
            return 0;
        },
        1, 0,      /* in half units: the points that TrueType leaves out lie halfway between two others */
    };
    FT_Outline_Decompose(&face->glyph->outline, &funcs, &d);
    d.close();
    pthread_mutex_unlock(&ft_lock);
    return d.path;
}

CFStringRef
CTFontCopyNameForGlyph(CTFontRef f, CGGlyph glyph)
{
    return f ? CGFontCopyGlyphNameForGlyph(f->cg, glyph) : NULL;
}

CGGlyph
CTFontGetGlyphWithName(CTFontRef f, CFStringRef name)
{
    return f ? CGFontGetGlyphWithGlyphName(f->cg, name) : 0;
}

CFIndex
CTFontGetLigatureCaretPositions(CTFontRef f, CGGlyph glyph, CGFloat positions[], CFIndex maxPositions)
{
    return 0;
}

void
CTFontDrawGlyphs(CTFontRef f, const CGGlyph glyphs[], const CGPoint positions[], size_t count, CGContextRef context)
{
    if (!f || !context)
        return;
    /*
     * As Apple's: the font is left set in the context (so is a text clip),
     * the glyphs are placed through the context's text matrix, and colour
     * glyphs are drawn in colour.
     */
    CGAffineTransform saved = CGContextGetTextMatrix(context);
    CGContextSetFont(context, f->cg);
    CGContextSetFontSize(context, f->size);
    CGAffineTransform tm = CGAffineTransformConcat(f->matrix, saved);
    tm.tx = saved.tx, tm.ty = saved.ty;
    CGContextSetTextMatrix(context, tm);
    CGContextFinchShowGlyphsWithColor(context, glyphs, positions, count);
    CGContextSetTextMatrix(context, saved);
}

#pragma mark - Tables, characters, variations, features

CFArrayRef
CTFontCopyAvailableTables(CTFontRef f, CTFontTableOptions options)
{
    return f ? CGFontCopyTableTags(f->cg) : NULL;
}

bool
CTFontHasTable(CTFontRef f, CTFontTableTag tag)
{
    return f && CTFontTable(f, tag, NULL) != NULL;
}

CFDataRef
CTFontCopyTable(CTFontRef f, CTFontTableTag tag, CTFontTableOptions options)
{
    return f ? CGFontCopyTableForTag(f->cg, tag) : NULL;
}

CFCharacterSetRef
CTFontCopyCharacterSet(CTFontRef f)
{
    if (!f)
        return NULL;
    CFMutableCharacterSetRef set = CFCharacterSetCreateMutable(NULL);
    FT_Face face = (FT_Face)f->face;
    pthread_mutex_lock(&ft_lock);
    FT_UInt gi;
    FT_ULong c = FT_Get_First_Char(face, &gi);
    while (gi) {
        CFCharacterSetAddCharactersInRange(set, CFRangeMake((CFIndex)c, 1));
        c = FT_Get_Next_Char(face, c, &gi);
    }
    pthread_mutex_unlock(&ft_lock);
    CFCharacterSetRef out = CFCharacterSetCreateCopy(NULL, set);
    CFRelease(set);
    return out;
}

CFArrayRef
CTFontCopySupportedLanguages(CTFontRef f)
{
    return CFArrayCreate(NULL, NULL, 0, &kCFTypeArrayCallBacks);
}

CFArrayRef
CTFontCopyVariationAxes(CTFontRef f)
{
    if (!f)
        return NULL;
    CFArrayRef cgaxes = CGFontCopyVariationAxes(f->cg);
    if (!cgaxes)
        return NULL;
    size_t len;
    const uint8_t *fvar = CTFontTable(f, 'fvar', &len);
    CFMutableArrayRef out = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    for (CFIndex i = 0; i < CFArrayGetCount(cgaxes); i++) {
        CFDictionaryRef a = (CFDictionaryRef)CFArrayGetValueAtIndex(cgaxes, i);
        uint32_t tag = 0;
        uint16_t flags = 0;
        if (fvar && len >= 16) {
            const uint8_t *rec = fvar + ct_be16(fvar + 4) + ct_be16(fvar + 10) * i;
            if (rec + 20 <= fvar + len)
                tag = ct_be32(rec), flags = ct_be16(rec + 16);
        }
        int hidden = flags & 1;
        CFNumberRef id = CFNumberCreate(NULL, kCFNumberSInt32Type, &tag), h = CFNumberCreate(NULL, kCFNumberIntType, &hidden);
        const void *keys[] = {kCTFontVariationAxisIdentifierKey, kCTFontVariationAxisMinimumValueKey,
                              kCTFontVariationAxisMaximumValueKey, kCTFontVariationAxisDefaultValueKey,
                              kCTFontVariationAxisNameKey, kCTFontVariationAxisHiddenKey};
        const void *vals[] = {id, CFDictionaryGetValue(a, kCGFontVariationAxisMinValue),
                              CFDictionaryGetValue(a, kCGFontVariationAxisMaxValue),
                              CFDictionaryGetValue(a, kCGFontVariationAxisDefaultValue),
                              CFDictionaryGetValue(a, kCGFontVariationAxisName), h};
        CFDictionaryRef d = CFDictionaryCreate(NULL, keys, vals, hidden ? 6 : 5, &kCFTypeDictionaryKeyCallBacks,
                                               &kCFTypeDictionaryValueCallBacks);
        CFArrayAppendValue(out, d);
        CFRelease(d), CFRelease(id), CFRelease(h);
    }
    CFRelease(cgaxes);
    return out;
}

extern "C" CFArrayRef
CTFontCopyVariationAxesInternal(CTFontRef font)
{
    return CTFontCopyVariationAxes(font);
}

CFDictionaryRef
CTFontCopyVariation(CTFontRef f)
{
    if (!f || !f->coords)
        return NULL;
    CFArrayRef axes = CTFontCopyVariationAxes(f);
    if (!axes)
        return NULL;
    CFMutableDictionaryRef out = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks,
                                                           &kCFTypeDictionaryValueCallBacks);
    for (CFIndex i = 0; i < CFArrayGetCount(axes) && (size_t)i < f->coords->size(); i++) {
        CFDictionaryRef a = (CFDictionaryRef)CFArrayGetValueAtIndex(axes, i);
        double standard = 0;
        if (CFTypeRef d = CFDictionaryGetValue(a, kCTFontVariationAxisDefaultValueKey))
            CFNumberGetValue((CFNumberRef)d, kCFNumberDoubleType, &standard);
        if ((*f->coords)[(size_t)i] == standard)
            continue; /* only what differs from the font as it is */
        CFNumberRef v = CFNumberCreate(NULL, kCFNumberDoubleType, &(*f->coords)[(size_t)i]);
        CFDictionarySetValue(out, CFDictionaryGetValue(a, kCTFontVariationAxisIdentifierKey), v);
        CFRelease(v);
    }
    CFRelease(axes);
    return out;
}

#pragma mark - Descriptors, fallback, UI fonts

CTFontDescriptorRef
CTFontCopyFontDescriptor(CTFontRef f)
{
    if (!f)
        return NULL;
    /* what it was asked for with, and the font that was found */
    CFDictionaryRef asked = f->descriptor ? CTFontDescriptorCopyAttributes(f->descriptor) : NULL;
    CFMutableDictionaryRef a = asked ? CFDictionaryCreateMutableCopy(NULL, 0, asked)
                                     : CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks,
                                                                 &kCFTypeDictionaryValueCallBacks);
    if (asked)
        CFRelease(asked);
    CFStringRef ps = CTFontCopyPostScriptName(f);
    if (f->heights) {
        if (ps)
            CFRelease(ps);
        ps = CFStringCreateWithCString(NULL, CTFontRegistryFindingName(f->cg).c_str(), kCFStringEncodingUTF8);
    }
    CFNumberRef size = CFNumberCreate(NULL, kCFNumberCGFloatType, &f->size);
    CFDictionarySetValue(a, kCTFontNameAttribute, ps ? ps : CFSTR(""));
    CFDictionarySetValue(a, kCTFontSizeAttribute, size);
    CFRelease(size);
    if (f->cascade)
        CFDictionarySetValue(a, kCTFontCascadeListAttribute, f->cascade);
    CFDictionaryRemoveValue(a, kCTFontMatrixAttribute);
    if (!CGAffineTransformIsIdentity(f->matrix)) {
        CFDataRef m = CFDataCreate(NULL, (const UInt8 *)&f->matrix, sizeof f->matrix);
        CFDictionarySetValue(a, kCTFontMatrixAttribute, m);
        CFRelease(m);
    }
    /* a font that isn't the one its name finds goes with the descriptor */
    CGFontRef same = ps ? CTFontRegistryCopyGraphicsFont(ps) : NULL;
    CTFontDescriptorRef d = same == f->cg
                                ? CTFontDescriptorCreateWithAttributesAndOptions(a, CTFontDescriptorGetStoredOptions(f->descriptor))
                                : CTFontDescriptorCreateWithGraphicsFont(f->cg, a);
    if (same)
        CFRelease(same);
    if (ps)
        CFRelease(ps);
    CFRelease(a);
    return d;
}

CFTypeRef
CTFontCopyAttribute(CTFontRef f, CFStringRef attribute)
{
    if (!f || !attribute)
        return NULL;
    if (CFEqual(attribute, kCTFontNameAttribute))
        return CTFontCopyPostScriptName(f);
    if (CFEqual(attribute, kCTFontFamilyNameAttribute))
        return CTFontCopyFamilyName(f);
    if (CFEqual(attribute, kCTFontDisplayNameAttribute))
        return CTFontCopyDisplayName(f);
    if (CFEqual(attribute, kCTFontStyleNameAttribute))
        return CTFontNameString(f, 2);
    if (CFEqual(attribute, kCTFontTraitsAttribute))
        return CTFontCopyTraits(f);
    if (CFEqual(attribute, kCTFontSizeAttribute))
        return CFNumberCreate(NULL, kCFNumberCGFloatType, &f->size);
    if (CFEqual(attribute, kCTFontCharacterSetAttribute))
        return CTFontCopyCharacterSet(f);
    if (CFEqual(attribute, kCTFontVariationAttribute))
        return CTFontCopyVariation(f);
    if (CFEqual(attribute, kCTFontCascadeListAttribute))
        return f->cascade ? CFRetain(f->cascade) : NULL;
    if (CFEqual(attribute, kCTFontURLAttribute) || CFEqual(attribute, kCTFontPriorityAttribute)) {
        CFStringRef ps = CTFontCopyPostScriptName(f);
        CFURLRef url = ps ? CTFontRegistryCopyURL(ps) : NULL;
        if (ps)
            CFRelease(ps);
        if (CFEqual(attribute, kCTFontURLAttribute) || !url)
            return url;
        /* Where the file is: the system's fonts, the computer's, the user's, or one an app
           registered (as Apple's priorities rank them) */
        char path[PATH_MAX];
        uint32_t priority = kCTFontPriorityProcess;
        if (CFURLGetFileSystemRepresentation(url, true, (UInt8 *)path, sizeof(path))) {
            const char *home = getenv("HOME");
            size_t h = home ? strlen(home) : 0;
            if (strstr(path, "/System/Library/"))
                priority = kCTFontPrioritySystem;
            else if (h && !strncmp(path, home, h) && !strncmp(path + h, "/Library/Fonts/", 15))
                priority = kCTFontPriorityUser;
            else if (!strncmp(path, "/Library/Fonts/", 15))
                priority = kCTFontPriorityComputer;
        }
        CFRelease(url);
        return CFNumberCreate(NULL, kCFNumberSInt32Type, &priority);
    }
    if (CFEqual(attribute, kCTFontPostScriptNameAttribute))
        return CTFontCopyPostScriptName(f);
    if (CFEqual(attribute, kCTFontVariationAxesAttribute))
        return CTFontCopyVariationAxes(f);
    if (CFEqual(attribute, kCTFontFeaturesAttribute))
        return CTFontCopyFeatures(f);
    if (CFEqual(attribute, kCTFontMatrixAttribute))
        return CFDataCreate(NULL, (const UInt8 *)&f->matrix, sizeof f->matrix);
    if (CFEqual(attribute, kCTFontEnabledAttribute))
        return CFRetain(kCFBooleanTrue);
    if (CFEqual(attribute, kCTFontCSSWeightAttribute) || CFEqual(attribute, kCTFontCSSWidthAttribute)) {
        /* font-weight, and font-stretch (percent), from the font's classes */
        static const double widths[] = {50, 62.5, 75, 87.5, 100, 112.5, 125, 150, 200};
        size_t len;
        const uint8_t *os2 = CTFontTable(f, 'OS/2', &len);
        double weight = os2 && len >= 6 ? ct_be16(os2 + 4) : 400;
        int width = os2 && len >= 8 ? ct_be16(os2 + 6) : 5;
        variation_weight(f, &weight);
        if (CFEqual(attribute, kCTFontCSSWeightAttribute))
            return CFNumberCreate(NULL, kCFNumberDoubleType, &weight);
        return CFNumberCreate(NULL, kCFNumberDoubleType, &widths[width >= 1 && width <= 9 ? width - 1 : 4]);
    }
    if (CFEqual(attribute, kCTFontReferenceURLAttribute)) {
        /* the file and the name of the face in it */
        CFURLRef url = (CFURLRef)CTFontCopyAttribute(f, kCTFontURLAttribute);
        if (!url)
            return NULL;
        CFStringRef ps = CTFontCopyPostScriptName(f);
        CFStringRef s = CFStringCreateWithFormat(NULL, NULL, CFSTR("%@#postscript-name=%@"), CFURLGetString(url), ps ? ps : CFSTR(""));
        CFURLRef out = CFURLCreateWithString(NULL, s, NULL);
        CFRelease(s);
        if (ps)
            CFRelease(ps);
        CFRelease(url);
        return out;
    }
    if (CFEqual(attribute, kCTFontUserInstalledAttribute) || CFEqual(attribute, kCTFontFallbackOptionAttribute)) {
        CFNumberRef n = (CFNumberRef)CTFontCopyAttribute(f, kCTFontPriorityAttribute);
        uint32_t priority = kCTFontPriorityProcess;
        if (n) {
            CFNumberGetValue(n, kCFNumberSInt32Type, &priority);
            CFRelease(n);
        }
        if (CFEqual(attribute, kCTFontUserInstalledAttribute))
            return CFRetain(priority == kCTFontPriorityUser || priority == kCTFontPriorityComputer ? kCFBooleanTrue : kCFBooleanFalse);
        int32_t both = 3; /* found among the system's fonts and the user's */
        return priority == kCTFontPriorityProcess ? NULL : CFNumberCreate(NULL, kCFNumberSInt32Type, &both);
    }
    /* what it was asked for with */
    if (f->descriptor) {
        CFDictionaryRef a = CTFontDescriptorCopyAttributes(f->descriptor);
        CFTypeRef v = CFDictionaryGetValue(a, attribute);
        if (v)
            CFRetain(v);
        CFRelease(a);
        return v;
    }
    return NULL;
}

/* Does the font have glyphs for every character in the range? (Those that show nothing don't count.) */
static bool
covers(CTFontRef f, CFStringRef s, CFRange r)
{
    std::vector<UniChar> chars((size_t)r.length);
    std::vector<CGGlyph> glyphs((size_t)r.length);
    CFStringGetCharacters(s, r, chars.data());
    if (CTFontGetGlyphsForCharacters(f, chars.data(), glyphs.data(), r.length))
        return true;
    for (size_t i = 0; i < chars.size();) {
        size_t at = i;
        UChar32 c;
        U16_NEXT(chars.data(), i, chars.size(), c);
        if (!glyphs[at] && !u_hasBinaryProperty(c, UCHAR_DEFAULT_IGNORABLE_CODE_POINT))
            return false;
    }
    return true;
}

/*
 * Finch's fallback cascade, in order, as regular and bold faces: the system
 * font, then Noto for wider Latin, Greek and Cyrillic and for other scripts,
 * symbols and emoji. Each font is loaded once, at 12 points, to test
 * coverage; the font returned is made at the asked size.
 */
static const char *const cascade_names[][2] = {
    {"SanGrotesque-Regular", "SanGrotesque-Bold"},
    {"NotoSans-Regular", "NotoSans-Bold"},
    {"NotoSansArabic-Regular", "NotoSansArabic-Bold"},
    {"NotoSansHebrew-Regular", "NotoSansHebrew-Bold"},
    {"NotoSansCJKsc-Regular", "NotoSansCJKsc-Bold"},
    {"NotoSansSymbols-Regular", NULL},
    {"NotoSansSymbols2-Regular", NULL},
    {"DejaVuSansMono", "DejaVuSansMono-Bold"},
    {"NotoColorEmoji", NULL},
    {"LiberationSans", "LiberationSans-Bold"},
};
enum { cascade_count = sizeof cascade_names / sizeof cascade_names[0], cascade_emoji = 8 };

static CTFontRef
cascade_font(size_t i, bool bold)
{
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
    static CTFontRef fonts[cascade_count][2];
    static bool tried[cascade_count][2];
    if (bold && !cascade_names[i][1])
        bold = false;
    pthread_mutex_lock(&lock);
    if (!tried[i][bold]) {
        tried[i][bold] = true;
        CFStringRef name = CFStringCreateWithCString(NULL, cascade_names[i][bold], kCFStringEncodingUTF8);
        CGFontRef cg = CTFontRegistryCopyGraphicsFont(name);
        CFRelease(name);
        if (cg) {
            fonts[i][bold] = font_from_graphics(cg, 12, NULL);
            CFRelease(cg);
        }
    }
    CTFontRef f = fonts[i][bold];
    pthread_mutex_unlock(&lock);
    return f;
}

/* The font for text `current` lacks: number `i` of its own list, then of the system's cascade. */
static CTFontRef
fallback_font(CTFontRef current, size_t i, bool bold)
{
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
    size_t own = current->cascade ? (size_t)CFArrayGetCount(current->cascade) : 0;
    struct __CTFont *f = (struct __CTFont *)current;
    pthread_mutex_lock(&lock);
    if (!f->fallbacks)
        f->fallbacks = new std::vector<CTFontRef>(own + cascade_count, NULL);
    CTFontRef made = (*f->fallbacks)[i];
    pthread_mutex_unlock(&lock);
    if (made)
        return made;
    CTFontRef font = NULL;
    if (i >= own) {
        CTFontRef probe = cascade_font(i - own, bold);
        font = probe ? font_from_graphics(probe->cg, current->size, &current->matrix) : NULL;
    } else {
        CTFontDescriptorRef d = (CTFontDescriptorRef)CFArrayGetValueAtIndex(current->cascade, (CFIndex)i);
        CFTypeRef name = CFGetTypeID(d) == CTFontDescriptorGetTypeID() ? CTFontDescriptorCopyAttribute(d, kCTFontNameAttribute)
                                                                       : NULL;
        /* (a name that finds nothing is passed over, not replaced by the default font) */
        CGFontRef cg = name && CFGetTypeID(name) == CFStringGetTypeID() ? CTFontRegistryCopyGraphicsFont((CFStringRef)name) : NULL;
        if (cg)
            font = font_from_graphics(cg, current->size, &current->matrix);
        else if (!name && CFGetTypeID(d) == CTFontDescriptorGetTypeID())
            font = CTFontCreateWithFontDescriptor(d, current->size, &current->matrix);
        if (cg)
            CFRelease(cg);
        if (name)
            CFRelease(name);
    }
    if (!font)
        return NULL;
    pthread_mutex_lock(&lock);
    made = (*f->fallbacks)[i];
    if (!made)
        made = (*f->fallbacks)[i] = (CTFontRef)CFRetain(font);
    pthread_mutex_unlock(&lock);
    CFRelease(font);
    return made;
}

/* The first character of the range as readers see it: with the marks, joiners and variation selectors after it. */
static CFRange
first_cluster(CFStringRef string, CFRange range)
{
    CFStringInlineBuffer buffer;
    CFStringInitInlineBuffer(string, &buffer, range);
    CFIndex i = 0;
    bool joined = true;
    while (i < range.length) {
        CFIndex at = i;
        UChar32 c = CFStringGetCharacterFromInlineBuffer(&buffer, i++);
        if (U16_IS_LEAD(c) && i < range.length && U16_IS_TRAIL(CFStringGetCharacterFromInlineBuffer(&buffer, i)))
            c = U16_GET_SUPPLEMENTARY(c, CFStringGetCharacterFromInlineBuffer(&buffer, i++));
        int8_t type = u_charType(c);
        bool extends = type == U_NON_SPACING_MARK || type == U_ENCLOSING_MARK || c == 0x200d ||
                       (c >= 0x1f3fb && c <= 0x1f3ff) || (c >= 0xe0020 && c <= 0xe007f);
        if (!joined && !extends)
            return CFRangeMake(range.location, at);
        joined = false;
    }
    return range;
}

/*
 * As Apple's: the font itself where it has the text, except that emoji
 * presentation (U+FE0F) asks for the emoji font; then the font's own list, in
 * order; then the system's, where characters shown as emoji unless told
 * otherwise (U+FE0E) try the emoji font first. A font for the whole cluster
 * is looked for before one for its first character alone.
 */
CTFontRef
CTFontCreateForCluster(CTFontRef current, CFStringRef string, CFRange range, bool *whole)
{
    CFStringInlineBuffer buffer;
    CFStringInitInlineBuffer(string, &buffer, range);
    UChar32 c = CFStringGetCharacterFromInlineBuffer(&buffer, 0);
    CFIndex len = 1;
    if (U16_IS_LEAD(c) && range.length > 1 && U16_IS_TRAIL(CFStringGetCharacterFromInlineBuffer(&buffer, 1)))
        c = U16_GET_SUPPLEMENTARY(c, CFStringGetCharacterFromInlineBuffer(&buffer, len++));
    UniChar selector = len < CFStringGetLength(string) - range.location
                           ? CFStringGetCharacterAtIndex(string, range.location + len) : 0;
    bool emoji = selector == 0xfe0f && u_hasBinaryProperty(c, UCHAR_EMOJI);
    bool emoji_first = emoji || (selector != 0xfe0e && u_hasBinaryProperty(c, UCHAR_EMOJI_PRESENTATION));
    bool bold = CTFontGetSymbolicTraits(current) & kCTFontTraitBold;
    size_t own = current->cascade ? (size_t)CFArrayGetCount(current->cascade) : 0, count = own + cascade_count;
    for (int pass = 0; pass < 2; pass++) {
        CFRange part = pass ? CFRangeMake(range.location, len) : range;
        if (pass && len == range.length)
            break;
        *whole = !pass;
        if (!emoji && covers(current, string, part))
            return (CTFontRef)CFRetain(current);
        CTFontRef emoji_font = emoji_first ? fallback_font(current, own + cascade_emoji, bold) : NULL;
        bool has_emoji = emoji_font && covers(emoji_font, string, part);
        if (emoji && has_emoji)
            return (CTFontRef)CFRetain(emoji_font);
        for (size_t i = 0; i < count; i++) {
            if (i == own && has_emoji)
                return (CTFontRef)CFRetain(emoji_font);
            CTFontRef f = i < own ? fallback_font(current, i, bold) : cascade_font(i - own, bold);
            if (f && covers(f, string, part)) {
                f = fallback_font(current, i, bold);
                if (f)
                    return (CTFontRef)CFRetain(f);
            }
        }
        if (emoji && covers(current, string, part))
            return (CTFontRef)CFRetain(current);
    }
    *whole = false;
    return (CTFontRef)CFRetain(current);
}

CTFontRef
CTFontCreateForString(CTFontRef current, CFStringRef string, CFRange range)
{
    if (!current)
        return NULL;
    if (!string || range.length <= 0 || range.location < 0 || range.location >= CFStringGetLength(string))
        return (CTFontRef)CFRetain(current);
    range.length = std::min(range.length, CFStringGetLength(string) - range.location);
    UniChar c = CFStringGetCharacterAtIndex(string, range.location);
    if (c == 0x2028 || c == 0x2029 || c < 0x20 || (c >= 0x7f && c < 0xa0))
        return (CTFontRef)CFRetain(current);
    bool whole;
    return CTFontCreateForCluster(current, string, first_cluster(string, range), &whole);
}

CTFontRef
CTFontCreateForStringWithLanguage(CTFontRef current, CFStringRef string, CFRange range, CFStringRef language)
{
    return CTFontCreateForString(current, string, range);
}

CFArrayRef
CTFontCopyDefaultCascadeListForLanguages(CTFontRef font, CFArrayRef languagePrefList)
{
    CFMutableArrayRef out = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    bool bold = font && (CTFontGetSymbolicTraits(font) & kCTFontTraitBold);
    for (size_t i = 0; i < cascade_count; i++) {
        CTFontRef f = cascade_font(i, bold);
        if (!f)
            continue;
        CFStringRef ps = CTFontCopyPostScriptName(f);
        if (font) {
            CFStringRef mine = CTFontCopyPostScriptName(font);
            bool same = mine && CFEqual(mine, ps);
            if (mine)
                CFRelease(mine);
            if (same) {
                CFRelease(ps);
                continue;
            }
        }
        CTFontDescriptorRef d = CTFontDescriptorCreateWithNameAndSize(ps, 0);
        CFArrayAppendValue(out, d);
        CFRelease(d);
        CFRelease(ps);
    }
    return out;
}

/* Apple's UI fonts: San Grotesque at each use's size, emphasized ones bold. */
CTFontRef
CTFontCreateUIFontForLanguage(CTFontUIFontType uiType, CGFloat size, CFStringRef language)
{
    static const struct {
        CTFontUIFontType type;
        CGFloat size;
        const char *name;
    } fonts[] = {
        {kCTFontUIFontUser, 12, "Helvetica"},
        {kCTFontUIFontUserFixedPitch, 10, "Menlo-Regular"},
        {kCTFontUIFontSystem, 13, ".AppleSystemUIFont"},
        {kCTFontUIFontEmphasizedSystem, 13, ".AppleSystemUIFontBold"},
        {kCTFontUIFontSmallSystem, 11, ".AppleSystemUIFont"},
        {kCTFontUIFontSmallEmphasizedSystem, 11, ".AppleSystemUIFontBold"},
        {kCTFontUIFontMiniSystem, 9, ".AppleSystemUIFont"},
        {kCTFontUIFontMiniEmphasizedSystem, 9, ".AppleSystemUIFontBold"},
        {kCTFontUIFontViews, 12, ".AppleSystemUIFont"},
        {kCTFontUIFontApplication, 13, ".AppleSystemUIFont"},
        {kCTFontUIFontLabel, 10, ".AppleSystemUIFont"},
        {kCTFontUIFontMenuTitle, 13, ".AppleSystemUIFont"},
        {kCTFontUIFontMenuItem, 13, ".AppleSystemUIFont"},
        {kCTFontUIFontMenuItemMark, 13, ".AppleSystemUIFont"},
        {kCTFontUIFontMenuItemCmdKey, 13, ".Keyboard"},
        {kCTFontUIFontWindowTitle, 13, ".AppleSystemUIFontBold"},
        {kCTFontUIFontPushButton, 13, ".AppleSystemUIFont"},
        {kCTFontUIFontUtilityWindowTitle, 11, ".AppleSystemUIFont"},
        {kCTFontUIFontAlertHeader, 13, ".AppleSystemUIFontBold"},
        {kCTFontUIFontSystemDetail, 9, ".AppleSystemUIFont"},
        {kCTFontUIFontEmphasizedSystemDetail, 9, ".AppleSystemUIFontBold"},
        {kCTFontUIFontToolbar, 11, ".AppleSystemUIFont"},
        {kCTFontUIFontSmallToolbar, 10, ".AppleSystemUIFont"},
        {kCTFontUIFontMessage, 13, ".AppleSystemUIFont"},
        {kCTFontUIFontPalette, 11, ".AppleSystemUIFont"},
        {kCTFontUIFontToolTip, 11, ".AppleSystemUIFont"},
        {kCTFontUIFontControlContent, 12, ".AppleSystemUIFont"},
    };
    for (auto &u : fonts) {
        if (u.type != uiType)
            continue;
        CFStringRef name = CFStringCreateWithCString(NULL, u.name, kCFStringEncodingUTF8);
        CTFontRef f = CTFontCreateWithName(name, size > 0 ? size : u.size, NULL);
        CFRelease(name);
        if (uiType == kCTFontUIFontWindowTitle)
            CTFontSetLine(f, CTTextStyleLine(CFSTR("UICTFontTextStyleHeadline")));
        return f;
    }
    return NULL;
}

CTFontUIFontType
CTFontGetUIFontType(CTFontRef font)
{
    return kCTFontUIFontNone;
}
