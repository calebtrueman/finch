/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The rest of Quartz Display Services: display configurations, colour transfer
 * (gamma) tables, OpenGL display masks, and the calls that take a display mode as a
 * dictionary. Finch's window server drives one display in one mode, unmirrored, with
 * no transfer table, so a change that asks for anything else fails, with the error
 * Apple's gives for a mode a display doesn't have.
 */
#include "CGInternal.h"
#include "../WindowServer/FinchWSProtocol.h"
#include <IOKit/IOTypes.h>
#include <initializer_list>
#include <math.h>
#include <pthread.h>
#include <stdlib.h>

/* What the client side of the window server knows (CGWindowServer.cpp). */
extern "C" {
bool FWSGetDisplayInfo(FWSDisplayInfo *out);
CG_PRIVATE bool CGCursorShown(void);
/* obsolete in the SDK, but still imported */
io_service_t CGDisplayIOServicePort_(CGDirectDisplayID display) __asm__("_CGDisplayIOServicePort");
CFArrayRef CGDisplayAvailableModes_(CGDirectDisplayID display) __asm__("_CGDisplayAvailableModes");
CFDictionaryRef CGDisplayBestModeForParameters_(CGDirectDisplayID display, size_t bitsPerPixel, size_t width, size_t height,
                                                boolean_t *exactMatch) __asm__("_CGDisplayBestModeForParameters");
CFDictionaryRef CGDisplayBestModeForParametersAndRefreshRate_(CGDirectDisplayID display, size_t bitsPerPixel, size_t width,
                                                              size_t height, CGRefreshRate refreshRate, boolean_t *exactMatch)
    __asm__("_CGDisplayBestModeForParametersAndRefreshRate");
CFDictionaryRef CGDisplayCurrentMode_(CGDirectDisplayID display) __asm__("_CGDisplayCurrentMode");
CGError CGDisplaySwitchToMode_(CGDirectDisplayID display, CFDictionaryRef mode) __asm__("_CGDisplaySwitchToMode");
CGError CGConfigureDisplayMode_(CGDisplayConfigRef config, CGDirectDisplayID display, CFDictionaryRef mode)
    __asm__("_CGConfigureDisplayMode");
CGContextRef CGDisplayGetDrawingContext_(CGDirectDisplayID display) __asm__("_CGDisplayGetDrawingContext");
CFStringRef CGDisplayModeCopyPixelEncoding_(CGDisplayModeRef mode) __asm__("_CGDisplayModeCopyPixelEncoding");
boolean_t CGCursorIsVisible_(void) __asm__("_CGCursorIsVisible");
boolean_t CGCursorIsDrawnInFramebuffer_(void) __asm__("_CGCursorIsDrawnInFramebuffer");
bool CGDisplayUsesForceToGray(void);
}

static bool
display_info(CGDirectDisplayID display, FWSDisplayInfo *d)
{
    return FWSGetDisplayInfo(d) && display == d->display;
}

static bool
known(CGDirectDisplayID display)
{
    FWSDisplayInfo d;
    return display_info(display, &d);
}

#pragma mark - Display modes as dictionaries

static void
set_number(CFMutableDictionaryRef m, const char *key, double value, bool integral)
{
    CFStringRef k = CFStringCreateWithCString(NULL, key, kCFStringEncodingUTF8);
    int64_t i = (int64_t)value;
    CFNumberRef n = integral ? CFNumberCreate(NULL, kCFNumberSInt64Type, &i) : CFNumberCreate(NULL, kCFNumberDoubleType, &value);
    CFDictionarySetValue(m, k, n);
    CFRelease(n);
    CFRelease(k);
}

