/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * More of the private CoreGraphics calls apps make (signatures read from Apple's binaries
 * and from how apps call them): window-server regions, connections, displays, window
 * shapes and the session; shadow styles; colour spaces by ID, their type and profile
 * description; aligned row bytes; continuous rounded rects; and a few context and PDF
 * getters. The window server keeps no per-window shapes or transforms yet, so those
 * calls succeed and are kept nowhere.
 */
#include "CGInternal.h"
#include "CGContextInternal.h"
#include "CGColorSpaceInternal.h"
#include <cmath>
#include <dlfcn.h>
#include <dispatch/dispatch.h>
#include <pwd.h>
#include <unistd.h>
#include <vector>

#define CG_EXTERN_C extern "C" __attribute__((visibility("default")))

typedef int CGSConnectionID;
typedef uint32_t CGSWindowID;

/* A region: a union of rectangles. */
struct CGSRegion {
    std::vector<CGRect> rects;
};
typedef CGSRegion *CGSRegionRef;

typedef void (*CGSConnectionNotifyProc)(int type, void *data, uint32_t length, void *userInfo);

extern "C" {
CGError CGSNewRegionWithRect(const CGRect *rect, CGSRegionRef *out);
CGError CGSUnionRegion(CGSRegionRef a, CGSRegionRef b, CGSRegionRef *out);
CGError CGSOffsetRegion(CGSRegionRef r, float dx, float dy, CGSRegionRef *out);
CGError CGSGetRegionBounds(CGSRegionRef r, CGRect *out);
CGError CGSReleaseRegion(CGSRegionRef r);
CGError CGSRegionRelease(CGSRegionRef r);
CGError CGSNewConnection(void *attributes, CGSConnectionID *out);
CGError CGSReleaseConnection(CGSConnectionID cid);
CGError CGSSetConnectionProperty(CGSConnectionID cid, CGSConnectionID target, CFStringRef key, CFTypeRef value);
CGError CGSCopyConnectionProperty(CGSConnectionID cid, CGSConnectionID target, CFStringRef key, CFTypeRef *value);
CGError CGSPackagesEnableConnectionOcclusionNotifications(CGSConnectionID cid, bool enable, bool *visible);
CGError CGSPackagesEnableConnectionWindowModificationNotifications(CGSConnectionID cid, bool enable, bool *idle);
CGError CGSRegisterConnectionNotifyProc(CGSConnectionID cid, CGSConnectionNotifyProc proc, int type, void *userInfo);
CGError CGSGetOnlineDisplayList(uint32_t max, CGDirectDisplayID *displays, uint32_t *count);
CGDirectDisplayID CGSMainDisplayID(void);
CGError CGSGetCurrentDisplayMode(CGDirectDisplayID display, int *mode);
int CGSDisplayStatusQuery(CGDirectDisplayID display, int query);
CGError CGSSetWindowAlpha(CGSConnectionID cid, CGSWindowID wid, float alpha);
CGError CGSSetWindowTransform(CGSConnectionID cid, CGSWindowID wid, CGAffineTransform t);
CGError CGSSetWindowTransformAtPlacement(CGSConnectionID cid, CGSWindowID wid, CGAffineTransform t, CGPoint placement);
CGError CGSGetWindowTransformAtPlacement(CGSConnectionID cid, CGSWindowID wid, CGPoint placement, CGAffineTransform *t);
CGError CGSCopySpecifiedWindowShape(CGSConnectionID cid, CGSWindowID wid, int kind, CGSRegionRef *out);
CGError CGSGetOnScreenWindowCount(CGSConnectionID cid, CGSConnectionID owner, int *count);
CGError CGSGetOnScreenWindowList(CGSConnectionID cid, CGSConnectionID owner, int capacity, CGSWindowID *list, int *count);
CGPoint CGSCurrentInputPointerPosition(void);
CGError CGSSetWindowCaptureExcludeShape(CGSConnectionID cid, CGSWindowID wid, CGSRegionRef region);
CFDictionaryRef CGSSessionCopyCurrentSessionProperties(void);
CFArrayRef CGSSessionCopyAllSessionProperties(void);
bool CGSEventIsAppUnresponsive(CGSConnectionID cid, const void *psn);
CGError CGSGetNumberOfDisplayModes(CGDirectDisplayID display, int *count);
CGError CGSGetDisplayModeDescriptionsOfLength(CGDirectDisplayID display, void *modes, int *count, int length);
CFDictionaryRef CGSCopyDisplayInfoDictionary(CGDirectDisplayID display);
CGError CGSCopyDisplayUUID(CGDirectDisplayID display, CFUUIDRef *uuid);
double CGSSecondsSinceLastInputEvent(int type);
uint32_t CGSInputModifierKeyState(int which);
int CGSServerOperationState(void);
CGError CGSDisableUpdateToken(CGSConnectionID cid, int *token);
CGError CGSReenableUpdateToken(CGSConnectionID cid, int *token);
bool CGFloatIsValid(CGFloat v);
CGColorSpaceRef CGColorSpaceCreateWithID(int ident);
int CGColorSpaceGetType(CGColorSpaceRef space);
CFStringRef CGColorSpaceCopyICCProfileDescription(CGColorSpaceRef space);
void *CGDirectDisplayCopyCurrentMetalDevice(CGDirectDisplayID display);
size_t CGBitmapGetAlignedBytesPerRow(size_t bytesPerRow);
size_t CGContextGetLineDashCount(CGContextRef c);
void CGContextGetLineDashPattern(CGContextRef c, CGFloat *phase, CGFloat *lengths, size_t count);
void CGContextSetCTM(CGContextRef c, CGAffineTransform t);
void CGContextSetFontSmoothingBackgroundColor(CGContextRef c, CGColorRef color);
bool CGFontRenderingGetFontSmoothingDisabled(void);
CGContextRef CGWindowContextCreate(CGSConnectionID cid, CGSWindowID wid, CFDictionaryRef options);
CGImageRef CGWindowContextCreateImage(CGContextRef c);
void *CGFontGetParserFont(CGFontRef font);
CFArrayRef CGPDFDocumentCopyOutputIntents(CGPDFDocumentRef document);
CGPDFDictionaryRef CGPDFDocumentGetDestination(CGPDFDocumentRef document, const char *name);
}

