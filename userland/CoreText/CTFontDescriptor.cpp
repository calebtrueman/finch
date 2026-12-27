/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * CTFontDescriptor: font attributes; attributes it doesn't hold are read
 * from the font it names, when that font can be found.
 */
#include "CTInternal.h"
#include <Block.h>
#include <stdatomic.h>
#include <dispatch/dispatch.h>

struct __CTFontDescriptor {
    CTRuntimeBase base;
    CFDictionaryRef attributes;
    CGFontRef font;            /* the font it was made from, or NULL: its name finds one */
    uint32_t options;
    _Atomic(CTFontRef) resolved; /* that font, for the attributes it doesn't hold: made when first asked */
};

static void
desc_finalize(CFTypeRef cf)
{
    struct __CTFontDescriptor *d = (struct __CTFontDescriptor *)cf;
    if (d->attributes)
        CFRelease(d->attributes);
    if (d->font)
        CFRelease(d->font);
    if (CTFontRef f = d->resolved)
        CFRelease(f);
}

static Boolean
desc_equal(CFTypeRef a, CFTypeRef b)
{
    CTFontDescriptorRef x = (CTFontDescriptorRef)a, y = (CTFontDescriptorRef)b;
    if (!CFEqual(x->attributes, y->attributes))
        return false;
    /* (fonts of the same name from different data differ; one by name alone is the installed one) */
    return x->font == y->font || !x->font || !y->font ||
           CFEqual(CFAutorelease(CTFontCreateFromGraphicsFont(x->font, 12, NULL)),
                   CFAutorelease(CTFontCreateFromGraphicsFont(y->font, 12, NULL)));
}

static CFHashCode
desc_hash(CFTypeRef cf)
{
    return CFHash(((CTFontDescriptorRef)cf)->attributes);
}

static CFStringRef
desc_desc(CFTypeRef cf)
{
    return CFStringCreateWithFormat(NULL, NULL, CFSTR("CTFontDescriptor <%p> = %@"), cf, ((CTFontDescriptorRef)cf)->attributes);
}

static const CTRuntimeClass desc_class = {
    0, "CTFontDescriptor", NULL, NULL, desc_finalize, desc_equal, desc_hash, NULL, desc_desc, NULL, NULL, 0,
};
static CFTypeID desc_type;

CFTypeID
CTFontDescriptorGetTypeID(void)
{
    return CTTypeRegister(&desc_class, &desc_type);
}

CTFontDescriptorRef
CTFontDescriptorCreateWithAttributes(CFDictionaryRef attributes)
{
    struct __CTFontDescriptor *d =
        (struct __CTFontDescriptor *)CTTypeCreateInstance(CTFontDescriptorGetTypeID(), sizeof(struct __CTFontDescriptor));
    d->attributes = attributes ? CFDictionaryCreateCopy(NULL, attributes)
                               : CFDictionaryCreate(NULL, NULL, NULL, 0, &kCFTypeDictionaryKeyCallBacks,
                                                    &kCFTypeDictionaryValueCallBacks);
    return d;
}

CTFontDescriptorRef
CTFontDescriptorCreateWithGraphicsFont(CGFontRef font, CFDictionaryRef attributes)
{
    struct __CTFontDescriptor *d = (struct __CTFontDescriptor *)CTFontDescriptorCreateWithAttributes(attributes);
    d->font = font ? (CGFontRef)CFRetain(font) : NULL;
    return d;
}

CGFontRef CTFontDescriptorGetGraphicsFont(CTFontDescriptorRef d) { return d ? d->font : NULL; }
uint32_t CTFontDescriptorGetStoredOptions(CTFontDescriptorRef d) { return d ? d->options : 0; }

extern "C" CTFontDescriptorRef
CTFontDescriptorCreateWithAttributesAndOptions(CFDictionaryRef attributes, uint32_t options)
{
    CTFontDescriptorRef d = CTFontDescriptorCreateWithAttributes(attributes);
    ((struct __CTFontDescriptor *)d)->options = options;
    return d;
}

/* A copy with these attributes, which stands for the same font unless they name another. */
static CTFontDescriptorRef
copy_of(CTFontDescriptorRef original, CFDictionaryRef attributes)
{
    CTFontDescriptorRef d = CTFontDescriptorCreateWithAttributesAndOptions(attributes, original->options);
    bool same = original->font != NULL;
    for (CFStringRef key : {kCTFontNameAttribute, kCTFontFamilyNameAttribute}) {
        CFTypeRef old = CFDictionaryGetValue(original->attributes, key), now = CFDictionaryGetValue(attributes, key);
        if (!same || old == now || !now || (old && CFEqual(old, now)))
            continue;
        CFStringRef own = key == kCTFontNameAttribute ? CGFontCopyPostScriptName(original->font) : NULL;
        same = own && CFEqual(own, now);
        if (own)
            CFRelease(own);
    }
    if (same)
        ((struct __CTFontDescriptor *)d)->font = (CGFontRef)CFRetain(original->font);
    return d;
}

