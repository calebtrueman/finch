/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Watching the screen: CGDisplayStream (frames of a display as IOSurfaces, on a queue or
 * a run loop) and the older screen-refresh callbacks and waits. The window server sends
 * no damage to its clients, so a watcher takes the composited screen at an interval and
 * compares it with what it took before. What moved is therefore reported as refreshed,
 * never as moved.
 *
 * IOSurface sits above CoreGraphics on Finch, so it is looked up when a stream is made.
 */
#include "CGInternal.h"
#include "../WindowServer/FinchWSProtocol.h"
#include <algorithm>
#include <deque>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <mach/mach_time.h>
#include <math.h>
#include <pthread.h>
#include <string.h>
#include <unistd.h>
#include <vector>

typedef struct __IOSurface *SurfaceRef;
typedef struct CGDisplayStream *StreamRef;
typedef const struct CGDisplayStreamUpdate *UpdateRef;
typedef void (^FrameHandler)(int32_t status, uint64_t displayTime, SurfaceRef frame, UpdateRef update);

extern "C" {
bool FWSGetDisplayInfo(FWSDisplayInfo *out);
CGImageRef FWSCaptureImage(FWSRect rect, uint32_t options, const uint32_t *windows, uint32_t count);
CFRunLoopSourceRef FWSStreamSource(StreamRef s) __asm__("_CGDisplayStreamGetRunLoopSource");
/* obsolete in the SDK (ScreenCaptureKit's place), but still imported */
CFTypeID StreamGetTypeID(void) __asm__("_CGDisplayStreamGetTypeID");
CFTypeID UpdateGetTypeID(void) __asm__("_CGDisplayStreamUpdateGetTypeID");
StreamRef StreamCreate(CGDirectDisplayID display, size_t width, size_t height, int32_t format, CFDictionaryRef properties,
                       FrameHandler handler) __asm__("_CGDisplayStreamCreate");
StreamRef StreamCreateWithQueue(CGDirectDisplayID display, size_t width, size_t height, int32_t format, CFDictionaryRef properties,
                                dispatch_queue_t queue, FrameHandler handler) __asm__("_CGDisplayStreamCreateWithDispatchQueue");
CGError StreamStart(StreamRef s) __asm__("_CGDisplayStreamStart");
CGError StreamStop(StreamRef s) __asm__("_CGDisplayStreamStop");
const CGRect *UpdateGetRects(UpdateRef u, int32_t type, size_t *count) __asm__("_CGDisplayStreamUpdateGetRects");
UpdateRef UpdateCreateMerged(UpdateRef a, UpdateRef b) __asm__("_CGDisplayStreamUpdateCreateMergedUpdate");
void UpdateGetMovedDelta(UpdateRef u, CGFloat *dx, CGFloat *dy) __asm__("_CGDisplayStreamUpdateGetMovedRectsDelta");
size_t UpdateGetDropCount(UpdateRef u) __asm__("_CGDisplayStreamUpdateGetDropCount");
CGError RegisterRefresh(CGScreenRefreshCallback callback, void *info) __asm__("_CGRegisterScreenRefreshCallback");
void UnregisterRefresh(CGScreenRefreshCallback callback, void *info) __asm__("_CGUnregisterScreenRefreshCallback");
CGError RegisterMove(CGScreenUpdateMoveCallback callback, void *info) __asm__("_CGScreenRegisterMoveCallback");
void UnregisterMove(CGScreenUpdateMoveCallback callback, void *info) __asm__("_CGScreenUnregisterMoveCallback");
CGError WaitRefresh(CGRect **rects, uint32_t *count) __asm__("_CGWaitForScreenRefreshRects");
CGError WaitUpdate(CGScreenUpdateOperation wanted, CGScreenUpdateOperation *operation, CGRect **rects, size_t *count,
                   CGScreenUpdateMoveDelta *delta) __asm__("_CGWaitForScreenUpdateRects");
void ReleaseRects(CGRect *rects) __asm__("_CGReleaseScreenRefreshRects");
}

#pragma mark - The screen, and what changed on it

static CFDataRef
image_bytes(CGImageRef im)
{
    return im ? CGDataProviderCopyData(CGImageGetDataProvider(im)) : NULL;
}

/* Where two pictures of one size differ, in pixels: tiles, joined along rows and then
   down where they line up. */