/* --- regions --- */

CGError
CGSNewRegionWithRect(const CGRect *rect, CGSRegionRef *out)
{
    if (!out)
        return kCGErrorIllegalArgument;
    *out = new CGSRegion;
    if (rect && !CGRectIsEmpty(*rect))
        (*out)->rects.push_back(CGRectStandardize(*rect));
    return kCGErrorSuccess;
}

CGError
CGSUnionRegion(CGSRegionRef a, CGSRegionRef b, CGSRegionRef *out)
{
    if (!out)
        return kCGErrorIllegalArgument;
    *out = new CGSRegion;
    if (a)
        (*out)->rects = a->rects;
    if (b)
        (*out)->rects.insert((*out)->rects.end(), b->rects.begin(), b->rects.end());
    return kCGErrorSuccess;
}

CGError
CGSOffsetRegion(CGSRegionRef r, float dx, float dy, CGSRegionRef *out)
{
    if (!out)
        return kCGErrorIllegalArgument;
    *out = new CGSRegion;
    if (r)
        for (CGRect rect : r->rects)
            (*out)->rects.push_back(CGRectOffset(rect, dx, dy));
    return kCGErrorSuccess;
}

CGError
CGSGetRegionBounds(CGSRegionRef r, CGRect *out)
{
    if (!out)
        return kCGErrorIllegalArgument;
    CGRect bounds = CGRectNull;
    if (r)
        for (CGRect rect : r->rects)
            bounds = CGRectUnion(bounds, rect);
    *out = CGRectIsNull(bounds) ? CGRectZero : bounds;
    return kCGErrorSuccess;
}

CGError
CGSReleaseRegion(CGSRegionRef r)
{
    delete r;
    return kCGErrorSuccess;
}

CGError
CGSRegionRelease(CGSRegionRef r)
{
    return CGSReleaseRegion(r);
}

/* A region's rectangles, one by one: top to bottom in bands, none over another, those of a band that
   meet joined and bands alike joined. */
struct CGSRegionEnumeratorObject {
    std::vector<CGRect> rects;
    size_t next;
};

CG_EXTERN_C CGSRegionEnumeratorObject *
CGSRegionEnumerator(CGSRegionRef r)
{
    CGSRegionEnumeratorObject *e = new CGSRegionEnumeratorObject{{}, 0};
    std::vector<CGFloat> edges;
    if (r)
        for (const CGRect &rect : r->rects)
            edges.push_back(CGRectGetMinY(rect)), edges.push_back(CGRectGetMaxY(rect));
    std::sort(edges.begin(), edges.end());
    edges.erase(std::unique(edges.begin(), edges.end()), edges.end());
    std::vector<std::pair<CGFloat, CGFloat>> above;
    size_t above_start = 0;
    for (size_t i = 0; i + 1 < edges.size(); i++) {
        std::vector<std::pair<CGFloat, CGFloat>> spans, joined;
        for (const CGRect &rect : r->rects)
            if (CGRectGetMinY(rect) <= edges[i] && CGRectGetMaxY(rect) >= edges[i + 1])
                spans.push_back({CGRectGetMinX(rect), CGRectGetMaxX(rect)});
        std::sort(spans.begin(), spans.end());
        for (auto &span : spans) {
            if (!joined.empty() && span.first <= joined.back().second)
                joined.back().second = std::max(joined.back().second, span.second);
            else
                joined.push_back(span);
        }
        CGFloat height = edges[i + 1] - edges[i];
        if (!joined.empty() && joined == above) {
            for (size_t k = above_start; k < e->rects.size(); k++)
                e->rects[k].size.height += height;
            continue;
        }
        above_start = e->rects.size();
        for (auto &span : joined)
            e->rects.push_back(CGRectMake(span.first, edges[i], span.second - span.first, height));
        above = joined;
    }
    return e;
}

