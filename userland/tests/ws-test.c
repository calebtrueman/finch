/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-ws-test: the window server and its client library in CoreGraphics
 * (docs/design/WINDOWSERVER.md). Starts a headless server on a private
 * socket, makes windows, draws into them, and checks the composited screen,
 * the window list, stacking, input routing and resizing, then display
 * configuration, transfer tables, display streams and screen refresh
 * callbacks, which need a display that is safe to change. Finch-only (Apple
 * has no such API): its output is compared with ws-test.expected.
 *
 *   finch-ws-test [path to finch-windowserver]
 */
#include <mach/mach.h>
#include <CoreGraphics/CoreGraphics.h>
#include <IOSurface/IOSurfaceRef.h>
#include <dispatch/dispatch.h>
#include <signal.h>
#include <spawn.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>
#include "../WindowServer/FinchWSProtocol.h"

extern char **environ;

/* Finch CoreGraphics' client API */
bool FWSConnect(void);
bool FWSGetDisplayInfo(FWSDisplayInfo *out);
uint32_t FWSCreateWindow(FWSRect frame, int32_t level, uint32_t flags);
CGContextRef FWSCreateWindowContext(uint32_t window);
void FWSSetWindowFrame(uint32_t window, FWSRect frame);
void FWSDestroyWindow(uint32_t w);
void FWSOrderWindow(uint32_t w, int32_t mode, uint32_t relative);
void FWSSetWindowTitle(uint32_t w, const char *t);
void FWSFlushWindow(uint32_t w, FWSRect r);
void FWSMakeKeyWindow(uint32_t w);
void FWSSetCursorVisible(bool v);
void FWSPostEvent(const FWSEvent *e);
bool FWSNextEvent(FWSEvent *out, bool wait);
CGImageRef FWSCopyScreenImage(void);
void *FWSWindowBuffer(uint32_t window, uint32_t *pw, uint32_t *ph, uint32_t *bpr);

static CGImageRef screen;
static const uint8_t *pixels;
static size_t bpr;

static void
snapshot(void)
{
    if (screen)
        CGImageRelease(screen);
    screen = FWSCopyScreenImage();
    CFDataRef d = CGDataProviderCopyData(CGImageGetDataProvider(screen));
    pixels = CFDataGetBytePtr(d);  /* kept for the test's life */
    bpr = CGImageGetBytesPerRow(screen);
}

/* The screen at a point (in points), as R G B A. */
static void
sample(const char *label, double x, double y)
{
    size_t px = (size_t)(x * 2), py = (size_t)(y * 2);
    const uint8_t *p = pixels + py * bpr + px * 4;
    printf("%s (%g,%g): %d %d %d %d\n", label, x, y, p[2], p[1], p[0], p[3]);
}

static void
fill(uint32_t w, double r, double g, double b, double a)
{
    CGContextRef c = FWSCreateWindowContext(w);
    CGContextClearRect(c, CGRectMake(0, 0, 10000, 10000));
    CGContextSetRGBFillColor(c, r, g, b, a);
    CGContextFillRect(c, CGRectMake(0, 0, 10000, 10000));
    CGContextRelease(c);
    FWSFlushWindow(w, (FWSRect){0, 0, 0, 0});
}

static void
event(uint32_t type, double x, double y, uint32_t key)
{
    FWSEvent e;
    memset(&e, 0, sizeof e);
    e.type = type;
    e.screen_x = x, e.screen_y = y;
    e.key_code = key;
    FWSPostEvent(&e);
}

static void
expect_event(const char *label)
{
    FWSEvent e;
    bool got;
    while ((got = FWSNextEvent(&e, true)) && e.type >= FWS_EVENT_APP_ACTIVATED)
        ;  /* activation and server moves aren't what this checks */
    if (got)
        printf("%s: type %u window %u at %g,%g clicks %u key %u\n", label, e.type, e.window, e.x, e.y, e.click_count,
               e.key_code);
    else
        printf("%s: none\n", label);
}

static void
list(const char *label)
{
    CFArrayRef a = CGWindowListCopyWindowInfo(kCGWindowListOptionAll, kCGNullWindowID);
    printf("%s:", label);
    for (CFIndex i = 0; i < CFArrayGetCount(a); i++) {
        CFDictionaryRef d = CFArrayGetValueAtIndex(a, i);
        int64_t n;
        CFNumberGetValue(CFDictionaryGetValue(d, kCGWindowNumber), kCFNumberSInt64Type, &n);
        CGRect r;
        CGRectMakeWithDictionaryRepresentation(CFDictionaryGetValue(d, kCGWindowBounds), &r);
        char title[64] = "";
        CFStringRef t = CFDictionaryGetValue(d, kCGWindowName);
        if (t)
            CFStringGetCString(t, title, sizeof title, kCFStringEncodingUTF8);
        printf(" [%lld \"%s\" %g,%g %gx%g%s]", n, title, r.origin.x, r.origin.y, r.size.width, r.size.height,
               CFDictionaryContainsKey(d, kCGWindowIsOnscreen) ? " on" : "");
    }
    printf("\n");
    CFRelease(a);
}