static std::vector<CGRect>
differences(const uint8_t *a, const uint8_t *b, size_t width, size_t height, size_t row)
{
    const size_t tile = 64;
    std::vector<CGRect> out;
    for (size_t y = 0; y < height; y += tile) {
        size_t h = std::min(tile, height - y);
        std::vector<CGRect> band;
        for (size_t x = 0; x < width; x += tile) {
            size_t w = std::min(tile, width - x);
            bool same = true;
            for (size_t i = 0; same && i < h; i++)
                same = !memcmp(a + (y + i) * row + x * 4, b + (y + i) * row + x * 4, w * 4);
            if (same)
                continue;
            if (!band.empty() && CGRectGetMaxX(band.back()) == (CGFloat)x)
                band.back().size.width += (CGFloat)w;
            else
                band.push_back(CGRectMake((CGFloat)x, (CGFloat)y, (CGFloat)w, (CGFloat)h));
        }
        for (CGRect r : band) {
            bool joined = false;
            for (CGRect &o : out)
                if (o.origin.x == r.origin.x && o.size.width == r.size.width && CGRectGetMaxY(o) == r.origin.y) {
                    o.size.height += r.size.height;
                    joined = true;
                    break;
                }
            if (!joined)
                out.push_back(r);
        }
    }
    return out;
}

struct Watcher {
    CFDataRef last;
    size_t width, height;

    ~Watcher() { forget(); }
    void
    forget()
    {
        if (last)
            CFRelease(last);
        last = NULL;
    }
    /* The screen's image (NULL when there is none), and the pixels changed since the last call. */
    CGImageRef
    look(FWSRect rect, uint32_t options, std::vector<CGRect> *changed)
    {
        changed->clear();
        CGImageRef im = FWSCaptureImage(rect, options, NULL, 0);
        CFDataRef now = image_bytes(im);
        if (!now) {
            CGImageRelease(im);
            return NULL;
        }
        size_t w = CGImageGetWidth(im), h = CGImageGetHeight(im), row = CGImageGetBytesPerRow(im);
        if (last && w == width && h == height && CFDataGetLength(last) == CFDataGetLength(now))
            *changed = differences(CFDataGetBytePtr(last), CFDataGetBytePtr(now), w, h, row);
        else
            changed->push_back(CGRectMake(0, 0, (CGFloat)w, (CGFloat)h));
        forget();
        last = now;
        width = w;
        height = h;
        return im;
    }
};

#pragma mark - Updates

struct CGDisplayStreamUpdate {
    CGRuntimeBase base;
    std::vector<CGRect> *rects;
    CGRect reduced;
    size_t dropped;
};

static void
update_finalize(CFTypeRef cf)
{
    delete ((CGDisplayStreamUpdate *)cf)->rects;
}

static const CGRuntimeClass update_class = {
    0, "CGDisplayStreamUpdate", NULL, NULL, update_finalize, NULL, NULL, NULL, NULL, NULL, NULL, 0,
};
static CFTypeID update_type;

CFTypeID
UpdateGetTypeID(void)
{
    return CGTypeRegister(&update_class, &update_type);
}

static UpdateRef
update_create(const std::vector<CGRect> &rects, size_t dropped)
{
    CGDisplayStreamUpdate *u = (CGDisplayStreamUpdate *)CGTypeCreateInstance(UpdateGetTypeID(), sizeof(CGDisplayStreamUpdate));
    u->rects = new std::vector<CGRect>(rects);
    u->reduced = CGRectNull;
    for (CGRect r : rects)
        u->reduced = CGRectUnion(u->reduced, r);
    u->dropped = dropped;
    return u;
}

const CGRect *
UpdateGetRects(UpdateRef u, int32_t type, size_t *count)
{
    bool some = u && !u->rects->empty() && type != kCGDisplayStreamUpdateMovedRects;
    bool reduced = type == kCGDisplayStreamUpdateReducedDirtyRects;
    if (count)
        *count = !some ? 0 : reduced ? 1 : u->rects->size();
    return !some ? NULL : reduced ? &u->reduced : u->rects->data();
}

UpdateRef
UpdateCreateMerged(UpdateRef a, UpdateRef b)
{
    if (!a || !b)
        return a || b ? (UpdateRef)CFRetain(a ? a : b) : NULL;
    std::vector<CGRect> all(*a->rects);
    for (CGRect r : *b->rects) {
        bool covered = false;
        for (CGRect o : *a->rects)
            covered = covered || CGRectContainsRect(o, r);
        if (!covered)
            all.push_back(r);
    }
    return update_create(all, a->dropped + b->dropped);
}

