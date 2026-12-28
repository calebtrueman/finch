/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Text Input Sources. Finch's input sources are its keyboard layouts (userland/KeyLayouts), each with
 * its kTISPropertyUnicodeKeyLayoutData as 'uchr' data, which UCKeyTranslate reads (CarbonCore). The
 * window server has the one the session types with, and turns the keys of the keyboard into its
 * characters; without a server it's the user's saved one. Input methods and palettes come when Finch
 * has them.
 *
 * What the user has enabled and selected is in com.apple.HIToolbox, as on macOS
 * (AppleEnabledInputSources, AppleSelectedInputSources, AppleCurrentKeyboardLayoutInputSourceID); the U.S.
 * layout is enabled until they choose.
 */
#include <Carbon/Carbon.h>
#include <pthread.h>
#include "../KeyLayouts/KeyLayouts.h"
#include "../WindowServer/FinchWSProtocol.h"
#include "CarbonEvents_Finch.h"

/* CoreGraphics' (CGWindowServer.cpp) */
extern bool FWSCopyKeyLayout(char identifier[64]);
extern void FWSSetKeyLayout(const char *identifier);

typedef struct {
    uintptr_t isa;
    _Atomic(uint64_t) info;
} CFRuntimeBase;

struct __TISInputSource {
    CFRuntimeBase base;
    const FinchKeyLayout *layout;
    CFDictionaryRef properties;
};

/* CoreFoundation's runtime, as the other Finch frameworks register their CF types. */
typedef struct {
    CFIndex version;
    const char *className;
    void (*init)(CFTypeRef);
    CFTypeRef (*copy)(CFAllocatorRef, CFTypeRef);
    void (*finalize)(CFTypeRef);
    Boolean (*equal)(CFTypeRef, CFTypeRef);
    CFHashCode (*hash)(CFTypeRef);
    CFStringRef (*copyFormattingDesc)(CFTypeRef, CFDictionaryRef);
    CFStringRef (*copyDebugDesc)(CFTypeRef);
    void (*reclaim)(CFTypeRef);
    uint32_t (*refcount)(intptr_t, CFTypeRef);
    uintptr_t requiredAlignment;
} CFRuntimeClass;
extern CFTypeID _CFRuntimeRegisterClass(const CFRuntimeClass *cls);
extern CFTypeRef _CFRuntimeCreateInstance(CFAllocatorRef allocator, CFTypeID typeID, CFIndex extraBytes, unsigned char *category);

static CFStringRef
source_description(CFTypeRef cf)
{
    const struct __TISInputSource *s = cf;
    return CFStringCreateWithFormat(NULL, NULL, CFSTR("<TSMInputSource %p> KB Layout: %@ (id=0)"), cf,
                                    CFDictionaryGetValue(s->properties, kTISPropertyLocalizedName));
}

static const CFRuntimeClass source_class = {0, "TSMInputSource", NULL, NULL, NULL, NULL, NULL, NULL, source_description, NULL, NULL, 0};
static CFTypeID source_type;

static void
register_type(void)
{
    source_type = _CFRuntimeRegisterClass(&source_class);
}

CFTypeID
TISInputSourceGetTypeID(void)
{
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, register_type);
    return source_type;
}

enum { ROOM = 32 };
static TISInputSourceRef sources[ROOM]; /* by the layouts' order, NULL past the last */