/* Obsolete in the SDK, but still imported. */
CFDictionaryRef current_mode(CGDirectDisplayID d) __asm__("_CGDisplayCurrentMode");
CGError switch_mode(CGDirectDisplayID d, CFDictionaryRef mode) __asm__("_CGDisplaySwitchToMode");
CGError register_refresh(CGScreenRefreshCallback callback, void *info) __asm__("_CGRegisterScreenRefreshCallback");
void unregister_refresh(CGScreenRefreshCallback callback, void *info) __asm__("_CGUnregisterScreenRefreshCallback");
typedef void (^frame_handler)(int32_t status, uint64_t time, IOSurfaceRef surface, const void *update);
CFTypeRef stream_create(CGDirectDisplayID d, size_t w, size_t h, int32_t format, CFDictionaryRef properties,
                        dispatch_queue_t queue, frame_handler handler) __asm__("_CGDisplayStreamCreateWithDispatchQueue");
CGError stream_start(CFTypeRef s) __asm__("_CGDisplayStreamStart");
CGError stream_stop(CFTypeRef s) __asm__("_CGDisplayStreamStop");
const CGRect *update_rects(const void *u, int32_t type, size_t *count) __asm__("_CGDisplayStreamUpdateGetRects");

static void
configuration(void)
{
    CGDirectDisplayID d = CGMainDisplayID();
    CGDisplayModeRef mode = CGDisplayCopyDisplayMode(d);
    CGDisplayConfigRef c = NULL;
    printf("begin configuration: %d\n", CGBeginDisplayConfiguration(&c));
    printf("origin %d mode %d no mode %d\n", CGConfigureDisplayOrigin(c, d, 0, 0),
           CGConfigureDisplayWithDisplayMode(c, d, mode, NULL), CGConfigureDisplayWithDisplayMode(c, d, NULL, NULL));
    printf("stop mirroring %d mirror itself %d unknown display %d\n", CGConfigureDisplayMirrorOfDisplay(c, d, 0),
           CGConfigureDisplayMirrorOfDisplay(c, d, d), CGConfigureDisplayOrigin(c, d + 99, 0, 0));
    printf("complete %d\n", CGCompleteDisplayConfiguration(c, kCGConfigureForSession));
    CGBeginDisplayConfiguration(&c);
    printf("cancel %d\n", CGCancelDisplayConfiguration(c));
    CGDisplayModeRelease(mode);
    int64_t w = 0, h = 0;
    CFDictionaryRef m = current_mode(d);
    CFNumberGetValue(CFDictionaryGetValue(m, CFSTR("Width")), kCFNumberSInt64Type, &w);
    CFNumberGetValue(CFDictionaryGetValue(m, CFSTR("Height")), kCFNumberSInt64Type, &h);
    printf("current mode %lldx%lld switch to it %d\n", w, h, switch_mode(d, m));
    CGOpenGLDisplayMask mask = CGDisplayIDToOpenGLDisplayMask(d);
    printf("mask round trip %d\n", mask && CGOpenGLDisplayMaskToDisplayID(mask) == d);

    CGGammaValue r[256], g[256], b[256];
    uint32_t n = 0;
    printf("gamma capacity %u get %d", CGDisplayGammaTableCapacity(d), CGGetDisplayTransferByTable(d, 256, r, g, b, &n));
    printf(" samples %u first %g last %g\n", n, r[0], r[n - 1]);
    printf("set the identity %d", CGSetDisplayTransferByTable(d, n, r, g, b));
    for (uint32_t i = 0; i < n; i++)
        r[i] /= 2;
    printf(" anything else %d by formula %d %d\n", CGSetDisplayTransferByTable(d, n, r, g, b),
           CGSetDisplayTransferByFormula(d, 0, 1, 1, 0, 1, 1, 0, 1, 1), CGSetDisplayTransferByFormula(d, 0, 1, 2, 0, 1, 2, 0, 1, 2));
}