void
UpdateGetMovedDelta(UpdateRef u, CGFloat *dx, CGFloat *dy)
{
    if (dx)
        *dx = 0;
    if (dy)
        *dy = 0;
}

size_t
UpdateGetDropCount(UpdateRef u)
{
    return u ? u->dropped : 0;
}

#pragma mark - IOSurface

static struct {
    SurfaceRef (*create)(CFDictionaryRef);
    int32_t (*lock)(SurfaceRef, uint32_t, uint32_t *);
    int32_t (*unlock)(SurfaceRef, uint32_t, uint32_t *);
    void *(*base)(SurfaceRef, size_t);
    size_t (*row)(SurfaceRef, size_t);
    Boolean (*in_use)(SurfaceRef);
} surface;

static bool
load_surface(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *lib = dlopen("/System/Library/Frameworks/IOSurface.framework/IOSurface", RTLD_LAZY | RTLD_LOCAL);
        if (!lib)
            return;
        *(void **)&surface.create = dlsym(lib, "IOSurfaceCreate");
        *(void **)&surface.lock = dlsym(lib, "IOSurfaceLock");
        *(void **)&surface.unlock = dlsym(lib, "IOSurfaceUnlock");
        *(void **)&surface.base = dlsym(lib, "IOSurfaceGetBaseAddressOfPlane");
        *(void **)&surface.row = dlsym(lib, "IOSurfaceGetBytesPerRowOfPlane");
        *(void **)&surface.in_use = dlsym(lib, "IOSurfaceIsInUse");
    });
    return surface.create && surface.lock && surface.unlock && surface.base && surface.row && surface.in_use;
}

static void
put(CFMutableDictionaryRef d, CFStringRef key, size_t value)
{
    int64_t v = (int64_t)value;
    CFNumberRef n = CFNumberCreate(NULL, kCFNumberSInt64Type, &v);
    CFDictionarySetValue(d, key, n);
    CFRelease(n);
}

static CFMutableDictionaryRef
new_dictionary(void)
{
    return CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
}

static bool
is_video(int32_t format)
{
    return format == '420v' || format == '420f';
}

static SurfaceRef
surface_create(size_t width, size_t height, int32_t format)
{
    CFMutableDictionaryRef d = new_dictionary();
    put(d, CFSTR("IOSurfaceWidth"), width);
    put(d, CFSTR("IOSurfaceHeight"), height);
    put(d, CFSTR("IOSurfacePixelFormat"), (uint32_t)format);
    if (is_video(format)) {
        size_t row = (width + 63) & ~(size_t)63, half = (height + 1) / 2;
        CFMutableArrayRef planes = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
        for (size_t i = 0; i < 2; i++) {
            CFMutableDictionaryRef p = new_dictionary();
            put(p, CFSTR("IOSurfacePlaneWidth"), i ? (width + 1) / 2 : width);
            put(p, CFSTR("IOSurfacePlaneHeight"), i ? half : height);
            put(p, CFSTR("IOSurfacePlaneBytesPerElement"), i + 1);
            put(p, CFSTR("IOSurfacePlaneBytesPerRow"), row);
            put(p, CFSTR("IOSurfacePlaneOffset"), i ? row * height : 0);
            put(p, CFSTR("IOSurfacePlaneSize"), row * (i ? half : height));
            CFArrayAppendValue(planes, p);
            CFRelease(p);
        }
        CFDictionarySetValue(d, CFSTR("IOSurfacePlaneInfo"), planes);
        CFRelease(planes);
        put(d, CFSTR("IOSurfaceAllocSize"), row * (height + half));
    } else {
        put(d, CFSTR("IOSurfaceBytesPerElement"), 4);
        put(d, CFSTR("IOSurfaceBytesPerRow"), (width * 4 + 63) & ~(size_t)63);
    }
    SurfaceRef s = surface.create(d);
    CFRelease(d);
    return s;
}

#pragma mark - Streams

struct Frame {
    int32_t status;
    uint64_t time;
    SurfaceRef surface;
    UpdateRef update;
};

struct StreamState {
    FWSRect source;            /* points */
    CGRect destination;        /* output pixels */
    size_t width, height;
    int32_t format;
    bool preserve_aspect, cursor;
    double interval;
    size_t depth;
    double kr, kb;             /* the YCbCr matrix */
    CGColorSpaceRef space;
    dispatch_queue_t work, queue;  /* taking frames; delivering them (NULL: by the run loop source) */
    dispatch_source_t timer;
    CFRunLoopSourceRef source_ref;
    FrameHandler handler;
    pthread_mutex_t lock;
    std::vector<CFRunLoopRef> loops;
    std::deque<Frame> ready;
    std::vector<SurfaceRef> pool;
    std::vector<uint8_t> scratch;
    Watcher watcher;
    size_t dropped;
    size_t undelivered;        /* frames handed to the queue */
    bool running;
};