CG_EXTERN_C CGRect *
CGSNextRect(CGSRegionEnumeratorObject *e)
{
    return e && e->next < e->rects.size() ? &e->rects[e->next++] : NULL;
}

CG_EXTERN_C CGError
CGSReleaseRegionEnumerator(CGSRegionEnumeratorObject *e)
{
    delete e;
    return kCGErrorSuccess;
}

/* --- connections (one per process, as CGSMainConnectionID says) --- */

CGError
CGSNewConnection(void *attributes, CGSConnectionID *out)
{
    if (!out)
        return kCGErrorIllegalArgument;
    *out = (CGSConnectionID)getpid();
    return kCGErrorSuccess;
}

CGError CGSReleaseConnection(CGSConnectionID cid) { return kCGErrorSuccess; }

/* A connection's properties. They are kept in the process that sets them: the window server acts on none yet. */
static dispatch_queue_t
properties_queue(void)
{
    static dispatch_queue_t q = dispatch_queue_create("finch.cgs-connection-properties", DISPATCH_QUEUE_SERIAL);
    return q;
}

static CFMutableDictionaryRef
connection_properties(void)
{
    static CFMutableDictionaryRef d = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    return d;
}

CGError
CGSSetConnectionProperty(CGSConnectionID cid, CGSConnectionID target, CFStringRef key, CFTypeRef value)
{
    if (key && cid == target)
        dispatch_sync(properties_queue(), ^{
            if (value)
                CFDictionarySetValue(connection_properties(), key, value);
            else
                CFDictionaryRemoveValue(connection_properties(), key);
        });
    return kCGErrorSuccess;
}

/* (a property that isn't set is no error: its value is NULL) */
CGError
CGSCopyConnectionProperty(CGSConnectionID cid, CGSConnectionID target, CFStringRef key, CFTypeRef *value)
{
    if (!value || !key)
        return kCGErrorIllegalArgument;
    __block CFTypeRef found = NULL;
    if (cid == target)
        dispatch_sync(properties_queue(), ^{
            found = CFDictionaryGetValue(connection_properties(), key);
            if (found)
                CFRetain(found);
        });
    *value = found;
    return kCGErrorSuccess;
}

/* The window server doesn't tell connections when their windows are covered, or stop changing. */
CGError CGSPackagesEnableConnectionOcclusionNotifications(CGSConnectionID cid, bool enable, bool *visible) { return kCGErrorNotImplemented; }
CGError CGSPackagesEnableConnectionWindowModificationNotifications(CGSConnectionID cid, bool enable, bool *idle) { return kCGErrorNotImplemented; }

/* (the window server doesn't send connection notifications yet; the procedure is kept nowhere) */
CGError
CGSRegisterConnectionNotifyProc(CGSConnectionID cid, CGSConnectionNotifyProc proc, int type, void *userInfo)
{
    return kCGErrorSuccess;
}

/* --- displays --- */

CGError
CGSGetOnlineDisplayList(uint32_t max, CGDirectDisplayID *displays, uint32_t *count)
{
    return CGGetOnlineDisplayList(max, displays, count);
}

CGDirectDisplayID CGSMainDisplayID(void) { return CGMainDisplayID(); }

CGError
CGSGetCurrentDisplayMode(CGDirectDisplayID display, int *mode)
{
    if (mode)
        *mode = 0;
    return kCGErrorSuccess;
}

/* A display's answer to a status query (numbers as Apple's: 0 online, 2 active, 3 main,
   4 and 5 built in, 16 to 18 and 30 always 1, 24 its dots per inch at 72 a point); -1
   for a display that isn't there or a query past the last. */
int
CGSDisplayStatusQuery(CGDirectDisplayID display, int query)
{
    if (display != CGMainDisplayID() || query < 0 || query > 30)
        return -1;
    switch (query) {
    case 0:
    case 2:
    case 3:
    case 4:
    case 5:
    case 16:
    case 17:
    case 18:
    case 22:
    case 30:
        return 1;
    case 24: {
        size_t points = CGDisplayPixelsWide(display);
        CGDisplayModeRef mode = CGDisplayCopyDisplayMode(display);
        size_t pixels = mode ? CGDisplayModeGetPixelWidth(mode) : points;
        CGDisplayModeRelease(mode);
        return points ? (int)(72 * pixels / points) : 72;
    }
    }
    return 0;
}

void *CGDirectDisplayCopyCurrentMetalDevice(CGDirectDisplayID display) { return NULL; }

/* --- windows --- */

CGError CGSSetWindowAlpha(CGSConnectionID cid, CGSWindowID wid, float alpha) { return kCGErrorSuccess; }
CGError CGSSetWindowTransform(CGSConnectionID cid, CGSWindowID wid, CGAffineTransform t) { return kCGErrorSuccess; }