CTFontDescriptorRef
CTFontDescriptorCreateWithNameAndSize(CFStringRef name, CGFloat size)
{
    CFMutableDictionaryRef a = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks,
                                                         &kCFTypeDictionaryValueCallBacks);
    if (name)
        CFDictionarySetValue(a, kCTFontNameAttribute, name);
    if (size > 0) {
        CFNumberRef n = CFNumberCreate(NULL, kCFNumberCGFloatType, &size);
        CFDictionarySetValue(a, kCTFontSizeAttribute, n);
        CFRelease(n);
    }
    CTFontDescriptorRef d = CTFontDescriptorCreateWithAttributes(a);
    CFRelease(a);
    return d;
}

CTFontDescriptorRef
CTFontDescriptorCreateCopyWithAttributes(CTFontDescriptorRef original, CFDictionaryRef attributes)
{
    if (!original)
        return NULL;
    CFMutableDictionaryRef a = CFDictionaryCreateMutableCopy(NULL, 0, original->attributes);
    if (attributes) {
        CFIndex n = CFDictionaryGetCount(attributes);
        std::vector<const void *> keys((size_t)n), vals((size_t)n);
        CFDictionaryGetKeysAndValues(attributes, keys.data(), vals.data());
        for (CFIndex i = 0; i < n; i++)
            CFDictionarySetValue(a, keys[(size_t)i], vals[(size_t)i]);
    }
    CTFontDescriptorRef d = copy_of(original, a);
    CFRelease(a);
    return d;
}

CTFontDescriptorRef
CTFontDescriptorCreateCopyWithFamily(CTFontDescriptorRef original, CFStringRef family)
{
    if (!original || !family)
        return NULL;
    CFMutableDictionaryRef a = CFDictionaryCreateMutableCopy(NULL, 0, original->attributes);
    CFDictionaryRemoveValue(a, kCTFontNameAttribute);
    CFDictionarySetValue(a, kCTFontFamilyNameAttribute, family);
    CTFontDescriptorRef d = CTFontDescriptorCreateWithAttributes(a);
    CFRelease(a);
    return d;
}

CTFontDescriptorRef
CTFontDescriptorCreateCopyWithSymbolicTraits(CTFontDescriptorRef original, CTFontSymbolicTraits value,
                                             CTFontSymbolicTraits mask)
{
    if (!original)
        return NULL;
    /* What the traits already say stays: another weight unless bold is asked about, the design, and
     * the other symbolic traits (Apple's names the face all of these choose instead). */
    CFDictionaryRef had = (CFDictionaryRef)CFDictionaryGetValue(original->attributes, kCTFontTraitsAttribute);
    CFMutableDictionaryRef traits = had ? CFDictionaryCreateMutableCopy(NULL, 0, had)
                                        : CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks,
                                                                    &kCFTypeDictionaryValueCallBacks);
    uint32_t v = 0;
    if (CFNumberRef old = (CFNumberRef)CFDictionaryGetValue(traits, kCTFontSymbolicTrait))
        CFNumberGetValue(old, kCFNumberSInt32Type, &v);
    v = (v & ~mask) | (value & mask);
    if (mask & kCTFontBoldTrait)
        CFDictionaryRemoveValue(traits, kCTFontWeightTrait);
    CFNumberRef n = CFNumberCreate(NULL, kCFNumberSInt32Type, &v);
    CFDictionarySetValue(traits, kCTFontSymbolicTrait, n);
    CFRelease(n);
    CFDictionaryRef add = CFDictionaryCreate(NULL, (const void **)&kCTFontTraitsAttribute, (const void **)&traits, 1,
                                             &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CTFontDescriptorRef d = CTFontDescriptorCreateCopyWithAttributes(original, add);
    CFRelease(add);
    CFRelease(traits);
    return d;
}

CTFontDescriptorRef
CTFontDescriptorCreateCopyWithVariation(CTFontDescriptorRef original, CFNumberRef identifier, CGFloat value)
{
    if (!original || !identifier)
        return NULL;
    CFDictionaryRef old = (CFDictionaryRef)CFDictionaryGetValue(original->attributes, kCTFontVariationAttribute);
    CFMutableDictionaryRef var = old ? CFDictionaryCreateMutableCopy(NULL, 0, old)
                                     : CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks,
                                                                 &kCFTypeDictionaryValueCallBacks);
    CFNumberRef v = CFNumberCreate(NULL, kCFNumberCGFloatType, &value);
    CFDictionarySetValue(var, identifier, v);
    CFRelease(v);
    CFDictionaryRef add = CFDictionaryCreate(NULL, (const void **)&kCTFontVariationAttribute, (const void **)&var, 1,
                                             &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CTFontDescriptorRef d = CTFontDescriptorCreateCopyWithAttributes(original, add);
    CFRelease(add);
    CFRelease(var);
    return d;
}