struct CGDisplayStream {
    CGRuntimeBase base;
    StreamState *state;
};

static void
frame_release(Frame &f)
{
    if (f.surface)
        CFRelease(f.surface);
    if (f.update)
        CFRelease(f.update);
}

static void
stream_finalize(CFTypeRef cf)
{
    StreamState *t = ((CGDisplayStream *)cf)->state;
    if (!t)
        return;
    if (t->source_ref) {
        CFRunLoopSourceInvalidate(t->source_ref);
        CFRelease(t->source_ref);
    }
    for (Frame &f : t->ready)
        frame_release(f);
    for (SurfaceRef s : t->pool)
        CFRelease(s);
    if (t->queue)
        dispatch_release(t->queue);
    dispatch_release(t->work);
    Block_release(t->handler);
    CGColorSpaceRelease(t->space);
    pthread_mutex_destroy(&t->lock);
    delete t;
}

static const CGRuntimeClass stream_class = {
    0, "CGDisplayStream", NULL, NULL, stream_finalize, NULL, NULL, NULL, NULL, NULL, NULL, 0,
};
static CFTypeID stream_type;

CFTypeID
StreamGetTypeID(void)
{
    return CGTypeRegister(&stream_class, &stream_type);
}

/* Hand a frame over: on the client's queue, or through the run loop source. */
static void
deliver(StreamRef s, Frame f)
{
    StreamState *t = s->state;
    if (t->queue) {
        CFRetain(s);
        pthread_mutex_lock(&t->lock);
        t->undelivered++;
        pthread_mutex_unlock(&t->lock);
        dispatch_async(t->queue, ^{
            Frame g = f;
            t->handler(g.status, g.time, g.surface, g.update);
            frame_release(g);
            pthread_mutex_lock(&t->lock);
            t->undelivered--;
            pthread_mutex_unlock(&t->lock);
            CFRelease(s);
        });
        return;
    }
    pthread_mutex_lock(&t->lock);
    t->ready.push_back(f);
    CFRunLoopSourceSignal(t->source_ref);
    for (CFRunLoopRef loop : t->loops)
        CFRunLoopWakeUp(loop);
    pthread_mutex_unlock(&t->lock);
}

static void
source_perform(void *info)
{
    StreamRef s = (StreamRef)info;
    StreamState *t = s->state;
    CFRetain(s);
    for (;;) {
        pthread_mutex_lock(&t->lock);
        if (t->ready.empty()) {
            pthread_mutex_unlock(&t->lock);
            break;
        }
        Frame f = t->ready.front();
        t->ready.pop_front();
        pthread_mutex_unlock(&t->lock);
        t->handler(f.status, f.time, f.surface, f.update);
        frame_release(f);
    }
    CFRelease(s);
}

static void
source_schedule(void *info, CFRunLoopRef loop, CFRunLoopMode mode)
{
    StreamState *t = ((StreamRef)info)->state;
    pthread_mutex_lock(&t->lock);
    t->loops.push_back(loop);
    if (!t->ready.empty()) {
        CFRunLoopSourceSignal(t->source_ref);
        CFRunLoopWakeUp(loop);
    }
    pthread_mutex_unlock(&t->lock);
}

static void
source_cancel(void *info, CFRunLoopRef loop, CFRunLoopMode mode)
{
    StreamState *t = ((StreamRef)info)->state;
    pthread_mutex_lock(&t->lock);
    auto it = std::find(t->loops.begin(), t->loops.end(), loop);
    if (it != t->loops.end())
        t->loops.erase(it);
    pthread_mutex_unlock(&t->lock);
}

/* A surface that neither the client nor a frame on its way holds. */
static SurfaceRef
free_surface(StreamState *t)
{
    for (SurfaceRef s : t->pool)
        if (!surface.in_use(s) && CFGetRetainCount(s) == 1)
            return s;
    if (t->pool.size() >= t->depth)
        return NULL;
    SurfaceRef s = surface_create(t->width, t->height, t->format);
    if (s)
        t->pool.push_back(s);
    return s;
}