CGError
CGSSetWindowTransformAtPlacement(CGSConnectionID cid, CGSWindowID wid, CGAffineTransform t, CGPoint placement)
{
    return kCGErrorSuccess;
}

CGError
CGSGetWindowTransformAtPlacement(CGSConnectionID cid, CGSWindowID wid, CGPoint placement, CGAffineTransform *t)
{
    if (t)
        *t = CGAffineTransformIdentity;
    return kCGErrorSuccess;
}

/* (a window's shape: its frame, as the window list has it) */
CGError
CGSCopySpecifiedWindowShape(CGSConnectionID cid, CGSWindowID wid, int kind, CGSRegionRef *out)
{
    CGRect frame = CGRectZero;
    CFArrayRef info = CGWindowListCopyWindowInfo(kCGWindowListOptionIncludingWindow, wid);
    if (info && CFArrayGetCount(info)) {
        CFDictionaryRef w = (CFDictionaryRef)CFArrayGetValueAtIndex(info, 0);
        CFDictionaryRef bounds = (CFDictionaryRef)CFDictionaryGetValue(w, kCGWindowBounds);
        if (bounds)
            CGRectMakeWithDictionaryRepresentation(bounds, &frame);
    }
    if (info)
        CFRelease(info);
    return CGSNewRegionWithRect(&frame, out);
}

/* The on-screen windows, front to back, of every connection (owner 0) or of one (this
   process's: Finch's connection IDs are process IDs), as the window list has them. */
static CFArrayRef
onscreen_windows(CGSConnectionID owner)
{
    CFArrayRef info = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID);
    CFMutableArrayRef ids = CFArrayCreateMutable(kCFAllocatorDefault, 0, NULL);
    for (CFIndex i = 0; info && i < CFArrayGetCount(info); i++) {
        CFDictionaryRef w = (CFDictionaryRef)CFArrayGetValueAtIndex(info, i);
        int number = 0, pid = 0;
        CFNumberRef n = (CFNumberRef)CFDictionaryGetValue(w, kCGWindowNumber);
        CFNumberRef p = (CFNumberRef)CFDictionaryGetValue(w, kCGWindowOwnerPID);
        if (!n || !CFNumberGetValue(n, kCFNumberIntType, &number))
            continue;
        if (p)
            CFNumberGetValue(p, kCFNumberIntType, &pid);
        if (owner == 0 || owner == pid)
            CFArrayAppendValue(ids, (const void *)(uintptr_t)number);
    }
    if (info)
        CFRelease(info);
    return ids;
}

CGError
CGSGetOnScreenWindowCount(CGSConnectionID cid, CGSConnectionID owner, int *count)
{
    CFArrayRef ids = onscreen_windows(owner);
    if (count)
        *count = (int)CFArrayGetCount(ids);
    CFRelease(ids);
    return kCGErrorSuccess;
}

CGError
CGSGetOnScreenWindowList(CGSConnectionID cid, CGSConnectionID owner, int capacity, CGSWindowID *list, int *count)
{
    CFArrayRef ids = onscreen_windows(owner);
    int n = 0;
    for (CFIndex i = 0; list && i < CFArrayGetCount(ids) && n < capacity; i++)
        list[n++] = (CGSWindowID)(uintptr_t)CFArrayGetValueAtIndex(ids, i);
    if (count)
        *count = n;
    CFRelease(ids);
    return kCGErrorSuccess;
}

CGError CGSSetWindowCaptureExcludeShape(CGSConnectionID cid, CGSWindowID wid, CGSRegionRef region) { return kCGErrorSuccess; }

/* --- the session --- */

CFDictionaryRef
CGSSessionCopyCurrentSessionProperties(void)
{
    return CGSessionCopyCurrentDictionary();
}

extern "C" __attribute__((visibility("default"))) const CFStringRef kCGSSessionUserNameKey = CFSTR("kCGSSessionUserNameKey");
extern "C" __attribute__((visibility("default"))) const CFStringRef kCGSSessionLongUserNameKey = CFSTR("kCGSessionLongUserNameKey");

/* Every session: Finch has the one at the console, with the user's long name too. */
CFArrayRef
CGSSessionCopyAllSessionProperties(void)
{
    CFDictionaryRef cur = CGSessionCopyCurrentDictionary();
    CFMutableDictionaryRef d = CFDictionaryCreateMutableCopy(NULL, 0, cur);
    CFRelease(cur);
    struct passwd *pw = getpwuid(getuid());
    if (pw && pw->pw_name) {
        CFStringRef name = CFStringCreateWithCString(NULL, pw->pw_name, kCFStringEncodingUTF8);
        CFDictionarySetValue(d, kCGSSessionUserNameKey, name);
        CFRelease(name);
        const char *gecos = pw->pw_gecos && *pw->pw_gecos ? pw->pw_gecos : pw->pw_name;
        CFStringRef longName = CFStringCreateWithCString(NULL, gecos, kCFStringEncodingUTF8);
        CFDictionarySetValue(d, kCGSSessionLongUserNameKey, longName);
        CFRelease(longName);
    }
    const void *v[] = {d};
    CFArrayRef a = CFArrayCreate(NULL, v, 1, &kCFTypeArrayCallBacks);
    CFRelease(d);
    return a;
}

