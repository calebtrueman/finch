/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What a font's layout and colour tables offer, and a run of glyphs shaped in
 * place: feature settings (by OpenType tag, or by the feature types and
 * selectors of Apple's SFNTLayoutTypes.h), the features a font has, the glyphs
 * a feature changes, vertical forms, colour glyphs, and CTFontShapeGlyphs,
 * which WebKit lays out simple text with.
 */
#include "CTInternal.h"
#include <CoreText/SFNTLayoutTypes.h>
#include <hb.h>
#include <hb-ot.h>
#include <string.h>
#include <algorithm>
#include <string>

#define CT_SPI extern "C" __attribute__((visibility("default")))

typedef std::vector<hb_feature_t> Features;

#pragma mark - Feature settings

/* Feature types and selectors, and the OpenType features they stand for. */
static const struct {
    int type, selector;
    const char *tag;
    int value;
} selectors[] = {
    {kLigaturesType, kRequiredLigaturesOnSelector, "rlig", 1},
    {kLigaturesType, kRequiredLigaturesOffSelector, "rlig", 0},
    {kLigaturesType, kCommonLigaturesOnSelector, "liga", 1},
    {kLigaturesType, kCommonLigaturesOffSelector, "liga", 0},
    {kLigaturesType, kRareLigaturesOnSelector, "dlig", 1},
    {kLigaturesType, kRareLigaturesOffSelector, "dlig", 0},
    {kLigaturesType, kContextualLigaturesOnSelector, "clig", 1},
    {kLigaturesType, kContextualLigaturesOffSelector, "clig", 0},
    {kLigaturesType, kHistoricalLigaturesOnSelector, "hlig", 1},
    {kLigaturesType, kHistoricalLigaturesOffSelector, "hlig", 0},
    {kNumberSpacingType, kMonospacedNumbersSelector, "tnum", 1},
    {kNumberSpacingType, kProportionalNumbersSelector, "pnum", 1},
    {kNumberSpacingType, kThirdWidthNumbersSelector, "twid", 1},
    {kNumberSpacingType, kQuarterWidthNumbersSelector, "qwid", 1},
    {kVerticalSubstitutionType, kSubstituteVerticalFormsOnSelector, "vert", 1},
    {kVerticalSubstitutionType, kSubstituteVerticalFormsOffSelector, "vert", 0},
    {kVerticalPositionType, kSuperiorsSelector, "sups", 1},
    {kVerticalPositionType, kInferiorsSelector, "subs", 1},
    {kVerticalPositionType, kOrdinalsSelector, "ordn", 1},
    {kVerticalPositionType, kScientificInferiorsSelector, "sinf", 1},
    {kFractionsType, kVerticalFractionsSelector, "afrc", 1},
    {kFractionsType, kDiagonalFractionsSelector, "frac", 1},
    {kTypographicExtrasType, kSlashedZeroOnSelector, "zero", 1},
    {kTypographicExtrasType, kSlashedZeroOffSelector, "zero", 0},
    {kNumberCaseType, kLowerCaseNumbersSelector, "onum", 1},
    {kNumberCaseType, kUpperCaseNumbersSelector, "lnum", 1},
    {kTextSpacingType, kProportionalTextSelector, "pwid", 1},
    {kTextSpacingType, kMonospacedTextSelector, "fwid", 1},
    {kTextSpacingType, kHalfWidthTextSelector, "hwid", 1},
    {kTextSpacingType, kThirdWidthTextSelector, "twid", 1},
    {kTextSpacingType, kQuarterWidthTextSelector, "qwid", 1},
    {kTextSpacingType, kAltProportionalTextSelector, "palt", 1},
    {kTextSpacingType, kAltHalfWidthTextSelector, "halt", 1},
    {kCaseSensitiveLayoutType, kCaseSensitiveLayoutOnSelector, "case", 1},
    {kCaseSensitiveLayoutType, kCaseSensitiveLayoutOffSelector, "case", 0},
    {kCaseSensitiveLayoutType, kCaseSensitiveSpacingOnSelector, "cpsp", 1},
    {kCaseSensitiveLayoutType, kCaseSensitiveSpacingOffSelector, "cpsp", 0},
    {kContextualAlternatesType, kContextualAlternatesOnSelector, "calt", 1},
    {kContextualAlternatesType, kContextualAlternatesOffSelector, "calt", 0},
    {kContextualAlternatesType, kSwashAlternatesOnSelector, "swsh", 1},
    {kContextualAlternatesType, kSwashAlternatesOffSelector, "swsh", 0},
    {kContextualAlternatesType, kContextualSwashAlternatesOnSelector, "cswh", 1},
    {kContextualAlternatesType, kContextualSwashAlternatesOffSelector, "cswh", 0},
    {kLowerCaseType, kLowerCaseSmallCapsSelector, "smcp", 1},
    {kLowerCaseType, kLowerCasePetiteCapsSelector, "pcap", 1},
    {kUpperCaseType, kUpperCaseSmallCapsSelector, "c2sc", 1},
    {kUpperCaseType, kUpperCasePetiteCapsSelector, "c2pc", 1},
};

static bool
int_in(CFDictionaryRef d, CFStringRef key, int *value)
{
    CFTypeRef n = CFDictionaryGetValue(d, key);
    return n && CFGetTypeID(n) == CFNumberGetTypeID() && CFNumberGetValue((CFNumberRef)n, kCFNumberIntType, value);
}

static bool
tag_of(CFTypeRef s, hb_tag_t *tag)
{
    char buf[8];
    if (!s || CFGetTypeID(s) != CFStringGetTypeID() || CFStringGetLength((CFStringRef)s) != 4 ||
        !CFStringGetCString((CFStringRef)s, buf, sizeof buf, kCFStringEncodingASCII))
        return false;
    *tag = hb_tag_from_string(buf, 4);
    return true;
}

static void
add_feature(Features *out, hb_tag_t tag, uint32_t value)
{
    /* the last setting of a feature stands */
    for (auto &f : *out)
        if (f.tag == tag) {
            f.value = value;
            return;
        }
    out->push_back({tag, value, HB_FEATURE_GLOBAL_START, HB_FEATURE_GLOBAL_END});
}

/* One setting, a dictionary of a tag and a value or of a type and a selector. */
static void
add_setting(Features *out, CFTypeRef setting)
{
    if (!setting || CFGetTypeID(setting) != CFDictionaryGetTypeID())
        return;
    CFDictionaryRef d = (CFDictionaryRef)setting;
    hb_tag_t tag;
    int value = 1, type, selector;
    if (tag_of(CFDictionaryGetValue(d, kCTFontOpenTypeFeatureTag), &tag)) {
        int_in(d, kCTFontOpenTypeFeatureValue, &value);
        add_feature(out, tag, value < 0 ? 0 : (uint32_t)value);
        return;
    }
    if (!int_in(d, kCTFontFeatureTypeIdentifierKey, &type) || !int_in(d, kCTFontFeatureSelectorIdentifierKey, &selector))
        return;
    if (type == kStylisticAlternativesType && selector >= 2 && selector <= 41) {
        int set = selector / 2;
        add_feature(out, HB_TAG('s', 's', (char)('0' + set / 10), (char)('0' + set % 10)), !(selector & 1));
        return;
    }
    for (auto &s : selectors)
        if (s.type == type && s.selector == selector)
            add_feature(out, hb_tag_from_string(s.tag, 4), (uint32_t)s.value);
}

/* An array of settings, or of tags each followed by its value. */
void *
CTFontFeaturesCreate(CFTypeRef settings)
{
    if (!settings || CFGetTypeID(settings) != CFArrayGetTypeID())
        return NULL;
    CFArrayRef a = (CFArrayRef)settings;
    Features *out = new Features();
    for (CFIndex i = 0; i < CFArrayGetCount(a); i++) {
        CFTypeRef one = CFArrayGetValueAtIndex(a, i);
        hb_tag_t tag;
        if (!tag_of(one, &tag)) {
            add_setting(out, one);
            continue;
        }
        int value = 1;
        CFTypeRef next = i + 1 < CFArrayGetCount(a) ? CFArrayGetValueAtIndex(a, i + 1) : NULL;
        if (next && CFGetTypeID(next) == CFNumberGetTypeID() && CFNumberGetValue((CFNumberRef)next, kCFNumberIntType, &value))
            i++;
        add_feature(out, tag, value < 0 ? 0 : (uint32_t)value);
    }
    if (out->empty()) {
        delete out;
        return NULL;
    }
    return out;
}

void CTFontFeaturesDestroy(void *features) { delete (Features *)features; }

bool
CTFontFeaturesEqual(const void *a, const void *b)
{
    const Features *x = (const Features *)a, *y = (const Features *)b;
    if (!x || !y)
        return x == y;
    if (x->size() != y->size())
        return false;
    for (auto &f : *x)
        if (std::none_of(y->begin(), y->end(), [&](const hb_feature_t &g) { return g.tag == f.tag && g.value == f.value; }))
            return false;
    return true;
}

#pragma mark - The features a font has

static std::vector<hb_tag_t>
feature_tags(CTFontRef f)
{
    hb_face_t *face = hb_font_get_face((hb_font_t *)f->hb);
    std::vector<hb_tag_t> all;
    for (hb_tag_t table : {HB_OT_TAG_GSUB, HB_OT_TAG_GPOS}) {
        unsigned n = hb_ot_layout_table_get_feature_tags(face, table, 0, NULL, NULL);
        std::vector<hb_tag_t> tags(n);
        hb_ot_layout_table_get_feature_tags(face, table, 0, &n, tags.data());
        all.insert(all.end(), tags.begin(), tags.end());
    }
    std::sort(all.begin(), all.end());
    all.erase(std::unique(all.begin(), all.end()), all.end());
    return all;
}

static void
set_int(CFMutableDictionaryRef d, CFStringRef key, int value)
{
    CFNumberRef n = CFNumberCreate(NULL, kCFNumberIntType, &value);
    CFDictionarySetValue(d, key, n);
    CFRelease(n);
}

static CFMutableDictionaryRef
new_dictionary(void)
{
    return CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
}

/* A selector: its number (or -1), its feature's tag (or NULL) and value, and whether it's how the font starts. */
static void
append_selector(CFMutableArrayRef list, const char *name, int selector, const char *tag, int value, bool standard)
{
    CFMutableDictionaryRef d = new_dictionary();
    CFStringRef s = CFStringCreateWithCString(NULL, name, kCFStringEncodingUTF8);
    CFDictionarySetValue(d, kCTFontFeatureSelectorNameKey, s);
    CFRelease(s);
    if (selector >= 0)
        set_int(d, kCTFontFeatureSelectorIdentifierKey, selector);
    if (tag) {
        s = CFStringCreateWithCString(NULL, tag, kCFStringEncodingASCII);
        CFDictionarySetValue(d, kCTFontOpenTypeFeatureTag, s);
        CFRelease(s);
        set_int(d, kCTFontOpenTypeFeatureValue, value);
    }
    if (standard)
        set_int(d, kCTFontFeatureSelectorDefaultKey, 1);
    CFArrayAppendValue(list, d);
    CFRelease(d);
}

static CFMutableArrayRef
append_type(CFMutableArrayRef out, CFStringRef name, int type, bool exclusive, const char *tag)
{
    CFMutableDictionaryRef d = new_dictionary();
    CFMutableArrayRef list = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    CFDictionarySetValue(d, kCTFontFeatureTypeNameKey, name);
    if (type >= 0)
        set_int(d, kCTFontFeatureTypeIdentifierKey, type);
    if (tag) {
        CFStringRef s = CFStringCreateWithCString(NULL, tag, kCFStringEncodingASCII);
        CFDictionarySetValue(d, kCTFontOpenTypeFeatureTag, s);
        CFRelease(s);
    }
    if (exclusive)
        set_int(d, kCTFontFeatureTypeExclusiveKey, 1);
    CFDictionarySetValue(d, kCTFontFeatureTypeSelectorsKey, list);
    CFArrayAppendValue(out, d);
    CFRelease(list);
    CFRelease(d);
    return list; /* the type's dictionary has it */
}

/* The font's own name for a stylistic set or character variant (its feature parameters). */
static CFStringRef
feature_name(CTFontRef f, hb_tag_t tag)
{
    hb_face_t *face = hb_font_get_face((hb_font_t *)f->hb);
    unsigned n = hb_ot_layout_table_get_feature_tags(face, HB_OT_TAG_GSUB, 0, NULL, NULL);
    std::vector<hb_tag_t> tags(n);
    hb_ot_layout_table_get_feature_tags(face, HB_OT_TAG_GSUB, 0, &n, tags.data());
    for (unsigned i = 0; i < n; i++) {
        hb_ot_name_id_t label = HB_OT_NAME_ID_INVALID;
        if (tags[i] == tag && hb_ot_layout_feature_get_name_ids(face, HB_OT_TAG_GSUB, i, &label, NULL, NULL, NULL, NULL) &&
            label != HB_OT_NAME_ID_INVALID)
            if (CFStringRef s = CTFontNameString(f, (uint16_t)label))
                return s;
    }
    return NULL;
}

CFArrayRef
CTFontCopyFeatures(CTFontRef f)
{
    CFMutableArrayRef out = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    std::vector<hb_tag_t> tags = f ? feature_tags(f) : std::vector<hb_tag_t>();
    if (tags.empty())
        return out;
    auto has = [&](const char *tag) { return std::binary_search(tags.begin(), tags.end(), hb_tag_from_string(tag, 4)); };
    static const struct {
        int type;
        const char *name;
        bool exclusive;
        const char *standard; /* the selector that is the absence of the others, if the type has one */
        int standard_selector;
        struct {
            const char *tag;
            int selector;
            const char *name;
        } features[7];
    } types[] = {
        {kLigaturesType, "Ligatures", false, NULL, 0,
         {{"dlig", kRareLigaturesOnSelector, "Rare Ligatures"}, {"hlig", kHistoricalLigaturesOnSelector, "Historical Ligatures"}}},
        {kNumberSpacingType, "Number Spacing", true, "Default", 4,
         {{"tnum", kMonospacedNumbersSelector, "Monospaced Numbers"}, {"pnum", kProportionalNumbersSelector, "Proportional Numbers"}}},
        {kVerticalPositionType, "Vertical Position", true, "Normal Vertical Position", kNormalPositionSelector,
         {{"sups", kSuperiorsSelector, "Superiors/Superscripts"}, {"subs", kInferiorsSelector, "Inferiors/Subscripts"},
          {"ordn", kOrdinalsSelector, "Ordinals"}, {"sinf", kScientificInferiorsSelector, "Scientific Inferiors"}}},
        {kFractionsType, "Contextual Fractional Forms", true, "No Fractional Forms", kNoFractionsSelector,
         {{"afrc", kVerticalFractionsSelector, "Vertical"}, {"frac", kDiagonalFractionsSelector, "Diagonal"}}},
        {kTypographicExtrasType, "Typographic Extras", false, NULL, 0, {{"zero", kSlashedZeroOnSelector, "Slashed Zero"}}},
        {kNumberCaseType, "Number Case", true, "Default", 2,
         {{"onum", kLowerCaseNumbersSelector, "Old-Style Figures"}, {"lnum", kUpperCaseNumbersSelector, "Lining Figures"}}},
        {kTextSpacingType, "Text Spacing", true, "Default", 7,
         {{"pwid", kProportionalTextSelector, "Proportional"}, {"fwid", kMonospacedTextSelector, "Full Width"},
          {"hwid", kHalfWidthTextSelector, "Half Width"}, {"palt", kAltProportionalTextSelector, "Alternate Proportional"},
          {"halt", kAltHalfWidthTextSelector, "Alternate Half Width"}, {"kern", 8, "No Kerning"}}},
        {kCaseSensitiveLayoutType, "Case-Sensitive Layout", false, NULL, 0,
         {{"case", kCaseSensitiveLayoutOnSelector, "Capital Forms"}, {"cpsp", kCaseSensitiveSpacingOnSelector, "Capital Spacing"}}},
        {kLowerCaseType, "Lower Case", true, "Default", kDefaultLowerCaseSelector,
         {{"smcp", kLowerCaseSmallCapsSelector, "Small Capitals"}, {"pcap", kLowerCasePetiteCapsSelector, "Petite Capitals"}}},
        {kUpperCaseType, "Upper Case", true, "Default", kDefaultUpperCaseSelector,
         {{"c2sc", kUpperCaseSmallCapsSelector, "Small Capitals"}, {"c2pc", kUpperCasePetiteCapsSelector, "Petite Capitals"}}},
    };
    append_selector(append_type(out, CFSTR("All Typographic Features"), kAllTypographicFeaturesType, false, NULL), "On", 0, NULL, 0,
                    true);
    bool sets_done = false;
    auto sets = [&] {
        sets_done = true;
        CFMutableArrayRef list = NULL;
        for (int i = 1; i <= 20; i++) {
            char tag[5];
            snprintf(tag, sizeof tag, "ss%02d", i);
            if (!has(tag))
                continue;
            if (!list)
                list = append_type(out, CFSTR("Alternative Stylistic Sets"), kStylisticAlternativesType, false, NULL);
            CFStringRef given = feature_name(f, hb_tag_from_string(tag, 4));
            char name[256];
            if (!given || !CFStringGetCString(given, name, sizeof name, kCFStringEncodingUTF8))
                snprintf(name, sizeof name, "Stylistic Set %d", i);
            if (given)
                CFRelease(given);
            append_selector(list, name, i * 2, tag, 1, false);
        }
        if (has("calt"))
            append_selector(append_type(out, CFSTR("Contextual Alternates"), kContextualAlternatesType, false, NULL),
                            "Contextual Alternates", kContextualAlternatesOnSelector, "calt", 1, true);
    };
    for (auto &t : types) {
        if (t.type > kStylisticAlternativesType && !sets_done)
            sets();
        CFMutableArrayRef list = NULL;
        for (auto &feature : t.features) {
            if (!feature.tag || !has(feature.tag))
                continue;
            if (!list) {
                CFStringRef name = CFStringCreateWithCString(NULL, t.name, kCFStringEncodingUTF8);
                list = append_type(out, name, t.type, t.exclusive, NULL);
                CFRelease(name);
                if (t.standard)
                    append_selector(list, t.standard, t.standard_selector, NULL, 0, true);
            }
            append_selector(list, feature.name, feature.selector, feature.tag, 1, false);
        }
    }
    if (!sets_done)
        sets();
    /* features with no type of Apple's: on or off */
    for (hb_tag_t tag : tags) {
        char t[5] = {0};
        hb_tag_to_string(tag, t);
        bool variant = t[0] == 'c' && t[1] == 'v' && t[2] >= '0' && t[2] <= '9';
        static const struct { const char *tag, *name; } others[] = {
            {"dnom", "Denominators"}, {"numr", "Numerators"}, {"salt", "Stylistic Alternates"}, {"swsh", "Swash"},
            {"titl", "Titling"}, {"unic", "Unicase"},
        };
        const char *plain = NULL;
        for (auto &o : others)
            if (!strcmp(o.tag, t))
                plain = o.name;
        if (!variant && !plain)
            continue;
        CFStringRef name = feature_name(f, tag);
        if (!name)
            name = CFStringCreateWithCString(NULL, plain ? plain : t, kCFStringEncodingUTF8);
        CFMutableArrayRef list = append_type(out, name, -1, true, t);
        CFRelease(name);
        append_selector(list, "Off", -1, t, 0, true);
        append_selector(list, "On", -1, t, 1, false);
    }
    return out;
}

CFArrayRef
CTFontCopyFeatureSettings(CTFontRef f)
{
    CFTypeRef v = f && f->descriptor ? CFDictionaryGetValue(
        (CFDictionaryRef)CFAutorelease(CTFontDescriptorCopyAttributes(f->descriptor)), kCTFontFeatureSettingsAttribute) : NULL;
    return v && CFGetTypeID(v) == CFArrayGetTypeID() ? (CFArrayRef)CFRetain(v) : CFArrayCreate(NULL, NULL, 0, &kCFTypeArrayCallBacks);
}

static CFBitVectorRef
bits(const std::vector<bool> &set)
{
    CFMutableBitVectorRef v = CFBitVectorCreateMutable(NULL, 0);
    CFBitVectorSetCount(v, (CFIndex)set.size());
    for (size_t i = 0; i < set.size(); i++)
        if (set[i])
            CFBitVectorSetBitAtIndex(v, (CFIndex)i, 1);
    return v;
}

/* The glyphs a feature may change or move: those its lookups cover. */
CT_SPI CFBitVectorRef
CTFontCopyGlyphCoverageForFeature(CTFontRef f, CFDictionaryRef feature)
{
    if (!f || !feature)
        return NULL;
    Features asked;
    add_setting(&asked, feature);
    std::vector<bool> covered((size_t)CTFontGetGlyphCount(f));
    hb_face_t *face = hb_font_get_face((hb_font_t *)f->hb);
    for (auto &one : asked) {
        hb_tag_t tags[] = {one.tag, HB_TAG_NONE};
        for (hb_tag_t table : {HB_OT_TAG_GSUB, HB_OT_TAG_GPOS}) {
            hb_set_t *lookups = hb_set_create(), *glyphs = hb_set_create();
            hb_ot_layout_collect_lookups(face, table, NULL, NULL, tags, lookups);
            for (hb_codepoint_t l = HB_SET_VALUE_INVALID; hb_set_next(lookups, &l);)
                hb_ot_layout_lookup_collect_glyphs(face, table, l, NULL, glyphs, NULL, NULL);
            for (hb_codepoint_t g = HB_SET_VALUE_INVALID; hb_set_next(glyphs, &g);)
                if (g < covered.size())
                    covered[g] = true;
            hb_set_destroy(lookups);
            hb_set_destroy(glyphs);
        }
    }
    return bits(covered);
}

#pragma mark - Colour

CT_SPI CFBitVectorRef
CTFontCopyColorGlyphCoverage(CTFontRef f)
{
    if (!f || !(CTFontGetSymbolicTraits(f) & kCTFontTraitColorGlyphs))
        return NULL;
    hb_font_t *font = (hb_font_t *)f->hb;
    hb_face_t *face = hb_font_get_face(font);
    std::vector<bool> covered((size_t)CTFontGetGlyphCount(f));
    bool layers = hb_ot_color_has_layers(face), paint = hb_ot_color_has_paint(face), svg = hb_ot_color_has_svg(face),
         png = hb_ot_color_has_png(face);
    for (size_t g = 0; g < covered.size(); g++) {
        hb_codepoint_t glyph = (hb_codepoint_t)g;
        bool colour = (layers && hb_ot_color_glyph_get_layers(face, glyph, 0, NULL, NULL)) ||
                      (paint && hb_ot_color_glyph_has_paint(face, glyph));
        for (int k = 0; k < 2 && !colour; k++) {
            if (k ? !png : !svg)
                continue;
            hb_blob_t *blob = k ? hb_ot_color_glyph_reference_png(font, glyph) : hb_ot_color_glyph_reference_svg(face, glyph);
            colour = hb_blob_get_length(blob) > 0;
            hb_blob_destroy(blob);
        }
        covered[g] = colour;
    }
    return bits(covered);
}

/* The size (pixels per em) of the picture of a glyph drawn at a scale, or 0 when it has none: the
   smallest that needn't be enlarged, else the largest. */
CT_SPI CGFloat
CTFontGetSbixImageSizeForGlyphAndContentsScale(CTFontRef f, CGGlyph glyph, CGFloat scale)
{
    size_t len;
    const uint8_t *t = f ? CTFontTable(f, 'sbix', &len) : NULL;
    if (!t || len < 8 || glyph >= CTFontGetGlyphCount(f))
        return 0;
    double need = f->size * (scale > 0 ? scale : 1), best = 0;
    uint32_t strikes = ct_be32(t + 4);
    for (uint32_t i = 0; i < strikes && 8 + 4 * (size_t)(i + 1) <= len; i++) {
        size_t at = ct_be32(t + 8 + 4 * i), record = at + 4 + 4 * (size_t)glyph;
        if (record + 8 > len || ct_be32(t + record + 4) <= ct_be32(t + record))
            continue;
        double ppem = ct_be16(t + at);
        if (!best || (best < need ? ppem > best : ppem >= need && ppem < best))
            best = ppem;
    }
    return best;
}

CT_SPI bool
CTFontHasComplexColorFormatForGlyph(CTFontRef f, CGGlyph glyph)
{
    if (!f)
        return false;
    hb_face_t *face = hb_font_get_face((hb_font_t *)f->hb);
    if (hb_ot_color_has_svg(face)) {
        hb_blob_t *blob = hb_ot_color_glyph_reference_svg(face, glyph);
        bool has = hb_blob_get_length(blob) > 0;
        hb_blob_destroy(blob);
        if (has)
            return true;
    }
    return CTFontGetSbixImageSizeForGlyphAndContentsScale(f, glyph, 0) > 0 || hb_ot_color_glyph_has_paint(face, glyph);
}

CT_SPI bool
CTFontIsAppleColorEmoji(CTFontRef f)
{
    /* (or the font Finch has in its place) */
    CFStringRef name = f ? CTFontCopyPostScriptName(f) : NULL;
    bool is = name && (CFEqual(name, CFSTR("AppleColorEmoji")) || CFEqual(name, CFSTR("NotoColorEmoji")));
    if (name)
        CFRelease(name);
    return is;
}

#pragma mark - Glyphs for characters

CT_SPI bool
CTFontGetGlyphsForCharacterRange(CTFontRef f, CGGlyph glyphs[], CFRange range)
{
    if (!f || !glyphs || range.location < 0 || range.length <= 0 || range.location + range.length > 0x10000)
        return false;
    std::vector<UniChar> chars((size_t)range.length);
    bool all = true;
    for (CFIndex i = 0; i < range.length; i++) {
        /* one at a time: a range of surrogates isn't text */
        chars[(size_t)i] = (UniChar)(range.location + i);
        all &= CTFontGetGlyphsForCharacters(f, &chars[(size_t)i], &glyphs[i], 1);
    }
    return all;
}

/* As CTFontGetGlyphsForCharacters, with the forms for vertical text ('vert') where there are any. */
CT_SPI bool
CTFontGetVerticalGlyphsForCharacters(CTFontRef f, const UniChar characters[], CGGlyph glyphs[], CFIndex count)
{
    bool all = CTFontGetGlyphsForCharacters(f, characters, glyphs, count);
    if (!f || !characters || !glyphs)
        return all;
    hb_font_t *font = (hb_font_t *)f->hb;
    hb_face_t *face = hb_font_get_face(font);
    hb_tag_t tags[] = {HB_TAG('v', 'e', 'r', 't'), HB_TAG_NONE};
    hb_set_t *lookups = hb_set_create();
    hb_ot_layout_collect_lookups(face, HB_OT_TAG_GSUB, NULL, NULL, tags, lookups);
    for (CFIndex i = 0; i < count; i++) {
        for (hb_codepoint_t l = HB_SET_VALUE_INVALID; glyphs[i] && hb_set_next(lookups, &l);) {
            hb_codepoint_t in = glyphs[i], out;
            if (!hb_ot_layout_lookup_would_substitute(face, l, &in, 1, true))
                continue;
            unsigned n = 1;
            if (hb_ot_layout_lookup_get_glyph_alternates(face, l, in, 0, &n, &out) && n) {
                glyphs[i] = (CGGlyph)out;
                break;
            }
        }
    }
    hb_set_destroy(lookups);
    return all;
}

#pragma mark - Shaping in place

enum { kShapeWithKerning = 1 << 0, kShapeWithClusterComposition = 1 << 1, kShapeRightToLeft = 1 << 2 };

namespace {
/* The glyphs the caller chose for its characters, which stand in for the font's own. */
struct Chosen {
    std::vector<std::pair<hb_codepoint_t, CGGlyph>> glyphs; /* by character */
    hb_font_t *font;
};
}  // namespace

static hb_font_funcs_t *
chosen_funcs(void)
{
    static hb_font_funcs_t *funcs = [] {
        hb_font_funcs_t *f = hb_font_funcs_create();
        hb_font_funcs_set_nominal_glyph_func(
            f,
            [](hb_font_t *, void *data, hb_codepoint_t c, hb_codepoint_t *glyph, void *) -> hb_bool_t {
                const Chosen *chosen = (const Chosen *)data;
                auto it = std::lower_bound(chosen->glyphs.begin(), chosen->glyphs.end(), std::make_pair(c, (CGGlyph)0));
                if (it != chosen->glyphs.end() && it->first == c) {
                    *glyph = it->second;
                    return true;
                }
                return hb_font_get_nominal_glyph(chosen->font, c, glyph);
            },
            NULL, NULL);
        hb_font_funcs_make_immutable(f);
        return f;
    }();
    return funcs;
}

/*
 * Shapes a run of glyphs, one for each character of `chars` (indexes[] says which), where they are: the
 * run's glyphs, advances, offsets and string indexes are replaced, in the order they're drawn. A character
 * whose glyph is gone (into a ligature, or composed with the one before) keeps a place, with the glyph
 * 0xffff and no advance. An advance the caller has changed stays changed where the glyph does. When there
 * are more glyphs than there were, `handler` makes the room, and gives where the arrays then are.
 */
CT_SPI CGSize
CTFontShapeGlyphs(CTFontRef f, CGGlyph glyphs[], CGSize advances[], CGPoint origins[], CFIndex indexes[], const UniChar chars[],
                  CFIndex count, CFOptionFlags options, CFStringRef language,
                  void (^handler)(CFRange, CGGlyph **, CGSize **, CGPoint **, CFIndex **))
{
    if (!f || count <= 0 || !glyphs || !advances || !origins || !indexes || !chars)
        return CGSizeZero;
    bool rtl = options & kShapeRightToLeft;
    hb_buffer_t *buffer = hb_buffer_create();
    Chosen chosen;
    chosen.font = (hb_font_t *)f->hb;
    for (CFIndex i = 0; i < count; i++) {
        hb_codepoint_t c = chars[indexes[i]];
        if (CFStringIsSurrogateHighCharacter((UniChar)c) && CFStringIsSurrogateLowCharacter(chars[indexes[i] + 1]))
            c = CFStringGetLongCharacterForSurrogatePair((UniChar)c, chars[indexes[i] + 1]);
        hb_buffer_add(buffer, c, (unsigned)i);
        if (glyphs[i] != 0xffff)
            chosen.glyphs.push_back({c, glyphs[i]});
    }
    hb_buffer_set_content_type(buffer, HB_BUFFER_CONTENT_TYPE_UNICODE);
    std::stable_sort(chosen.glyphs.begin(), chosen.glyphs.end(), [](auto &a, auto &b) { return a.first < b.first; });
    hb_buffer_set_direction(buffer, rtl ? HB_DIRECTION_RTL : HB_DIRECTION_LTR);
    char lang[64];
    if (language && CFStringGetCString(language, lang, sizeof lang, kCFStringEncodingASCII))
        hb_buffer_set_language(buffer, hb_language_from_string(lang, -1));
    hb_buffer_guess_segment_properties(buffer);
    /* Against its script's direction, the text is still shaped in it (so kerned by its pairs), then turned round. */
    hb_direction_t natural = hb_script_get_horizontal_direction(hb_buffer_get_script(buffer));
    bool against = natural != HB_DIRECTION_INVALID && natural != hb_buffer_get_direction(buffer);
    if (against)
        hb_buffer_set_direction(buffer, natural);
    hb_buffer_set_cluster_level(buffer, HB_BUFFER_CLUSTER_LEVEL_CHARACTERS);
    hb_buffer_set_flags(buffer, HB_BUFFER_FLAG_REMOVE_DEFAULT_IGNORABLES);
    Features features = f->features ? *(Features *)f->features : Features();
    if (!(options & kShapeWithKerning))
        add_feature(&features, HB_TAG('k', 'e', 'r', 'n'), 0);
    hb_font_t *font = hb_font_create_sub_font(chosen.font);
    hb_font_set_funcs(font, chosen_funcs(), &chosen, NULL);
    hb_shape(font, buffer, features.data(), (unsigned)features.size());
    if (against)
        hb_buffer_reverse_clusters(buffer);

    unsigned n;
    hb_glyph_info_t *info = hb_buffer_get_glyph_infos(buffer, &n);
    hb_glyph_position_t *pos = hb_buffer_get_glyph_positions(buffer, &n);
    double s = f->size / f->upem;
    struct Out {
        CGGlyph glyph;
        CGSize advance;
        CGPoint origin;
        CFIndex index;
    };
    std::vector<Out> out;
    std::vector<bool> shown((size_t)count);
    for (unsigned i = 0; i < n; i++)
        shown[info[i].cluster] = true;
    /* the places of the characters without a glyph after one that has: by its last glyph in the order of the text */
    auto spare = [&](unsigned cluster) {
        std::vector<Out> places;
        for (size_t k = cluster + 1; k < (size_t)count && !shown[k]; k++)
            places.push_back({0xffff, CGSizeZero, CGPointZero, indexes[k]});
        if (rtl)
            std::reverse(places.begin(), places.end());
        out.insert(out.end(), places.begin(), places.end());
    };
    for (unsigned i = 0; i < n; i++) {
        unsigned cluster = info[i].cluster;
        if (rtl && (!i || info[i - 1].cluster != cluster))
            spare(cluster);
        CGGlyph glyph = (CGGlyph)info[i].codepoint;
        CGSize advance = CGSizeMake(pos[i].x_advance * s, 0);
        if (glyph == glyphs[cluster]) {
            advance = advances[cluster];
            advance.width += (pos[i].x_advance - hb_font_get_glyph_h_advance(chosen.font, glyph)) * s;
        }
        out.push_back({glyph, advance, CGPointMake(pos[i].x_offset * s, pos[i].y_offset * s), indexes[cluster]});
        if (!rtl && (i + 1 == n || info[i + 1].cluster != cluster))
            spare(cluster);
    }
    hb_font_destroy(font);
    hb_buffer_destroy(buffer);
    if ((CFIndex)out.size() > count) {
        if (!handler)
            return CGSizeZero;
        handler(CFRangeMake(count, (CFIndex)out.size() - count), &glyphs, &advances, &origins, &indexes);
    }
    for (size_t i = 0; i < out.size(); i++) {
        glyphs[i] = out[i].glyph;
        advances[i] = out[i].advance;
        origins[i] = out[i].origin;
        indexes[i] = out[i].index;
    }
    return CGSizeZero;
}