/* Where the source lands in the output, in its pixels from the top left. */
static CGRect
placement(StreamState *t, CGImageRef im)
{
    CGRect d = t->destination;
    if (!t->preserve_aspect)
        return d;
    double iw = (double)CGImageGetWidth(im), ih = (double)CGImageGetHeight(im);
    double k = fmin(d.size.width / iw, d.size.height / ih);
    return CGRectMake(d.origin.x + (d.size.width - iw * k) / 2, d.origin.y + (d.size.height - ih * k) / 2, iw * k, ih * k);
}

static uint8_t
byte(double v)
{
    return (uint8_t)fmin(255, fmax(0, v + 0.5));
}

static bool
draw_frame(StreamState *t, CGImageRef im, SurfaceRef s, CGRect place)
{
    if (surface.lock(s, 0, NULL))
        return false;
    bool direct = t->format == 'BGRA';
    size_t row = direct ? surface.row(s, 0) : t->width * 4;
    if (!direct)
        t->scratch.assign(row * t->height, 0);
    uint8_t *pixels = direct ? (uint8_t *)surface.base(s, 0) : t->scratch.data();
    CGContextRef c = CGBitmapContextCreate(pixels, t->width, t->height, 8, row, t->space,
                                           (CGBitmapInfo)((uint32_t)kCGImageAlphaPremultipliedFirst | (uint32_t)kCGBitmapByteOrder32Little));
    if (c) {
        CGContextSetGrayFillColor(c, 0, 1);
        CGContextFillRect(c, CGRectMake(0, 0, (CGFloat)t->width, (CGFloat)t->height));
        CGContextDrawImage(c, CGRectMake(place.origin.x, (CGFloat)t->height - CGRectGetMaxY(place), place.size.width, place.size.height), im);
        CGContextRelease(c);
    }
    if (c && t->format == 'l10r') {
        for (size_t y = 0; y < t->height; y++) {
            uint32_t *out = (uint32_t *)((uint8_t *)surface.base(s, 0) + y * surface.row(s, 0));
            const uint8_t *in = pixels + y * row;
            for (size_t x = 0; x < t->width; x++, in += 4) {
                uint32_t b = in[0], g = in[1], r = in[2];
                out[x] = 3u << 30 | (r << 2 | r >> 6) << 20 | (g << 2 | g >> 6) << 10 | (b << 2 | b >> 6);
            }
        }
    } else if (c && is_video(t->format)) {
        bool full = t->format == '420f';
        double kr = t->kr, kb = t->kb, kg = 1 - kr - kb;
        double ys = full ? 1 : 219.0 / 255, y0 = full ? 0 : 16, cs = full ? 1 : 224.0 / 255;
        for (size_t y = 0; y < t->height; y++) {
            uint8_t *out = (uint8_t *)surface.base(s, 0) + y * surface.row(s, 0);
            const uint8_t *in = pixels + y * row;
            for (size_t x = 0; x < t->width; x++, in += 4)
                out[x] = byte(y0 + ys * (kr * in[2] + kg * in[1] + kb * in[0]));
        }
        for (size_t y = 0; y < t->height; y += 2) {
            uint8_t *out = (uint8_t *)surface.base(s, 1) + y / 2 * surface.row(s, 1);
            for (size_t x = 0; x < t->width; x += 2) {
                double sum[3] = {0, 0, 0};
                int n = 0;
                for (size_t j = y; j < std::min(y + 2, t->height); j++)
                    for (size_t i = x; i < std::min(x + 2, t->width); i++, n++)
                        for (int k = 0; k < 3; k++)
                            sum[k] += pixels[j * row + i * 4 + (size_t)k];
                double b = sum[0] / n, g = sum[1] / n, r = sum[2] / n, luma = kr * r + kg * g + kb * b;
                out[x] = byte(128 + cs * (b - luma) / (2 * (1 - kb)));
                out[x + 1] = byte(128 + cs * (r - luma) / (2 * (1 - kr)));
            }
        }
    }
    surface.unlock(s, 0, NULL);
    return c != NULL;
}