/* (no app is ever flagged as not responding: the window server doesn't watch for it yet) */
bool
CGSEventIsAppUnresponsive(CGSConnectionID cid, const void *psn)
{
    return false;
}

/* --- display modes, as Apple's 212-byte descriptions: Finch's display has one mode --- */

extern "C" __attribute__((visibility("default"))) const CFStringRef kCGDisplayProductNameKey = CFSTR("DisplayProductName");

CGError
CGSGetNumberOfDisplayModes(CGDirectDisplayID display, int *count)
{
    if (count)
        *count = display == CGMainDisplayID() ? 1 : 0;
    return display == CGMainDisplayID() ? kCGErrorSuccess : kCGErrorIllegalArgument;
}

CGError
CGSGetDisplayModeDescriptionsOfLength(CGDirectDisplayID display, void *modes, int *count, int length)
{
    if (display != CGMainDisplayID() || !modes || !count || *count < 1 || length < 212)
        return kCGErrorIllegalArgument;
    CGDisplayModeRef m = CGDisplayCopyDisplayMode(display);
    uint8_t *d = (uint8_t *)modes;
    memset(d, 0, (size_t)length);
    uint32_t w = m ? (uint32_t)CGDisplayModeGetWidth(m) : 0, h = m ? (uint32_t)CGDisplayModeGetHeight(m) : 0;
    uint32_t pw = m ? (uint32_t)CGDisplayModeGetPixelWidth(m) : w, ph = m ? (uint32_t)CGDisplayModeGetPixelHeight(m) : h;
    uint32_t hz = m ? (uint32_t)lround(CGDisplayModeGetRefreshRate(m)) : 60;
    float scale = w ? (float)pw / (float)w : 1;
    CGDisplayModeRelease(m);
    uint32_t f[] = {0, 1, w, h, 8, w * 4, 32, 8, 3, hz ? hz : 60, (uint32_t)lround(72 * scale), (uint32_t)lround(72 * scale)};
    memcpy(d, f, sizeof f);
    memcpy(d + 48, "--------RRRRRRRRGGGGGGGGBBBBBBBB", 32);
    uint32_t tail[] = {1, 212, 0, 3, 0, pw, ph};
    memcpy(d + 180, tail, sizeof tail);
    memcpy(d + 208, &scale, sizeof scale);
    *count = 1;
    return kCGErrorSuccess;
}

/* (a display's UUID is ColorSync's, which builds it from the display ID) */
static CFUUIDRef
display_uuid(CGDirectDisplayID display)
{
    static CFUUIDRef (*make)(uint32_t);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *h = dlopen("/System/Library/Frameworks/ColorSync.framework/ColorSync", RTLD_LAZY | RTLD_LOCAL);
        make = h ? (CFUUIDRef(*)(uint32_t))dlsym(h, "CGDisplayCreateUUIDFromDisplayID") : NULL;
    });
    return make ? make(display) : NULL;
}

CGError
CGSCopyDisplayUUID(CGDirectDisplayID display, CFUUIDRef *uuid)
{
    if (!uuid)
        return kCGErrorIllegalArgument;
    *uuid = display == CGMainDisplayID() ? display_uuid(display) : NULL;
    return *uuid ? kCGErrorSuccess : kCGErrorIllegalArgument;
}

/* What the window server knows of a display, under Apple's keys. */
CFDictionaryRef
CGSCopyDisplayInfoDictionary(CGDirectDisplayID display)
{
    if (display != CGMainDisplayID())
        return NULL;
    CFMutableDictionaryRef d = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    auto num = [&](CFStringRef k, int64_t v) {
        CFNumberRef n = CFNumberCreate(NULL, kCFNumberSInt64Type, &v);
        CFDictionarySetValue(d, k, n);
        CFRelease(n);
    };
    CGDisplayModeRef m = CGDisplayCopyDisplayMode(display);
    num(CFSTR("kCGDisplayID"), display);
    num(CFSTR("kCGDisplayPixelWidth"), m ? (int64_t)CGDisplayModeGetPixelWidth(m) : 0);
    num(CFSTR("kCGDisplayPixelHeight"), m ? (int64_t)CGDisplayModeGetPixelHeight(m) : 0);
    CGDisplayModeRelease(m);
    num(CFSTR("DisplayVendorID"), CGDisplayVendorNumber(display));
    num(CFSTR("DisplayProductID"), CGDisplayModelNumber(display));
    num(CFSTR("DisplaySerialNumber"), CGDisplaySerialNumber(display));
    CGSize mm = CGDisplayScreenSize(display);
    num(CFSTR("DisplayHorizontalImageSize"), lround(mm.width));
    num(CFSTR("DisplayVerticalImageSize"), lround(mm.height));
    const void *nk[] = {CFSTR("en_US")}, *nv[] = {CFSTR("Display")};
    CFDictionaryRef names = CFDictionaryCreate(NULL, nk, nv, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(d, kCGDisplayProductNameKey, names);
    CFRelease(names);
    CFUUIDRef u = display_uuid(display);
    if (u) {
        CFStringRef us = CFUUIDCreateString(NULL, u);
        CFDictionarySetValue(d, CFSTR("kCGDisplayUUID"), us);
        CFRelease(us);
        CFRelease(u);
    }
    CFDictionarySetValue(d, CFSTR("kCGDisplayIsVirtualDevice"), kCFBooleanFalse);
    CFDictionarySetValue(d, CFSTR("kCGDisplaySupportsRotation"), kCFBooleanFalse);
    return d;
}

double
CGSSecondsSinceLastInputEvent(int type)
{
    return CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateHIDSystemState, type < 0 ? kCGAnyInputEventType : (CGEventType)type);
}

