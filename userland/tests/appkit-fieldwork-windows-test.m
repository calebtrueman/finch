/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-appkit-fieldwork-windows-test: placing windows in Fieldwork
 * (docs/design/FIELDWORK.md) on a headless window server, by the pointer:
 * edges that hold a dragged window and the guides that show it, the zones
 * Option shows, Escape, double-clicking the title bar, full screen, and that
 * a window hears the pointer leave for another. Finch-only: compare with the
 * .expected file.
 *
 *   finch-appkit-fieldwork-windows-test SERVER [folder for the pictures]
 */
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>
#include "../WindowServer/FinchWSProtocol.h"

extern char **environ;
bool FWSConnect(void);
void FWSPostEvent(const FWSEvent *e);
CGImageRef FWSCopyScreenImage(void);
void FWSSetCursorVisible(bool v);
void FWSActivateApplication(int32_t pid);
size_t FWSListClients(int32_t *pids, size_t room);
bool FWSGetInputState(FWSInputState *st);

static NSString *folder;
static NSMutableArray<dispatch_block_t> *steps;
static NSUInteger next_step;

static void
show(const char *what, NSWindow *w)
{
    NSRect f = w.frame;
    printf("%s: %g,%g %gx%g\n", what, f.origin.x, f.origin.y, f.size.width, f.size.height);
}

/* When events happen, as they say: each step is 0.12 seconds after the one before, however long the test
   takes to get to it (in an emulated guest that can be more than a double click's half second). */
static double event_time;

/* Once the server has answered, what it was sent before is dealt with, and the event it made of that is
   here: the application has it before the next step, however slow the two are. */
static void
arrived(void)
{
    FWSInputState st;
    FWSGetInputState(&st);
}

/* A pointer event at a point of the screen, y up as AppKit has it. */
static void
post(uint32_t type, double x, double y, uint64_t modifiers)
{
    FWSEvent e = {.type = type, .screen_x = x, .screen_y = 600 - y, .modifiers = modifiers, .timestamp = event_time};
    FWSPostEvent(&e);
    arrived();
}

static void
picture(NSString *name)
{
    if (!folder)
        return;
    CGImageRef im = FWSCopyScreenImage();
    NSURL *url = [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:name]];
    CGImageDestinationRef d = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, CFSTR("public.png"), 1, NULL);
    CGImageDestinationAddImage(d, im, NULL);
    CGImageDestinationFinalize(d);
    CFRelease(d);
    CGImageRelease(im);
}

/* Whether the screen has the accent colour at a point (y up). */
static BOOL
accent_at(double x, double y)
{
    CGImageRef im = FWSCopyScreenImage();
    CFDataRef data = CGDataProviderCopyData(CGImageGetDataProvider(im));
    const uint8_t *p = CFDataGetBytePtr(data) + (size_t)((600 - y) * 2) * CGImageGetBytesPerRow(im) + (size_t)(x * 2) * 4;
    BOOL is = abs(p[2] - 0x3d) < 8 && abs(p[1] - 0x70) < 8 && abs(p[0] - 0x58) < 8;
    CFRelease(data);
    CGImageRelease(im);
    return is;
}

/* Each step runs once the events before it have been dealt with, inside a drag's loop too. */
static void
step(dispatch_block_t b)
{
    [steps addObject:[b copy]];
}

static void
run_steps(void)
{
    next_step = 0;
    double pause = getenv("FINCH_TEST_TICK") ? atof(getenv("FINCH_TEST_TICK")) : 0.12;
    NSTimer *t = [NSTimer timerWithTimeInterval:pause repeats:YES block:^(NSTimer *x) {
      event_time += 0.12;
      if (next_step < steps.count)
          steps[next_step++]();
    }];
    [NSRunLoop.currentRunLoop addTimer:t forMode:NSRunLoopCommonModes];
    [NSRunLoop.currentRunLoop addTimer:t forMode:NSEventTrackingRunLoopMode];
    while (next_step < steps.count) {
        NSEvent *e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]
                                           inMode:NSDefaultRunLoopMode dequeue:YES];
        if (e)
            [NSApp sendEvent:e];
        [NSApp updateWindows];
    }
    [t invalidate];
    [steps removeAllObjects];
}

@interface Tracked : NSView
@end
@implementation Tracked
- (void)mouseEntered:(NSEvent *)e { printf("pointer in\n"); }
- (void)mouseExited:(NSEvent *)e { printf("pointer out\n"); }
@end