static void
take_frame(StreamRef s)
{
    StreamState *t = s->state;
    pthread_mutex_lock(&t->lock);
    bool running = t->running, full = t->ready.size() + t->undelivered >= t->depth;
    pthread_mutex_unlock(&t->lock);
    if (!running)
        return;
    if (full) {
        t->dropped++;
        return;
    }
    std::vector<CGRect> changed;
    uint32_t options = FWS_CAPTURE_DESKTOP | FWS_CAPTURE_SHADOWS | (t->cursor ? (uint32_t)FWS_CAPTURE_CURSOR : 0u);
    CGImageRef im = t->watcher.look(t->source, options, &changed);
    uint64_t now = mach_absolute_time();
    if (!im) {
        deliver(s, (Frame){kCGDisplayStreamFrameStatusFrameBlank, now, NULL, NULL});
        return;
    }
    if (changed.empty()) {
        CGImageRelease(im);
        deliver(s, (Frame){kCGDisplayStreamFrameStatusFrameIdle, now, NULL, NULL});
        return;
    }
    SurfaceRef out = free_surface(t);
    CGRect place = placement(t, im);
    if (!out || !draw_frame(t, im, out, place)) {
        t->dropped++;
        t->watcher.forget(); /* so the next frame carries what this one would have */
        CGImageRelease(im);
        return;
    }
    double kx = place.size.width / (double)CGImageGetWidth(im), ky = place.size.height / (double)CGImageGetHeight(im);
    CGRect bounds = CGRectMake(0, 0, (CGFloat)t->width, (CGFloat)t->height);
    for (CGRect &r : changed)
        r = CGRectIntersection(bounds, CGRectIntegral(CGRectMake(place.origin.x + r.origin.x * kx, place.origin.y + r.origin.y * ky,
                                                                 r.size.width * kx, r.size.height * ky)));
    CGImageRelease(im);
    UpdateRef u = update_create(changed, t->dropped);
    t->dropped = 0;
    deliver(s, (Frame){kCGDisplayStreamFrameStatusFrameComplete, now, (SurfaceRef)CFRetain(out), u});
}

static bool
rect_property(CFDictionaryRef d, CFStringRef key, CGRect *out)
{
    CFTypeRef v = d ? CFDictionaryGetValue(d, key) : NULL;
    return v && CFGetTypeID(v) == CFDictionaryGetTypeID() && CGRectMakeWithDictionaryRepresentation((CFDictionaryRef)v, out);
}

static double
number_property(CFDictionaryRef d, CFStringRef key, double otherwise)
{
    CFTypeRef v = d ? CFDictionaryGetValue(d, key) : NULL;
    if (v && CFGetTypeID(v) == CFBooleanGetTypeID())
        return CFBooleanGetValue((CFBooleanRef)v);
    if (v && CFGetTypeID(v) == CFNumberGetTypeID())
        CFNumberGetValue((CFNumberRef)v, kCFNumberDoubleType, &otherwise);
    return otherwise;
}

static StreamRef
stream_create(CGDirectDisplayID display, size_t width, size_t height, int32_t format, CFDictionaryRef properties, dispatch_queue_t queue,
              bool on_loop, FrameHandler handler)
{
    FWSDisplayInfo d;
    if (!handler || (!queue && !on_loop) || !width || !height || width > 16384 || height > 16384)
        return NULL;
    if (format != 'BGRA' && format != 'l10r' && !is_video(format))
        return NULL;
    if (!FWSGetDisplayInfo(&d) || display != d.display || !load_surface())
        return NULL;
    CGDisplayStream *s = (CGDisplayStream *)CGTypeCreateInstance(StreamGetTypeID(), sizeof(CGDisplayStream));
    StreamState *t = s->state = new StreamState();
    t->width = width;
    t->height = height;
    t->format = format;
    CGRect r;
    if (rect_property(properties, CFSTR("kCGDisplayStreamSourceRect"), &r))
        t->source = (FWSRect){r.origin.x, r.origin.y, r.size.width, r.size.height};
    t->destination = CGRectMake(0, 0, (CGFloat)width, (CGFloat)height);
    if (rect_property(properties, CFSTR("kCGDisplayStreamDestinationRect"), &r) && !CGRectIsEmpty(r))
        t->destination = r;
    t->preserve_aspect = number_property(properties, CFSTR("kCGDisplayStreamPreserveAspectRatio"), 1) != 0;
    t->cursor = number_property(properties, CFSTR("kCGDisplayStreamShowCursor"), 0) != 0;
    double refresh = d.refresh > 0 ? 1 / d.refresh : 1.0 / 60;
    t->interval = fmax(refresh, number_property(properties, CFSTR("kCGDisplayStreamMinimumFrameTime"), 0));
    t->depth = (size_t)fmin(8, fmax(1, number_property(properties, CFSTR("kCGDisplayStreamQueueDepth"), 3)));
    t->kr = 0.2126, t->kb = 0.0722;
    CFTypeRef matrix = properties ? CFDictionaryGetValue(properties, CFSTR("kCGDisplayStreamYCbCrMatrix")) : NULL;
    if (matrix && CFEqual(matrix, kCGDisplayStreamYCbCrMatrix_ITU_R_601_4))
        t->kr = 0.299, t->kb = 0.114;
    else if (matrix && CFEqual(matrix, kCGDisplayStreamYCbCrMatrix_SMPTE_240M_1995))
        t->kr = 0.212, t->kb = 0.087;
    CFTypeRef space = properties ? CFDictionaryGetValue(properties, CFSTR("kCGDisplayStreamColorSpace")) : NULL;
    t->space = space && CFGetTypeID(space) == CGColorSpaceGetTypeID() && CGColorSpaceGetModel((CGColorSpaceRef)space) == kCGColorSpaceModelRGB
                   ? CGColorSpaceRetain((CGColorSpaceRef)space)
                   : CGDisplayCopyColorSpace(display);
    pthread_mutex_init(&t->lock, NULL);
    t->handler = (FrameHandler)Block_copy(handler);
    t->work = dispatch_queue_create("CGDisplayStream", DISPATCH_QUEUE_SERIAL);
    if (queue) {
        t->queue = queue;
        dispatch_retain(queue);
    } else {
        /* (not retained by its context: the stream owns the source) */
        CFRunLoopSourceContext c = {0, s, NULL, NULL, NULL, NULL, NULL, source_schedule, source_cancel, source_perform};
        t->source_ref = CFRunLoopSourceCreate(NULL, 0, &c);
    }
    return s;
}