CTFontDescriptorRef
CTFontDescriptorCreateCopyWithFeature(CTFontDescriptorRef original, CFNumberRef type, CFNumberRef selector)
{
    if (!original || !type || !selector)
        return original ? (CTFontDescriptorRef)CFRetain(original) : NULL;
    const void *keys[] = {kCTFontFeatureTypeIdentifierKey, kCTFontFeatureSelectorIdentifierKey}, *vals[] = {type, selector};
    CFDictionaryRef setting =
        CFDictionaryCreate(NULL, keys, vals, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFTypeRef old = CFDictionaryGetValue(original->attributes, kCTFontFeatureSettingsAttribute);
    CFMutableArrayRef all = old && CFGetTypeID(old) == CFArrayGetTypeID()
                                ? CFArrayCreateMutableCopy(NULL, 0, (CFArrayRef)old)
                                : CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    CFArrayAppendValue(all, setting);
    CFDictionaryRef add = CFDictionaryCreate(NULL, (const void **)&kCTFontFeatureSettingsAttribute, (const void **)&all, 1,
                                             &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CTFontDescriptorRef d = CTFontDescriptorCreateCopyWithAttributes(original, add);
    CFRelease(add), CFRelease(all), CFRelease(setting);
    return d;
}

CFDictionaryRef
CTFontDescriptorCopyAttributes(CTFontDescriptorRef d)
{
    return d ? (CFDictionaryRef)CFRetain(d->attributes) : NULL;
}

CFTypeRef
CTFontDescriptorCopyAttribute(CTFontDescriptorRef d, CFStringRef attribute)
{
    if (!d || !attribute)
        return NULL;
    CFTypeRef v = CFDictionaryGetValue(d->attributes, attribute);
    if (v)
        return CFRetain(v);
    if (CFEqual(attribute, kCTFontSizeAttribute) || CFEqual(attribute, kCTFontMatrixAttribute))
        return NULL;
    /* from the font it stands for or names, or whose family it does */
    CTFontRef f = d->resolved;
    if (!f) {
        CFStringRef name = (CFStringRef)CFDictionaryGetValue(d->attributes, kCTFontNameAttribute);
        CGFontRef cg = d->font ? (CGFontRef)CFRetain(d->font) : name ? CTFontRegistryCopyGraphicsFont(name) : NULL;
        if (!cg)
            return NULL;
        CFRelease(cg);
        CTFontRef made = CTFontCreateFromDescriptor(d, 0, NULL);
        if (atomic_compare_exchange_strong(&((struct __CTFontDescriptor *)d)->resolved, &f, made))
            f = made;
        else if (made)
            CFRelease(made);
    }
    return f ? CTFontCopyAttribute(f, attribute) : NULL;
}

CFTypeRef
CTFontDescriptorCopyLocalizedAttribute(CTFontDescriptorRef d, CFStringRef attribute, CFStringRef *language)
{
    if (language)
        *language = NULL;
    return CTFontDescriptorCopyAttribute(d, attribute);
}

bool
CTFontDescriptorMatchFontDescriptorsWithProgressHandler(CFArrayRef descriptors, CFSetRef mandatoryAttributes,
                                                        CTFontDescriptorProgressHandler progressBlock)
{
    /* Matching against the fonts on the system (there's nothing to download): on another
       queue, as Apple's is, the handler hears it begin, each descriptor's matches, and the end. */
    if (!descriptors || !progressBlock)
        return false;
    CFArrayRef ds = CFArrayCreateCopy(NULL, descriptors);
    CFSetRef mandatory = mandatoryAttributes ? CFSetCreateCopy(NULL, mandatoryAttributes) : NULL;
    CTFontDescriptorProgressHandler handler = (CTFontDescriptorProgressHandler)Block_copy(progressBlock);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        CFMutableArrayRef all = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
        auto params = [&](CFTypeRef source, CFArrayRef result) {
            CFMutableDictionaryRef d =
                CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
            CFDictionarySetValue(d, kCTFontDescriptorMatchingDescriptors, ds);
            if (source)
                CFDictionarySetValue(d, kCTFontDescriptorMatchingSourceDescriptor, source);
            if (result)
                CFDictionarySetValue(d, kCTFontDescriptorMatchingResult, result);
            return d;
        };
        CFDictionaryRef p = params(NULL, NULL);
        bool go = handler(kCTFontDescriptorMatchingDidBegin, p);
        CFRelease(p);
        for (CFIndex i = 0; go && i < CFArrayGetCount(ds); i++) {
            CTFontDescriptorRef d = (CTFontDescriptorRef)CFArrayGetValueAtIndex(ds, i);
            CFArrayRef m = CTFontDescriptorCreateMatchingFontDescriptors(d, mandatory);
            CFArrayRef found = m ? m : CFArrayCreate(NULL, NULL, 0, &kCFTypeArrayCallBacks);
            CFArrayAppendArray(all, found, CFRangeMake(0, CFArrayGetCount(found)));
            p = params(d, found);
            go = handler(CFArrayGetCount(found) ? kCTFontDescriptorMatchingDidMatch : kCTFontDescriptorMatchingDidFailWithError, p);
            CFRelease(p);
            CFRelease(found);
        }
        p = params(NULL, all);
        handler(kCTFontDescriptorMatchingDidFinish, p);
        CFRelease(p);
        CFRelease(all);
        CFRelease(ds);
        if (mandatory)
            CFRelease(mandatory);
        Block_release(handler);
    });
    return true;
}