static void
make_sources(void)
{
    const FinchKeyLayout *l;
    for (int i = 0; i < ROOM - 1 && (l = FinchKeyLayoutAt(i)); i++) {
        struct __TISInputSource *s = (struct __TISInputSource *)_CFRuntimeCreateInstance(
            NULL, TISInputSourceGetTypeID(), sizeof(struct __TISInputSource) - sizeof(CFRuntimeBase), NULL);
        CFMutableDictionaryRef p = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        CFDictionarySetValue(p, kTISPropertyInputSourceCategory, kTISCategoryKeyboardInputSource);
        CFDictionarySetValue(p, kTISPropertyInputSourceType, kTISTypeKeyboardLayout);
        CFDictionarySetValue(p, kTISPropertyInputSourceIsASCIICapable, kCFBooleanTrue);
        CFDictionarySetValue(p, kTISPropertyInputSourceIsEnableCapable, kCFBooleanTrue);
        CFDictionarySetValue(p, kTISPropertyInputSourceIsSelectCapable, kCFBooleanTrue);
        CFStringRef identifier = CFStringCreateWithCString(NULL, l->identifier, kCFStringEncodingUTF8);
        CFStringRef name = CFStringCreateWithCString(NULL, l->name, kCFStringEncodingUTF8);
        CFStringRef language = CFStringCreateWithCString(NULL, l->language, kCFStringEncodingUTF8);
        CFArrayRef languages = CFArrayCreate(NULL, (const void **)&language, 1, &kCFTypeArrayCallBacks);
        CFDataRef data = FinchCopyKeyLayoutData(l);
        CFDictionarySetValue(p, kTISPropertyInputSourceID, identifier);
        CFDictionarySetValue(p, kTISPropertyBundleID, CFSTR("com.apple.keyboardlayout.all"));
        CFDictionarySetValue(p, kTISPropertyLocalizedName, name);
        CFDictionarySetValue(p, kTISPropertyInputSourceLanguages, languages);
        CFDictionarySetValue(p, kTISPropertyUnicodeKeyLayoutData, data);
        CFRelease(identifier);
        CFRelease(name);
        CFRelease(language);
        CFRelease(languages);
        CFRelease(data);
        s->layout = l;
        s->properties = p;
        sources[i] = s;
    }
}

static TISInputSourceRef
source_at(int i)
{
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, make_sources);
    return i < ROOM ? sources[i] : NULL;
}

#pragma mark - What the user has

#define PREFS CFSTR("com.apple.HIToolbox")
#define CURRENT CFSTR("AppleCurrentKeyboardLayoutInputSourceID")
#define ENABLED CFSTR("AppleEnabledInputSources")
#define SELECTED CFSTR("AppleSelectedInputSources")

/* An entry of the lists of sources. A layout goes by the name that its identifier is made of: U.S., Spanish - ISO. */
static CFStringRef
copy_entry_name(TISInputSourceRef s)
{
    const char *end = strrchr(s->layout->identifier, '.') + 1;
    if (!strcmp(end, "US"))
        return CFSTR("U.S.");
    CFMutableStringRef name = CFStringCreateMutable(NULL, 0);
    CFStringAppendCString(name, end, kCFStringEncodingUTF8);
    CFStringFindAndReplace(name, CFSTR("-"), CFSTR(" - "), CFRangeMake(0, CFStringGetLength(name)), 0);
    return name;
}

