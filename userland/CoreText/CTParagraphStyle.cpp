/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* CTParagraphStyle and CTTextTab: paragraph settings with Apple's defaults (twelve 28-point tab stops). */
#include "CTParagraphInternal.h"
#include <math.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <string.h>

#pragma mark - CTTextTab

struct __CTTextTab {
    CTRuntimeBase base;
    CTTextAlignment alignment;
    double location;
    CFDictionaryRef options;
};

static void
tab_finalize(CFTypeRef cf)
{
    struct __CTTextTab *t = (struct __CTTextTab *)cf;
    if (t->options)
        CFRelease(t->options);
}

static Boolean
tab_equal(CFTypeRef a, CFTypeRef b)
{
    CTTextTabRef x = (CTTextTabRef)a, y = (CTTextTabRef)b;
    return x->alignment == y->alignment && x->location == y->location;
}

static const CTRuntimeClass tab_class = {
    0, "CTTextTab", NULL, NULL, tab_finalize, tab_equal, NULL, NULL, NULL, NULL, NULL, 0,
};
static CFTypeID tab_type;

CFTypeID
CTTextTabGetTypeID(void)
{
    return CTTypeRegister(&tab_class, &tab_type);
}

CTTextTabRef
CTTextTabCreate(CTTextAlignment alignment, double location, CFDictionaryRef options)
{
    struct __CTTextTab *t = (struct __CTTextTab *)CTTypeCreateInstance(CTTextTabGetTypeID(), sizeof(struct __CTTextTab));
    t->alignment = alignment;
    t->location = location;
    t->options = options ? CFDictionaryCreateCopy(NULL, options) : NULL;
    return t;
}

CTTextAlignment CTTextTabGetAlignment(CTTextTabRef t) { return t ? t->alignment : kCTTextAlignmentLeft; }
double CTTextTabGetLocation(CTTextTabRef t) { return t ? t->location : 0; }
CFDictionaryRef CTTextTabGetOptions(CTTextTabRef t) { return t ? t->options : NULL; }

#pragma mark - CTParagraphStyle

static void
style_finalize(CFTypeRef cf)
{
    struct __CTParagraphStyle *p = (struct __CTParagraphStyle *)cf;
    if (p->tabs)
        CFRelease(p->tabs);
}

static Boolean
style_equal(CFTypeRef a, CFTypeRef b)
{
    CTParagraphStyleRef x = (CTParagraphStyleRef)a, y = (CTParagraphStyleRef)b;
    return !memcmp(&x->values, &y->values, sizeof x->values) && CFEqual(x->tabs, y->tabs);
}

static const CTRuntimeClass style_class = {
    0, "CTParagraphStyle", NULL, NULL, style_finalize, style_equal, NULL, NULL, NULL, NULL, NULL, 0,
};
static CFTypeID style_type;

CFTypeID
CTParagraphStyleGetTypeID(void)
{
    return CTTypeRegister(&style_class, &style_type);
}

static CFArrayRef
default_tabs(void)
{
    CFMutableArrayRef tabs = CFArrayCreateMutable(NULL, 12, &kCFTypeArrayCallBacks);
    for (int i = 1; i <= 12; i++) {
        CTTextTabRef t = CTTextTabCreate(kCTTextAlignmentLeft, 28.0 * i, NULL);
        CFArrayAppendValue(tabs, t);
        CFRelease(t);
    }
    return tabs;
}