uint32_t
CGSInputModifierKeyState(int which)
{
    return (uint32_t)CGEventSourceFlagsState(kCGEventSourceStateHIDSystemState) & 0xffff0000;
}

int CGSServerOperationState(void) { return 0; }

/* The pointer, in global display coordinates (top left origin), as an event has it. */
CGPoint
CGSCurrentInputPointerPosition(void)
{
    CGEventRef e = CGEventCreate(NULL);
    CGPoint p = e ? CGEventGetLocation(e) : CGPointZero;
    if (e)
        CFRelease(e);
    return p;
}

CGError
CGSDisableUpdateToken(CGSConnectionID cid, int *token)
{
    if (token)
        *token = 1;
    return kCGErrorSuccess;
}

CGError CGSReenableUpdateToken(CGSConnectionID cid, int *token) { return kCGErrorSuccess; }

/* --- colour spaces --- */

bool
CGFloatIsValid(CGFloat v)
{
    return std::isfinite(v);
}

/* (named in Apple's CoreGraphics, not in the SDK's headers) */
static const CFStringRef kFinchDisplayP3_709OETF = CFSTR("kCGColorSpaceDisplayP3_709OETF");

/* (Apple's numbering of its named spaces) */
CGColorSpaceRef
CGColorSpaceCreateWithID(int ident)
{
    static const CFStringRef *const names[] = {
        nullptr, &kCGColorSpaceGenericGrayGamma2_2, &kCGColorSpaceExtendedGray, &kCGColorSpaceLinearGray,
        &kCGColorSpaceExtendedLinearGray, &kCGColorSpaceGenericLab, &kCGColorSpaceGenericXYZ, &kCGColorSpaceDisplayP3,
        &kCGColorSpaceExtendedDisplayP3, &kCGColorSpaceLinearDisplayP3, &kCGColorSpaceExtendedLinearDisplayP3,
        &kCGColorSpaceDisplayP3_PQ, &kCGColorSpaceDisplayP3_HLG, &kFinchDisplayP3_709OETF, &kCGColorSpaceAdobeRGB1998,
        &kCGColorSpaceSRGB, &kCGColorSpaceExtendedSRGB, &kCGColorSpaceLinearSRGB, &kCGColorSpaceExtendedLinearSRGB,
        &kCGColorSpaceACESCGLinear, &kCGColorSpaceITUR_709, &kCGColorSpaceITUR_709_PQ, &kCGColorSpaceITUR_709_HLG,
        &kCGColorSpaceITUR_2020, &kCGColorSpaceLinearITUR_2020, &kCGColorSpaceExtendedITUR_2020,
        &kCGColorSpaceExtendedLinearITUR_2020, &kCGColorSpaceITUR_2020_sRGBGamma, &kCGColorSpaceITUR_2100_PQ,
        &kCGColorSpaceITUR_2100_HLG, &kCGColorSpaceROMMRGB, &kCGColorSpaceDCIP3, &kCGColorSpaceCoreMedia709,
    };
    if (ident <= 0 || (size_t)ident >= sizeof names / sizeof names[0])
        return NULL;
    return CGColorSpaceCreateWithName(*names[ident]);
}

/* (Apple's types: device gray, RGB and CMYK 0 to 2, Lab 5, ICC-based 6, indexed 7, pattern 8) */
int
CGColorSpaceGetType(CGColorSpaceRef space)
{
    if (!space)
        return -1;
    switch (space->kind) {
    case CG_SPACE_DEVICE_GRAY:
        return 0;
    case CG_SPACE_DEVICE_RGB:
        return 1;
    case CG_SPACE_DEVICE_CMYK:
        return 2;
    case CG_SPACE_LAB:
        return 5;
    case CG_SPACE_INDEXED:
        return 7;
    case CG_SPACE_PATTERN:
        return 8;
    default:
        return 6;
    }
}