@interface Screens : NSObject <NSWindowDelegate>
@end
@implementation Screens
- (void)windowWillEnterFullScreen:(NSNotification *)n { printf("will enter full screen\n"); }
- (void)windowDidEnterFullScreen:(NSNotification *)n { printf("did enter full screen\n"); }
- (void)windowWillExitFullScreen:(NSNotification *)n { printf("will exit full screen\n"); }
- (void)windowDidExitFullScreen:(NSNotification *)n { printf("did exit full screen\n"); }
@end

static NSWindow *
window(NSString *title, NSRect r)
{
    NSWindow *w = [[NSWindow alloc] initWithContentRect:r
                                              styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
                                                backing:NSBackingStoreBuffered defer:NO];
    w.releasedWhenClosed = NO;
    w.title = title;
    [w setFrame:r display:NO];
    [w makeKeyAndOrderFront:nil];
    return w;
}

int
main(int argc, char **argv)
{
    if (argc < 2)
        return 2;
    if (!strcmp(argv[1], "other")) { /* another process that the window server knows */
        FWSConnect();
        pause();
        return 0;
    }
    setenv("FINCH_THEME", "Fieldwork", 1);
    event_time = NSProcessInfo.processInfo.systemUptime;
    setvbuf(stdout, NULL, _IOLBF, 0);
    char sock[64];
    snprintf(sock, sizeof sock, "/tmp/finch-fww-test.%d", getpid());
    setenv(FWS_SOCKET_ENV, sock, 1);
    pid_t server;
    char *sargs[] = {argv[1], "--headless", "--size", "800x600", "--scale", "2", NULL};
    if (posix_spawn(&server, argv[1], NULL, NULL, sargs, environ))
        return 1;
    for (int i = 0; i < 6000 && !FWSConnect(); i++)
        usleep(20000);
    @autoreleasepool {
        folder = argc > 2 ? @(argv[2]) : nil;
        steps = [NSMutableArray array];
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        [NSApp finishLaunching];
        FWSSetCursorVisible(false);
        NSRect bench = NSScreen.mainScreen.visibleFrame;
        printf("workbench: %g,%g %gx%g\n", bench.origin.x, bench.origin.y, bench.size.width, bench.size.height);
        NSWindow *b = window(@"Reference", NSMakeRect(480, 200, 240, 200));
        NSWindow *a = window(@"Drawing", NSMakeRect(100, 260, 220, 160));
        Tracked *view = [[Tracked alloc] initWithFrame:a.contentView.bounds];
        [view addTrackingArea:[[NSTrackingArea alloc] initWithRect:view.bounds
                                                          options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways
                                                            owner:view userInfo:nil]];
        [a.contentView addSubview:view];
        Screens *d = [Screens new];
        a.delegate = d;
        const uint64_t option = NSEventModifierFlagOption;

        printf("-- the pointer leaves for another window\n");
        step(^{ post(FWS_EVENT_MOUSE_MOVED, 200, 300, 0); });
        step(^{ post(FWS_EVENT_MOUSE_MOVED, 600, 300, 0); });
        step(^{ post(FWS_EVENT_MOUSE_MOVED, 200, 300, 0); });
        step(^{ post(FWS_EVENT_MOUSE_MOVED, 400, 100, 0); });
        step(^{});
        run_steps();

        printf("-- held at another window's edges\n");
        /* its right edge comes to 477: held at 480. Its top to 403: held at 400 */
        step(^{ post(FWS_EVENT_LEFT_DOWN, 210, 412, 0); });
        step(^{ post(FWS_EVENT_LEFT_DRAGGED, 300, 412, 0); });
        step(^{ post(FWS_EVENT_LEFT_DRAGGED, 367, 395, 0); });
        step(^{
          show("near", a);
          printf("guides: across %d up %d\n", accent_at(480.25, 394 - 200), accent_at(728, 400.5));
          picture(@"2026-12-27-fieldwork-guides.png");
        });
        step(^{ post(FWS_EVENT_LEFT_DRAGGED, 340, 370, 0); });
        step(^{ show("let go of", a); });
        step(^{ post(FWS_EVENT_LEFT_DRAGGED, 367, 395, 0); });
        step(^{ post(FWS_EVENT_LEFT_UP, 367, 395, 0); });
        step(^{
          show("dropped", a);
          printf("guides: across %d up %d\n", accent_at(480.25, 394 - 200), accent_at(728, 400.5));
        });
        run_steps();

        printf("-- Escape puts it back\n");
        NSRect was = a.frame;
        double x = NSMinX(was) + 110, y = NSMaxY(was) - 8;
        step(^{ post(FWS_EVENT_LEFT_DOWN, x, y, 0); });
        step(^{ post(FWS_EVENT_LEFT_DRAGGED, x - 100, y - 90, 0); });
        step(^{ show("dragged", a); });
        step(^{
          FWSEvent e = {.type = FWS_EVENT_KEY_DOWN, .key_code = 53, .length = 1, .characters = {0x1b}, .unmodified = {0x1b}};
          FWSPostEvent(&e);
          arrived();
        });
        step(^{ post(FWS_EVENT_LEFT_UP, x - 100, y - 90, 0); });
        step(^{ show("escaped", a); });
        run_steps();

        printf("-- Option shows the zones\n");
        step(^{ post(FWS_EVENT_LEFT_DOWN, x, y, option); });
        step(^{ post(FWS_EVENT_LEFT_DRAGGED, 100, 300, option); });
        step(^{ picture(@"2026-12-27-fieldwork-zones.png"); });
        step(^{ post(FWS_EVENT_LEFT_UP, 100, 300, option); });
        step(^{ show("left half", a); });
        step(^{ double t = NSMaxY(a.frame) - 8; post(FWS_EVENT_LEFT_DOWN, 230, t, 0); });
        step(^{ post(FWS_EVENT_LEFT_DRAGGED, 330, 400, 0); });
        step(^{ post(FWS_EVENT_LEFT_DRAGGED, 340, 410, 0); });
        step(^{ post(FWS_EVENT_LEFT_UP, 340, 410, 0); });
        step(^{ show("dragged away, its own size", a); });
        run_steps();
        for (int i = 0; i < 4; i++) {
            double to[4][2] = {{90, 560}, {790, 10}, {790, 300}, {420, 300}};
            static const char *const names[4] = {"top left", "bottom right", "right half", "the workbench"};
            double px = to[i][0], py = to[i][1];
            step(^{ post(FWS_EVENT_LEFT_DOWN, NSMidX(a.frame), NSMaxY(a.frame) - 8, option); });
            step(^{ post(FWS_EVENT_LEFT_DRAGGED, px, py, option); });
            step(^{ post(FWS_EVENT_LEFT_UP, px, py, option); });
            step(^{ show(names[i], a); });
        }
        run_steps();

        printf("-- a double-click in the title bar\n");
        [a setFrame:NSMakeRect(150, 150, 300, 200) display:YES];
        for (int i = 0; i < 2; i++) {
            for (int click = 0; click < 2; click++) {
                step(^{ post(FWS_EVENT_LEFT_DOWN, 300, NSMaxY(a.frame) - 8, 0); });
                step(^{ post(FWS_EVENT_LEFT_UP, 300, NSMaxY(a.frame) - 8, 0); });
            }
            step(^{ show(i ? "again" : "once", a); });
            step(^{ usleep(600000), event_time += 0.6; }); /* (or it's a triple click) */
        }
        run_steps();
        printf("zoomed %d\n", a.isZoomed);
        [a zoom:nil];
        printf("zoomed %d\n", a.isZoomed);
        [a zoom:nil];
        show("zoomed and back", a);

        printf("-- a window made key before the news of another app's turn is heard\n");
        [b makeKeyWindow];
        step(^{ arrived(); });
        run_steps();
        pid_t other = 0;
        char *oargs[] = {argv[0], "other", NULL};
        posix_spawn(&other, argv[0], NULL, NULL, oargs, environ);
        int32_t clients[8];
        for (int i = 0; i < 3000 && FWSListClients(clients, 8) < 2; i++)
            usleep(20000);
        FWSActivateApplication(other);
        [a makeKeyWindow];
        step(^{ arrived(); });
        step(^{ printf("the app is active %d, the window key %d\n", NSApp.isActive, a.isKeyWindow); });
        run_steps();

        kill(other, SIGTERM);
        waitpid(other, NULL, 0);

        printf("-- full screen\n");
        [a toggleFullScreen:nil];
        show("full screen", a);
        printf("full screen style %d\n", (a.styleMask & NSWindowStyleMaskFullScreen) != 0);
        [a toggleFullScreen:nil];
        show("windowed", a);
        [b close];
        [a close];
    }
    kill(server, SIGTERM);
    waitpid(server, NULL, 0);
    unlink(sock);
    return 0;
}