CTParagraphStyleRef
CTParagraphStyleCreate(const CTParagraphStyleSetting *settings, size_t count)
{
    struct __CTParagraphStyle *p =
        (struct __CTParagraphStyle *)CTTypeCreateInstance(CTParagraphStyleGetTypeID(), sizeof(struct __CTParagraphStyle));
    CTParagraphValues &v = p->values;
    v.alignment = kCTTextAlignmentNatural;
    v.line_break = kCTLineBreakByWordWrapping;
    v.direction = kCTWritingDirectionNatural;
    v.max_line_spacing = 1e30;  /* "unlimited" */
    p->tabs = default_tabs();
    for (size_t i = 0; settings && i < count; i++) {
        const CTParagraphStyleSetting &s = settings[i];
        if (!s.value)
            continue;
        auto f = [&](CGFloat *dst) {
            if (s.valueSize == sizeof(CGFloat))
                memcpy(dst, s.value, sizeof(CGFloat));
        };
        switch (s.spec) {
        case kCTParagraphStyleSpecifierAlignment:
            if (s.valueSize == sizeof(CTTextAlignment))
                memcpy(&v.alignment, s.value, sizeof v.alignment);
            break;
        case kCTParagraphStyleSpecifierFirstLineHeadIndent: f(&v.first_indent); break;
        case kCTParagraphStyleSpecifierHeadIndent: f(&v.head_indent); break;
        case kCTParagraphStyleSpecifierTailIndent: f(&v.tail_indent); break;
        case kCTParagraphStyleSpecifierTabStops:
            if (s.valueSize == sizeof(CFArrayRef)) {
                CFArrayRef tabs = *(const CFArrayRef *)s.value;
                CFRelease(p->tabs);
                p->tabs = tabs ? CFArrayCreateCopy(NULL, tabs) : CFArrayCreate(NULL, NULL, 0, &kCFTypeArrayCallBacks);
            }
            break;
        case kCTParagraphStyleSpecifierDefaultTabInterval: f(&v.tab_interval); break;
        case kCTParagraphStyleSpecifierLineBreakMode:
            if (s.valueSize == sizeof(CTLineBreakMode))
                memcpy(&v.line_break, s.value, sizeof v.line_break);
            break;
        case kCTParagraphStyleSpecifierLineHeightMultiple: f(&v.line_height_multiple); break;
        case kCTParagraphStyleSpecifierMaximumLineHeight: f(&v.max_line_height); break;
        case kCTParagraphStyleSpecifierMinimumLineHeight: f(&v.min_line_height); break;
        case kCTParagraphStyleSpecifierLineSpacing: f(&v.line_spacing); break;
        case kCTParagraphStyleSpecifierParagraphSpacing: f(&v.paragraph_spacing); break;
        case kCTParagraphStyleSpecifierParagraphSpacingBefore: f(&v.paragraph_spacing_before); break;
        case kCTParagraphStyleSpecifierBaseWritingDirection:
            if (s.valueSize == sizeof(CTWritingDirection))
                memcpy(&v.direction, s.value, sizeof v.direction);
            break;
        case kCTParagraphStyleSpecifierMaximumLineSpacing: f(&v.max_line_spacing); break;
        case kCTParagraphStyleSpecifierMinimumLineSpacing: f(&v.min_line_spacing); break;
        case kCTParagraphStyleSpecifierLineSpacingAdjustment: f(&v.line_spacing_adjustment); break;
        case kCTParagraphStyleSpecifierLineBoundsOptions:
            if (s.valueSize == sizeof(CTLineBoundsOptions))
                memcpy(&v.bounds_options, s.value, sizeof v.bounds_options);
            break;
        default:
            break;
        }
    }
    return p;
}

/* AppKit counts center 1 and right 2 on Apple silicon; CoreText the other way round. */
static CTTextAlignment
alignment_from_appkit(long a)
{
    return a == 1 ? kCTTextAlignmentCenter : a == 2 ? kCTTextAlignmentRight : (CTTextAlignment)a;
}

static CGFloat
ask_float(id o, const char *name)
{
    return ((CGFloat(*)(id, SEL))objc_msgSend)(o, sel_registerName(name));
}

static long
ask_integer(id o, const char *name)
{
    return ((long (*)(id, SEL))objc_msgSend)(o, sel_registerName(name));
}

CTParagraphStyleRef
CTParagraphStyleCopyFromAttribute(CFTypeRef attribute)
{
    if (!attribute)
        return NULL;
    if (CFGetTypeID(attribute) == CTParagraphStyleGetTypeID())
        return (CTParagraphStyleRef)CFRetain(attribute);
    static Class ns;
    if (!ns)
        ns = (Class)objc_lookUpClass("NSParagraphStyle");
    bool is = false;
    for (Class c = object_getClass((id)attribute); ns && c && !is; c = class_getSuperclass(c))
        is = c == ns;
    if (!is)
        return NULL;
    id s = (id)attribute;
    struct __CTParagraphStyle *p = (struct __CTParagraphStyle *)CTParagraphStyleCreate(NULL, 0);
    CTParagraphValues &v = p->values;
    v.alignment = alignment_from_appkit(ask_integer(s, "alignment"));
    v.line_break = (CTLineBreakMode)ask_integer(s, "lineBreakMode");
    v.direction = (CTWritingDirection)ask_integer(s, "baseWritingDirection");
    v.first_indent = ask_float(s, "firstLineHeadIndent");
    v.head_indent = ask_float(s, "headIndent");
    v.tail_indent = ask_float(s, "tailIndent");
    v.tab_interval = ask_float(s, "defaultTabInterval");
    v.line_height_multiple = ask_float(s, "lineHeightMultiple");
    v.max_line_height = ask_float(s, "maximumLineHeight");
    v.min_line_height = ask_float(s, "minimumLineHeight");
    v.paragraph_spacing = ask_float(s, "paragraphSpacing");
    v.paragraph_spacing_before = ask_float(s, "paragraphSpacingBefore");
    v.line_spacing_adjustment = ask_float(s, "lineSpacing");
    v.max_line_spacing = 1e7;
    CFArrayRef stops = ((CFArrayRef(*)(id, SEL))objc_msgSend)(s, sel_registerName("tabStops"));
    CFIndex count = stops ? CFArrayGetCount(stops) : 0;
    CFMutableArrayRef tabs = CFArrayCreateMutable(NULL, count, &kCFTypeArrayCallBacks);
    for (CFIndex i = 0; i < count; i++) {
        id stop = (id)CFArrayGetValueAtIndex(stops, i);
        CTTextTabRef tab = CTTextTabCreate(alignment_from_appkit(ask_integer(stop, "alignment")), ask_float(stop, "location"),
                                           ((CFDictionaryRef(*)(id, SEL))objc_msgSend)(stop, sel_registerName("options")));
        CFArrayAppendValue(tabs, tab);
        CFRelease(tab);
    }
    CFRelease(p->tabs);
    p->tabs = tabs;
    return p;
}

