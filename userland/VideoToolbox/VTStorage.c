/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What multi-pass encoding stores: the frames of each pass (VTFrameSilo), and what an
 * encoder learns between passes (VTMultiPassStorage). Finch keeps the frames in memory and
 * its encoder learns nothing, so neither makes the file it may be given a place for.
 */
#include "VTInternal.h"
#include <stdlib.h>

struct OpaqueVTFrameSilo {
    VTCFRuntimeBase base;
    pthread_mutex_t lock;
    CFMutableArrayRef samples; /* in decode order */
    CMTimeRange *ranges;       /* the pass's; none while any time will do */
    CMItemCount rangeCount;
    CMTime last; /* the pass's last sample */
};

static CMTime
decode_time(CMSampleBufferRef sample)
{
    CMTime time = CMSampleBufferGetDecodeTimeStamp(sample);
    return CMTIME_IS_NUMERIC(time) ? time : CMSampleBufferGetPresentationTimeStamp(sample);
}

static void
finalize_silo(CFTypeRef cf)
{
    struct OpaqueVTFrameSilo *silo = (struct OpaqueVTFrameSilo *)cf;
    if (silo->samples) CFRelease(silo->samples);
    free(silo->ranges);
    pthread_mutex_destroy(&silo->lock);
}

static const VTCFRuntimeClass siloClass = {0, "VTFrameSilo", NULL, NULL, finalize_silo, NULL, NULL, NULL, NULL, NULL, NULL, 0};

CFTypeID
VTFrameSiloGetTypeID(void)
{
    static CFTypeID type;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ type = _CFRuntimeRegisterClass(&siloClass); });
    return type;
}

static Boolean
is_silo(VTFrameSiloRef silo)
{
    return silo && CFGetTypeID(silo) == VTFrameSiloGetTypeID();
}

static Boolean
usable(CMTimeRange range)
{
    return CMTIMERANGE_IS_VALID(range) && CMTIME_IS_NUMERIC(range.start) && CMTIME_IS_NUMERIC(range.duration);
}

OSStatus
VTFrameSiloCreate(CFAllocatorRef allocator, CFURLRef fileURL, CMTimeRange timeRange, CFDictionaryRef options, VTFrameSiloRef *siloOut)
{
    (void)fileURL; (void)options;
    if (!siloOut)
        return kVTParameterErr;
    *siloOut = NULL;
    struct OpaqueVTFrameSilo *silo = (struct OpaqueVTFrameSilo *)
        _CFRuntimeCreateInstance(allocator, VTFrameSiloGetTypeID(), sizeof *silo - sizeof(VTCFRuntimeBase), NULL);
    if (!silo)
        return kVTAllocationFailedErr;
    pthread_mutex_init(&silo->lock, NULL);
    silo->samples = CFArrayCreateMutable(allocator, 0, &kCFTypeArrayCallBacks);
    silo->ranges = NULL;
    silo->rangeCount = 0;
    silo->last = kCMTimeInvalid;
    if (usable(timeRange) && (silo->ranges = malloc(sizeof timeRange))) {
        silo->ranges[0] = timeRange;
        silo->rangeCount = 1;
    }
    *siloOut = silo;
    return noErr;
}

OSStatus
VTFrameSiloAddSampleBuffer(VTFrameSiloRef silo, CMSampleBufferRef sample)
{
    if (!is_silo(silo) || !sample)
        return kVTParameterErr;
    CMTime time = decode_time(sample);
    if (!CMTIME_IS_NUMERIC(time))
        return kVTFrameSiloInvalidTimeStampErr;
    pthread_mutex_lock(&silo->lock);
    OSStatus status = noErr;
    if (CMTIME_IS_VALID(silo->last) && CMTimeCompare(time, silo->last) <= 0)
        status = kVTParameterErr;
    Boolean inside = silo->rangeCount == 0;
    for (CMItemCount i = 0; i < silo->rangeCount && !inside; i++)
        inside = CMTimeRangeContainsTime(silo->ranges[i], time);
    /* (A time outside the ranges still counts as the last.) */
    if (status == noErr) {
        silo->last = time;
        if (!inside)
            status = kVTFrameSiloInvalidTimeStampErr;
    }
    if (status == noErr) {
        CFIndex at = CFArrayGetCount(silo->samples);
        while (at > 0 && CMTimeCompare(decode_time((CMSampleBufferRef)CFArrayGetValueAtIndex(silo->samples, at - 1)), time) > 0)
            at--;
        CFArrayInsertValueAtIndex(silo->samples, at, sample);
    }
    pthread_mutex_unlock(&silo->lock);
    return status;
}