StreamRef
StreamCreate(CGDirectDisplayID display, size_t width, size_t height, int32_t format, CFDictionaryRef properties, FrameHandler handler)
{
    return stream_create(display, width, height, format, properties, NULL, true, handler);
}

StreamRef
StreamCreateWithQueue(CGDirectDisplayID display, size_t width, size_t height, int32_t format, CFDictionaryRef properties,
                      dispatch_queue_t queue, FrameHandler handler)
{
    return stream_create(display, width, height, format, properties, queue, false, handler);
}

CFRunLoopSourceRef
FWSStreamSource(StreamRef s)
{
    return s ? s->state->source_ref : NULL;
}

/* A running stream keeps itself. */
CGError
StreamStart(StreamRef s)
{
    if (!s)
        return kCGErrorIllegalArgument;
    StreamState *t = s->state;
    pthread_mutex_lock(&t->lock);
    bool was = t->running;
    t->running = true;
    if (!was) {
        CFRetain(s);
        t->timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, t->work);
        dispatch_source_set_timer(t->timer, DISPATCH_TIME_NOW, (uint64_t)(t->interval * NSEC_PER_SEC), NSEC_PER_MSEC);
        dispatch_source_set_event_handler(t->timer, ^{ take_frame(s); });
        dispatch_source_set_cancel_handler(t->timer, ^{ CFRelease(s); });
        dispatch_resume(t->timer);
    }
    pthread_mutex_unlock(&t->lock);
    return kCGErrorSuccess;
}

CGError
StreamStop(StreamRef s)
{
    if (!s)
        return kCGErrorIllegalArgument;
    StreamState *t = s->state;
    pthread_mutex_lock(&t->lock);
    dispatch_source_t timer = t->timer;
    t->timer = NULL;
    t->running = false;
    pthread_mutex_unlock(&t->lock);
    if (!timer)
        return kCGErrorSuccess;
    /* The last word, after any frame being taken. */
    CFRetain(s);
    dispatch_async(t->work, ^{
        t->watcher.forget();
        deliver(s, (Frame){kCGDisplayStreamFrameStatusStopped, mach_absolute_time(), NULL, NULL});
        CFRelease(s);
    });
    dispatch_source_cancel(timer);
    dispatch_release(timer);
    return kCGErrorSuccess;
}

#pragma mark - Screen refresh callbacks

/* The screen as its callbacks and waits see it: in points, polled no faster than this. */
static const double kPoll = 1.0 / 20;

static std::vector<CGRect>
screen_changes(Watcher *w)
{
    std::vector<CGRect> changed;
    CGImageRef im = w->look((FWSRect){0, 0, 0, 0}, FWS_CAPTURE_DESKTOP | FWS_CAPTURE_SHADOWS, &changed);
    CGImageRelease(im);
    FWSDisplayInfo d;
    double k = FWSGetDisplayInfo(&d) && d.scale > 0 ? 1 / d.scale : 1;
    for (CGRect &r : changed)
        r = CGRectMake(r.origin.x * k, r.origin.y * k, r.size.width * k, r.size.height * k);
    return changed;
}