CTParagraphStyleRef
CTParagraphStyleCreateCopy(CTParagraphStyleRef style)
{
    if (!style)
        return NULL;
    if (CFGetTypeID(style) != CTParagraphStyleGetTypeID())
        return CTParagraphStyleCopyFromAttribute(style);
    struct __CTParagraphStyle *p =
        (struct __CTParagraphStyle *)CTTypeCreateInstance(CTParagraphStyleGetTypeID(), sizeof(struct __CTParagraphStyle));
    p->values = style->values;
    p->tabs = (CFArrayRef)CFRetain(style->tabs);
    return p;
}

bool
CTParagraphStyleGetValueForSpecifier(CTParagraphStyleRef style, CTParagraphStyleSpecifier spec, size_t size, void *out)
{
    static CTParagraphStyleRef defaults;
    if (!style) {
        if (!defaults)
            defaults = CTParagraphStyleCreate(NULL, 0);
        style = defaults;
    }
    if (!out)
        return false;
    if (CFGetTypeID(style) != CTParagraphStyleGetTypeID()) {
        /* an NSParagraphStyle; its tabs belong to the caller's pool */
        CTParagraphStyleRef own = CTParagraphStyleCopyFromAttribute(style);
        return own && CTParagraphStyleGetValueForSpecifier((CTParagraphStyleRef)CFAutorelease(own), spec, size, out);
    }
    const CTParagraphValues &v = style->values;
    auto put = [&](const void *src, size_t n) {
        if (size != n)
            return false;
        memcpy(out, src, n);
        return true;
    };
    switch (spec) {
    case kCTParagraphStyleSpecifierAlignment: return put(&v.alignment, sizeof v.alignment);
    case kCTParagraphStyleSpecifierFirstLineHeadIndent: return put(&v.first_indent, sizeof(CGFloat));
    case kCTParagraphStyleSpecifierHeadIndent: return put(&v.head_indent, sizeof(CGFloat));
    case kCTParagraphStyleSpecifierTailIndent: return put(&v.tail_indent, sizeof(CGFloat));
    case kCTParagraphStyleSpecifierTabStops: return put(&style->tabs, sizeof(CFArrayRef));
    case kCTParagraphStyleSpecifierDefaultTabInterval: return put(&v.tab_interval, sizeof(CGFloat));
    case kCTParagraphStyleSpecifierLineBreakMode: return put(&v.line_break, sizeof v.line_break);
    case kCTParagraphStyleSpecifierLineHeightMultiple: return put(&v.line_height_multiple, sizeof(CGFloat));
    case kCTParagraphStyleSpecifierMaximumLineHeight: return put(&v.max_line_height, sizeof(CGFloat));
    case kCTParagraphStyleSpecifierMinimumLineHeight: return put(&v.min_line_height, sizeof(CGFloat));
    case kCTParagraphStyleSpecifierLineSpacing: return put(&v.line_spacing, sizeof(CGFloat));
    case kCTParagraphStyleSpecifierParagraphSpacing: return put(&v.paragraph_spacing, sizeof(CGFloat));
    case kCTParagraphStyleSpecifierParagraphSpacingBefore: return put(&v.paragraph_spacing_before, sizeof(CGFloat));
    case kCTParagraphStyleSpecifierBaseWritingDirection: return put(&v.direction, sizeof v.direction);
    case kCTParagraphStyleSpecifierMaximumLineSpacing: return put(&v.max_line_spacing, sizeof(CGFloat));
    case kCTParagraphStyleSpecifierMinimumLineSpacing: return put(&v.min_line_spacing, sizeof(CGFloat));
    case kCTParagraphStyleSpecifierLineSpacingAdjustment: return put(&v.line_spacing_adjustment, sizeof(CGFloat));
    case kCTParagraphStyleSpecifierLineBoundsOptions: return put(&v.bounds_options, sizeof v.bounds_options);
    default: return false;
    }
}

extern "C" __attribute__((visibility("default"))) void
CTParagraphStyleSetCompositionLanguage(CTParagraphStyleRef style, uint8_t language)
{
    if (style)
        ((struct __CTParagraphStyle *)style)->values.composition_language = language;
}