OSStatus
VTFrameSiloSetTimeRangesForNextPass(VTFrameSiloRef silo, CMItemCount count, const CMTimeRange *ranges)
{
    if (!is_silo(silo))
        return kVTParameterErr;
    if (count <= 0 || !ranges)
        return kVTFrameSiloInvalidTimeRangeErr;
    for (CMItemCount i = 0; i < count; i++)
        if (!usable(ranges[i]) || (i && CMTimeCompare(CMTimeRangeGetEnd(ranges[i - 1]), ranges[i].start) > 0))
            return kVTFrameSiloInvalidTimeRangeErr;
    CMTimeRange *copied = calloc((size_t)count, sizeof *copied);
    if (!copied)
        return kVTAllocationFailedErr;
    for (CMItemCount i = 0; i < count; i++)
        copied[i] = ranges[i];
    pthread_mutex_lock(&silo->lock);
    free(silo->ranges);
    silo->ranges = copied;
    silo->rangeCount = count;
    silo->last = kCMTimeInvalid;
    /* The pass makes these anew. */
    for (CFIndex at = CFArrayGetCount(silo->samples); at-- > 0;) {
        CMTime time = decode_time((CMSampleBufferRef)CFArrayGetValueAtIndex(silo->samples, at));
        for (CMItemCount i = 0; i < count; i++)
            if (CMTimeRangeContainsTime(copied[i], time)) {
                CFArrayRemoveValueAtIndex(silo->samples, at);
                break;
            }
    }
    pthread_mutex_unlock(&silo->lock);
    return noErr;
}

OSStatus
VTFrameSiloGetProgressOfCurrentPass(VTFrameSiloRef silo, Float32 *progressOut)
{
    if (!is_silo(silo) || !progressOut)
        return kVTParameterErr;
    pthread_mutex_lock(&silo->lock);
    double total = 0, done = 0;
    for (CMItemCount i = 0; i < silo->rangeCount; i++) {
        CMTimeRange range = silo->ranges[i];
        total += CMTimeGetSeconds(range.duration);
        if (!CMTIME_IS_VALID(silo->last) || CMTimeCompare(silo->last, range.start) <= 0)
            continue;
        done += CMTimeRangeContainsTime(range, silo->last) ? CMTimeGetSeconds(CMTimeSubtract(silo->last, range.start)) :
                                                              CMTimeGetSeconds(range.duration);
    }
    OSStatus status = silo->rangeCount ? noErr : kVTFrameSiloInvalidTimeRangeErr;
    pthread_mutex_unlock(&silo->lock);
    if (status == noErr)
        *progressOut = total > 0 ? (Float32)(done / total) : 0;
    return status;
}

OSStatus
VTFrameSiloCallBlockForEachSampleBuffer(VTFrameSiloRef silo, CMTimeRange timeRange, OSStatus (^handler)(CMSampleBufferRef))
{
    if (!is_silo(silo) || !handler)
        return kVTParameterErr;
    Boolean all = !CMTIMERANGE_IS_VALID(timeRange);
    if (!all && !usable(timeRange))
        return kVTFrameSiloInvalidTimeRangeErr;
    pthread_mutex_lock(&silo->lock);
    CFArrayRef samples = CFArrayCreateCopy(NULL, silo->samples);
    pthread_mutex_unlock(&silo->lock);
    OSStatus status = noErr;
    for (CFIndex i = 0; i < CFArrayGetCount(samples) && status == noErr; i++) {
        CMSampleBufferRef sample = (CMSampleBufferRef)CFArrayGetValueAtIndex(samples, i);
        if (all || CMTimeRangeContainsTime(timeRange, decode_time(sample)))
            status = handler(sample);
    }
    CFRelease(samples);
    return status;
}

OSStatus
VTFrameSiloCallFunctionForEachSampleBuffer(VTFrameSiloRef silo, CMTimeRange timeRange, void *refcon,
                                           OSStatus (*callback)(void *refcon, CMSampleBufferRef sample))
{
    if (!callback)
        return kVTParameterErr;
    return VTFrameSiloCallBlockForEachSampleBuffer(silo, timeRange, ^OSStatus(CMSampleBufferRef sample) { return callback(refcon, sample); });
}

/* --- what encoders learn --- */

struct OpaqueVTMultiPassStorage {
    VTCFRuntimeBase base;
    _Atomic(bool) closed;
};

static const VTCFRuntimeClass storageClass = {0, "VTMultiPassStorage", NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 0};

CFTypeID
VTMultiPassStorageGetTypeID(void)
{
    static CFTypeID type;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ type = _CFRuntimeRegisterClass(&storageClass); });
    return type;
}

OSStatus
VTMultiPassStorageCreate(CFAllocatorRef allocator, CFURLRef fileURL, CMTimeRange timeRange, CFDictionaryRef options,
                         VTMultiPassStorageRef *storageOut)
{
    (void)fileURL; (void)timeRange; (void)options;
    if (!storageOut)
        return kVTParameterErr;
    struct OpaqueVTMultiPassStorage *storage = (struct OpaqueVTMultiPassStorage *)
        _CFRuntimeCreateInstance(allocator, VTMultiPassStorageGetTypeID(), sizeof *storage - sizeof(VTCFRuntimeBase), NULL);
    *storageOut = storage;
    if (!storage)
        return kVTAllocationFailedErr;
    atomic_init(&storage->closed, false);
    return noErr;
}

OSStatus
VTMultiPassStorageClose(VTMultiPassStorageRef storage)
{
    if (!storage || CFGetTypeID(storage) != VTMultiPassStorageGetTypeID())
        return kVTParameterErr;
    return atomic_exchange(&storage->closed, true) ? kVTMultiPassStorageInvalidErr : noErr;
}