/* A stream's first frame is the whole screen, a later one says what changed, and a last call says it stopped. */
static void
stream(uint32_t window)
{
    dispatch_queue_t queue = dispatch_queue_create("ws-test.stream", NULL);
    dispatch_semaphore_t frame = dispatch_semaphore_create(0), stopped = dispatch_semaphore_create(0);
    __block int frames = 0;
    CFTypeRef s = stream_create(CGMainDisplayID(), 800, 600, 'BGRA', NULL, queue,
        ^(int32_t status, uint64_t time, IOSurfaceRef surface, const void *update) {
            if (status == 3) {  /* stopped */
                printf("stream stopped: surface %d\n", surface != NULL);
                dispatch_semaphore_signal(stopped);
            }
            if (status)  /* idle */
                return;
            size_t n = 0;
            const CGRect *rects = update_rects(update, 2, &n);  /* dirty */
            CGRect all = CGRectNull;
            for (size_t i = 0; i < n; i++)
                all = CGRectUnion(all, rects[i]);
            IOSurfaceLock(surface, kIOSurfaceLockReadOnly, NULL);
            const uint8_t *p = (const uint8_t *)IOSurfaceGetBaseAddress(surface) + 100 * IOSurfaceGetBytesPerRow(surface) + 100 * 4;
            printf("stream frame %d: %zux%zu time %d dirty %g,%g %gx%g pixel %d %d %d\n", ++frames, IOSurfaceGetWidth(surface),
                   IOSurfaceGetHeight(surface), time != 0, all.origin.x, all.origin.y, all.size.width, all.size.height, p[2],
                   p[1], p[0]);
            IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, NULL);
            dispatch_semaphore_signal(frame);
        });
    printf("stream: %d start %d\n", s != NULL, s ? stream_start(s) : -1);
    if (!s)
        return;
    dispatch_time_t (^soon)(void) = ^{ return dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC); };
    printf("first frame: %s\n", dispatch_semaphore_wait(frame, soon()) ? "none" : "came");
    FWSOrderWindow(window, FWS_ORDER_ABOVE, 0);
    printf("after ordering a window in: %s\n", dispatch_semaphore_wait(frame, soon()) ? "none" : "came");
    printf("stop %d\n", stream_stop(s));
    printf("stopped: %s\n", dispatch_semaphore_wait(stopped, soon()) ? "not told" : "told");
    CFRelease(s);
}

static CGRect refreshed;
static void
refresh(uint32_t count, const CGRect *rects, void *info)
{
    (void)info;
    for (uint32_t i = 0; i < count; i++)
        refreshed = CGRectUnion(refreshed, rects[i]);
    CFRunLoopStop(CFRunLoopGetCurrent());
}

static void
screen_refresh(uint32_t window)
{
    refreshed = CGRectNull;
    printf("register for refreshes: %d\n", register_refresh(refresh, NULL));
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.3, false);  /* (the baseline) */
    refreshed = CGRectNull;
    FWSOrderWindow(window, FWS_ORDER_OUT, 0);
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 5, false);
    printf("refreshed: %g,%g %gx%g\n", refreshed.origin.x, refreshed.origin.y, refreshed.size.width, refreshed.size.height);
    unregister_refresh(refresh, NULL);
}

/* Waiting on the event port, and taking Quartz events without a handler. */
CGError CGSGetEventPort(int connection, mach_port_t *port);
CGEventRef CGEventCreateNextEvent(int connection);

static void
event_port(uint32_t window)
{
    mach_port_t port = MACH_PORT_NULL;
    CGEventRef e;
    FWSEvent old;
    FWSOrderWindow(window, FWS_ORDER_ABOVE, 0);
    snapshot();
    while (FWSNextEvent(&old, false))
        ;
    printf("event port: %d", CGSGetEventPort(0, &port));
    printf(" %s\n", port ? "yes" : "none");
    for (int round = 0; round < 3; round++) {
        struct { mach_msg_header_t header; char room[64]; } m;
        kern_return_t k;
        int count = 0;
        if (round) {
            event(FWS_EVENT_LEFT_DOWN, 40 + round, 50, 0);
            event(FWS_EVENT_LEFT_UP, 40 + round, 50, 0);
        }
        while (count < 2) {
            memset(&m, 0, sizeof m);
            k = mach_msg(&m.header, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof m, port, round ? 3000 : 300, MACH_PORT_NULL);
            while ((e = CGEventCreateNextEvent(0))) {
                CGPoint at = CGEventGetLocation(e);
                printf("  type %d at %g, %g\n", (int)CGEventGetType(e), at.x, at.y);
                CFRelease(e);
                count++;
            }
            if (k != KERN_SUCCESS || !round)
                break;
        }
        printf("  %d events\n", count);
    }
}