/* A callback is called on the run loop of the thread that registered it. */
struct RefreshCallback {
    CGScreenRefreshCallback callback;
    void *info;
    CFRunLoopTimerRef timer;
    Watcher *watcher;
};
static std::vector<RefreshCallback> *refresh_callbacks;
static pthread_mutex_t refresh_lock = PTHREAD_MUTEX_INITIALIZER;

static void
refresh_poll(CFRunLoopTimerRef timer, void *info)
{
    RefreshCallback found = {};
    pthread_mutex_lock(&refresh_lock);
    for (RefreshCallback &r : *refresh_callbacks)
        if (r.timer == timer)
            found = r;
    pthread_mutex_unlock(&refresh_lock);
    if (!found.callback)
        return;
    std::vector<CGRect> changed = screen_changes(found.watcher);
    if (!changed.empty())
        found.callback((uint32_t)changed.size(), changed.data(), found.info);
}

static void
watcher_release(const void *info)
{
    delete (Watcher *)info;
}

CGError
RegisterRefresh(CGScreenRefreshCallback callback, void *info)
{
    if (!callback)
        return kCGErrorSuccess;
    Watcher *w = new Watcher();
    screen_changes(w); /* what is there already isn't a change */
    CFRunLoopTimerContext c = {0, w, NULL, watcher_release, NULL};
    CFRunLoopTimerRef timer = CFRunLoopTimerCreate(NULL, CFAbsoluteTimeGetCurrent() + kPoll, kPoll, 0, 0, refresh_poll, &c);
    pthread_mutex_lock(&refresh_lock);
    if (!refresh_callbacks)
        refresh_callbacks = new std::vector<RefreshCallback>();
    refresh_callbacks->push_back((RefreshCallback){callback, info, timer, w});
    pthread_mutex_unlock(&refresh_lock);
    CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, kCFRunLoopCommonModes);
    return kCGErrorSuccess;
}

void
UnregisterRefresh(CGScreenRefreshCallback callback, void *info)
{
    CFRunLoopTimerRef timer = NULL;
    pthread_mutex_lock(&refresh_lock);
    for (size_t i = 0; refresh_callbacks && i < refresh_callbacks->size(); i++)
        if ((*refresh_callbacks)[i].callback == callback && (*refresh_callbacks)[i].info == info) {
            timer = (*refresh_callbacks)[i].timer;
            refresh_callbacks->erase(refresh_callbacks->begin() + (long)i);
            break;
        }
    pthread_mutex_unlock(&refresh_lock);
    if (timer) {
        CFRunLoopTimerInvalidate(timer);
        CFRelease(timer);
    }
}

/* (Moves reach the refresh callbacks, so there is never one to report here.) */
CGError RegisterMove(CGScreenUpdateMoveCallback callback, void *info) { return kCGErrorSuccess; }
void UnregisterMove(CGScreenUpdateMoveCallback callback, void *info) {}

CGError
WaitUpdate(CGScreenUpdateOperation wanted, CGScreenUpdateOperation *operation, CGRect **rects, size_t *count, CGScreenUpdateMoveDelta *delta)
{
    if (!rects || !count)
        return kCGErrorIllegalArgument;
    *rects = NULL;
    *count = 0;
    FWSDisplayInfo d;
    if (!FWSGetDisplayInfo(&d))
        return kCGErrorCannotComplete;
    if (operation)
        *operation = kCGScreenUpdateOperationRefresh;
    if (delta)
        *delta = (CGScreenUpdateMoveDelta){0, 0};
    Watcher w = {};
    screen_changes(&w);
    for (;;) {
        usleep((useconds_t)(kPoll * 1e6));
        std::vector<CGRect> changed = screen_changes(&w);
        if (!w.last)
            return kCGErrorCannotComplete;
        if (changed.empty())
            continue;
        *rects = (CGRect *)malloc(changed.size() * sizeof(CGRect));
        std::copy(changed.begin(), changed.end(), *rects);
        *count = changed.size();
        return kCGErrorSuccess;
    }
}

CGError
WaitRefresh(CGRect **rects, uint32_t *count)
{
    size_t n = 0;
    CGError e = count ? WaitUpdate(kCGScreenUpdateOperationRefresh, NULL, rects, &n, NULL) : kCGErrorIllegalArgument;
    if (count)
        *count = (uint32_t)n;
    return e;
}

void
ReleaseRects(CGRect *rects)
{
    free(rects);
}