static CFDictionaryRef
entry_for(TISInputSourceRef s)
{
    CFStringRef name = copy_entry_name(s);
    const void *k[] = {CFSTR("InputSourceKind"), CFSTR("KeyboardLayout Name")};
    const void *v[] = {CFSTR("Keyboard Layout"), name};
    CFDictionaryRef entry = CFDictionaryCreate(NULL, k, v, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFRelease(name);
    return entry;
}

static Boolean
entry_is(CFTypeRef entry, TISInputSourceRef s)
{
    CFTypeRef has = CFGetTypeID(entry) == CFDictionaryGetTypeID() ? CFDictionaryGetValue(entry, CFSTR("KeyboardLayout Name")) : NULL;
    CFStringRef name = copy_entry_name(s);
    Boolean is = has && CFEqual(has, name);
    CFRelease(name);
    return is;
}

static CFArrayRef
copy_list(CFStringRef key)
{
    CFTypeRef v = CFPreferencesCopyAppValue(key, PREFS);
    if (v && CFGetTypeID(v) != CFArrayGetTypeID()) {
        CFRelease(v);
        v = NULL;
    }
    return v;
}

static const FinchKeyLayout *
saved_layout(void)
{
    char identifier[64] = "";
    CFTypeRef v = CFPreferencesCopyAppValue(CURRENT, PREFS);
    if (v && CFGetTypeID(v) == CFStringGetTypeID())
        CFStringGetCString(v, identifier, sizeof identifier, kCFStringEncodingUTF8);
    if (v)
        CFRelease(v);
    return FinchKeyLayoutNamed(identifier);
}

const FinchKeyLayout *
FinchCurrentKeyLayout(void)
{
    char identifier[64];
    const FinchKeyLayout *l = FWSCopyKeyLayout(identifier) ? FinchKeyLayoutNamed(identifier) : saved_layout();
    return l ?: FinchKeyLayoutAt(0);
}

static TISInputSourceRef
current(void)
{
    const FinchKeyLayout *l = FinchCurrentKeyLayout();
    for (int i = 0; source_at(i); i++)
        if (source_at(i)->layout == l)
            return source_at(i);
    return source_at(0);
}

static Boolean
is_enabled(TISInputSourceRef s)
{
    CFArrayRef list = copy_list(ENABLED);
    Boolean found = false, any = false;
    for (CFIndex i = 0; list && i < CFArrayGetCount(list); i++)
        for (int k = 0; source_at(k); k++)
            if (entry_is(CFArrayGetValueAtIndex(list, i), source_at(k))) {
                any = true;
                found = found || source_at(k) == s;
            }
    if (list)
        CFRelease(list);
    return found || (!any && s == source_at(0)) || s == current();
}

/* (from the session on the system's window server: a test's, with one of its own, is nobody else's) */
static void
tell(CFStringRef what)
{
    if (getenv(FWS_SOCKET_ENV))
        return;
    CFNotificationCenterPostNotification(CFNotificationCenterGetDistributedCenter(), what, NULL, NULL, true);
}

/* The list of enabled sources, with one added or left out; what it has that isn't Finch's stays. */
static void
save_enabled(TISInputSourceRef changed, Boolean on)
{
    CFMutableArrayRef list = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    CFArrayRef old = copy_list(ENABLED);
    for (CFIndex i = 0; old && i < CFArrayGetCount(old); i++) {
        CFTypeRef e = CFArrayGetValueAtIndex(old, i);
        Boolean known = false;
        for (int k = 0; source_at(k); k++)
            known = known || entry_is(e, source_at(k));
        if (!known)
            CFArrayAppendValue(list, e);
    }
    for (int k = 0; source_at(k); k++)
        if (source_at(k) == changed ? on : is_enabled(source_at(k))) {
            CFDictionaryRef e = entry_for(source_at(k));
            CFArrayAppendValue(list, e);
            CFRelease(e);
        }
    CFPreferencesSetAppValue(ENABLED, list, PREFS);
    CFPreferencesAppSynchronize(PREFS);
    CFRelease(list);
    if (old)
        CFRelease(old);
}

#pragma mark - The calls

static Boolean
is_source(TISInputSourceRef s)
{
    for (int i = 0; s && source_at(i); i++)
        if (source_at(i) == s)
            return true;
    return false;
}

void *
TISGetInputSourceProperty(TISInputSourceRef inputSource, CFStringRef propertyKey)
{
    if (!inputSource || !propertyKey)
        return NULL;
    if (CFEqual(propertyKey, kTISPropertyInputSourceIsSelected))
        return (void *)(inputSource == current() ? kCFBooleanTrue : kCFBooleanFalse);
    if (CFEqual(propertyKey, kTISPropertyInputSourceIsEnabled))
        return (void *)(is_enabled(inputSource) ? kCFBooleanTrue : kCFBooleanFalse);
    return (void *)CFDictionaryGetValue(inputSource->properties, propertyKey);
}

static TISInputSourceRef copy_current(void) { return (TISInputSourceRef)CFRetain(current()); }

TISInputSourceRef TISCopyCurrentKeyboardInputSource(void) { return copy_current(); }
TISInputSourceRef TISCopyCurrentKeyboardLayoutInputSource(void) { return copy_current(); }
TISInputSourceRef TISCopyCurrentASCIICapableKeyboardInputSource(void) { return copy_current(); }
TISInputSourceRef TISCopyCurrentASCIICapableKeyboardLayoutInputSource(void) { return copy_current(); }
TISInputSourceRef TISCopyInputMethodKeyboardLayoutOverride(void) { return NULL; }

/* One of the enabled sources, the current one if it will do. */
TISInputSourceRef
TISCopyInputSourceForLanguage(CFStringRef language)
{
    TISInputSourceRef found = NULL, now = current();
    for (int i = -1; language && !found && (i < 0 || source_at(i)); i++) {
        TISInputSourceRef s = i < 0 ? now : source_at(i);
        CFStringRef own = CFArrayGetValueAtIndex(CFDictionaryGetValue(s->properties, kTISPropertyInputSourceLanguages), 0);
        if (CFStringHasPrefix(language, own) && (i < 0 || is_enabled(s)))
            found = s;
    }
    return found ? (TISInputSourceRef)CFRetain(found) : NULL;
}

/* The sources whose properties match those given; NULL: none does. */
CFArrayRef
TISCreateInputSourceList(CFDictionaryRef properties, Boolean includeAllInstalled)
{
    CFIndex n = properties ? CFDictionaryGetCount(properties) : 0;
    const void **keys = calloc((size_t)n + 1, sizeof(void *)), **values = calloc((size_t)n + 1, sizeof(void *));
    if (n)
        CFDictionaryGetKeysAndValues(properties, keys, values);
    CFMutableArrayRef list = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    for (int k = 0; source_at(k); k++) {
        Boolean match = includeAllInstalled || is_enabled(source_at(k));
        for (CFIndex i = 0; match && i < n; i++) {
            CFTypeRef have = TISGetInputSourceProperty(source_at(k), keys[i]);
            match = have && CFEqual(have, values[i]);
        }
        if (match)
            CFArrayAppendValue(list, source_at(k));
    }
    free(keys);
    free(values);
    if (CFArrayGetCount(list))
        return list;
    CFRelease(list);
    return NULL;
}

CFArrayRef TISCreateASCIICapableInputSourceList(void) { return TISCreateInputSourceList(NULL, false); }

OSStatus
TISSelectInputSource(TISInputSourceRef inputSource)
{
    if (!is_source(inputSource) || !is_enabled(inputSource))
        return paramErr;
    if (inputSource == current() && saved_layout() == inputSource->layout)
        return noErr;
    CFDictionaryRef e = entry_for(inputSource);
    CFArrayRef list = CFArrayCreate(NULL, (const void **)&e, 1, &kCFTypeArrayCallBacks);
    save_enabled(inputSource, true); /* (the one before stays enabled) */
    CFPreferencesSetAppValue(CURRENT, CFDictionaryGetValue(inputSource->properties, kTISPropertyInputSourceID), PREFS);
    CFPreferencesSetAppValue(SELECTED, list, PREFS);
    CFPreferencesAppSynchronize(PREFS);
    CFRelease(list);
    CFRelease(e);
    FWSSetKeyLayout(inputSource->layout->identifier);
    tell(kTISNotifySelectedKeyboardInputSourceChanged);
    return noErr;
}

/* (a keyboard layout goes when another is selected) */
OSStatus TISDeselectInputSource(TISInputSourceRef inputSource) { return paramErr; }

OSStatus
TISEnableInputSource(TISInputSourceRef inputSource)
{
    if (!is_source(inputSource))
        return paramErr;
    if (!is_enabled(inputSource)) {
        save_enabled(inputSource, true);
        tell(kTISNotifyEnabledKeyboardInputSourcesChanged);
    }
    return noErr;
}

OSStatus
TISDisableInputSource(TISInputSourceRef inputSource)
{
    if (!is_source(inputSource))
        return paramErr;
    if (!is_enabled(inputSource))
        return noErr;
    /* one is always left, and if it's the current one that goes, another takes over */
    TISInputSourceRef other = NULL;
    for (int i = 0; source_at(i) && !other; i++)
        if (source_at(i) != inputSource && is_enabled(source_at(i)))
            other = source_at(i);
    if (!other)
        return paramErr;
    if (inputSource == current())
        TISSelectInputSource(other);
    save_enabled(inputSource, false);
    tell(kTISNotifyEnabledKeyboardInputSourcesChanged);
    return noErr;
}

OSStatus TISSetInputMethodKeyboardLayoutOverride(TISInputSourceRef keyboardLayout) { return noErr; }
OSStatus TISRegisterInputSource(CFURLRef location) { return paramErr; }

/* The keyboard type (LowMem): an ANSI keyboard. */
UInt8 LMGetKbdType(void) { return 40; }
UInt8 LMGetKbdLast(void) { return 40; }
UInt32 KBGetLayoutType(SInt16 iKeyboardType) { return kKeyboardANSI; }