int
main(int argc, char **argv)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    const char *server = argc > 1 ? argv[1] : "/usr/libexec/finch-windowserver";
    char sock[64];
    snprintf(sock, sizeof sock, "/tmp/finch-ws-test.%d", getpid());
    setenv(FWS_SOCKET_ENV, sock, 1);
    pid_t pid;
    char *args[] = {(char *)server, "--headless", "--size", "400x300", "--scale", "2", NULL};
    if (posix_spawn(&pid, server, NULL, NULL, args, environ)) {
        printf("can't start %s\n", server);
        return 1;
    }
    for (int i = 0; i < 100 && !FWSConnect(); i++)
        usleep(20000);
    FWSDisplayInfo d;
    printf("connected: %d\n", FWSGetDisplayInfo(&d));
    FWSSetCursorVisible(false);  /* keep the cursor out of the sampled pixels */
    printf("display: %gx%g scale %g refresh %g\n", d.width, d.height, d.scale, d.refresh);
    printf("main display bounds: %g %g\n", CGDisplayBounds(CGMainDisplayID()).size.width,
           CGDisplayBounds(CGMainDisplayID()).size.height);

    uint32_t a = FWSCreateWindow((FWSRect){50, 40, 200, 150}, 0, FWS_WINDOW_OPAQUE);
    uint32_t b = FWSCreateWindow((FWSRect){150, 120, 200, 120}, 0, 0);
    uint32_t pw, ph, row;
    FWSWindowBuffer(a, &pw, &ph, &row);
    printf("window %u buffer %ux%u, row %u\n", a, pw, ph, row);
    FWSSetWindowTitle(a, "Red");
    FWSSetWindowTitle(b, "Blue");
    fill(a, 1, 0, 0, 1);
    fill(b, 0, 0, 1, 0.5);
    list("before ordering");
    snapshot();
    sample("desktop where a would be", 100, 100);
    FWSOrderWindow(a, FWS_ORDER_ABOVE, 0);
    FWSOrderWindow(b, FWS_ORDER_ABOVE, 0);
    snapshot();
    sample("a only", 60, 50);
    sample("overlap, b above", 200, 150);
    sample("b only", 300, 220);
    sample("desktop", 10, 10);
    list("ordered");
    FWSOrderWindow(a, FWS_ORDER_ABOVE, b);
    snapshot();
    sample("overlap, a above", 200, 150);
    list("a above b");

    /* input */
    event(FWS_EVENT_LEFT_DOWN, 300, 220, 0);
    expect_event("click in b");
    event(FWS_EVENT_LEFT_DRAGGED, 100, 60, 0);
    expect_event("drag captured by b");
    event(FWS_EVENT_LEFT_UP, 100, 60, 0);
    expect_event("release to b");
    event(FWS_EVENT_LEFT_DOWN, 100, 60, 0);
    expect_event("click in a");
    event(FWS_EVENT_LEFT_UP, 100, 60, 0);
    expect_event("release in a");
    event(FWS_EVENT_LEFT_DOWN, 100, 60, 0);
    expect_event("double click in a");
    event(FWS_EVENT_LEFT_UP, 100, 60, 0);
    expect_event("release");
    FWSMakeKeyWindow(b);
    event(FWS_EVENT_KEY_DOWN, 0, 0, 0x00);
    expect_event("key to b");
    event(FWS_EVENT_MOUSE_MOVED, 10, 10, 0);
    event(FWS_EVENT_KEY_UP, 0, 0, 0x00);
    expect_event("key up to b (moving over the desktop sends nothing)");

    /* move and resize */
    FWSSetWindowFrame(a, (FWSRect){0, 0, 100, 80});
    FWSWindowBuffer(a, &pw, &ph, &row);
    printf("resized buffer %ux%u, row %u\n", pw, ph, row);
    fill(a, 0, 1, 0, 1);
    snapshot();
    sample("moved and resized a", 20, 20);
    sample("where a was", 60, 100);
    FWSOrderWindow(b, FWS_ORDER_OUT, 0);
    snapshot();
    sample("b ordered out", 300, 220);
    list("b out");
    FWSDestroyWindow(a);
    list("a destroyed");

    /* the display */
    configuration();
    uint32_t c = FWSCreateWindow((FWSRect){32, 32, 64, 64}, 0, FWS_WINDOW_OPAQUE);
    fill(c, 1, 1, 0, 1);
    stream(c);
    screen_refresh(c);
    event_port(c);

    kill(pid, SIGTERM);
    waitpid(pid, NULL, 0);
    unlink(sock);
    return 0;
}