CFStringRef
CGColorSpaceCopyICCProfileDescription(CGColorSpaceRef space)
{
    if (!space || !space->desc)
        return NULL;
    return CFStringCreateWithCString(kCFAllocatorDefault, space->desc, kCFStringEncodingUTF8);
}

/* --- bitmaps and paths --- */

size_t
CGBitmapGetAlignedBytesPerRow(size_t bytesPerRow)
{
    return (bytesPerRow + 31) & ~(size_t)31;
}

/* --- context state --- */

size_t
CGContextGetLineDashCount(CGContextRef c)
{
    return c ? CGContextState(c).dashes.size() : 0;
}

/* as Apple's: count is the room in lengths, and at most that many are copied */
void
CGContextGetLineDashPattern(CGContextRef c, CGFloat *phase, CGFloat *lengths, size_t count)
{
    if (!c)
        return;
    if (phase)
        *phase = CGContextState(c).dash_phase;
    if (lengths)
        for (size_t i = 0; i < CGContextState(c).dashes.size() && i < count; i++)
            lengths[i] = CGContextState(c).dashes[i];
}

void
CGContextSetCTM(CGContextRef c, CGAffineTransform t)
{
    if (c)
        CGContextState(c).ctm = t;
}

/* (Finch smooths text over whatever is drawn below it; the colour isn't needed) */
void CGContextSetFontSmoothingBackgroundColor(CGContextRef c, CGColorRef color) {}
/* (text is antialiased in gray, never in the screen's subpixels) */
bool CGFontRenderingGetFontSmoothingDisabled(void) { return true; }

/* --- what Finch doesn't have yet --- */

CGContextRef CGWindowContextCreate(CGSConnectionID cid, CGSWindowID wid, CFDictionaryRef options) { return NULL; }
CGImageRef CGWindowContextCreateImage(CGContextRef c) { return NULL; }
void *CGFontGetParserFont(CGFontRef font) { return NULL; }

/* (PostScript isn't interpreted: no converter can be made) */
CGPSConverterRef CGPSConverterCreate(void *info, const CGPSConverterCallbacks *callbacks, CFDictionaryRef options) { return NULL; }
bool CGPSConverterConvert(CGPSConverterRef converter, CGDataProviderRef provider, CGDataConsumerRef consumer, CFDictionaryRef options) { return false; }
bool CGPSConverterAbort(CGPSConverterRef converter) { return false; }

/* The output intents in the document's catalog, as Apple's gives them: each intent's
   dictionary as a CFDictionary of its subtype and identifiers. */
CFArrayRef
CGPDFDocumentCopyOutputIntents(CGPDFDocumentRef document)
{
    CGPDFDictionaryRef catalog = document ? CGPDFDocumentGetCatalog(document) : NULL;
    CGPDFArrayRef intents = NULL;
    if (!catalog || !CGPDFDictionaryGetArray(catalog, "OutputIntents", &intents) || !intents)
        return NULL;
    CFMutableArrayRef out = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
    for (size_t i = 0; i < CGPDFArrayGetCount(intents); i++) {
        CGPDFDictionaryRef intent = NULL;
        if (!CGPDFArrayGetDictionary(intents, i, &intent))
            continue;
        CFMutableDictionaryRef d = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks,
                                                             &kCFTypeDictionaryValueCallBacks);
        const char *keys[] = {"S", "OutputConditionIdentifier", "OutputCondition", "RegistryName", "Info"};
        for (const char *k : keys) {
            const char *name = NULL;
            CGPDFStringRef str = NULL;
            CFStringRef value = NULL;
            if (CGPDFDictionaryGetName(intent, k, &name) && name)
                value = CFStringCreateWithCString(kCFAllocatorDefault, name, kCFStringEncodingUTF8);
            else if (CGPDFDictionaryGetString(intent, k, &str) && str)
                value = CGPDFStringCopyTextString(str);
            if (!value)
                continue;
            CFStringRef key = CFStringCreateWithCString(kCFAllocatorDefault, k, kCFStringEncodingUTF8);
            CFDictionarySetValue(d, key, value);
            CFRelease(key);
            CFRelease(value);
        }
        CFArrayAppendValue(out, d);
        CFRelease(d);
    }
    return out;
}

/* (named destinations aren't looked up yet) */
CGPDFDictionaryRef CGPDFDocumentGetDestination(CGPDFDocumentRef document, const char *name) { return NULL; }

/* --- more SkyLight calls (ColorSync Utility's Devices module) --- */

typedef void (*CGSNotifyProcPtr)(int type, void *data, uint32_t length, void *userInfo);

/* (the public call, which the SDK marks unavailable to callers: CGEvent.cpp) */
extern "C" CGImageRef finch_windows_image(CGRect bounds, CFArrayRef windows, CGWindowImageOption option)
    __asm__("_CGWindowListCreateImageFromArray");

