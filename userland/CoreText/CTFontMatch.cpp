/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Finding fonts: descriptors matched against the registered and installed
 * fonts (names compared ignoring case, as Apple's are), CSS's generic
 * families, and a font for characters another lacks.
 */
#include "CTRegistry.h"
#include "../fonts/FinchFonts.h"
#include <unicode/uchar.h>
#include <unicode/utf16.h>
#include <algorithm>

#define CT_SPI extern "C" __attribute__((visibility("default")))

extern "C" bool CTFontIsSystemUIFont(CTFontRef font);
extern "C" bool CTFontDescriptorIsSystemUIFont(CTFontDescriptorRef descriptor);

static std::string
utf8(CFTypeRef s)
{
    char buf[512];
    return s && CFGetTypeID(s) == CFStringGetTypeID() && CFStringGetCString((CFStringRef)s, buf, sizeof buf, kCFStringEncodingUTF8)
               ? buf : "";
}

static CTFontDescriptorRef
named(const std::string &postscript)
{
    CFStringRef s = CFStringCreateWithCString(NULL, postscript.c_str(), kCFStringEncodingUTF8);
    CTFontDescriptorRef d = CTFontDescriptorCreateWithNameAndSize(s, 0);
    CFRelease(s);
    return d;
}

static std::string
postscript_name(CGFontRef cg)
{
    CFStringRef s = CGFontCopyPostScriptName(cg);
    std::string out = utf8(s);
    if (s)
        CFRelease(s);
    return out;
}

/* The font that stands in for an Apple font's name, or "". */
static std::string
stand_in(const std::string &name, CFStringRef (*copy)(CTFontRef))
{
    const char *alias = finch_font_alias(name.c_str());
    if (!alias)
        return "";
    CFStringRef s = CFStringCreateWithCString(NULL, alias, kCFStringEncodingUTF8);
    CTFontRef f = CTFontCreateWithName(s, 12, NULL);
    CFStringRef own = f ? copy(f) : NULL;
    std::string out = utf8(own);
    CFRelease(s);
    if (own)
        CFRelease(own);
    if (f)
        CFRelease(f);
    return out;
}

std::string CTStandInFamily(const std::string &family) { return stand_in(family, CTFontCopyFamilyName); }
std::string CTStandInName(const std::string &name) { return stand_in(name, CTFontCopyPostScriptName); }

/* A family's faces: its own, or those of the family that stands in for it. */
static std::vector<CTFamilyFace>
family_faces(const std::string &family)
{
    std::vector<CTFamilyFace> faces = CTFontRegistryFamilyFaces(family);
    if (!faces.empty())
        return faces;
    std::string own = CTStandInFamily(family);
    return own.empty() ? faces : CTFontRegistryFamilyFaces(own);
}

CFArrayRef
CTFontDescriptorCreateMatchingFontDescriptors(CTFontDescriptorRef d, CFSetRef mandatoryAttributes)
{
    if (!d)
        return NULL;
    CFDictionaryRef a = CTFontDescriptorCopyAttributes(d);
    std::string name = utf8(CFDictionaryGetValue(a, kCTFontNameAttribute)),
                postscript = utf8(CFDictionaryGetValue(a, kCTFontPostScriptNameAttribute)),
                family = utf8(CFDictionaryGetValue(a, kCTFontFamilyNameAttribute));
    CFRelease(a);
    CFMutableArrayRef out = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    auto add = [&](CTFontDescriptorRef one) {
        CFArrayAppendValue(out, one);
        CFRelease(one);
    };
    if (CGFontRef own = CTFontDescriptorGetGraphicsFont(d)) {
        /* the font it was made from */
        std::string ps = postscript_name(own);
        CFStringRef s = CFStringCreateWithCString(NULL, ps.c_str(), kCFStringEncodingUTF8);
        CFDictionaryRef just = CFDictionaryCreate(NULL, (const void **)&kCTFontNameAttribute, (const void **)&s, 1,
                                                  &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        add(CTFontDescriptorCreateWithGraphicsFont(own, just));
        CFRelease(just);
        CFRelease(s);
    } else if (name.empty() && !postscript.empty()) {
        CFStringRef s = CFStringCreateWithCString(NULL, postscript.c_str(), kCFStringEncodingUTF8);
        CGFontRef cg = CTFontRegistryCopyGraphicsFont(s);
        CFRelease(s);
        std::string found = cg ? postscript_name(cg) : "";
        /* (not a full or a family name) */
        if (cg && (!strcasecmp(found.c_str(), postscript.c_str()) || finch_font_alias(postscript.c_str())))
            add(named(CTFontRegistryFindingName(cg)));
        if (cg)
            CFRelease(cg);
    } else {
        std::vector<CTFamilyFace> faces;
        bool exists = true;
        if (!name.empty()) {
            CFStringRef s = CFStringCreateWithCString(NULL, name.c_str(), kCFStringEncodingUTF8);
            CGFontRef cg = CTFontRegistryCopyGraphicsFont(s);
            CFRelease(s);
            exists = cg != NULL;
            if (cg)
                CFRelease(cg);
        } else if (!family.empty()) {
            faces = family_faces(family);
            exists = !faces.empty();
        }
        /* the nearest to what it asks for, then the family's others */
        CTFontRef f = exists ? CTFontCreateFromDescriptor(d, 0, NULL) : NULL;
        std::string first = f ? postscript_name(f->cg) : "";
        if (f) {
            add(named(CTFontRegistryFindingName(f->cg)));
            CFRelease(f);
        }
        uint32_t want = 0;
        CFTypeRef traits = mandatoryAttributes && CFSetContainsValue(mandatoryAttributes, kCTFontTraitsAttribute)
                               ? CTFontDescriptorCopyAttribute(d, kCTFontTraitsAttribute) : NULL;
        if (traits && CFGetTypeID(traits) == CFDictionaryGetTypeID()) {
            CFTypeRef n = CFDictionaryGetValue((CFDictionaryRef)traits, kCTFontSymbolicTrait);
            if (n && CFGetTypeID(n) == CFNumberGetTypeID())
                CFNumberGetValue((CFNumberRef)n, kCFNumberSInt32Type, &want);
            want &= 0xffff;
        }
        if (traits)
            CFRelease(traits);
        for (auto &face : faces) {
            bool ok = face.font && face.postscript != first;
            if (ok && want) {
                CTFontRef one = CTFontCreateFromGraphicsFont(face.font, 12, NULL);
                ok = (CTFontGetSymbolicTraits(one) & want) == want;
                CFRelease(one);
            }
            const char *as = family.empty() ? NULL : finch_font_name_in_family(face.postscript.c_str(), family.c_str());
            if (ok)
                add(named(as ? as : face.postscript));
            if (face.font)
                CFRelease(face.font);
        }
    }
    if (!CFArrayGetCount(out)) {
        CFRelease(out);
        return NULL;
    }
    return out;
}

CTFontDescriptorRef
CTFontDescriptorCreateMatchingFontDescriptor(CTFontDescriptorRef d, CFSetRef mandatoryAttributes)
{
    CFArrayRef all = CTFontDescriptorCreateMatchingFontDescriptors(d, mandatoryAttributes);
    if (!all)
        return NULL;
    CTFontDescriptorRef first = (CTFontDescriptorRef)CFRetain(CFArrayGetValueAtIndex(all, 0));
    CFRelease(all);
    return first;
}

/* A CSS generic family's font. (Finch has no cursive or fantasy faces: the names are Apple's, which find
   what stands in for them, and the plain sans-serif where nothing does.) */
CT_SPI CTFontDescriptorRef
CTFontDescriptorCreateForCSSFamily(CFStringRef family, CFStringRef language)
{
    static const struct {
        const char *css, *names[2];
    } families[] = {
        {"serif", {"Times"}},
        {"sans-serif", {"Helvetica"}},
        {"monospace", {"Menlo"}},
        {"cursive", {"Apple Chancery", "Helvetica"}},
        {"fantasy", {"Zapfino", "Helvetica"}},
        {"system-ui", {".AppleSystemUIFont"}},
    };
    std::string want = utf8(family), lang = utf8(language);
    for (auto &f : families) {
        if (strcasecmp(f.css, want.c_str()))
            continue;
        bool cjk = !lang.compare(0, 2, "ja") || !lang.compare(0, 2, "zh") || !lang.compare(0, 2, "ko");
        bool plain = !strcmp(f.css, "serif") || !strcmp(f.css, "sans-serif");
        const char *names[] = {cjk && plain ? "PingFang SC" : f.names[0], f.names[1], f.names[0]};
        for (const char *name : names) {
            CFStringRef s = name ? CFStringCreateWithCString(NULL, name, kCFStringEncodingUTF8) : NULL;
            CGFontRef cg = s ? CTFontRegistryCopyGraphicsFont(s) : NULL;
            if (s)
                CFRelease(s);
            if (!cg)
                continue;
            CTFontDescriptorRef d = named(CTFontRegistryFindingName(cg));
            CFRelease(cg);
            return d;
        }
    }
    return NULL;
}

CT_SPI CTFontDescriptorRef
CTFontDescriptorCreateLastResort(void)
{
    return CTFontDescriptorCreateWithNameAndSize(CFSTR("LastResort"), 0);
}

CT_SPI uint32_t
CTFontDescriptorGetOptions(CTFontDescriptorRef d)
{
    return d ? CTFontDescriptorGetStoredOptions(d) | (CTFontDescriptorIsSystemUIFont(d) ? 1 << 2 : 0) : 0;
}

CT_SPI CTFontSymbolicTraits
CTFontGetPhysicalSymbolicTraits(CTFontRef f)
{
    return CTFontGetSymbolicTraits(f);
}

/* How many of the characters, from the first, the font has glyphs for. */
static CFIndex
covered_prefix(CTFontRef f, const UniChar *s, CFIndex n)
{
    CFIndex i = 0;
    while (i < n) {
        CFIndex at = i;
        UChar32 c;
        U16_NEXT(s, i, n, c);
        CGGlyph g[2];
        if (!CTFontGetGlyphsForCharacters(f, s + at, g, i - at) && !(at && u_hasBinaryProperty(c, UCHAR_DEFAULT_IGNORABLE_CODE_POINT)))
            return at;
    }
    return n;
}

/* The font itself where it has the first characters, else one that does (option 0: no other), else NULL. */
CT_SPI CTFontRef
CTFontCreateForCharactersWithLanguageAndOption(CTFontRef current, const UniChar *characters, CFIndex length, CFStringRef language,
                                               CFOptionFlags option, CFIndex *covered)
{
    CFIndex n = 0;
    CTFontRef found = NULL;
    if (current && characters && length > 0) {
        CFStringRef s = CFStringCreateWithCharacters(NULL, characters, length);
        UChar32 c;
        CFIndex i = 0;
        U16_NEXT(characters, i, length, c);
        bool emoji = u_hasBinaryProperty(c, UCHAR_EMOJI) && i < length && characters[i] == 0xfe0f;
        n = emoji ? 0 : covered_prefix(current, characters, length);
        if (n)
            found = (CTFontRef)CFRetain(current);
        else if (option)
            found = CTFontCreateForString(current, s, CFRangeMake(0, length));
        if (found && !n)
            n = covered_prefix(found, characters, length);
        if (found && !n) {
            CFRelease(found);
            found = NULL;
        }
        CFRelease(s);
    }
    if (covered)
        *covered = n;
    return found;
}