/* The current mode (Apple's keys), kept as Get functions promise. */
CFDictionaryRef
CGDisplayCurrentMode_(CGDirectDisplayID display)
{
    static pthread_mutex_t mode_lock = PTHREAD_MUTEX_INITIALIZER;
    static CFDictionaryRef current;
    CGDisplayModeRef mode = CGDisplayCopyDisplayMode(display);
    if (!mode)
        return NULL;
    size_t w = CGDisplayModeGetWidth(mode), pw = CGDisplayModeGetPixelWidth(mode);
    CFMutableDictionaryRef m = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    set_number(m, "Width", (double)w, true);
    set_number(m, "Height", (double)CGDisplayModeGetHeight(mode), true);
    set_number(m, "Mode", CGDisplayModeGetIODisplayModeID(mode), true);
    set_number(m, "IODisplayModeID", CGDisplayModeGetIODisplayModeID(mode), true);
    set_number(m, "IOFlags", CGDisplayModeGetIOFlags(mode), true);
    set_number(m, "RefreshRate", CGDisplayModeGetRefreshRate(mode), false);
    set_number(m, "BitsPerPixel", 32, true);
    set_number(m, "BitsPerSample", 8, true);
    set_number(m, "SamplesPerPixel", 3, true);
    set_number(m, "UsableForDesktopGUI", 1, true);
    set_number(m, "kCGDisplayModeIsSafeForHardware", 1, true);
    set_number(m, "kCGDisplayBytesPerRow", (double)pw * 4, true);
    set_number(m, "kCGDisplayPixelsWide", (double)pw, true);
    set_number(m, "kCGDisplayPixelsHigh", (double)CGDisplayModeGetPixelHeight(mode), true);
    set_number(m, "kCGDisplayResolution", w ? (double)pw / (double)w : 1, false);
    CGDisplayModeRelease(mode);
    pthread_mutex_lock(&mode_lock);
    if (current && CFEqual(current, m)) {
        CFRelease(m);
    } else {
        /* (the one before stays: a caller may hold it, unretained) */
        current = m;
    }
    CFDictionaryRef out = current;
    pthread_mutex_unlock(&mode_lock);
    return out;
}

CFArrayRef
CGDisplayAvailableModes_(CGDirectDisplayID display)
{
    static CFArrayRef modes;
    static CFDictionaryRef listed;
    CFDictionaryRef m = CGDisplayCurrentMode_(display);
    if (!m)
        return NULL;
    static pthread_mutex_t modes_lock = PTHREAD_MUTEX_INITIALIZER;
    pthread_mutex_lock(&modes_lock);
    if (listed != m) {
        modes = CFArrayCreate(NULL, (const void **)&m, 1, &kCFTypeArrayCallBacks);
        listed = m;
    }
    CFArrayRef out = modes;
    pthread_mutex_unlock(&modes_lock);
    return out;
}

/* Only one mode, so it is the best for any parameters. */
CFDictionaryRef
CGDisplayBestModeForParametersAndRefreshRate_(CGDirectDisplayID display, size_t bitsPerPixel, size_t width, size_t height,
                                              CGRefreshRate refreshRate, boolean_t *exactMatch)
{
    FWSDisplayInfo d;
    if (!display_info(display, &d))
        return NULL;
    if (exactMatch)
        *exactMatch = bitsPerPixel == 32 && width == (size_t)d.width && height == (size_t)d.height &&
                      (refreshRate == 0 || refreshRate == d.refresh);
    return CGDisplayCurrentMode_(display);
}

CFDictionaryRef
CGDisplayBestModeForParameters_(CGDirectDisplayID display, size_t bitsPerPixel, size_t width, size_t height, boolean_t *exactMatch)
{
    return CGDisplayBestModeForParametersAndRefreshRate_(display, bitsPerPixel, width, height, 0, exactMatch);
}

CGError
CGDisplaySwitchToMode_(CGDirectDisplayID display, CFDictionaryRef mode)
{
    CFDictionaryRef current = CGDisplayCurrentMode_(display);
    if (!current || !mode)
        return kCGErrorFailure;
    return CFEqual(current, mode) ? kCGErrorSuccess : kCGErrorFailure;
}

/* 8 bits a component, as the window server composites. */
CFStringRef
CGDisplayModeCopyPixelEncoding_(CGDisplayModeRef mode)
{
    return mode ? (CFStringRef)CFRetain(CFSTR("--------RRRRRRRRGGGGGGGGBBBBBBBB")) : NULL;
}

#pragma mark - Configurations

/* The changes are checked as they are asked for, so none is left to make at the end. */
struct _CGDisplayConfigRef {
    bool open;
};

static bool
valid(CGDisplayConfigRef config)
{
    return config && config->open;
}

CGError
CGBeginDisplayConfiguration(CGDisplayConfigRef *config)
{
    if (!config)
        return kCGErrorIllegalArgument;
    *config = NULL;
    FWSDisplayInfo d;
    if (!FWSGetDisplayInfo(&d))
        return kCGErrorCannotComplete;
    *config = (CGDisplayConfigRef)calloc(1, sizeof(struct _CGDisplayConfigRef));
    if (!*config)
        return kCGErrorFailure;
    (*config)->open = true;
    return kCGErrorSuccess;
}

