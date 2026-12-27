/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Sample buffers as CoreMediaIO passes them: numbered, and saying where the stream broke. */
#include <CoreMediaIO/CMIOSampleBuffer.h>
#include <stdlib.h>

enum { ParameterError = -50, MemoryError = -108 };

static void set_number(CFAllocatorRef allocator, CMSampleBufferRef buffer, CFStringRef key, CFNumberType type,
                       const void *value) {
    if (!buffer) return;
    CFNumberRef number = CFNumberCreate(allocator, type, value);
    if (!number) return;
    CMSetAttachment(buffer, key, number, kCMAttachmentMode_ShouldPropagate);
    CFRelease(number);
}

static bool get_number(CMSampleBufferRef buffer, CFStringRef key, CFNumberType type, void *value) {
    CFTypeRef number = buffer ? CMGetAttachment(buffer, key, NULL) : NULL;
    return number && CFGetTypeID(number) == CFNumberGetTypeID() && CFNumberGetValue(number, type, value);
}

void CMIOSampleBufferSetSequenceNumber(CFAllocatorRef allocator, CMSampleBufferRef buffer, UInt64 number) {
    set_number(allocator, buffer, kCMIOSampleBufferAttachmentKey_SequenceNumber, kCFNumberSInt64Type, &number);
}

UInt64 CMIOSampleBufferGetSequenceNumber(CMSampleBufferRef buffer) {
    UInt64 number;
    return get_number(buffer, kCMIOSampleBufferAttachmentKey_SequenceNumber, kCFNumberSInt64Type, &number)
        ? number : kCMIOInvalidSequenceNumber;
}

void CMIOSampleBufferSetDiscontinuityFlags(CFAllocatorRef allocator, CMSampleBufferRef buffer, UInt32 flags) {
    set_number(allocator, buffer, kCMIOSampleBufferAttachmentKey_DiscontinuityFlags, kCFNumberSInt32Type, &flags);
}

UInt32 CMIOSampleBufferGetDiscontinuityFlags(CMSampleBufferRef buffer) {
    UInt32 flags;
    return get_number(buffer, kCMIOSampleBufferAttachmentKey_DiscontinuityFlags, kCFNumberSInt32Type, &flags)
        ? flags : kCMIOSampleBufferDiscontinuityFlag_UnknownDiscontinuity;
}

static OSStatus number(CFAllocatorRef allocator, OSStatus status, CMSampleBufferRef buffer, UInt64 sequence,
                       UInt32 flags) {
    if (status) return status;
    CMIOSampleBufferSetSequenceNumber(allocator, buffer, sequence);
    CMIOSampleBufferSetDiscontinuityFlags(allocator, buffer, flags);
    return noErr;
}

OSStatus CMIOSampleBufferCreate(CFAllocatorRef allocator, CMBlockBufferRef data, CMFormatDescriptionRef format,
                                UInt32 samples, UInt32 timing_count, const CMSampleTimingInfo *timing,
                                UInt32 size_count, const size_t *sizes, UInt64 sequence, UInt32 flags,
                                CMSampleBufferRef *out) {
    if (!out || !format || !timing) return ParameterError;
    /* A video buffer is one frame. */
    if (CMFormatDescriptionGetMediaType(format) == kCMMediaType_Video && (samples != 1 || size_count != 1))
        return ParameterError;
    OSStatus status = CMSampleBufferCreate(allocator, data, true, NULL, NULL, format, samples, timing_count, timing,
                                           size_count, sizes, out);
    return number(allocator, status, status ? NULL : *out, sequence, flags);
}

OSStatus CMIOSampleBufferCreateForImageBuffer(CFAllocatorRef allocator, CVImageBufferRef image,
                                              CMVideoFormatDescriptionRef format, const CMSampleTimingInfo *timing,
                                              UInt64 sequence, UInt32 flags, CMSampleBufferRef *out) {
    if (!out || !format || !timing) return ParameterError;
    OSStatus status = CMSampleBufferCreateForImageBuffer(allocator, image, true, NULL, NULL, format, timing, out);
    return number(allocator, status, status ? NULL : *out, sequence, flags);
}

OSStatus CMIOSampleBufferCreateNoDataMarker(CFAllocatorRef allocator, UInt32 event, CMFormatDescriptionRef format,
                                            UInt64 sequence, UInt32 flags, CMSampleBufferRef *out) {
    if (!out || sequence == kCMIOInvalidSequenceNumber) return ParameterError;
    OSStatus status = CMSampleBufferCreate(allocator, NULL, false, NULL, NULL, format, 0, 0, NULL, 0, NULL, out);
    if (status) return status;
    number(allocator, noErr, *out, sequence, flags | kCMIOSampleBufferDiscontinuityFlag_NoDataMarker);
    set_number(allocator, *out, kCMIOSampleBufferAttachmentKey_NoDataMarker, kCFNumberSInt32Type, &event);
    return noErr;
}

OSStatus CMIOSampleBufferCopyNonRequiredAttachments(CMSampleBufferRef source, CMSampleBufferRef dest,
                                                    CMAttachmentMode mode) {
    if (!source || !dest) return ParameterError;
    CFDictionaryRef all = CMCopyDictionaryOfAttachments(kCFAllocatorDefault, source, mode);
    if (!all) return noErr;
    CFMutableDictionaryRef others = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, all);
    CFRelease(all);
    if (!others) return MemoryError;
    CFDictionaryRemoveValue(others, kCMIOSampleBufferAttachmentKey_DiscontinuityFlags);
    CFDictionaryRemoveValue(others, kCMIOSampleBufferAttachmentKey_SequenceNumber);
    if (CFDictionaryGetCount(others)) CMSetAttachments(dest, others, mode);
    CFRelease(others);
    return noErr;
}

static void set_value(const void *key, const void *value, void *dictionary) {
    CFDictionarySetValue(dictionary, key, value);
}

OSStatus CMIOSampleBufferCopySampleAttachments(CMSampleBufferRef source, CMSampleBufferRef dest) {
    if (!source || !dest) return ParameterError;
    CFArrayRef from = CMSampleBufferGetSampleAttachmentsArray(source, false);
    if (!from || !CFArrayGetCount(from)) return noErr;
    CFArrayRef to = CMSampleBufferGetSampleAttachmentsArray(dest, true);
    if (!to) return MemoryError;
    CFIndex count = CFArrayGetCount(from), room = CFArrayGetCount(to);
    for (CFIndex i = 0; i < count && i < room; i++) {
        CFDictionaryRef values = CFArrayGetValueAtIndex(from, i);
        CFMutableDictionaryRef into = (CFMutableDictionaryRef)CFArrayGetValueAtIndex(to, i);
        if (!values || !into) return ParameterError;
        CFDictionaryApplyFunction(values, set_value, into);
    }
    return noErr;
}
