/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Pixel buffer conformers (SPI, WebKit's): a buffer as attributes want it, itself when it
 * already is. What the attributes don't say is taken from the buffer, but that a buffer of
 * no said format is made BGRA; those made are always IOSurfaces, as on macOS.
 */
#include "VTInternal.h"

typedef struct OpaqueVTPixelBufferConformer {
    VTCFRuntimeBase base;
    CFDictionaryRef attributes;
    VTPixelTransferSessionRef transfer;
} *VTPixelBufferConformerRef;

#define EXPORT __attribute__((visibility("default")))
EXPORT CFTypeID VTPixelBufferConformerGetTypeID(void);
EXPORT OSStatus VTPixelBufferConformerCreateWithAttributes(CFAllocatorRef allocator, CFDictionaryRef attributes, VTPixelBufferConformerRef *conformerOut);
EXPORT Boolean VTPixelBufferConformerIsConformantPixelBuffer(VTPixelBufferConformerRef conformer, CVPixelBufferRef buffer);
EXPORT OSStatus VTPixelBufferConformerCopyConformedPixelBuffer(VTPixelBufferConformerRef conformer, CVPixelBufferRef buffer, Boolean ensureModifiable,
                                                               CVPixelBufferRef *conformedOut);

static void
finalize_conformer(CFTypeRef cf)
{
    VTPixelBufferConformerRef conformer = (VTPixelBufferConformerRef)cf;
    if (conformer->attributes) CFRelease(conformer->attributes);
    if (conformer->transfer) CFRelease(conformer->transfer);
}

static const VTCFRuntimeClass conformerClass = {0, "VTPixelBufferConformer", NULL, NULL, finalize_conformer, NULL, NULL, NULL, NULL, NULL, NULL, 0};

CFTypeID
VTPixelBufferConformerGetTypeID(void)
{
    static CFTypeID type;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ type = _CFRuntimeRegisterClass(&conformerClass); });
    return type;
}

OSStatus
VTPixelBufferConformerCreateWithAttributes(CFAllocatorRef allocator, CFDictionaryRef attributes, VTPixelBufferConformerRef *conformerOut)
{
    if (!conformerOut)
        return kVTParameterErr;
    *conformerOut = NULL;
    VTPixelBufferConformerRef conformer = (VTPixelBufferConformerRef)_CFRuntimeCreateInstance(allocator, VTPixelBufferConformerGetTypeID(),
        sizeof(struct OpaqueVTPixelBufferConformer) - sizeof(VTCFRuntimeBase), NULL);
    if (!conformer)
        return kVTAllocationFailedErr;
    conformer->attributes = attributes ? CFDictionaryCreateCopy(allocator, attributes) : NULL;
    conformer->transfer = NULL;
    OSStatus status = VTPixelTransferSessionCreate(allocator, &conformer->transfer);
    if (status != noErr) {
        CFRelease(conformer);
        return status;
    }
    *conformerOut = conformer;
    return noErr;
}

Boolean
VTPixelBufferConformerIsConformantPixelBuffer(VTPixelBufferConformerRef conformer, CVPixelBufferRef buffer)
{
    return conformer && buffer && CVPixelBufferIsCompatibleWithAttributes(buffer, conformer->attributes);
}

static size_t
size_named(CFDictionaryRef attributes, CFStringRef key, size_t otherwise)
{
    CFTypeRef value = attributes ? CFDictionaryGetValue(attributes, key) : NULL;
    int64_t size = 0;
    return _VTIsCFNumber(value) && CFNumberGetValue(value, kCFNumberSInt64Type, &size) && size > 0 ? (size_t)size : otherwise;
}

/* The format to make: the one said, or of several the buffer's own, else the first. */
static OSType
format_to_make(CFDictionaryRef attributes, OSType own)
{
    CFTypeRef value = attributes ? CFDictionaryGetValue(attributes, kCVPixelBufferPixelFormatTypeKey) : NULL;
    SInt32 format = kCVPixelFormatType_32BGRA;
    if (value && CFGetTypeID(value) == CFArrayGetTypeID()) {
        for (CFIndex i = CFArrayGetCount(value); i-- > 0;) {
            CFTypeRef one = CFArrayGetValueAtIndex(value, i);
            if (_VTIsCFNumber(one) && CFNumberGetValue(one, kCFNumberSInt32Type, &format) && (OSType)format == own)
                return own;
        }
    } else if (_VTIsCFNumber(value))
        CFNumberGetValue(value, kCFNumberSInt32Type, &format);
    return (OSType)format;
}

OSStatus
VTPixelBufferConformerCopyConformedPixelBuffer(VTPixelBufferConformerRef conformer, CVPixelBufferRef buffer, Boolean ensureModifiable,
                                               CVPixelBufferRef *conformedOut)
{
    if (!conformer || !buffer || !conformedOut)
        return kVTParameterErr;
    *conformedOut = NULL;
    if (!ensureModifiable && VTPixelBufferConformerIsConformantPixelBuffer(conformer, buffer)) {
        *conformedOut = (CVPixelBufferRef)CFRetain(buffer);
        return noErr;
    }
    CFMutableDictionaryRef wanted = conformer->attributes
        ? CFDictionaryCreateMutableCopy(NULL, 0, conformer->attributes)
        : CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    if (!CFDictionaryContainsKey(wanted, kCVPixelBufferIOSurfacePropertiesKey)) {
        CFDictionaryRef none = CFDictionaryCreate(NULL, NULL, NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        CFDictionarySetValue(wanted, kCVPixelBufferIOSurfacePropertiesKey, none);
        CFRelease(none);
    }
    CVPixelBufferRef made = NULL;
    CVReturn created = CVPixelBufferCreate(NULL, size_named(conformer->attributes, kCVPixelBufferWidthKey, CVPixelBufferGetWidth(buffer)),
                                           size_named(conformer->attributes, kCVPixelBufferHeightKey, CVPixelBufferGetHeight(buffer)),
                                           format_to_make(conformer->attributes, CVPixelBufferGetPixelFormatType(buffer)), wanted, &made);
    CFRelease(wanted);
    if (created != kCVReturnSuccess)
        return created == kCVReturnAllocationFailed ? kVTAllocationFailedErr : created;
    OSStatus status = VTPixelTransferSessionTransferImage(conformer->transfer, buffer, made);
    if (status != noErr) {
        CFRelease(made);
        return status;
    }
    *conformedOut = made;
    return noErr;
}