static CGError
end_configuration(CGDisplayConfigRef config)
{
    if (!valid(config))
        return kCGErrorIllegalArgument;
    config->open = false;
    free(config);
    return kCGErrorSuccess;
}

CGError CGCancelDisplayConfiguration(CGDisplayConfigRef config) { return end_configuration(config); }
CGError CGCompleteDisplayConfiguration(CGDisplayConfigRef config, CGConfigureOption option) { return end_configuration(config); }

/* The main display is the origin of the global space wherever it is put, and Finch's
   one display is always the main one. */
CGError
CGConfigureDisplayOrigin(CGDisplayConfigRef config, CGDirectDisplayID display, int32_t x, int32_t y)
{
    return valid(config) && known(display) ? kCGErrorSuccess : kCGErrorIllegalArgument;
}

CGError
CGConfigureDisplayWithDisplayMode(CGDisplayConfigRef config, CGDirectDisplayID display, CGDisplayModeRef mode, CFDictionaryRef options)
{
    return valid(config) && known(display) && mode ? CGDisplaySetDisplayMode(display, mode, options) : kCGErrorIllegalArgument;
}

CGError
CGConfigureDisplayMode_(CGDisplayConfigRef config, CGDirectDisplayID display, CFDictionaryRef mode)
{
    return valid(config) && known(display) && mode && CGDisplaySwitchToMode_(display, mode) == kCGErrorSuccess
               ? kCGErrorSuccess
               : kCGErrorIllegalArgument;
}

/* (to stop mirroring is always possible: nothing mirrors) */
CGError
CGConfigureDisplayMirrorOfDisplay(CGDisplayConfigRef config, CGDirectDisplayID display, CGDirectDisplayID master)
{
    return valid(config) && known(display) && master == kCGNullDirectDisplay ? kCGErrorSuccess : kCGErrorIllegalArgument;
}

CGError
CGConfigureDisplayStereoOperation(CGDisplayConfigRef config, CGDirectDisplayID display, boolean_t stereo, boolean_t forceBlueLine)
{
    return valid(config) && known(display) && !stereo ? kCGErrorSuccess : kCGErrorIllegalArgument;
}

/* A fade covers a change of mode, and Finch has none to cover. */
CGError
CGConfigureDisplayFadeEffect(CGDisplayConfigRef config, CGDisplayFadeInterval fadeOutSeconds, CGDisplayFadeInterval fadeInSeconds,
                             float fadeRed, float fadeGreen, float fadeBlue)
{
    return valid(config) ? kCGErrorSuccess : kCGErrorIllegalArgument;
}

CGError
CGDisplaySetStereoOperation(CGDirectDisplayID display, boolean_t stereo, boolean_t forceBlueLine, CGConfigureOption option)
{
    return known(display) && !stereo ? kCGErrorSuccess : kCGErrorIllegalArgument;
}

#pragma mark - Transfer tables

/* Finch's window server applies no transfer function: what is read is the identity, and
   only the identity can be set. */
enum { kTransferCapacity = 256 };

uint32_t
CGDisplayGammaTableCapacity(CGDirectDisplayID display)
{
    return known(display) ? kTransferCapacity : 0;
}

CGError
CGGetDisplayTransferByFormula(CGDirectDisplayID display, CGGammaValue *redMin, CGGammaValue *redMax, CGGammaValue *redGamma,
                              CGGammaValue *greenMin, CGGammaValue *greenMax, CGGammaValue *greenGamma, CGGammaValue *blueMin,
                              CGGammaValue *blueMax, CGGammaValue *blueGamma)
{
    if (!known(display) || !redMin || !redMax || !redGamma || !greenMin || !greenMax || !greenGamma || !blueMin || !blueMax || !blueGamma)
        return kCGErrorIllegalArgument;
    *redMin = *greenMin = *blueMin = 0;
    *redMax = *greenMax = *blueMax = 1;
    *redGamma = *greenGamma = *blueGamma = 1;
    return kCGErrorSuccess;
}