/* Windows' contents in a screen rectangle, through the window server's captures. */
extern "C" CGError
CGSCaptureWindowsContentsToRectWithOptions(CGSConnectionID cid, const CGSWindowID *windows, int count, CGRect rect, int options,
                                           CGImageRef *out)
{
    if (!out || !windows || count <= 0)
        return kCGErrorIllegalArgument;
    CFMutableArrayRef ids = CFArrayCreateMutable(kCFAllocatorDefault, count, NULL);
    for (int i = 0; i < count; i++)
        CFArrayAppendValue(ids, (const void *)(uintptr_t)windows[i]);
    *out = finch_windows_image(rect, ids, kCGWindowImageDefault);
    CFRelease(ids);
    return *out ? kCGErrorSuccess : kCGErrorFailure;
}

/* Each window by itself, without its shadow: an array of images, or NULL if there are none. The options ask for
   the nominal resolution (0x200) or no rounding of corners (0x800); captures are at the screen's own scale. */
extern "C" CFArrayRef
CGSHWCaptureWindowList(CGSConnectionID cid, const CGSWindowID *windows, int count, uint32_t options)
{
    CFMutableArrayRef images = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
    for (int i = 0; windows && i < count; i++) {
        const void *window = (const void *)(uintptr_t)windows[i];
        CFArrayRef one = CFArrayCreate(kCFAllocatorDefault, &window, 1, NULL);
        CGImageRef image = finch_windows_image(CGRectNull, one, kCGWindowImageBoundsIgnoreFraming);
        CFRelease(one);
        if (image) {
            CFArrayAppendValue(images, image);
            CGImageRelease(image);
        }
    }
    if (CFArrayGetCount(images))
        return images;
    CFRelease(images);
    return NULL;
}

/* A window's frame on the screen, from its top left corner. */
extern "C" CGError
CGSGetScreenRectForWindow(CGSConnectionID cid, CGSWindowID window, CGRect *rect)
{
    if (!rect)
        return kCGErrorIllegalArgument;
    const void *value = (const void *)(uintptr_t)window;
    CFArrayRef one = CFArrayCreate(kCFAllocatorDefault, &value, 1, NULL), info = CGWindowListCreateDescriptionFromArray(one);
    CFRelease(one);
    CFDictionaryRef first = info && CFArrayGetCount(info) ? (CFDictionaryRef)CFArrayGetValueAtIndex(info, 0) : NULL;
    CFDictionaryRef bounds = first ? (CFDictionaryRef)CFDictionaryGetValue(first, kCGWindowBounds) : NULL;
    CGRect frame = CGRectNull;
    CGError error = bounds && CGRectMakeWithDictionaryRepresentation(bounds, &frame) ? kCGErrorSuccess : kCGErrorFailure;
    *rect = frame;
    if (info)
        CFRelease(info);
    return error;
}

/* Whether the document says that it is tagged, and has a structure tree. */
extern "C" bool
CGPDFDocumentIsTaggedPDF(CGPDFDocumentRef document)
{
    CGPDFDictionaryRef catalog = document ? CGPDFDocumentGetCatalog(document) : NULL, info = NULL, tree = NULL;
    CGPDFBoolean marked = false;
    return catalog && CGPDFDictionaryGetDictionary(catalog, "MarkInfo", &info) && CGPDFDictionaryGetBoolean(info, "Marked", &marked)
        && marked && CGPDFDictionaryGetDictionary(catalog, "StructTreeRoot", &tree);
}

/* (Finch's window server sets its cursors by shape: custom cursor data and the system's
   numbered cursors are taken and not shown; the server doesn't capture events for a
   client; notify procs are kept for nothing yet) */
extern "C" CGError
CGSSetCursorFromData(CGSConnectionID cid, const void *data, size_t size, size_t bytesPerRow, int width, int height, int bpp, int spp)
{
    return kCGErrorSuccess;
}

extern "C" CGError CGSSetEventCapture(CGSConnectionID cid, void *a, void *b, void *c) { return kCGErrorSuccess; }
extern "C" CGError CGSSetSystemDefinedCursor(CGSConnectionID cid, int cursor) { return kCGErrorSuccess; }
extern "C" CGError CGSRegisterNotifyProc(CGSNotifyProcPtr proc, int type, void *userInfo) { return proc ? kCGErrorSuccess : kCGErrorIllegalArgument; }
extern "C" CGError CGSRemoveNotifyProc(CGSNotifyProcPtr proc, int type, void *userInfo) { return kCGErrorSuccess; }

/* The task a context draws for, whose memory its surface should count as: kept (Finch doesn't
   count graphics memory by task). The token stays the caller's, as with Apple's. */
CG_EXTERN_C void CGContextSetOwnerIdentity(CGContextRef context, mach_port_t token);
CG_EXTERN_C mach_port_t CGContextGetOwnerIdentity(CGContextRef context);
void
CGContextSetOwnerIdentity(CGContextRef context, mach_port_t token)
{
    if (context)
        context->owner = token;
}
mach_port_t CGContextGetOwnerIdentity(CGContextRef context) { return context ? context->owner : MACH_PORT_NULL; }
