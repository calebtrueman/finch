/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * A camera stream's clock: a CMClock that runs at the speed of the device, worked out from
 * the times its driver posts (this frame, at this time of the host's).
 */
#include <CoreMedia/CoreMedia.h>
#include <CoreMediaIO/CMIOHardwareStream.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdlib.h>

/* CoreMedia's, for clocks whose time comes from somewhere else. */
typedef struct {
    size_t version;
    size_t storageSize;
    CFStringRef (*copyDescription)(CMClockRef clock);
    void (*finalize)(CMClockRef clock);
    Boolean (*mightDrift)(CMClockRef clock, CMClockRef otherClock);
    double (*rate)(CMClockRef clock);
    OSStatus (*getAnchorTime)(CMClockRef clock, CMTime *clockTimeOut, CMTime *referenceClockTimeOut);
} DerivedClockCallbacks;
extern OSStatus FigDerivedClockCreateWithGetTimeCallback(CFAllocatorRef allocator, const DerivedClockCallbacks *callbacks,
                                                         CMClockRef referenceClock, CMTime minimumInterval, uint32_t flags,
                                                         CMClockRef *clockOut);
extern void *FigDerivedClockGetDerivedStorage(CMClockRef clock);
extern void FigDerivedClockDiscontinuityOccurred(CMClockRef clock);
OSStatus CMIOStreamClockPostTimingEventUsingNanos(CMTime event, UInt64 host, Boolean resynchronize, CFTypeRef clock);

enum { ParameterError = -50, MemoryError = -108, NoClock = -17970, NoTimeYet = -17972 };

/* A time of the device's, or between two, and the host's for it in nanoseconds. Drivers may
 * change timescales as they go, so the scale is kept with each. */
typedef struct { CMTime time; int64_t host; } Pair;

typedef struct {
    pthread_mutex_t lock;
    CFStringRef name;
    const void *source;
    bool invalid;

    /* The last events, and the last average steps between them, as rings. */
    uint32_t event_room, average_room;
    uint32_t event_count, average_count, event_next, average_next;
    Pair *events, *averages;
    Pair average_sum;
    uint32_t smoothing_step; /* of exponential smoothing, used with no averages */
    double smoothed_value, smoothed_host;

    CMTime last;      /* the last event */
    uint64_t last_host;
    CMTime offset;    /* what resynchronizing added to the events' times */
    double rate;

    CMTime published; /* the clock's time at published_host */
    uint64_t published_host;
    CMTime returned;  /* the last time given out */
} StreamClock;

typedef struct { StreamClock *clock; } Storage;

static CFStringRef copy_description(CMClockRef clock);
static void finalize(CMClockRef clock);
static Boolean might_drift(CMClockRef clock, CMClockRef other);
static double get_rate(CMClockRef clock);
static OSStatus get_anchor(CMClockRef clock, CMTime *time, CMTime *host);

static const DerivedClockCallbacks callbacks = {
    1, sizeof(Storage), copy_description, finalize, might_drift, get_rate, get_anchor,
};

static pthread_mutex_t registry_lock = PTHREAD_MUTEX_INITIALIZER;
static CFMutableSetRef registry; /* the CMClocks made here, to tell them from others */

static StreamClock *get(CFTypeRef clock) {
    if (!clock) return NULL;
    pthread_mutex_lock(&registry_lock);
    bool ours = registry && CFSetContainsValue(registry, clock);
    pthread_mutex_unlock(&registry_lock);
    Storage *storage = ours ? FigDerivedClockGetDerivedStorage((CMClockRef)clock) : NULL;
    return storage ? storage->clock : NULL;
}

static CFStringRef copy_description(CMClockRef clock) {
    StreamClock *c = get(clock);
    return CFRetain(c && c->name ? c->name : CFSTR("<unnamed>")); /* CoreMedia says the rest */
}

static void destroy(StreamClock *c) {
    if (!c) return;
    if (c->name) CFRelease(c->name);
    free(c->events);
    free(c->averages);
    pthread_mutex_destroy(&c->lock);
    free(c);
}

static void finalize(CMClockRef clock) {
    StreamClock *c = get(clock);
    pthread_mutex_lock(&registry_lock);
    if (registry) CFSetRemoveValue(registry, clock);
    pthread_mutex_unlock(&registry_lock);
    destroy(c);
}

/* Two clocks of the same source keep the same time. */
static Boolean might_drift(CMClockRef clock, CMClockRef other) {
    if (clock == other) return false;
    StreamClock *a = get(clock), *b = get(other);
    return !(a && b && !a->invalid && !b->invalid && a->source == b->source);
}

static double get_rate(CMClockRef clock) {
    StreamClock *c = get(clock);
    if (!c) return 1;
    pthread_mutex_lock(&c->lock);
    double rate = (float)c->rate;
    pthread_mutex_unlock(&c->lock);
    return rate;
}

static uint64_t nanoseconds(uint64_t ticks) {
    static mach_timebase_info_data_t base;
    if (!base.denom) mach_timebase_info(&base);
    return (uint64_t)((__uint128_t)ticks * base.numer / base.denom);
}

/* Host nanoseconds at the device's rate, in a timescale. */
static CMTime device_time(int64_t host, double rate, int32_t timescale) {
    CMTime time = CMTimeMake((int64_t)((double)host * rate + 0.5), 1000000000);
    return CMTimeConvertScale(time, timescale, kCMTimeRoundingMethod_RoundHalfAwayFromZero);
}

static OSStatus get_anchor(CMClockRef clock, CMTime *time, CMTime *host) {
    StreamClock *c = get(clock);
    if (!c) return NoClock;
    uint64_t now = nanoseconds(mach_absolute_time());
    pthread_mutex_lock(&c->lock);
    if (!CMTIME_IS_VALID(c->published)) {
        pthread_mutex_unlock(&c->lock);
        return NoTimeYet;
    }
    CMTime current = CMTimeAdd(c->published, device_time((int64_t)(now - c->published_host), c->rate,
                                                         c->published.timescale));
    bool jumped = CMTIME_IS_VALID(c->returned) && CMTimeCompare(current, c->returned) <= 0;
    c->returned = current;
    pthread_mutex_unlock(&c->lock);
    if (jumped) FigDerivedClockDiscontinuityOccurred(clock);
    *time = current;
    *host = CMTimeMake((int64_t)now, 1000000000);
    return noErr;
}

OSStatus CMIOStreamClockCreate(CFAllocatorRef allocator, CFStringRef name, const void *source, CMTime interval,
                               UInt32 events, UInt32 averages, CFTypeRef *out) {
    if (!out) return ParameterError;
    *out = NULL;
    if (CMTIME_IS_INDEFINITE(interval) || !events || events == UINT32_MAX)
        return ParameterError;
    StreamClock *c = calloc(1, sizeof *c);
    if (!c) return MemoryError;
    pthread_mutex_init(&c->lock, NULL);
    c->name = name ? CFStringCreateCopy(allocator, name) : NULL;
    c->source = source;
    c->event_room = events + 1;
    c->average_room = averages;
    c->events = calloc(c->event_room, sizeof(Pair));
    c->averages = averages ? calloc(averages, sizeof(Pair)) : NULL;
    c->last = c->published = c->returned = kCMTimeInvalid;
    c->offset = kCMTimeZero;
    c->rate = 1;
    CMClockRef clock = NULL;
    OSStatus status = c->events && (c->averages || !averages)
        ? FigDerivedClockCreateWithGetTimeCallback(allocator, &callbacks, CMClockGetHostTimeClock(), interval, 0, &clock)
        : MemoryError;
    if (status) {
        destroy(c);
        return status;
    }
    ((Storage *)FigDerivedClockGetDerivedStorage(clock))->clock = c;
    pthread_mutex_lock(&registry_lock);
    if (!registry) registry = CFSetCreateMutable(NULL, 0, NULL);
    CFSetAddValue(registry, clock);
    pthread_mutex_unlock(&registry_lock);
    *out = clock;
    return noErr;
}

/* The time and host time between two events, averaged over those kept. False until there
 * are enough. */
static bool step_between_events(StreamClock *c, CMTime event, uint64_t host, Pair *step) {
    if (c->event_room == 2) {
        step->time = CMTimeSubtract(event, c->last);
        step->host = (int64_t)(host - c->last_host);
        return c->event_count++ > 0 || (c->event_count = 1, false);
    }
    c->events[c->event_next] = (Pair){event, (int64_t)host};
    c->event_next = (c->event_next + 1) % c->event_room;
    if (c->event_count < c->event_room) c->event_count++;
    if (c->event_count < c->event_room) return false;
    Pair oldest = c->events[c->event_next];
    int64_t steps = c->event_room - 1;
    step->time = CMTimeSubtract(event, oldest.time);
    step->time.value = (step->time.value + steps / 2) / steps;
    step->host = ((int64_t)host - oldest.host + steps / 2) / steps;
    return true;
}

/* Smooths the steps: over the last averages, or with weights that settle as the clock runs. */
static bool smooth(StreamClock *c, Pair step, Pair *result) {
    if (c->average_room == 1) {
        *result = step;
        return true;
    }
    if (!c->average_room) {
        uint32_t k = c->smoothing_step++;
        if (!k) {
            c->smoothed_value = (double)step.time.value;
            c->smoothed_host = (double)step.host;
        } else {
            double old = k < 7 ? .25 : k < 13 ? .5 : (k & 63) == 0 ? .95 : (k & 63) == 1 ? .975 : .999999;
            c->smoothed_value = old * c->smoothed_value + (1 - old) * (double)step.time.value;
            c->smoothed_host = old * c->smoothed_host + (1 - old) * (double)step.host;
        }
        *result = (Pair){CMTimeMake((int64_t)c->smoothed_value, step.time.timescale), (int64_t)c->smoothed_host};
        return true;
    }
    Pair *slot = &c->averages[c->average_next];
    if (!c->average_count) c->average_sum = (Pair){kCMTimeZero, 0};
    if (c->average_count == c->average_room) {
        c->average_sum.time = CMTimeSubtract(c->average_sum.time, slot->time);
        c->average_sum.host -= slot->host;
    } else {
        c->average_count++;
    }
    *slot = step;
    c->average_sum.time = c->average_count == 1 ? step.time : CMTimeAdd(c->average_sum.time, step.time);
    c->average_sum.host += step.host;
    c->average_next = (c->average_next + 1) % c->average_room;
    if (c->average_count < c->average_room) return false;
    int64_t count = c->average_room;
    result->time = c->average_sum.time;
    result->time.value = (result->time.value + count / 2) / count;
    result->host = (c->average_sum.host + count / 2) / count;
    return true;
}

static void post(StreamClock *c, CMTime event, uint64_t host, bool resynchronize) {
    if (!CMTIME_IS_NUMERIC(event)) return;
    if (CMTIME_IS_VALID(c->last)) {
        if (c->last.timescale != event.timescale)
            c->last = CMTimeConvertScale(c->last, event.timescale, kCMTimeRoundingMethod_RoundHalfAwayFromZero);
        if (resynchronize || CMTimeCompare(event, c->last) <= 0 || host < c->last_host) {
            /* Go on from where the clock would be now, and learn the rate again. */
            CMTime passed = device_time((int64_t)(host - c->last_host), c->rate, event.timescale);
            c->offset = CMTimeSubtract(CMTimeAdd(CMTimeAdd(c->last, c->offset), passed), event);
            c->rate = 1;
            c->event_count = c->event_next = 0;
            c->average_count = c->average_next = c->smoothing_step = 0;
        }
        Pair step, smoothed;
        if (step_between_events(c, event, host, &step) && smooth(c, step, &smoothed) && smoothed.host)
            c->rate = CMTimeGetSeconds(smoothed.time) / ((double)smoothed.host / 1e9);
    }
    c->published = CMTimeAdd(event, c->offset);
    c->published_host = host;
    c->last = event;
    c->last_host = host;
}

OSStatus CMIOStreamClockPostTimingEventUsingNanos(CMTime event, UInt64 host, Boolean resynchronize, CFTypeRef clock) {
    StreamClock *c = get(clock);
    if (!c) return ParameterError;
    pthread_mutex_lock(&c->lock);
    post(c, event, host, resynchronize);
    pthread_mutex_unlock(&c->lock);
    return noErr;
}

OSStatus CMIOStreamClockPostTimingEvent(CMTime event, UInt64 host, Boolean resynchronize, CFTypeRef clock) {
    return CMIOStreamClockPostTimingEventUsingNanos(event, nanoseconds(host), resynchronize, clock);
}

/* From now on it can't be told to run with another clock. It keeps its time. */
OSStatus CMIOStreamClockInvalidate(CFTypeRef clock) {
    StreamClock *c = get(clock);
    if (!c) return ParameterError;
    c->invalid = true;
    return noErr;
}

CMTime CMIOStreamClockConvertHostTimeToDeviceTime(UInt64 host, CFTypeRef clock) {
    return CMSyncConvertTime(CMTimeMake((int64_t)nanoseconds(host), 1000000000), CMClockGetHostTimeClock(),
                             (CMClockOrTimebaseRef)clock);
}