CGError
CGGetDisplayTransferByTable(CGDirectDisplayID display, uint32_t capacity, CGGammaValue *redTable, CGGammaValue *greenTable,
                            CGGammaValue *blueTable, uint32_t *sampleCount)
{
    if (!known(display) || !capacity || !redTable || !greenTable || !blueTable || !sampleCount)
        return kCGErrorIllegalArgument;
    uint32_t n = capacity < kTransferCapacity ? capacity : (uint32_t)kTransferCapacity;
    for (uint32_t i = 0; i < n; i++)
        redTable[i] = greenTable[i] = blueTable[i] = n > 1 ? (float)i / (float)(n - 1) : 0;
    *sampleCount = n;
    return kCGErrorSuccess;
}

CGError
CGSetDisplayTransferByFormula(CGDirectDisplayID display, CGGammaValue redMin, CGGammaValue redMax, CGGammaValue redGamma,
                              CGGammaValue greenMin, CGGammaValue greenMax, CGGammaValue greenGamma, CGGammaValue blueMin,
                              CGGammaValue blueMax, CGGammaValue blueGamma)
{
    if (!known(display))
        return kCGErrorIllegalArgument;
    bool identity = redMin == 0 && greenMin == 0 && blueMin == 0 && redMax == 1 && greenMax == 1 && blueMax == 1 && redGamma == 1 &&
                    greenGamma == 1 && blueGamma == 1;
    return identity ? kCGErrorSuccess : kCGErrorNotImplemented;
}

template <typename T>
static CGError
set_table(CGDirectDisplayID display, uint32_t size, const T *red, const T *green, const T *blue, double full)
{
    if (!known(display) || !size || !red || !green || !blue)
        return kCGErrorIllegalArgument;
    for (const T *table : {red, green, blue})
        for (uint32_t i = 0; i < size; i++)
            if (size < 2 || fabs(table[i] / full - (double)i / (size - 1)) > 1.0 / 255)
                return kCGErrorNotImplemented;
    return kCGErrorSuccess;
}

CGError
CGSetDisplayTransferByTable(CGDirectDisplayID display, uint32_t tableSize, const CGGammaValue *redTable, const CGGammaValue *greenTable,
                            const CGGammaValue *blueTable)
{
    return set_table(display, tableSize, redTable, greenTable, blueTable, 1);
}

CGError
CGSetDisplayTransferByByteTable(CGDirectDisplayID display, uint32_t tableSize, const uint8_t *redTable, const uint8_t *greenTable,
                                const uint8_t *blueTable)
{
    return set_table(display, tableSize, redTable, greenTable, blueTable, 255);
}

void CGDisplayRestoreColorSyncSettings(void) {} /* (always the identity) */

#pragma mark - Colour, OpenGL and services

/* The window server composites in sRGB, which Apple's also gives for a display it doesn't know. */
CGColorSpaceRef
CGDisplayCopyColorSpace(CGDirectDisplayID display)
{
    return CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
}

CGOpenGLDisplayMask
CGDisplayIDToOpenGLDisplayMask(CGDirectDisplayID display)
{
    return known(display) ? 1 : 0;
}

CGDirectDisplayID
CGOpenGLDisplayMaskToDisplayID(CGOpenGLDisplayMask mask)
{
    FWSDisplayInfo d;
    return (mask & 1) && FWSGetDisplayInfo(&d) ? d.display : kCGNullDirectDisplay;
}

CGError
CGGetDisplaysWithOpenGLDisplayMask(CGOpenGLDisplayMask mask, uint32_t maxDisplays, CGDirectDisplayID *displays,
                                   uint32_t *matchingDisplayCount)
{
    CGDirectDisplayID display = CGOpenGLDisplayMaskToDisplayID(mask);
    if (display && displays && maxDisplays)
        displays[0] = display;
    if (matchingDisplayCount)
        *matchingDisplayCount = display ? 1 : 0;
    return kCGErrorSuccess;
}

/* (no IOKit framebuffer behind it, as for Apple silicon's displays) */
io_service_t CGDisplayIOServicePort_(CGDirectDisplayID display) { return 0; }
CGContextRef CGDisplayGetDrawingContext_(CGDirectDisplayID display) { return NULL; }
bool CGDisplayUsesForceToGray(void) { return false; }

/* The window server draws the cursor into its frames. */
boolean_t CGCursorIsVisible_(void) { return CGCursorShown(); }
boolean_t CGCursorIsDrawnInFramebuffer_(void) { return CGCursorShown(); }
